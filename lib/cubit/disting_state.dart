part of 'disting_cubit.dart';

@freezed
sealed class Slot with _$Slot {
  const factory Slot({
    required Algorithm algorithm,
    required RoutingInfo routing,
    required ParameterPages pages,
    required List<ParameterInfo> parameters,
    required List<ParameterValue> values,
    required List<ParameterEnumStrings> enums,
    required List<Mapping> mappings,
    required List<ParameterValueString> valueStrings,

    /// Required hydration responses that were read directly from the manager.
    /// Ordinary refresh may still install fallback data with these set false;
    /// strict respecification hydration requires all three to be true.
    @Default(false) bool parameterCountFromDevice,
    @Default(false) bool parameterPagesFromDevice,
    @Default(false) bool parameterValuesFromDevice,

    /// Output mode usage map: parameter number -> list of affected parameter numbers
    /// Populated from SysEx 0x55 responses (Story 7.4)
    @Default({}) Map<int, List<int>> outputModeMap,
  }) = _Slot;
}

@freezed
sealed class MappedParameter with _$MappedParameter {
  const factory MappedParameter({
    required ParameterInfo parameter,
    required ParameterValue value,
    required ParameterEnumStrings enums,
    required ParameterValueString valueString,
    required Mapping mapping,
    required Algorithm algorithm,
  }) = _MappedParameter;
}

@freezed
sealed class DistingState with _$DistingState {
  const factory DistingState.initial() = DistingStateInitial;

  const factory DistingState.selectDevice({
    required List<MidiDevice> inputDevices,
    required List<MidiDevice> outputDevices,
    required bool canWorkOffline,
    @Default(null) MidiDevice? selectedInputDevice,
    @Default(null) MidiDevice? selectedOutputDevice,
    @Default(0) int selectedSysExId,
    @Default(DistingConnectionMode.midi) DistingConnectionMode connectionMode,
    @Default(SettingsService.defaultBridgeUrl) String bridgeUrl,
    @Default('') String bridgeToken,
    @Default([]) List<BridgeNtInfo> bridgeNts,
    @Default(null) String? selectedBridgeNtName,
    @Default(false) bool bridgeLoading,
    @Default(false) bool bridgeConnecting,
    @Default(null) String? bridgeError,
  }) = DistingStateSelectDevice;

  const factory DistingState.connected({
    required IDistingMidiManager disting,
    MidiDevice? inputDevice,
    MidiDevice? outputDevice,
    @Default(null) BridgeNtInfo? bridgeNt,
    @Default(null) String? bridgeUrl,
    @Default(false) bool offline,
    @Default(false) bool loading,
    @Default(null) String? syncStatus,
    @Default(null) double? syncProgress,
  }) = DistingStateConnected;

  const factory DistingState.synchronized({
    required IDistingMidiManager disting,
    required String distingVersion,
    required FirmwareVersion firmwareVersion,
    @Default(DeviceIoProfile.distingExtended) DeviceIoProfile deviceIoProfile,
    required String presetName,
    required List<AlgorithmInfo> algorithms,
    required List<Slot> slots,
    required List<String> unitStrings,
    @Default(null) MidiDevice? inputDevice,
    @Default(null) MidiDevice? outputDevice,
    @Default(null) BridgeNtInfo? bridgeNt,
    @Default(null) String? bridgeUrl,
    @Default(false) bool loading,
    @Default(false) bool offline,
    @Default(null) Uint8List? screenshot,
    @Default(false) bool demo,
    @Default(null) VideoStreamState? videoStream,

    /// Available firmware update (null if no update available or not checked)
    @Default(null) FirmwareRelease? availableFirmwareUpdate,

    /// Performance page items (firmware v1.16+, populated via SysEx 0x57/0x58)
    @Default([]) List<PerformancePageItem> perfPageItems,

    /// True when the in-memory preset has been mutated since the last
    /// save / load / new / device refresh. Cleared on save/load/new/refresh.
    @Default(false) bool isDirty,

    /// The name of a preset that is currently awaiting confirmation to be overwritten
    @Default(null) String? renameConfirmationName,
    @Default(false) bool algorithmLibraryLoading,
    @Default(null) String? algorithmLibraryError,
  }) = DistingStateSynchronized;
}
