import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/models/gallery_models.dart';
import 'package:nt_helper/services/gallery_service.dart';
import 'package:nt_helper/services/settings_service.dart';

class _MockSettingsService extends Mock implements SettingsService {}

GalleryPlugin _plugin({
  GalleryPluginType type = GalleryPluginType.cpp,
  String? downloadUrl,
  String? sourceDirectoryPath,
  String? extractPattern,
}) => GalleryPlugin(
  id: 'preset-test',
  name: 'Preset Test Plugin',
  description: 'Fixture plugin with bundled presets',
  type: type,
  author: 'author',
  repository: const PluginRepository(
    owner: 'owner',
    name: 'repo',
    url: 'https://example.invalid/owner/repo',
  ),
  releases: const PluginReleases(latest: 'v1.0.0'),
  installation: PluginInstallation(
    targetPath: type == GalleryPluginType.lua
        ? 'programs/lua'
        : 'programs/plug-ins',
    sourceDirectoryPath: sourceDirectoryPath,
    extractPattern: extractPattern,
    downloadUrl: downloadUrl,
  ),
);

List<int> _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  late GalleryService service;

  setUp(() {
    service = GalleryService(
      settingsService: _MockSettingsService(),
      fileInstallRetryBaseDelay: Duration.zero,
    );
  });

  tearDown(() => service.dispose());

  group('standard presets/ layout', () {
    test('installs presets from root presets/ (case-insensitive) without prompting, skipping conflicts and ignoring non-preset JSON', () async {
      final plugins = <String>[];
      final presets = <String, String>{};
      final progress = <double>[];
      var pickerCalled = false;
      PresetInstallationResult? reported;

      await service.installPlugin(
        _plugin(type: GalleryPluginType.lua),
        cachedArchiveBytes: _zip({
          'MyPlugin.lua': utf8.encode('-- lua plugin'),
          'presets/MyPlugin/demo.json': utf8.encode('{"name":"Demo"}'),
          'Presets/MyPlugin/Bank2/pad.json': utf8.encode('{"name":"Pad"}'),
          'PRESETS/MyPlugin/existing.json': utf8.encode('{"name":"Old"}'),
          'presets/MyPlugin/._demo.json': utf8.encode('mac junk'),
          '__MACOSX/presets/MyPlugin/._demo.json': utf8.encode('mac junk'),
          'package.json': utf8.encode('{"ignored":true}'),
          'docs/config.json': utf8.encode('{"ignored":true}'),
        }),
        distingInstallPlugin: (
          fileName,
          fileData, {
          onProgress,
          galleryPluginId,
          galleryPluginVersion,
        }) async => plugins.add(fileName),
        distingInstallPreset: (targetPath, data, {onProgress}) async {
          presets[targetPath] = utf8.decode(data);
          onProgress?.call(1.0);
          return !targetPath.endsWith('/existing.json');
        },
        selectPresetFolder: (name, candidates) async {
          pickerCalled = true;
          return null;
        },
        onPresetInstallComplete: (result) => reported = result,
        onProgress: (phase, value) => progress.add(value),
      );

      expect(pickerCalled, isFalse);
      expect(plugins, ['MyPlugin.lua']);
      expect(presets, {
        '/presets/MyPlugin/demo.json': '{"name":"Demo"}',
        '/presets/MyPlugin/Bank2/pad.json': '{"name":"Pad"}',
        '/presets/MyPlugin/existing.json': '{"name":"Old"}',
      });
      expect(reported, isNotNull);
      expect(reported!.installedPresets, [
        '/presets/MyPlugin/demo.json',
        '/presets/MyPlugin/Bank2/pad.json',
      ]);
      expect(reported!.skippedPresets, ['/presets/MyPlugin/existing.json']);
      expect(reported!.failedPresets, isEmpty);
      expect(
        reported!.formatSummary(),
        'Installed 2 presets, skipped 1 existing',
      );
      expect(progress.last, 1.0);
      expect(progress, orderedEquals([...progress]..sort()));
    });

    test('auto-matches presets/ inside a top-level wrapper folder alongside samples', () async {
      final samples = <String>[];
      final presets = <String>[];
      final progress = <double>[];

      final sampleResult = await service.installPlugin(
        _plugin(sourceDirectoryPath: 'MyPlugin-v1.0', extractPattern: r'\.o$'),
        cachedArchiveBytes: _zip({
          'MyPlugin-v1.0/plugin.o': [1, 2, 3],
          'MyPlugin-v1.0/presets/MyPlugin/lead.json': utf8.encode('{}'),
          'samples/kick.wav': [4, 5],
          'samples/kit.json': utf8.encode('{"sampleMeta":true}'),
        }),
        distingInstallPlugin: (
          fileName,
          fileData, {
          onProgress,
          galleryPluginId,
          galleryPluginVersion,
        }) async {},
        distingInstallSample: (targetPath, data, {onProgress}) async {
          samples.add(targetPath);
          onProgress?.call(1.0);
          return true;
        },
        distingInstallPreset: (targetPath, data, {onProgress}) async {
          presets.add(targetPath);
          onProgress?.call(1.0);
          return true;
        },
        onProgress: (phase, value) => progress.add(value),
      );

      expect(samples, ['/samples/kick.wav', '/samples/kit.json']);
      expect(sampleResult!.installedSamples, [
        '/samples/kick.wav',
        '/samples/kit.json',
      ]);
      expect(presets, ['/presets/MyPlugin/lead.json']);
      expect(progress.last, 1.0);
      expect(progress, orderedEquals([...progress]..sort()));
    });
  });

  group('non-standard layout fallback folder picker', () {
    test(
      'prompts user and installs only presets from the chosen folder',
      () async {
        final presets = <String>[];
        List<PresetFolderCandidate>? offered;
        PresetInstallationResult? reported;

        await service.installPlugin(
          _plugin(),
          cachedArchiveBytes: _zip({
            'my_synth.o': [1],
            'factory_patches/demo.json': utf8.encode('{}'),
            'factory_patches/bank2/pad.json': utf8.encode('{}'),
            'docs/schema.json': utf8.encode('{}'),
            'root.json': utf8.encode('{}'),
            '__MACOSX/factory_patches/._demo.json': utf8.encode('{}'),
          }),
          distingInstallPlugin: (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) async {},
          distingInstallPreset: (targetPath, data, {onProgress}) async {
            presets.add(targetPath);
            return true;
          },
          selectPresetFolder: (archiveName, candidates) async {
            offered = candidates;
            return candidates.firstWhere(
              (c) => c.folderPath == 'factory_patches',
            );
          },
          onPresetInstallComplete: (result) => reported = result,
        );

        expect(offered, isNotNull);
        expect(
          offered!.map((c) => c.folderPath),
          containsAll(['factory_patches', 'docs']),
        );
        expect(presets, [
          '/presets/factory_patches/demo.json',
          '/presets/factory_patches/bank2/pad.json',
        ]);
        expect(reported!.formatSummary(), 'Installed 2 presets');
      },
    );

    test(
      'skips presets and still installs plugin when user skips in picker',
      () async {
        final plugins = <String>[];
        final presets = <String>[];
        var pickerCalled = false;
        PresetInstallationResult? reported;

        await service.installPlugin(
          _plugin(),
          cachedArchiveBytes: _zip({
            'my_synth.o': [1],
            'MySynth/demo.json': utf8.encode('{}'),
          }),
          distingInstallPlugin: (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) async => plugins.add(fileName),
          distingInstallPreset: (targetPath, data, {onProgress}) async {
            presets.add(targetPath);
            return true;
          },
          selectPresetFolder: (archiveName, candidates) async {
            pickerCalled = true;
            return null;
          },
          onPresetInstallComplete: (result) => reported = result,
        );

        expect(pickerCalled, isTrue);
        expect(plugins, ['my_synth.o']);
        expect(presets, isEmpty);
        expect(reported, isNull);
      },
    );
  });

  group('preset error resilience', () {
    test('retries transient preset write errors and reports failures without failing plugin install', () async {
      var failAttempts = 0;
      PresetInstallationResult? reported;

      await service.installPlugin(
        _plugin(),
        cachedArchiveBytes: _zip({
          'my_synth.o': [1],
          'presets/MySynth/ok.json': utf8.encode('{}'),
          'presets/MySynth/existing.json': utf8.encode('{}'),
          'presets/MySynth/broken.json': utf8.encode('{}'),
        }),
        distingInstallPlugin: (
          fileName,
          fileData, {
          onProgress,
          galleryPluginId,
          galleryPluginVersion,
        }) async {},
        distingInstallPreset: (targetPath, data, {onProgress}) async {
          if (targetPath.endsWith('/existing.json')) return false;
          if (targetPath.endsWith('/broken.json')) {
            failAttempts++;
            throw StateError('SD write failed');
          }
          return true;
        },
        onPresetInstallComplete: (result) => reported = result,
      );

      expect(failAttempts, 3);
      expect(reported!.installedPresets, ['/presets/MySynth/ok.json']);
      expect(reported!.skippedPresets, ['/presets/MySynth/existing.json']);
      expect(reported!.failedPresets.keys, ['/presets/MySynth/broken.json']);
      expect(
        reported!.formatSummary(),
        'Installed 1 preset, skipped 1 existing, 1 failed',
      );
    });

    test('does not retry directory-at-path preset conflicts', () async {
      var attempts = 0;
      PresetInstallationResult? reported;

      await service.installPlugin(
        _plugin(),
        cachedArchiveBytes: _zip({
          'my_synth.o': [1],
          'presets/MySynth/conflict.json': utf8.encode('{}'),
        }),
        distingInstallPlugin: (
          fileName,
          fileData, {
          onProgress,
          galleryPluginId,
          galleryPluginVersion,
        }) async {},
        distingInstallPreset: (targetPath, data, {onProgress}) async {
          attempts++;
          throw Exception(
            'Cannot install preset: a directory exists at path $targetPath',
          );
        },
        onPresetInstallComplete: (result) => reported = result,
      );

      expect(attempts, 1);
      expect(reported!.failedCount, 1);
    });
  });

  group('local plugin zip installation', () {
    test('installs wrapped local plugin zip with plugin files, companions, samples, and presets', () async {
      final plugins = <String>[];
      final samples = <String>[];
      final presets = <String>[];

      final result = await service.installLocalPluginZip(
        _zip({
          'MyRelease-v1.0/programs/plug-ins/my_plugin.o': [1, 2],
          'MyRelease-v1.0/programs/helper/companion.lua': utf8.encode('-- c'),
          'MyRelease-v1.0/presets/MyPlugin/init.json': utf8.encode('{}'),
          'MyRelease-v1.0/presets/MyPlugin/existing.json': utf8.encode('{}'),
          'MyRelease-v1.0/README.md': utf8.encode('readme'),
          'samples/kick.wav': [9, 8],
          '__MACOSX/MyRelease-v1.0/presets/MyPlugin/._init.json': [0],
        }),
        'MyRelease-v1.0.zip',
        distingInstallPlugin:
            (
              fileName,
              fileData, {
              onProgress,
              galleryPluginId,
              galleryPluginVersion,
            }) async {
              expect(galleryPluginId, isNull);
              expect(galleryPluginVersion, isNull);
              plugins.add(fileName);
            },
        distingInstallSample: (targetPath, data, {onProgress}) async {
          samples.add(targetPath);
          return true;
        },
        distingInstallPreset: (targetPath, data, {onProgress}) async {
          presets.add(targetPath);
          return !targetPath.endsWith('/existing.json');
        },
      );

      expect(plugins, [
        'programs/helper/companion.lua',
        'programs/plug-ins/my_plugin.o',
      ]);
      expect(samples, ['/samples/kick.wav']);
      expect(presets, [
        '/presets/MyPlugin/init.json',
        '/presets/MyPlugin/existing.json',
      ]);
      expect(result.installedPluginCount, 2);
      expect(
        result.presetResult!.formatSummary(),
        'Installed 1 preset, skipped 1 existing',
      );
    });

    test(
      'local plugin zip triggers fallback picker for non-standard preset dirs',
      () async {
        final presets = <String>[];
        String? promptedArchive;

        final result = await service.installLocalPluginZip(
          _zip({
            'script.lua': utf8.encode('-- lua'),
            'MyPatches/a.json': utf8.encode('{}'),
            'MyPatches/sub/b.json': utf8.encode('{}'),
          }),
          'local-bundle.zip',
          distingInstallPlugin: (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) async {},
          distingInstallPreset: (targetPath, data, {onProgress}) async {
            presets.add(targetPath);
            return true;
          },
          selectPresetFolder: (archiveName, candidates) async {
            promptedArchive = archiveName;
            expect(candidates.map((c) => c.folderPath), [
              'MyPatches',
              'MyPatches/sub',
            ]);
            return candidates.first;
          },
        );

        expect(promptedArchive, 'local-bundle.zip');
        expect(presets, [
          '/presets/MyPatches/a.json',
          '/presets/MyPatches/sub/b.json',
        ]);
        expect(result.presetResult!.formatSummary(), 'Installed 2 presets');
      },
    );

    test(
      'local plugin zip throws GalleryException when no plugin files exist',
      () async {
        await expectLater(
          service.installLocalPluginZip(
            _zip({'presets/MyPlugin/demo.json': utf8.encode('{}')}),
            'presets-only.zip',
            distingInstallPlugin: (
              fileName,
              fileData, {
              onProgress,
              galleryPluginId,
              galleryPluginVersion,
            }) async {},
          ),
          throwsA(isA<GalleryException>()),
        );
      },
    );
  });

  group('queued gallery install', () {
    test(
      'installs bundled presets and fires onPresetInstallComplete',
      () async {
        final bytes = _zip({
          'plugin.o': [1],
          'presets/QueuedPlugin/demo.json': utf8.encode('{"ok":true}'),
          'presets/QueuedPlugin/existing.json': utf8.encode('{}'),
        });
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          request.response.add(bytes);
          await request.response.close();
        });
        addTearDown(() async {
          await subscription.cancel();
          await server.close(force: true);
        });

        final plugin = _plugin(
          downloadUrl:
              'http://${server.address.host}:${server.port}/plugin.zip',
        );
        await service.addToQueue(plugin);
        final uploadedPresets = <String>[];
        final presetResults = <PresetInstallationResult>[];

        await service.installQueuedPlugins(
          distingInstallPlugin: (
            fileName,
            fileData, {
            onProgress,
            galleryPluginId,
            galleryPluginVersion,
          }) async {},
          distingInstallPreset: (targetPath, data, {onProgress}) async {
            uploadedPresets.add(targetPath);
            return !targetPath.endsWith('/existing.json');
          },
          onPresetInstallComplete: (_, result) => presetResults.add(result),
        );

        expect(uploadedPresets, [
          '/presets/QueuedPlugin/demo.json',
          '/presets/QueuedPlugin/existing.json',
        ]);
        expect(presetResults, hasLength(1));
        expect(
          presetResults.single.formatSummary(),
          'Installed 1 preset, skipped 1 existing',
        );
      },
    );
  });
}
