import 'dart:typed_data';

import 'package:nt_helper/utils/plugin_installation_path.dart';

/// A preset `.json` entry extracted from a plugin archive and mapped to its
/// canonical SD card path under `/presets/`.
class PresetArchiveEntry {
  /// Normalized path inside the source archive.
  final String zipPath;

  /// Canonical SD card target path (always starts with `/presets/`).
  final String targetPath;

  /// Raw file bytes.
  final Uint8List data;

  const PresetArchiveEntry({
    required this.zipPath,
    required this.targetPath,
    required this.data,
  });
}

/// A candidate preset root directory in a plugin archive that has no standard
/// `presets/` folder, presented to the user so they can choose which folder to
/// install or skip preset installation.
class PresetFolderCandidate {
  /// Normalized folder path inside the archive (e.g. `MyPlugin` or `patches/BankA`).
  final String folderPath;

  /// Preset entries mapped to `/presets/...` if this folder is selected.
  final List<PresetArchiveEntry> presets;

  const PresetFolderCandidate({
    required this.folderPath,
    required this.presets,
  });

  int get presetCount => presets.length;

  /// Unique parent directories under `/presets/` that will receive files.
  List<String> get targetDirectories {
    final dirs = <String>{};
    for (final preset in presets) {
      final lastSlash = preset.targetPath.lastIndexOf('/');
      if (lastSlash > 0) {
        dirs.add('${preset.targetPath.substring(0, lastSlash)}/');
      }
    }
    final sorted = dirs.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return sorted;
  }

  /// Concise destination preview suitable for displaying in a folder picker.
  String get targetPreview {
    final dirs = targetDirectories;
    if (dirs.isEmpty) return '/presets/';
    if (dirs.length <= 2) return dirs.join(', ');
    return '${dirs.take(2).join(', ')} +${dirs.length - 2} more';
  }
}

/// Outcome of scanning a plugin archive for bundled presets.
class PresetDiscoveryResult {
  /// Presets matched automatically from a standard `presets/` folder.
  final List<PresetArchiveEntry> standardPresets;

  /// Candidate folders to prompt the user with when no standard `presets/`
  /// folder was matched.
  final List<PresetFolderCandidate> folderCandidates;

  const PresetDiscoveryResult({
    this.standardPresets = const [],
    this.folderCandidates = const [],
  });

  static const empty = PresetDiscoveryResult();

  bool get hasStandardPresets => standardPresets.isNotEmpty;

  bool get needsFolderSelection =>
      standardPresets.isEmpty && folderCandidates.isNotEmpty;

  bool get hasAnyPresets => hasStandardPresets || needsFolderSelection;
}

/// Result of installing bundled presets to the disting NT SD card.
class PresetInstallationResult {
  /// SD paths of presets that were written.
  final List<String> installedPresets;

  /// SD paths of presets skipped because a file already existed there.
  final List<String> skippedPresets;

  /// SD paths of presets that failed to write, mapped to error messages.
  final Map<String, String> failedPresets;

  const PresetInstallationResult({
    this.installedPresets = const [],
    this.skippedPresets = const [],
    this.failedPresets = const {},
  });

  int get totalPresets =>
      installedPresets.length + skippedPresets.length + failedPresets.length;

  int get installedCount => installedPresets.length;

  int get skippedCount => skippedPresets.length;

  int get failedCount => failedPresets.length;

  bool get hasFailures => failedPresets.isNotEmpty;

  bool get hasSuccesses =>
      installedPresets.isNotEmpty || skippedPresets.isNotEmpty;

  bool get isEmpty => totalPresets == 0;

  bool get isNotEmpty => totalPresets > 0;

  PresetInstallationResult merge(PresetInstallationResult other) {
    return PresetInstallationResult(
      installedPresets: [...installedPresets, ...other.installedPresets],
      skippedPresets: [...skippedPresets, ...other.skippedPresets],
      failedPresets: {...failedPresets, ...other.failedPresets},
    );
  }

  /// Brief user-facing summary of preset outcomes, or `null` when no presets
  /// were processed.
  String? formatSummary() => formatPresetCountsSummary(
    installed: installedCount,
    skipped: skippedCount,
    failed: failedCount,
  );
}

/// Formats brief preset installation counts, e.g.
/// `"Installed 4 presets, skipped 1 existing"`. Returns `null` when all counts
/// are zero.
String? formatPresetCountsSummary({
  required int installed,
  required int skipped,
  required int failed,
}) {
  if (installed == 0 && skipped == 0 && failed == 0) {
    return null;
  }

  String pluralPreset(int count) => count == 1 ? '1 preset' : '$count presets';

  if (installed > 0) {
    final parts = <String>['Installed ${pluralPreset(installed)}'];
    if (skipped > 0) {
      parts.add('skipped $skipped existing');
    }
    if (failed > 0) {
      parts.add('$failed failed');
    }
    return parts.join(', ');
  }

  if (skipped > 0) {
    final noun = skipped == 1 ? 'preset' : 'presets';
    final parts = <String>['Skipped $skipped existing $noun'];
    if (failed > 0) {
      parts.add('$failed failed');
    }
    return parts.join(', ');
  }

  return 'Failed to install ${pluralPreset(failed)}';
}

