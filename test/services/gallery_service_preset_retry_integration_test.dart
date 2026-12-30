import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/daos/plugin_installations_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/gallery_models.dart';
import 'package:nt_helper/models/sd_card_file_system.dart';
import 'package:nt_helper/services/gallery_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _MockSettingsService extends Mock implements SettingsService {}

class _MockAppDatabase extends Mock implements AppDatabase {}

class _MockMetadataDao extends Mock implements MetadataDao {}

class _MockPluginInstallationsDao extends Mock
    implements PluginInstallationsDao {}

class _MockDistingMidiManager extends Mock implements IDistingMidiManager {}

/// Minimal FAT32-like in-memory SD card filesystem backing a mocked
/// [IDistingMidiManager] for multi-chunk upload and retry integration tests.
class _InMemorySdCard {
  final Set<String> directories = {
    '/',
    '/presets',
    '/programs',
    '/programs/lua',
  };
  final Map<String, List<int>> files = {};

  final Map<String, String> _dirCaseMap = {
    '/': '/',
    '/presets': '/presets',
    '/programs': '/programs',
    '/programs/lua': '/programs/lua',
  };
  final Map<String, String> _fileCaseMap = {};

  int listingCalls = 0;
  int deleteCalls = 0;

  void seedFile(String path, List<int> bytes) {
    final parent = _parentOf(path);
    _addDirRecursive(parent);
    final key = path.toLowerCase();
    final canonical = _fileCaseMap[key] ?? path;
    _fileCaseMap[key] = canonical;
    files[canonical] = List<int>.from(bytes);
  }

  List<int>? readFile(String path) {
    final canonical = _fileCaseMap[path.toLowerCase()];
    return canonical == null ? null : files[canonical];
  }

  bool hasFile(String path) => _fileCaseMap.containsKey(path.toLowerCase());

  void _addDirRecursive(String dir) {
    if (dir.isEmpty || dir == '/') return;
    final parent = _parentOf(dir);
    if (parent != dir) _addDirRecursive(parent);
    final key = dir.toLowerCase();
    if (!_dirCaseMap.containsKey(key)) {
      _dirCaseMap[key] = dir;
      directories.add(dir);
    }
  }

  static String _parentOf(String p) {
    final idx = p.lastIndexOf('/');
    if (idx <= 0) return '/';
    return p.substring(0, idx);
  }

  static String _basenameOf(String p) {
    final idx = p.lastIndexOf('/');
    return idx < 0 ? p : p.substring(idx + 1);
  }

  DirectoryListing list(String path) {
    listingCalls++;
    final normalized = path.length > 1 && path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
    final lowerDir = normalized.toLowerCase();
    if (!_dirCaseMap.containsKey(lowerDir)) {
      throw const SdCardOperationException(
        operation: SdCardOperation.directoryListing,
        message: 'No path',
      );
    }

    final entries = <DirectoryEntry>[];
    for (final dir in directories) {
      if (dir == '/') continue;
      if (_parentOf(dir).toLowerCase() == lowerDir) {
        entries.add(
          DirectoryEntry(
            name: _basenameOf(dir),
            attributes: 0x10,
            date: 0,
            time: 0,
            size: 0,
          ),
        );
      }
    }
    for (final entry in files.entries) {
      if (_parentOf(entry.key).toLowerCase() == lowerDir) {
        entries.add(
          DirectoryEntry(
            name: _basenameOf(entry.key),
            attributes: 0x20,
            date: 0,
            time: 0,
            size: entry.value.length,
          ),
        );
      }
    }
    return DirectoryListing(entries: entries);
  }

  SdCardStatus createDir(String path) {
    final key = path.toLowerCase();
    if (_dirCaseMap.containsKey(key)) {
      return SdCardStatus(success: false, message: 'Directory exists');
    }
    final parent = _parentOf(path);
    if (!_dirCaseMap.containsKey(parent.toLowerCase())) {
      return SdCardStatus(success: false, message: 'Parent missing');
    }
    _dirCaseMap[key] = path;
    directories.add(path);
    return SdCardStatus(success: true, message: 'ok');
  }

