import 'package:nt_helper/models/device_io_profile.dart';

/// The outcome of renaming or resetting bus names on the module.
sealed class BusNameEditResult {
  const BusNameEditResult();
}

/// The names the module reported after the edit.
final class BusNameEditApplied extends BusNameEditResult {
  /// The profile carrying the names read back from the module, or the
  /// current profile when nothing needed to be sent.
  final DeviceIoProfile profile;

  /// The buses the edit asked to change.
  final List<int> buses;

  /// Whether anything was sent; false when the names were already as asked.
  final bool written;

  BusNameEditApplied({
    required this.profile,
    required List<int> buses,
    required this.written,
  }) : buses = List.unmodifiable(buses);

  /// The name the module shows for [bus]: its custom name or its default.
  String storedLabel(int bus) => profile.labelForBus(bus) ?? 'Bus $bus';
}

/// The edit was refused or could not be confirmed; shown names are unchanged.
final class BusNameEditFailed extends BusNameEditResult {
  final String message;

  /// Whether a name was sent before the failure, so the module's names may
  /// differ from the ones shown until they are read again.
  final bool written;

  const BusNameEditFailed(this.message, {this.written = false});

  @override
  String toString() => message;
}
