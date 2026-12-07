part of 'disting_cubit.dart';

/// Reads the current preset's bus names (firmware 1.21+) into the profile.
class _BusNamesDelegate {
  /// [profile] carrying the device's bus names, or default labels only when
  /// the device offers none. A failed read means default labels; it never
  /// fails the sync or refresh that asked for it.
  Future<DeviceIoProfile> withDeviceBusNames(
    IDistingMidiManager disting,
    DeviceIoProfile profile,
  ) async {
    try {
      return profile.withBusNames(await disting.requestBusNames());
    } catch (_) {
      return profile.withBusNames(null);
    }
  }
}