/// Callback for installing a bundled preset `.json` file to the SD card if it
/// does not already exist.
///
/// Returns `true` if installed, `false` if skipped (already exists).
/// Throws an exception on I/O or conflict errors.
typedef PresetInstallCallback = Future<bool> Function(
  String targetPath,
  Uint8List data, {
  Function(double)? onProgress,
});

/// Thrown when uploading a preset file fails after exhausting internal upload
/// retries and attempting best-effort cleanup of any partial file.
///
/// Outer callers must not retry this exception by re-running conflict checks,
/// because a partial file could remain if cleanup failed while the device was
/// unreachable.
class PresetUploadFailedException implements Exception {
  const PresetUploadFailedException(this.targetPath, this.cause);

  final String targetPath;
  final Object cause;

  @override
  String toString() => 'Failed to upload preset $targetPath: $cause';
}

/// Callback for prompting the user to select a preset root folder when a plugin
/// zip has no standard `presets/` folder but contains candidate subdirectories
/// holding `.json` files.
///
/// Return the selected candidate to install its presets, or `null` to skip.
typedef PresetFolderPickerCallback = Future<PresetFolderCandidate?> Function(
  String archiveName,
  List<PresetFolderCandidate> candidates,
);

/// Discovers and maps bundled preset `.json` files inside plugin zip archives.
abstract final class PluginArchivePresets {
  /// Returns `true` for macOS archive metadata entries (`__MACOSX/`, `._*`,
  /// `.DS_Store`) that must never be installed or offered to the user.
  static bool isMacOsMetadataPath(String normalizedPath) {
    if (normalizedPath.isEmpty) return true;
    final segments = normalizedPath.split('/');
    for (final segment in segments) {
      if (segment.toLowerCase() == '__macosx') {
        return true;
      }
    }
    final basename = segments.last;
    final lowerBasename = basename.toLowerCase();
    return basename.startsWith('._') || lowerBasename == '.ds_store';
  }

  /// Returns `true` when [normalizedPath] ends with `.json` (case-insensitive).
  static bool isJsonFile(String normalizedPath) {
    return normalizedPath.toLowerCase().endsWith('.json') &&
        normalizedPath.split('/').last.length > '.json'.length;
  }

