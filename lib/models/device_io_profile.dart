import 'dart:collection';

import 'package:collection/collection.dart' show MapEquality;
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/slot_count_info.dart';

enum DeviceBusGroup { input, output, aux }

/// Immutable description of the buses exposed by the connected firmware.
///
/// Bus numbers are contiguous: inputs start at 1, followed by outputs and AUX.
/// ES-5 is intentionally not part of this profile because it is contextual to
/// USB From Host and dedicated ES-5 routing algorithms.
///
/// Firmware 1.21 stores a custom name per bus with the preset. A profile may
/// carry those names; [labelForBus] shows them and [defaultLabelForBus] keeps
/// the fixed "Input 3"/"Aux 7" text. Names can repeat, so they never identify
/// a bus: use bus numbers for identity.
class DeviceIoProfile {
  static const int maximumBusNumber = 64;

  static const DeviceIoProfile distingLegacy = DeviceIoProfile._(
    inputBusCount: 12,
    outputBusCount: 8,
    auxBusCount: 8,
  );

  static const DeviceIoProfile distingExtended = DeviceIoProfile._(
    inputBusCount: 12,
    outputBusCount: 8,
    auxBusCount: 44,
  );

  final int inputBusCount;
  final int outputBusCount;
  final int auxBusCount;

  /// Custom names by bus number; buses with default labels are absent.
  final Map<int, String> customBusNames;

  /// Whether the names came from the device, so a bus without a custom name
  /// is known to show its default label there too.
  final bool busNamesRead;

  const DeviceIoProfile._({
    required this.inputBusCount,
    required this.outputBusCount,
    required this.auxBusCount,
    this.customBusNames = const {},
    this.busNamesRead = false,
  });

  static DeviceIoProfile? tryCreate({
    required int inputBusCount,
    required int outputBusCount,
    required int auxBusCount,
  }) {
    final counts = [inputBusCount, outputBusCount, auxBusCount];
    if (counts.any((count) => count < 0 || count > maximumBusNumber)) {
      return null;
    }
    if (inputBusCount + outputBusCount + auxBusCount > maximumBusNumber) {
      return null;
    }
    return DeviceIoProfile._(
      inputBusCount: inputBusCount,
      outputBusCount: outputBusCount,
      auxBusCount: auxBusCount,
    );
  }

  static DeviceIoProfile distingForFirmware(FirmwareVersion firmwareVersion) =>
      firmwareVersion.hasExtendedAuxBuses ? distingExtended : distingLegacy;

  static DeviceIoProfile resolve({
    required SlotCountInfo? slotCountInfo,
    required FirmwareVersion firmwareVersion,
  }) {
    final fallback = distingForFirmware(firmwareVersion);
    if (slotCountInfo == null || !slotCountInfo.hasCompleteBusCounts) {
      return fallback;
    }
    return tryCreate(
          inputBusCount: slotCountInfo.inputBusCount!,
          outputBusCount: slotCountInfo.outputBusCount!,
          auxBusCount: slotCountInfo.auxBusCount!,
        ) ??
        fallback;
  }

  int get inputStart => 1;
  int get outputStart => inputStart + inputBusCount;
  int get auxStart => outputStart + outputBusCount;
  int get maxBus => inputBusCount + outputBusCount + auxBusCount;

  List<int> get inputBuses => _range(inputStart, inputBusCount);
  List<int> get outputBuses => _range(outputStart, outputBusCount);
  List<int> get auxBuses => _range(auxStart, auxBusCount);
  List<int> get buses =>
      UnmodifiableListView<int>([...inputBuses, ...outputBuses, ...auxBuses]);

  /// The two contextual ES-5 bus values immediately after AUX.
  ///
  /// These are not generally valid profile buses. USB From Host may expose
  /// them when its parameter range includes them.
  List<int> get contextualEs5Buses =>
      UnmodifiableListView<int>([maxBus + 1, maxBus + 2]);

  bool isInput(int bus) => _contains(inputStart, inputBusCount, bus);
  bool isOutput(int bus) => _contains(outputStart, outputBusCount, bus);
  bool isAux(int bus) => _contains(auxStart, auxBusCount, bus);
  bool contains(int bus) => isInput(bus) || isOutput(bus) || isAux(bus);

  DeviceBusGroup? groupOf(int bus) {
    if (isInput(bus)) return DeviceBusGroup.input;
    if (isOutput(bus)) return DeviceBusGroup.output;
    if (isAux(bus)) return DeviceBusGroup.aux;
    return null;
  }

  int? localNumber(int bus) {
    return switch (groupOf(bus)) {
      DeviceBusGroup.input => bus - inputStart + 1,
      DeviceBusGroup.output => bus - outputStart + 1,
      DeviceBusGroup.aux => bus - auxStart + 1,
      null => null,
    };
  }

  /// The name a person sees for [bus]: its custom name, else its default.
  String? labelForBus(int bus) =>
      customBusNames[bus] ?? defaultLabelForBus(bus);

  /// The fixed label ("Input 3", "Output 1", "Aux 7"), ignoring custom names.
  String? defaultLabelForBus(int bus) {
    final local = localNumber(bus);
    if (local == null) return null;
    return switch (groupOf(bus)!) {
      DeviceBusGroup.input => 'Input $local',
      DeviceBusGroup.output => 'Output $local',
      DeviceBusGroup.aux => 'Aux $local',
    };
  }

