part of 'disting_cubit.dart';

/// Reads the current preset's bus names (firmware 1.21+) into the profile.
class _BusNamesDelegate {
  /// [profile] carrying the names the device reports. When the device gives
  /// no answer (no support, unknown version, timeout or a failed read),
  /// [profile] is returned unchanged, the way a refresh keeps other state it
  /// could not read. It never fails the sync or refresh that asked for it.
  Future<DeviceIoProfile> withDeviceBusNames(
    IDistingMidiManager disting,
    DeviceIoProfile profile,
  ) async {
    try {
      final names = await disting.requestBusNames();
      return names == null ? profile : profile.withBusNames(names);
    } catch (_) {
      return profile;
    }
  }
}