  SdCardStatus writeChunk(
    String path,
    Uint8List data,
    int position, {
    required bool createAlways,
  }) {
    final parent = _parentOf(path);
    if (!_dirCaseMap.containsKey(parent.toLowerCase())) {
      return SdCardStatus(success: false, message: 'Parent missing');
    }
    final key = path.toLowerCase();
    final canonical = _fileCaseMap[key] ?? path;
    _fileCaseMap[key] = canonical;

    if (createAlways) {
      files[canonical] = <int>[];
    } else if (!files.containsKey(canonical)) {
      return SdCardStatus(success: false, message: 'File does not exist');
    }

    final buffer = files[canonical]!;
    final end = position + data.length;
    if (buffer.length < end) {
      buffer.addAll(List<int>.filled(end - buffer.length, 0));
    }
    for (var i = 0; i < data.length; i++) {
      buffer[position + i] = data[i];
    }
    return SdCardStatus(success: true, message: 'ok');
  }

  SdCardStatus deleteFile(String path) {
    deleteCalls++;
    final key = path.toLowerCase();
    final canonical = _fileCaseMap.remove(key);
    if (canonical == null) {
      return SdCardStatus(success: false, message: 'No file');
    }
    files.remove(canonical);
    return SdCardStatus(success: true, message: 'ok');
  }
}

List<int> _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

GalleryPlugin _luaPlugin() => const GalleryPlugin(
  id: 'retry-test',
  name: 'Retry Test Plugin',
  description: 'Plugin with multi-chunk bundled presets',
  type: GalleryPluginType.lua,
  author: 'author',
  repository: PluginRepository(
    owner: 'owner',
    name: 'repo',
    url: 'https://example.invalid/owner/repo',
  ),
  releases: PluginReleases(latest: 'v1.0.0'),
  installation: PluginInstallation(targetPath: 'programs/lua'),
);

