import 'dart:typed_data';

/// Preset data messages: `59` reads, `5A` writes (firmware 1.21+).
///
/// Wire source: upstream `tools/dnt_preset_editor.html`, commit
/// e72aad88eb88c3c00bcde7480cb9f987334f13c1. Every reply starts with the
/// kind and that kind's version.
abstract final class PresetDataKind {
  static const int directory = 0;
  static const int busNames = 1;
}

abstract final class PresetDataCodec {
  static const int directoryVersion = 1;
  static const int busNamesVersion = 1;

  /// The module keeps at most this many characters of a bus name.
  static const int busNameMaxLength = 11;

  /// Why [name] cannot be sent as a bus name, or null when it can.
  ///
  /// Only printable ASCII (0x20-0x7E) up to [busNameMaxLength] characters is
  /// accepted; longer text is refused rather than cut, so what is sent is
  /// what was asked for. A blank name is valid: it restores the default.
  static String? busNameProblem(String name) {
    if (name.codeUnits.any((c) => c < 0x20 || c > 0x7E)) {
      return 'Bus names may contain only printable ASCII characters.';
    }
    if (name.length > busNameMaxLength) {
      return 'Bus names may be at most $busNameMaxLength characters.';
    }
    return null;
  }

  /// Decodes a `59` reply payload (the bytes after the command byte).
  ///
  /// Never throws: anything this codec cannot fully read is an
  /// [InvalidPresetDataReply] with a reason.
  static PresetDataReply decode(Uint8List payload) {
    if (payload.length < 2) {
      return const InvalidPresetDataReply(null, 'Missing kind or version.');
    }
    if (payload.any((b) => b > 0x7F)) {
      return InvalidPresetDataReply(payload[0], 'Bytes are not 7-bit.');
    }
    final kind = payload[0];
    final version = payload[1];
    return switch (kind) {
      PresetDataKind.directory =>
        version == directoryVersion
            ? _directory(payload)
            : InvalidPresetDataReply(
                kind,
                'Unsupported directory version $version.',
              ),
      PresetDataKind.busNames =>
        version == busNamesVersion
            ? _busNames(payload)
            : InvalidPresetDataReply(
                kind,
                'Unsupported bus names version $version.',
              ),
      _ => InvalidPresetDataReply(kind, 'Unknown preset data kind $kind.'),
    };
  }

  static PresetDataReply _directory(Uint8List payload) {
    if (payload.length < 3) {
      return const InvalidPresetDataReply(
        PresetDataKind.directory,
        'Missing directory count.',
      );
    }
    final count = payload[2];
    if (payload.length != 3 + count * 2) {
      return InvalidPresetDataReply(
        PresetDataKind.directory,
        'Directory lists $count entries in ${payload.length - 3} bytes.',
      );
    }
    return PresetDataDirectory([
      for (var i = 0; i < count; i++)
        PresetDataDirectoryEntry(
          kind: payload[3 + i * 2],
          version: payload[4 + i * 2],
        ),
    ]);
  }

  static PresetDataReply _busNames(Uint8List payload) {
    if (payload.length < 3) {
      return const InvalidPresetDataReply(
        PresetDataKind.busNames,
        'Missing bus name count.',
      );
    }
    final count = payload[2];
    final names = <String>[];
    var offset = 3;
    for (var i = 0; i < count; i++) {
      final end = payload.indexOf(0, offset);
      if (end < 0) {
        return InvalidPresetDataReply(
          PresetDataKind.busNames,
          'Bus name ${i + 1} of $count is truncated.',
        );
      }
      final bytes = payload.sublist(offset, end);
      if (bytes.any((b) => b < 0x20 || b > 0x7E)) {
        return InvalidPresetDataReply(
          PresetDataKind.busNames,
          'Bus name ${i + 1} is not printable ASCII.',
        );
      }
      names.add(String.fromCharCodes(bytes));
      offset = end + 1;
    }
    if (offset != payload.length) {
      return InvalidPresetDataReply(
        PresetDataKind.busNames,
        'Unexpected data after $count bus names.',
      );
    }
    return BusNamesReply(names);
  }
}

sealed class PresetDataReply {
  const PresetDataReply();
}

final class PresetDataDirectoryEntry {
  final int kind;
  final int version;

  const PresetDataDirectoryEntry({required this.kind, required this.version});

  @override
  bool operator ==(Object other) =>
      other is PresetDataDirectoryEntry &&
      kind == other.kind &&
      version == other.version;

  @override
  int get hashCode => Object.hash(kind, version);

  @override
  String toString() => 'PresetDataDirectoryEntry(kind: $kind, v$version)';
}

final class PresetDataDirectory extends PresetDataReply {
  final List<PresetDataDirectoryEntry> entries;

  PresetDataDirectory(List<PresetDataDirectoryEntry> entries)
    : entries = List.unmodifiable(entries);

  bool lists(int kind, int version) =>
      entries.any((e) => e.kind == kind && e.version == version);

  bool get hasBusNames =>
      lists(PresetDataKind.busNames, PresetDataCodec.busNamesVersion);
}

final class BusNamesReply extends PresetDataReply {
  /// The name of each bus from bus 1, custom or default.
  final List<String> names;

  BusNamesReply(List<String> names) : names = List.unmodifiable(names);
}

final class InvalidPresetDataReply extends PresetDataReply {
  /// The kind byte of the reply, when there was one.
  final int? kind;
  final String reason;

  const InvalidPresetDataReply(this.kind, this.reason);

  @override
  String toString() => 'InvalidPresetDataReply(kind: $kind, $reason)';
}