  /// Scans normalized non-sample archive file entries for bundled presets.
  ///
  /// 1. Matches a root `presets/` folder (case-insensitive) automatically.
  /// 2. Otherwise matches a unique nested `presets/` folder (e.g. inside a
  ///    release wrapper like `MyPlugin-v1.0/presets/...`) automatically.
  /// 3. Otherwise collects candidate subdirectories containing `.json` files
  ///    (ignoring root-level `.json` files and `programs/` directories) for
  ///    user selection.
  static PresetDiscoveryResult discoverFromEntries(
    Iterable<MapEntry<String, List<int>>> entries,
  ) {
    final jsonEntries = <_JsonZipEntry>[];

    for (final entry in entries) {
      final normalized = PluginInstallationPath.normalize(entry.key);
      if (isMacOsMetadataPath(normalized)) continue;
      if (!isJsonFile(normalized)) continue;

      final segments = normalized.split('/');
      if (segments.isEmpty) continue;
      jsonEntries.add(
        _JsonZipEntry(
          zipPath: normalized,
          segments: segments,
          data: Uint8List.fromList(entry.value),
        ),
      );
    }

    if (jsonEntries.isEmpty) {
      return PresetDiscoveryResult.empty;
    }

    // 1. Standard root `presets/` directory (case-insensitive).
    final rootPresets = <PresetArchiveEntry>[];
    final seenRootTargets = <String>{};
    for (final entry in jsonEntries) {
      if (entry.segments.length >= 2 &&
          entry.segments.first.toLowerCase() == 'presets') {
        final targetPath = '/presets/${entry.segments.sublist(1).join('/')}';
        if (seenRootTargets.add(targetPath.toLowerCase())) {
          rootPresets.add(
            PresetArchiveEntry(
              zipPath: entry.zipPath,
              targetPath: targetPath,
              data: entry.data,
            ),
          );
        }
      }
    }
    if (rootPresets.isNotEmpty) {
      return PresetDiscoveryResult(standardPresets: rootPresets);
    }

    // 2. Single nested `presets/` directory (e.g. top-level release wrapper).
    final nestedGroups = <String, List<PresetArchiveEntry>>{};
    final nestedSeenTargets = <String, Set<String>>{};
    for (final entry in jsonEntries) {
      final presetIdx = _firstPresetsDirectoryIndex(entry.segments);
      if (presetIdx == null) continue;

      final prefixKey = entry.segments
          .sublist(0, presetIdx + 1)
          .join('/')
          .toLowerCase();
      final targetPath =
          '/presets/${entry.segments.sublist(presetIdx + 1).join('/')}';
      final seen = nestedSeenTargets.putIfAbsent(prefixKey, () => <String>{});
      if (seen.add(targetPath.toLowerCase())) {
        nestedGroups
            .putIfAbsent(prefixKey, () => <PresetArchiveEntry>[])
            .add(
              PresetArchiveEntry(
                zipPath: entry.zipPath,
                targetPath: targetPath,
                data: entry.data,
              ),
            );
      }
    }
    if (nestedGroups.length == 1) {
      return PresetDiscoveryResult(standardPresets: nestedGroups.values.single);
    }

    // 3. Fallback: collect candidate subdirectories containing `.json` files.
    final subdirJsonEntries = jsonEntries
        .where(
          (entry) =>
              entry.segments.length >= 2 && !_isUnderPrograms(entry.segments),
        )
        .toList();

    if (subdirJsonEntries.isEmpty) {
      return PresetDiscoveryResult.empty;
    }

    final dirDisplayNames = <String, String>{};
    for (final entry in subdirJsonEntries) {
      for (var depth = 1; depth < entry.segments.length; depth++) {
        final dirPath = entry.segments.sublist(0, depth).join('/');
        dirDisplayNames.putIfAbsent(dirPath.toLowerCase(), () => dirPath);
      }
    }

    final bySignature = <String, PresetFolderCandidate>{};
    for (final dirEntry in dirDisplayNames.entries) {
      final dirLower = dirEntry.key;
      final dirPath = dirEntry.value;
      final prefixLower = '$dirLower/';

      final matching = subdirJsonEntries
          .where((e) => e.zipPath.toLowerCase().startsWith(prefixLower))
          .toList();
      if (matching.isEmpty) continue;

      final hasDirectJson = matching.any(
        (e) => !e.zipPath.substring(dirPath.length + 1).contains('/'),
      );
      final dirBasename = dirPath.split('/').last;
      final stripFolderName =
          dirBasename.toLowerCase() == 'presets' || !hasDirectJson;

      final mapped = <PresetArchiveEntry>[];
      final seenTargets = <String>{};
      for (final entry in matching) {
        final relative = entry.zipPath.substring(dirPath.length + 1);
        final targetPath = stripFolderName
            ? '/presets/$relative'
            : '/presets/$dirBasename/$relative';
        if (seenTargets.add(targetPath.toLowerCase())) {
          mapped.add(
            PresetArchiveEntry(
              zipPath: entry.zipPath,
              targetPath: targetPath,
              data: entry.data,
            ),
          );
        }
      }

      final candidate = PresetFolderCandidate(
        folderPath: dirPath,
        presets: mapped,
      );
      final signature = mapped
          .map(
            (p) => '${p.zipPath.toLowerCase()}=>${p.targetPath.toLowerCase()}',
          )
          .join('\n');

      final existing = bySignature[signature];
      if (existing == null ||
          candidate.folderPath.split('/').length >
              existing.folderPath.split('/').length) {
        bySignature[signature] = candidate;
      }
    }

    final candidates = bySignature.values.toList()
      ..sort((a, b) {
        final aNamedPreset = a.folderPath
            .split('/')
            .last
            .toLowerCase()
            .contains('preset');
        final bNamedPreset = b.folderPath
            .split('/')
            .last
            .toLowerCase()
            .contains('preset');
        if (aNamedPreset != bNamedPreset) {
          return aNamedPreset ? -1 : 1;
        }
        return a.folderPath.toLowerCase().compareTo(b.folderPath.toLowerCase());
      });

    return PresetDiscoveryResult(folderCandidates: candidates);
  }

  static int? _firstPresetsDirectoryIndex(List<String> segments) {
    // Only directory segments (exclude the filename at segments.last).
    for (var i = 0; i < segments.length - 1; i++) {
      if (segments[i].toLowerCase() == 'presets') {
        return i;
      }
    }
    return null;
  }

  static bool _isUnderPrograms(List<String> segments) {
    for (var i = 0; i < segments.length - 1; i++) {
      if (segments[i].toLowerCase() == 'programs') {
        return true;
      }
    }
    return false;
  }
}

class _JsonZipEntry {
  final String zipPath;
  final List<String> segments;
  final Uint8List data;

  const _JsonZipEntry({
    required this.zipPath,
    required this.segments,
    required this.data,
  });
}