void main() {
  late GalleryService service;
  late DistingCubit cubit;
  late _MockDistingMidiManager mockDisting;
  late _InMemorySdCard sd;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    registerFallbackValue(Uint8List(0));
  });

  setUp(() {
    service = GalleryService(
      settingsService: _MockSettingsService(),
      fileInstallRetryBaseDelay: Duration.zero,
    );
    sd = _InMemorySdCard();
    final mockDatabase = _MockAppDatabase();
    final mockMetadataDao = _MockMetadataDao();
    final mockInstallationsDao = _MockPluginInstallationsDao();
    mockDisting = _MockDistingMidiManager();

    when(() => mockDatabase.metadataDao).thenReturn(mockMetadataDao);
    when(() => mockDatabase.pluginInstallationsDao)
        .thenReturn(mockInstallationsDao);
    when(
      () => mockInstallationsDao.recordPluginByPath(
        installationPath: any(named: 'installationPath'),
        pluginName: any(named: 'pluginName'),
        pluginType: any(named: 'pluginType'),
        totalBytes: any(named: 'totalBytes'),
        pluginId: any(named: 'pluginId'),
        pluginVersion: any(named: 'pluginVersion'),
      ),
    ).thenAnswer((_) async => 1);

    when(() => mockDisting.requestWake()).thenAnswer((_) async {});
    when(() => mockDisting.requestDirectoryListing(any())).thenAnswer(
      (invocation) async =>
          sd.list(invocation.positionalArguments.first as String),
    );
    when(() => mockDisting.requestDirectoryCreate(any())).thenAnswer(
      (invocation) async =>
          sd.createDir(invocation.positionalArguments.first as String),
    );
    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final targetPath = invocation.positionalArguments[0] as String;
      final data = invocation.positionalArguments[1] as Uint8List;
      final position = invocation.positionalArguments[2] as int;
      final createAlways =
          invocation.namedArguments[#createAlways] as bool? ?? false;
      return sd.writeChunk(
        targetPath,
        data,
        position,
        createAlways: createAlways,
      );
    });
    when(() => mockDisting.requestFileDelete(any())).thenAnswer(
      (invocation) async =>
          sd.deleteFile(invocation.positionalArguments.first as String),
    );

    cubit = DistingCubit(
      mockDatabase,
      midiCommand: MockMidiCommand(),
      pacingDelay: (_) async {},
    );
    cubit.emit(
      DistingStateSynchronized(
        disting: mockDisting,
        distingVersion: '1.15.0',
        firmwareVersion: FirmwareVersion('1.15.0'),
        presetName: 'Test',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
        inputDevice: null,
        outputDevice: null,
        loading: false,
        offline: false,
        screenshot: null,
        demo: false,
        videoStream: null,
      ),
    );
  });

  tearDown(() async {
    service.dispose();
    await cubit.close();
  });

  test('retries mid-upload chunk failure on multi-chunk preset and reports installed, not skipped', () async {
    final presetBytes = Uint8List.fromList(
      List.generate(1100, (i) => 0x20 + (i % 60)),
    );
    var failedChunk512Once = false;

    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final targetPath = invocation.positionalArguments[0] as String;
      final data = invocation.positionalArguments[1] as Uint8List;
      final position = invocation.positionalArguments[2] as int;
      final createAlways =
          invocation.namedArguments[#createAlways] as bool? ?? false;

      if (targetPath == '/presets/P/demo.json' &&
          position == 512 &&
          !failedChunk512Once) {
        failedChunk512Once = true;
        return SdCardStatus(success: false, message: 'Transient SD error');
      }
      return sd.writeChunk(
        targetPath,
        data,
        position,
        createAlways: createAlways,
      );
    });

    final result = await service.installLocalPluginZip(
      _zip({
        'x.lua': utf8.encode('-- lua'),
        'presets/P/demo.json': presetBytes,
      }),
      'plugin.zip',
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
    );

    expect(failedChunk512Once, isTrue);
    expect(result.presetResult, isNotNull);
    expect(result.presetResult!.installedPresets, ['/presets/P/demo.json']);
    expect(result.presetResult!.skippedPresets, isEmpty);
    expect(result.presetResult!.failedPresets, isEmpty);
    expect(result.presetResult!.formatSummary(), 'Installed 1 preset');
    expect(sd.readFile('/presets/P/demo.json'), equals(presetBytes));
    expect(sd.deleteCalls, 0);
  });

  test('reports failed and deletes partial file when every retry fails at chunk 512, allowing later reinstall', () async {
    final presetBytes = Uint8List.fromList(
      List.generate(1100, (i) => 0x30 + (i % 50)),
    );
    var failChunk512 = true;

    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final targetPath = invocation.positionalArguments[0] as String;
      final data = invocation.positionalArguments[1] as Uint8List;
      final position = invocation.positionalArguments[2] as int;
      final createAlways =
          invocation.namedArguments[#createAlways] as bool? ?? false;

      if (targetPath == '/presets/P/demo.json' &&
          position == 512 &&
          failChunk512) {
        throw TimeoutException('Chunk timed out');
      }
      return sd.writeChunk(
        targetPath,
        data,
        position,
        createAlways: createAlways,
      );
    });

    final zipBytes = _zip({
      'x.lua': utf8.encode('-- lua'),
      'presets/P/demo.json': presetBytes,
    });

    final firstResult = await service.installLocalPluginZip(
      zipBytes,
      'plugin.zip',
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
    );

    expect(firstResult.presetResult!.installedPresets, isEmpty);
    expect(firstResult.presetResult!.skippedPresets, isEmpty);
    expect(firstResult.presetResult!.failedPresets.keys, [
      '/presets/P/demo.json',
    ]);
    expect(
      firstResult.presetResult!.formatSummary(),
      'Failed to install 1 preset',
    );
    expect(sd.hasFile('/presets/P/demo.json'), isFalse);
    expect(sd.deleteCalls, 1);

    failChunk512 = false;
    final secondResult = await service.installLocalPluginZip(
      zipBytes,
      'plugin.zip',
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
    );

    expect(secondResult.presetResult!.installedPresets, [
      '/presets/P/demo.json',
    ]);
    expect(secondResult.presetResult!.skippedPresets, isEmpty);
    expect(secondResult.presetResult!.failedPresets, isEmpty);
    expect(sd.readFile('/presets/P/demo.json'), equals(presetBytes));
  });

  test('reports failed and never skipped when every retry fails and device is unreachable during cleanup', () async {
    final presetBytes = Uint8List.fromList(
      List.generate(1100, (i) => 0x41 + (i % 26)),
    );
    var chunk512Attempts = 0;

    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final targetPath = invocation.positionalArguments[0] as String;
      final data = invocation.positionalArguments[1] as Uint8List;
      final position = invocation.positionalArguments[2] as int;
      final createAlways =
          invocation.namedArguments[#createAlways] as bool? ?? false;

      if (targetPath == '/presets/P/demo.json' && position == 512) {
        chunk512Attempts++;
        throw StateError('Device unreachable');
      }
      return sd.writeChunk(
        targetPath,
        data,
        position,
        createAlways: createAlways,
      );
    });
    when(() => mockDisting.requestFileDelete(any()))
        .thenThrow(StateError('Device unreachable'));

    final result = await service.installLocalPluginZip(
      _zip({
        'x.lua': utf8.encode('-- lua'),
        'presets/P/demo.json': presetBytes,
      }),
      'plugin.zip',
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
    );

    expect(chunk512Attempts, 3);
    expect(result.presetResult!.installedPresets, isEmpty);
    expect(result.presetResult!.skippedPresets, isEmpty);
    expect(result.presetResult!.failedPresets.keys, ['/presets/P/demo.json']);
    expect(result.presetResult!.formatSummary(), 'Failed to install 1 preset');
    verify(() => mockDisting.requestFileDelete('/presets/P/demo.json'))
        .called(1);
  });

  test('never overwrites or deletes a pre-existing preset across listing retries and alongside a retried new preset', () async {
    final userBytes = utf8.encode('{"user":"custom-do-not-touch"}');
    final newPresetBytes = Uint8List.fromList(
      List.generate(1100, (i) => 0x61 + (i % 26)),
    );
    sd.seedFile('/presets/P/existing.json', userBytes);

    var listingFailuresRemaining = 1;
    when(() => mockDisting.requestDirectoryListing(any()))
        .thenAnswer((invocation) async {
          final path = invocation.positionalArguments.first as String;
          if (path == '/presets/P' && listingFailuresRemaining > 0) {
            listingFailuresRemaining--;
            throw TimeoutException('Transient listing timeout');
          }
          return sd.list(path);
        });

    var failedNewChunk512Once = false;
    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final targetPath = invocation.positionalArguments[0] as String;
      final data = invocation.positionalArguments[1] as Uint8List;
      final position = invocation.positionalArguments[2] as int;
      final createAlways =
          invocation.namedArguments[#createAlways] as bool? ?? false;

      if (targetPath == '/presets/P/new.json' &&
          position == 512 &&
          !failedNewChunk512Once) {
        failedNewChunk512Once = true;
        return SdCardStatus(success: false, message: 'SD busy');
      }
      return sd.writeChunk(
        targetPath,
        data,
        position,
        createAlways: createAlways,
      );
    });

    PresetInstallationResult? reported;
    await service.installPlugin(
      _luaPlugin(),
      cachedArchiveBytes: _zip({
        'x.lua': utf8.encode('-- lua'),
        'presets/P/existing.json': utf8.encode('{"bundled":"overwrite"}'),
        'presets/P/new.json': newPresetBytes,
      }),
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
      onPresetInstallComplete: (result) => reported = result,
    );

    expect(reported, isNotNull);
    expect(reported!.installedPresets, ['/presets/P/new.json']);
    expect(reported!.skippedPresets, ['/presets/P/existing.json']);
    expect(reported!.failedPresets, isEmpty);
    expect(reported!.formatSummary(), 'Installed 1 preset, skipped 1 existing');
    expect(sd.readFile('/presets/P/existing.json'), equals(userBytes));
    expect(sd.readFile('/presets/P/new.json'), equals(newPresetBytes));
    expect(sd.deleteCalls, 0);
  });

  test('never deletes a pre-existing preset when directory listing or wake fails before the first chunk', () async {
    final userBytes = utf8.encode('{"user":"keep-me"}');
    sd.seedFile('/presets/P/existing.json', userBytes);

    when(() => mockDisting.requestDirectoryListing('/presets/P'))
        .thenThrow(TimeoutException('Persistent listing timeout'));

    final result = await service.installLocalPluginZip(
      _zip({
        'x.lua': utf8.encode('-- lua'),
        'presets/P/existing.json': utf8.encode('{"bundled":"overwrite"}'),
      }),
      'plugin.zip',
      distingInstallPlugin: (
        fileName,
        fileData, {
        onProgress,
        galleryPluginId,
        galleryPluginVersion,
      }) async {},
      distingInstallPreset: cubit.installPresetFile,
    );

    expect(result.presetResult!.installedPresets, isEmpty);
    expect(result.presetResult!.skippedPresets, isEmpty);
    expect(result.presetResult!.failedPresets.keys, [
      '/presets/P/existing.json',
    ]);
    expect(sd.readFile('/presets/P/existing.json'), equals(userBytes));
    expect(sd.deleteCalls, 0);
    verifyNever(
      () => mockDisting.requestFileUploadChunk(
        '/presets/P/existing.json',
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    );
  });

  test(
    'retries a transient failure at chunk 0 and installs the complete preset',
    () async {
      final presetBytes = Uint8List.fromList(
        List.generate(1100, (i) => 0x21 + (i % 70)),
      );
      var failedChunk0Once = false;

      when(
        () => mockDisting.requestFileUploadChunk(
          any(),
          any(),
          any(),
          createAlways: any(named: 'createAlways'),
        ),
      ).thenAnswer((invocation) async {
        final targetPath = invocation.positionalArguments[0] as String;
        final data = invocation.positionalArguments[1] as Uint8List;
        final position = invocation.positionalArguments[2] as int;
        final createAlways =
            invocation.namedArguments[#createAlways] as bool? ?? false;

        if (targetPath == '/presets/P/demo.json' &&
            position == 0 &&
            !failedChunk0Once) {
          failedChunk0Once = true;
          return SdCardStatus(success: false, message: 'SD busy on chunk 0');
        }
        return sd.writeChunk(
          targetPath,
          data,
          position,
          createAlways: createAlways,
        );
      });

      final result = await service.installLocalPluginZip(
        _zip({
          'x.lua': utf8.encode('-- lua'),
          'presets/P/demo.json': presetBytes,
        }),
        'plugin.zip',
        distingInstallPlugin: (
          fileName,
          fileData, {
          onProgress,
          galleryPluginId,
          galleryPluginVersion,
        }) async {},
        distingInstallPreset: cubit.installPresetFile,
      );

      expect(failedChunk0Once, isTrue);
      expect(result.presetResult!.installedPresets, ['/presets/P/demo.json']);
      expect(result.presetResult!.skippedPresets, isEmpty);
      expect(result.presetResult!.failedPresets, isEmpty);
      expect(sd.readFile('/presets/P/demo.json'), equals(presetBytes));
      expect(sd.deleteCalls, 0);
    },
  );
}
