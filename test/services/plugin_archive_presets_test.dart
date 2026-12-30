import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/services/plugin_archive_presets.dart';

MapEntry<String, List<int>> _jsonEntry(String path, [String body = '{}']) =>
    MapEntry(path, utf8.encode(body));

void main() {
  group('PluginArchivePresets.isMacOsMetadataPath', () {
    test('detects __MACOSX, AppleDouble ._* and .DS_Store entries', () {
      expect(
        PluginArchivePresets.isMacOsMetadataPath(
          '__MACOSX/presets/MyPlugin/._demo.json',
        ),
        isTrue,
      );
      expect(
        PluginArchivePresets.isMacOsMetadataPath(
          'presets/MyPlugin/._demo.json',
        ),
        isTrue,
      );
      expect(
        PluginArchivePresets.isMacOsMetadataPath('presets/.DS_Store'),
        isTrue,
      );
      expect(
        PluginArchivePresets.isMacOsMetadataPath('__macosx/foo.json'),
        isTrue,
      );
    });

    test('accepts normal preset paths', () {
      expect(
        PluginArchivePresets.isMacOsMetadataPath('presets/MyPlugin/demo.json'),
        isFalse,
      );
      expect(
        PluginArchivePresets.isMacOsMetadataPath('MyPlugin/_init.json'),
        isFalse,
      );
    });
  });

  group('PluginArchivePresets.discoverFromEntries — standard presets/', () {
    test('matches root presets/ case-insensitively and preserves subdirs', () {
      final result = PluginArchivePresets.discoverFromEntries([
        _jsonEntry('presets/MyPlugin/demo.json', '{"a":1}'),
        _jsonEntry('Presets/MyPlugin/Bank2/pad.JSON', '{"b":2}'),
        _jsonEntry('PRESETS/direct.json', '{"c":3}'),
        _jsonEntry('package.json', '{"ignored":true}'),
        _jsonEntry('docs/schema.json', '{"ignored":true}'),
        MapEntry('presets/MyPlugin/readme.txt', utf8.encode('hello')),
      ]);

      expect(result.hasStandardPresets, isTrue);
      expect(result.needsFolderSelection, isFalse);
      expect(result.folderCandidates, isEmpty);
      expect(result.standardPresets.map((e) => e.targetPath), [
        '/presets/MyPlugin/demo.json',
        '/presets/MyPlugin/Bank2/pad.JSON',
        '/presets/direct.json',
      ]);
      expect(utf8.decode(result.standardPresets.first.data), '{"a":1}');
    });

    test('matches presets/ inside a single top-level release wrapper', () {
      final result = PluginArchivePresets.discoverFromEntries([
        _jsonEntry('MyPlugin-v1.0/presets/MyPlugin/demo.json'),
        _jsonEntry('MyPlugin-v1.0/Presets/MyPlugin/sub/pad.json'),
        _jsonEntry('MyPlugin-v1.0/metadata.json'),
        _jsonEntry('MyPlugin-v1.0/docs/config.json'),
      ]);

      expect(result.hasStandardPresets, isTrue);
      expect(result.needsFolderSelection, isFalse);
      expect(result.standardPresets.map((e) => e.targetPath), [
        '/presets/MyPlugin/demo.json',
        '/presets/MyPlugin/sub/pad.json',
      ]);
    });

    test('prefers root presets/ over nested presets/ if both exist', () {
      final result = PluginArchivePresets.discoverFromEntries([
        _jsonEntry('presets/Main/lead.json'),
        _jsonEntry('extra/presets/Other/ignored.json'),
      ]);

      expect(result.hasStandardPresets, isTrue);
      expect(result.standardPresets.map((e) => e.targetPath), [
        '/presets/Main/lead.json',
      ]);
    });

    test('ignores macOS metadata inside presets/ and __MACOSX/', () {
      final result = PluginArchivePresets.discoverFromEntries([
        _jsonEntry('presets/MyPlugin/demo.json'),
        _jsonEntry('presets/MyPlugin/._demo.json'),
        _jsonEntry('__MACOSX/presets/MyPlugin/._demo.json'),
        _jsonEntry('__MACOSX/presets/MyPlugin/demo.json'),
      ]);

      expect(result.hasStandardPresets, isTrue);
      expect(result.standardPresets.map((e) => e.targetPath), [
        '/presets/MyPlugin/demo.json',
      ]);
    });

    test('deduplicates case-only duplicate target paths', () {
      final result = PluginArchivePresets.discoverFromEntries([
        _jsonEntry('presets/MyPlugin/Demo.json', '{"first":true}'),
        _jsonEntry('Presets/myplugin/demo.json', '{"second":true}'),
      ]);

      expect(result.standardPresets, hasLength(1));
      expect(
        result.standardPresets.first.targetPath,
        '/presets/MyPlugin/Demo.json',
      );
      expect(utf8.decode(result.standardPresets.first.data), '{"first":true}');
    });
  });

  group(
    'PluginArchivePresets.discoverFromEntries — fallback folder picker',
    () {
      test('returns empty when only root-level JSON or metadata exist', () {
        final result = PluginArchivePresets.discoverFromEntries([
          _jsonEntry('package.json'),
          _jsonEntry('__MACOSX/MyPlugin/._demo.json'),
          _jsonEntry('MyPlugin/._demo.json'),
          _jsonEntry('programs/plug-ins/meta.json'),
        ]);

        expect(result.hasAnyPresets, isFalse);
        expect(result.hasStandardPresets, isFalse);
        expect(result.needsFolderSelection, isFalse);
      });

      test(
        'offers single folder with direct JSON preserving its folder name',
        () {
          final result = PluginArchivePresets.discoverFromEntries([
            _jsonEntry('MyPlugin/demo.json'),
            _jsonEntry('MyPlugin/bank2/pad.json'),
            _jsonEntry('manifest.json'),
          ]);

          expect(result.hasStandardPresets, isFalse);
          expect(result.needsFolderSelection, isTrue);
          expect(result.folderCandidates.map((c) => c.folderPath), [
            'MyPlugin',
            'MyPlugin/bank2',
          ]);
          expect(
            result.folderCandidates.first.presets.map((p) => p.targetPath),
            ['/presets/MyPlugin/demo.json', '/presets/MyPlugin/bank2/pad.json'],
          );
          expect(
            result.folderCandidates.first.targetPreview,
            '/presets/MyPlugin/, /presets/MyPlugin/bank2/',
          );
        },
      );

      test('treats wrapper folder with only subdir JSON as preset root', () {
        final result = PluginArchivePresets.discoverFromEntries([
          _jsonEntry('factory_presets/BankA/a.json'),
          _jsonEntry('factory_presets/BankB/b.json'),
          _jsonEntry('docs/config.json'),
        ]);

        expect(result.needsFolderSelection, isTrue);
        // Folder containing "preset" in basename is prioritized first.
        expect(result.folderCandidates.first.folderPath, 'factory_presets');
        expect(result.folderCandidates.first.presets.map((p) => p.targetPath), [
          '/presets/BankA/a.json',
          '/presets/BankB/b.json',
        ]);

        final bankA = result.folderCandidates.firstWhere(
          (c) => c.folderPath == 'factory_presets/BankA',
        );
        expect(bankA.presets.map((p) => p.targetPath), [
          '/presets/BankA/a.json',
        ]);

        final docs = result.folderCandidates.firstWhere(
          (c) => c.folderPath == 'docs',
        );
        expect(docs.presets.map((p) => p.targetPath), [
          '/presets/docs/config.json',
        ]);
      });

      test(
        'deduplicates redundant wrapper folders with identical mappings',
        () {
          final result = PluginArchivePresets.discoverFromEntries([
            _jsonEntry('MyPlugin-v1.0/Factory/demo.json'),
            _jsonEntry('MyPlugin-v1.0/Factory/lead.json'),
          ]);

          expect(result.needsFolderSelection, isTrue);
          expect(result.folderCandidates, hasLength(1));
          expect(
            result.folderCandidates.single.folderPath,
            'MyPlugin-v1.0/Factory',
          );
          expect(
            result.folderCandidates.single.presets.map((p) => p.targetPath),
            ['/presets/Factory/demo.json', '/presets/Factory/lead.json'],
          );
        },
      );

      test('falls back to picker without /presets/presets doubling when multiple nested presets/ exist', () {
        final result = PluginArchivePresets.discoverFromEntries([
          _jsonEntry('bank1/presets/a.json'),
          _jsonEntry('bank2/presets/b.json'),
        ]);

        expect(result.hasStandardPresets, isFalse);
        expect(result.needsFolderSelection, isTrue);
        final bank1 = result.folderCandidates.firstWhere(
          (c) => c.folderPath == 'bank1/presets',
        );
        expect(bank1.presets.map((p) => p.targetPath), ['/presets/a.json']);
      });

      test(
        'rejects path traversal entries via PluginInstallationPath.normalize',
        () {
          expect(
            () => PluginArchivePresets.discoverFromEntries([
              _jsonEntry('presets/../evil.json'),
            ]),
            throwsA(isA<FormatException>()),
          );
        },
      );
    },
  );

  group('PresetInstallationResult & formatPresetCountsSummary', () {
    test('formats all count combinations cleanly', () {
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 0, failed: 0),
        isNull,
      );
      expect(
        formatPresetCountsSummary(installed: 1, skipped: 0, failed: 0),
        'Installed 1 preset',
      );
      expect(
        formatPresetCountsSummary(installed: 4, skipped: 0, failed: 0),
        'Installed 4 presets',
      );
      expect(
        formatPresetCountsSummary(installed: 4, skipped: 1, failed: 0),
        'Installed 4 presets, skipped 1 existing',
      );
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 1, failed: 0),
        'Skipped 1 existing preset',
      );
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 3, failed: 0),
        'Skipped 3 existing presets',
      );
      expect(
        formatPresetCountsSummary(installed: 2, skipped: 1, failed: 1),
        'Installed 2 presets, skipped 1 existing, 1 failed',
      );
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 2, failed: 1),
        'Skipped 2 existing presets, 1 failed',
      );
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 0, failed: 1),
        'Failed to install 1 preset',
      );
      expect(
        formatPresetCountsSummary(installed: 0, skipped: 0, failed: 2),
        'Failed to install 2 presets',
      );
    });

    test('merge combines counts and lists', () {
      const a = PresetInstallationResult(
        installedPresets: ['/presets/A/1.json'],
        skippedPresets: ['/presets/A/2.json'],
      );
      const b = PresetInstallationResult(
        installedPresets: ['/presets/B/1.json'],
        failedPresets: {'/presets/B/2.json': 'I/O error'},
      );
      final merged = a.merge(b);
      expect(merged.installedCount, 2);
      expect(merged.skippedCount, 1);
      expect(merged.failedCount, 1);
      expect(merged.totalPresets, 4);
      expect(merged.hasFailures, isTrue);
      expect(merged.hasSuccesses, isTrue);
      expect(
        merged.formatSummary(),
        'Installed 2 presets, skipped 1 existing, 1 failed',
      );
    });

    test(
      'PresetFolderCandidate.targetPreview truncates beyond 2 directories',
      () {
        final candidate = PresetFolderCandidate(
          folderPath: 'root',
          presets: [
            PresetArchiveEntry(
              zipPath: 'root/a/1.json',
              targetPath: '/presets/a/1.json',
              data: Uint8List(0),
            ),
            PresetArchiveEntry(
              zipPath: 'root/b/1.json',
              targetPath: '/presets/b/1.json',
              data: Uint8List(0),
            ),
            PresetArchiveEntry(
              zipPath: 'root/c/1.json',
              targetPath: '/presets/c/1.json',
              data: Uint8List(0),
            ),
          ],
        );
        expect(candidate.targetPreview, '/presets/a/, /presets/b/ +1 more');
      },
    );
  });
}
