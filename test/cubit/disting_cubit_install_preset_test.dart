import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/daos/plugin_installations_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/sd_card_file_system.dart';
import 'package:nt_helper/services/plugin_archive_presets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _MockAppDatabase extends Mock implements AppDatabase {}

class _MockMetadataDao extends Mock implements MetadataDao {}

class _MockPluginInstallationsDao extends Mock
    implements PluginInstallationsDao {}

class _MockDistingMidiManager extends Mock implements IDistingMidiManager {}

DirectoryEntry _fileEntry(String name, {int size = 10}) =>
    DirectoryEntry(name: name, attributes: 0x20, date: 0, time: 0, size: size);

DirectoryEntry _dirEntry(String name) =>
    DirectoryEntry(name: name, attributes: 0x10, date: 0, time: 0, size: 0);

void main() {
  late DistingCubit cubit;
  late _MockDistingMidiManager mockDisting;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    registerFallbackValue(Uint8List(0));
  });

  DistingStateSynchronized syncedState({
    String version = '1.15.0',
    bool offline = false,
    bool demo = false,
  }) => DistingStateSynchronized(
    disting: mockDisting,
    distingVersion: version,
    firmwareVersion: FirmwareVersion(version),
    presetName: 'Test',
    algorithms: const [],
    slots: const [],
    unitStrings: const [],
    inputDevice: null,
    outputDevice: null,
    loading: false,
    offline: offline,
    screenshot: null,
    demo: demo,
    videoStream: null,
  );

  setUp(() {
    final mockDatabase = _MockAppDatabase();
    final mockMetadataDao = _MockMetadataDao();
    final mockInstallationsDao = _MockPluginInstallationsDao();
    mockDisting = _MockDistingMidiManager();

    when(() => mockDatabase.metadataDao).thenReturn(mockMetadataDao);
    when(() => mockDatabase.pluginInstallationsDao)
        .thenReturn(mockInstallationsDao);
    when(() => mockDisting.requestWake()).thenAnswer((_) async {});
    when(() => mockDisting.requestDirectoryCreate(any()))
        .thenAnswer((_) async => SdCardStatus(success: true, message: 'ok'));
    when(() => mockDisting.requestFileDelete(any()))
        .thenAnswer((_) async => SdCardStatus(success: true, message: 'ok'));
    when(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((_) async => SdCardStatus(success: true, message: 'ok'));

    cubit = DistingCubit(
      mockDatabase,
      midiCommand: MockMidiCommand(),
      pacingDelay: (_) async {},
    );
    cubit.emit(syncedState());
  });

  tearDown(() => cubit.close());

  test(
    'creates missing nested subdirectories and uploads in 512-byte chunks',
    () async {
      final presetData = Uint8List.fromList(
        List.generate(1100, (index) => 0x20 + (index % 60)),
      );

      when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin/Bank1'))
          .thenThrow(
            const SdCardOperationException(
              operation: SdCardOperation.directoryListing,
              message: 'No path',
            ),
          );
      when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
          .thenAnswer((_) async => null);
      when(() => mockDisting.requestDirectoryListing('/presets'))
          .thenAnswer((_) async => DirectoryListing(entries: const []));

      final progress = <double>[];
      final installed = await cubit.installPresetFile(
        '/presets/MyPlugin/Bank1/demo.json',
        presetData,
        onProgress: progress.add,
      );

      expect(installed, isTrue);
      verifyNever(() => mockDisting.requestDirectoryCreate('/presets'));
      verify(() => mockDisting.requestDirectoryCreate('/presets/MyPlugin'))
          .called(1);
      verify(
        () => mockDisting.requestDirectoryCreate('/presets/MyPlugin/Bank1'),
      ).called(1);

      final calls = verify(
        () => mockDisting.requestFileUploadChunk(
          '/presets/MyPlugin/Bank1/demo.json',
          captureAny(),
          captureAny(),
          createAlways: captureAny(named: 'createAlways'),
        ),
      );
      calls.called(3);
      expect(calls.captured, [
        presetData.sublist(0, 512),
        0,
        true,
        presetData.sublist(512, 1024),
        512,
        false,
        presetData.sublist(1024),
        1024,
        false,
      ]);
      expect(progress.last, 1.0);
    },
  );

  test('skips existing preset without uploading (exact and FAT32 case-insensitive)', () async {
    when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .thenAnswer(
          (_) async => DirectoryListing(entries: [_fileEntry('Demo.JSON')]),
        );

    final exactSkipped = await cubit.installPresetFile(
      '/presets/MyPlugin/Demo.JSON',
      Uint8List.fromList(utf8.encode('{}')),
    );
    final caseVariantSkipped = await cubit.installPresetFile(
      '/presets/MyPlugin/demo.json',
      Uint8List.fromList(utf8.encode('{}')),
    );

    expect(exactSkipped, isFalse);
    expect(caseVariantSkipped, isFalse);
    verifyNever(() => mockDisting.requestDirectoryCreate(any()));
    verifyNever(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    );
  });

  test('installs non-conflicting preset into existing directory without recreating folder', () async {
    when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .thenAnswer(
          (_) async => DirectoryListing(entries: [_fileEntry('existing.json')]),
        );

    final data = Uint8List.fromList(utf8.encode('{"name":"New"}'));
    final installed = await cubit.installPresetFile(
      '/presets/MyPlugin/new.json',
      data,
    );

    expect(installed, isTrue);
    verifyNever(() => mockDisting.requestDirectoryCreate(any()));
    verify(
      () => mockDisting.requestFileUploadChunk(
        '/presets/MyPlugin/new.json',
        data,
        0,
        createAlways: true,
      ),
    ).called(1);
  });

  test('throws when a directory exists at the target preset path', () async {
    when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .thenAnswer(
          (_) async => DirectoryListing(entries: [_dirEntry('demo.json')]),
        );

    await expectLater(
      cubit.installPresetFile(
        '/presets/MyPlugin/demo.json',
        Uint8List.fromList(utf8.encode('{}')),
      ),
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('directory exists'),
        ),
      ),
    );
    verifyNever(
      () => mockDisting.requestFileUploadChunk(
        any(),
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    );
  });

  test(
    'propagates non-missing listing errors instead of skipping conflict check',
    () async {
      when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
          .thenThrow(StateError('USB disconnected'));

      await expectLater(
        cubit.installPresetFile(
          '/presets/MyPlugin/demo.json',
          Uint8List.fromList(utf8.encode('{}')),
        ),
        throwsStateError,
      );
      verifyNever(
        () => mockDisting.requestFileUploadChunk(
          any(),
          any(),
          any(),
          createAlways: any(named: 'createAlways'),
        ),
      );
    },
  );

  test('refuses offline, demo, and unsupported firmware sessions', () async {
    cubit.emit(syncedState(offline: true));
    await expectLater(
      cubit.installPresetFile('/presets/a.json', Uint8List.fromList([1])),
      throwsStateError,
    );

    cubit.emit(syncedState(demo: true));
    await expectLater(
      cubit.installPresetFile('/presets/a.json', Uint8List.fromList([1])),
      throwsStateError,
    );

    cubit.emit(syncedState(version: '1.9.0'));
    await expectLater(
      cubit.installPresetFile('/presets/a.json', Uint8List.fromList([1])),
      throwsException,
    );
  });

  test('retries a mid-upload chunk failure without re-checking conflicts or deleting', () async {
    final presetData = Uint8List.fromList(
      List.generate(1100, (index) => 0x20 + (index % 60)),
    );
    when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .thenAnswer((_) async => DirectoryListing(entries: const []));

    var failedPosition512 = false;
    when(
      () => mockDisting.requestFileUploadChunk(
        '/presets/MyPlugin/demo.json',
        any(),
        any(),
        createAlways: any(named: 'createAlways'),
      ),
    ).thenAnswer((invocation) async {
      final position = invocation.positionalArguments[2] as int;
      if (position == 512 && !failedPosition512) {
        failedPosition512 = true;
        return SdCardStatus(success: false, message: 'Transient error');
      }
      return SdCardStatus(success: true, message: 'ok');
    });

    final installed = await cubit.installPresetFile(
      '/presets/MyPlugin/demo.json',
      presetData,
    );

    expect(installed, isTrue);
    expect(failedPosition512, isTrue);
    verify(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .called(1);
    verifyNever(() => mockDisting.requestFileDelete(any()));
  });

  test('deletes partial file and throws PresetUploadFailedException when all upload retries fail', () async {
    final presetData = Uint8List.fromList(
      List.generate(1100, (index) => 0x20 + (index % 60)),
    );
    when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .thenAnswer((_) async => DirectoryListing(entries: const []));
    when(
      () => mockDisting.requestFileUploadChunk(
        '/presets/MyPlugin/demo.json',
        any(),
        512,
        createAlways: false,
      ),
    ).thenAnswer(
      (_) async => SdCardStatus(success: false, message: 'Persistent error'),
    );

    await expectLater(
      cubit.installPresetFile('/presets/MyPlugin/demo.json', presetData),
      throwsA(isA<PresetUploadFailedException>()),
    );

    verify(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
        .called(1);
    verify(() => mockDisting.requestFileDelete('/presets/MyPlugin/demo.json'))
        .called(1);
  });

  test(
    'still throws PresetUploadFailedException when best-effort delete fails',
    () async {
      final presetData = Uint8List.fromList(
        List.generate(1100, (index) => 0x20 + (index % 60)),
      );
      when(() => mockDisting.requestDirectoryListing('/presets/MyPlugin'))
          .thenAnswer((_) async => DirectoryListing(entries: const []));
      when(
        () => mockDisting.requestFileUploadChunk(
          '/presets/MyPlugin/demo.json',
          any(),
          512,
          createAlways: false,
        ),
      ).thenThrow(StateError('USB lost'));
      when(() => mockDisting.requestFileDelete('/presets/MyPlugin/demo.json'))
          .thenThrow(StateError('USB lost'));

      await expectLater(
        cubit.installPresetFile('/presets/MyPlugin/demo.json', presetData),
        throwsA(isA<PresetUploadFailedException>()),
      );

      verify(() => mockDisting.requestFileDelete('/presets/MyPlugin/demo.json'))
          .called(1);
    },
  );

  test(
    'refuses to upload or delete when root directory listing returns null',
    () async {
      when(() => mockDisting.requestDirectoryListing('/'))
          .thenAnswer((_) async => null);

      await expectLater(
        cubit.installPresetFile('/demo.json', Uint8List.fromList([1, 2, 3])),
        throwsException,
      );

      verifyNever(
        () => mockDisting.requestFileUploadChunk(
          any(),
          any(),
          any(),
          createAlways: any(named: 'createAlways'),
        ),
      );
      verifyNever(() => mockDisting.requestFileDelete(any()));
    },
  );
}
