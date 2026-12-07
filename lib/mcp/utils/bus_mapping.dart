import 'package:nt_helper/domain/disting_nt_sysex.dart' show ParameterInfo;
import 'package:nt_helper/models/device_io_profile.dart';

/// Dynamic bus mapping utilities for MCP tools.
/// Maps between bus numbers and human-friendly names using a device profile.
class BusMapping {
  /// Convert bus number to human-friendly name.
  /// Returns "None" for 0, "Input 1"-"Input 12", "Output 1"-"Output 8",
  /// "Aux 1"-"Aux N", "ES-5 L"/"ES-5 R", or "Unknown (N)" for unrecognized.
  /// A bus with a custom name keeps its default too: "Kick, Aux 1".
  static String busToName(
    int busNumber, {
    DeviceIoProfile? deviceIoProfile,
    bool hasExtendedAuxBuses = false,
    bool includeEs5 = true,
  }) {
    final profile = _profile(deviceIoProfile, hasExtendedAuxBuses);
    if (busNumber == 0) return 'None';
    final es5Index = profile.contextualEs5Buses.indexOf(busNumber);
    if (includeEs5 && es5Index >= 0) {
      final local = es5Index + 1;
      return local == 1 ? 'ES-5 L' : 'ES-5 R';
    }
    return profile.qualifiedLabelForBus(busNumber) ?? 'Unknown ($busNumber)';
  }

  static final _namePattern = RegExp(
    r'^(input|output|aux|es-5|none)\s*(\d+|l|r)?$',
    caseSensitive: false,
  );

  /// Convert human-friendly name to bus number.
  /// Case-insensitive. Returns null for unrecognized names.
  ///
  /// Default names ("Aux 1"), "None" and the ES-5 names keep their meaning
  /// when they have one, even when a bus has the same custom name. Any other
  /// text resolves through [DeviceIoProfile.busForLabel], which also accepts
  /// the "Kick, Aux 1" form from [busToName].
  static int? nameToBus(
    String name, {
    DeviceIoProfile? deviceIoProfile,
    bool hasExtendedAuxBuses = false,
    bool includeEs5 = true,
  }) {
    final profile = _profile(deviceIoProfile, hasExtendedAuxBuses);
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;

    final match = _namePattern.firstMatch(trimmed);
    if (match == null) return profile.busForLabel(name);

    final category = match.group(1)!.toLowerCase();
    final suffix = match.group(2)?.toLowerCase();
    final number = suffix == null ? null : int.tryParse(suffix);

    final fixed = switch (category) {
      'none' => suffix == null ? 0 : null,
      'input' when number != null => profile.busForLocalNumber(
        DeviceBusGroup.input,
        number,
      ),
      'output' when number != null => profile.busForLocalNumber(
        DeviceBusGroup.output,
        number,
      ),
      'aux' when number != null => profile.busForLocalNumber(
        DeviceBusGroup.aux,
        number,
      ),
      'es-5' when includeEs5 && (suffix == 'l' || suffix == 'r') => _es5Bus(
        profile,
        suffix == 'l' ? 0 : 1,
      ),
      _ => null,
    };
    return fixed ?? profile.busForLabel(name);
  }

  static int? _es5Bus(DeviceIoProfile profile, int index) {
    final buses = profile.contextualEs5Buses;
    return buses.length == 2 ? buses[index] : null;
  }

  /// Parse bus from either a name string or raw integer.
  /// Accepts "Aux 1", "Input 5", "None", or integer bus numbers.
  static int? parseBus(
    dynamic value, {
    DeviceIoProfile? deviceIoProfile,
    bool hasExtendedAuxBuses = false,
    bool includeEs5 = true,
    bool allowNone = true,
  }) {
    final profile = _profile(deviceIoProfile, hasExtendedAuxBuses);
    bool isAccepted(int bus) =>
        (allowNone && bus == 0) ||
        profile.contains(bus) ||
        (includeEs5 && profile.contextualEs5Buses.contains(bus));

    if (value is int) {
      return isAccepted(value) ? value : null;
    }
    if (value is String) {
      // Try as integer first
      final asInt = int.tryParse(value);
      if (asInt != null) {
        return isAccepted(asInt) ? asInt : null;
      }
      final bus = nameToBus(
        value,
        deviceIoProfile: profile,
        includeEs5: includeEs5,
      );
      return bus != null && isAccepted(bus) ? bus : null;
    }
    return null;
  }

  /// Detect whether a parameter is a bus assignment parameter.
  /// I/O flags identify algorithm bus inputs and outputs. The advertised
  /// range limits the choices later; it does not define the device topology.
  static bool isBusParameter(ParameterInfo param) {
    return param.unit == 1 &&
        (param.isInput || param.isOutput) &&
        param.min <= param.max &&
        param.max >= 0;
  }

  static DeviceIoProfile _profile(
    DeviceIoProfile? profile,
    bool hasExtendedAuxBuses,
  ) =>
      profile ??
      (hasExtendedAuxBuses
          ? DeviceIoProfile.distingExtended
          : DeviceIoProfile.distingLegacy);
}