  /// The custom name of [bus], or null when it shows its default label.
  String? customBusName(int bus) => customBusNames[bus];

  bool get hasCustomBusNames => customBusNames.isNotEmpty;

  /// A label that stays identifiable when a custom name is set, such as
  /// "Kick, Aux 1"; the default label alone otherwise.
  String? qualifiedLabelForBus(int bus) {
    final fallback = defaultLabelForBus(bus);
    final custom = customBusNames[bus];
    if (fallback == null || custom == null) return fallback;
    return '$custom, $fallback';
  }

  /// Applies the names a device reported, in bus order from bus 1; null
  /// means none were read.
  ///
  /// A name that is blank or equal to the bus's default label is not custom.
  /// Names beyond [maxBus] are ignored; a null or short list leaves the
  /// remaining buses with their default labels.
  DeviceIoProfile withBusNames(List<String>? names) {
    final custom = <int, String>{};
    if (names != null) {
      for (var index = 0; index < names.length; index++) {
        final bus = index + 1;
        final name = names[index];
        final fallback = defaultLabelForBus(bus);
        if (fallback == null || name.trim().isEmpty || name == fallback) {
          continue;
        }
        custom[bus] = name;
      }
    }
    return DeviceIoProfile._(
      inputBusCount: inputBusCount,
      outputBusCount: outputBusCount,
      auxBusCount: auxBusCount,
      customBusNames: Map<int, String>.unmodifiable(custom),
      busNamesRead: names != null,
    );
  }

  /// The bus a person means by [label], or null when none or several match.
  ///
  /// Default labels ("Aux 3", any case, surrounding spaces ignored) always
  /// mean their own bus, even when another bus has the same text as its
  /// custom name. Then a qualified label from [qualifiedLabelForBus], then a
  /// custom name. Each of those matches exactly (case and spaces as stored)
  /// before it matches trimmed and case-insensitively, and a match that
  /// several buses share selects none.
  int? busForLabel(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return null;
    final wanted = trimmed.toLowerCase();
    for (final bus in buses) {
      if (defaultLabelForBus(bus)!.toLowerCase() == wanted) return bus;
    }

    int? unique(bool Function(int bus) matches) {
      int? found;
      for (final bus in customBusNames.keys) {
        if (!matches(bus)) continue;
        if (found != null) return -1;
        found = bus;
      }
      return found;
    }

    for (final text in <String? Function(int)>[
      qualifiedLabelForBus,
      customBusName,
    ]) {
      final match =
          unique((bus) => text(bus) == label) ??
          unique((bus) => text(bus)!.trim().toLowerCase() == wanted);
      if (match != null) return match < 0 ? null : match;
    }
    return null;
  }

  /// Whether [other] has the same bus groups and counts, ignoring names.
  bool hasSameBusLayout(DeviceIoProfile other) =>
      inputBusCount == other.inputBusCount &&
      outputBusCount == other.outputBusCount &&
      auxBusCount == other.auxBusCount;

  int? busForLocalNumber(DeviceBusGroup group, int localNumber) {
    if (localNumber < 1) return null;
    final (start, count) = switch (group) {
      DeviceBusGroup.input => (inputStart, inputBusCount),
      DeviceBusGroup.output => (outputStart, outputBusCount),
      DeviceBusGroup.aux => (auxStart, auxBusCount),
    };
    if (localNumber > count) return null;
    return start + localNumber - 1;
  }

  List<int> busesWithin(int minimum, int maximum) {
    if (minimum > maximum) return const [];
    return UnmodifiableListView<int>(
      buses.where((bus) => bus >= minimum && bus <= maximum),
    );
  }

  int? clampBusToRange(
    int bus, {
    required int minimum,
    required int maximum,
    required bool allowNone,
    bool includeContextualEs5 = false,
  }) {
    final es5 = contextualEs5Buses;
    final available = <int>[
      if (allowNone && minimum <= 0 && maximum >= 0) 0,
      ...busesWithin(minimum, maximum),
      if (includeContextualEs5 &&
          es5.every((value) => value >= minimum && value <= maximum))
        ...es5,
    ];
    if (available.isEmpty) return null;
    if (available.contains(bus)) return bus;
    if (bus <= available.first) return available.first;
    if (bus >= available.last) return available.last;

    return available.reduce(
      (closest, candidate) =>
          (candidate - bus).abs() < (closest - bus).abs() ? candidate : closest,
    );
  }

  static List<int> _range(int start, int count) => UnmodifiableListView<int>(
    List<int>.generate(count, (index) => start + index),
  );

  static bool _contains(int start, int count, int bus) =>
      count > 0 && bus >= start && bus < start + count;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeviceIoProfile &&
          hasSameBusLayout(other) &&
          busNamesRead == other.busNamesRead &&
          const MapEquality<int, String>().equals(
            customBusNames,
            other.customBusNames,
          );

  @override
  int get hashCode => Object.hash(
    inputBusCount,
    outputBusCount,
    auxBusCount,
    busNamesRead,
    const MapEquality<int, String>().hash(customBusNames),
  );

  @override
  String toString() =>
      'DeviceIoProfile(inputs: $inputBusCount, outputs: $outputBusCount, aux: $auxBusCount'
      '${busNamesRead ? ', namesRead' : ''}'
      '${customBusNames.isEmpty ? '' : ', customNames: $customBusNames'})';
}
