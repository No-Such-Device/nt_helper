import 'package:nt_helper/core/routing/ntx8cv_routing.dart';
import 'package:nt_helper/core/routing/algorithm_routing.dart' as routing;
import 'package:nt_helper/core/routing/models/port.dart' as routing_port;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:nt_helper/utils/plugin_installation_path.dart';
import 'package:nt_helper/core/routing/cv_modulation.dart'
    show cvRoutingOptimizationBlockReason;

import 'package:async/async.dart';
import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart'; // Added
import 'package:nt_helper/db/daos/presets_dao.dart'; // Added
import 'package:nt_helper/db/database.dart'; // Added
import 'package:nt_helper/domain/cc_reverse_lookup.dart';
import 'package:nt_helper/domain/disting_limits.dart';
import 'package:nt_helper/domain/disting_midi_manager.dart';
import 'package:nt_helper/domain/disting_request_control.dart';
import 'package:nt_helper/domain/midi_command_factory.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/memory_query_input.dart';
import 'package:nt_helper/domain/demo_disting_midi_manager.dart';
import 'package:nt_helper/domain/mock_disting_midi_manager.dart';
import 'package:nt_helper/domain/offline_disting_midi_manager.dart';
import 'package:nt_helper/domain/parameter_update_queue.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_client.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';
import 'package:nt_helper/domain/transport/nt_bridge_transport.dart';
import 'package:nt_helper/mcp/utils/bus_mapping.dart';
import 'package:nt_helper/models/algorithm_respecification.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/cpu_usage.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/models/package_file.dart';
import 'package:nt_helper/models/plugin_cleanup_outcome.dart';
import 'package:nt_helper/models/plugin_info.dart';
import 'package:nt_helper/models/plugin_install_report.dart';
import 'package:nt_helper/models/plugin_smoke_test_report.dart';
import 'package:nt_helper/models/routing_information.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/firmware_release.dart';
import 'package:nt_helper/models/memory_display_state.dart';
import 'package:nt_helper/models/memory_usage.dart';
import 'package:nt_helper/models/remote_action.dart';
import 'package:nt_helper/models/module_settings.dart';
import 'package:nt_helper/models/remote_control_state.dart';
import 'package:nt_helper/models/sd_card_file_system.dart';
import 'package:nt_helper/models/performance_page_item.dart';
import 'package:nt_helper/cubit/preset_load_completion.dart';
import 'package:nt_helper/services/elf_guid_extractor.dart';
import 'package:nt_helper/services/firmware_version_service.dart';
import 'package:nt_helper/services/plugin_archive_presets.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/services/startup_log_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:collection/collection.dart';
import 'package:dart_elf/dart_elf.dart'
    show ElfFileType; // Add collection package import
import 'package:nt_helper/domain/video/video_stream_state.dart';
import 'package:nt_helper/domain/video/usb_video_manager.dart';

part 'disting_cubit.freezed.dart';

part 'disting_state.dart';
part 'disting_cubit_algorithm_ops.dart';
part 'disting_cubit_preset_ops.dart';
part 'disting_cubit_slot_ops.dart';
part 'disting_cubit_offline_demo_delegate.dart';
part 'disting_cubit_parameter_fetch_delegate.dart';
part 'disting_cubit_plugin_delegate.dart';
part 'disting_cubit_plugin_verify_delegate.dart';
part 'disting_cubit_plugin_smoke_test_delegate.dart';
part 'disting_cubit_connection_delegate.dart';
part 'disting_cubit_parameter_refresh_delegate.dart';
part 'disting_cubit_monitoring_delegate.dart';
part 'disting_cubit_memory_delegate.dart';
part 'disting_cubit_slot_state_delegate.dart';
part 'disting_cubit_algorithm_library_delegate.dart';
part 'disting_cubit_sd_card_delegate.dart';
part 'disting_cubit_lua_reload_delegate.dart';
part 'disting_cubit_parameter_string_delegate.dart';
part 'disting_cubit_mapping_delegate.dart';
part 'disting_cubit_state_refresh_delegate.dart';
part 'disting_cubit_slot_maintenance_delegate.dart';
part 'disting_cubit_parameter_value_delegate.dart';
part 'disting_cubit_hardware_commands_delegate.dart';
part 'disting_cubit_remote_delegate.dart';
part 'disting_cubit_module_settings_delegate.dart';
part 'disting_cubit_state_helpers_delegate.dart';
part 'disting_cubit_refresh_delegate.dart';
part 'disting_cubit_perf_page_delegate.dart';
part 'disting_cubit_bus_names_delegate.dart';
part 'disting_cubit_cc_notification_delegate.dart';
part 'disting_cubit_checkpoint_delegate.dart';
part 'disting_cubit_internal_types.dart';

abstract class _DistingCubitBase extends Cubit<DistingState> {
  _DistingCubitBase(super.initialState);

  IDistingMidiManager requireDisting();
  Future<Slot> fetchSlot(IDistingMidiManager disting, int algorithmIndex);
  Future<List<Slot>> fetchSlots(
    int numAlgorithmsInPreset,
    IDistingMidiManager disting, {
    bool Function(int completed, int total)? onSlotProgress,
    bool requireComplete = false,
    PresetSlotRead? sync,
  });

  /// Set [refreshBusNames] when the preset itself may have been replaced.
  Future<void> _refreshStateFromManager({Duration delay, bool refreshBusNames});
  Future<void> _performSyncAndEmit({
    DistingStateSynchronized? preserveSlotSpecificationsFrom,
  });

  /// Call before anything replaces the preset on the module.
  void _presetReplaced();
  Future<_SlotRefreshStatus> _refreshSlotWithResult(
    int algorithmIndex, {
    _SlotHydrationExpectation? expectation,
  });
  Future<void> refreshRouting();
  Future<bool> _refreshRoutingForRespecification(
    _RespecificationLifetime lifetime,
  );
  void _discardParameterRetriesForRespecification(
    _RespecificationLifetime lifetime,
  );
  void _rebuildCcLookup();
  void _refreshMemoryAfterDeviceMutation();
  Slot _fixAlgorithmIndex(Slot slot, int algorithmIndex);
  List<Slot> updateSlot(
    int algorithmIndex,
    List<Slot> slots,
    Slot Function(Slot) updateFunction,
  );
  Slot _preserveKnownSlotSpecifications({
    required DistingStateSynchronized previousState,
    required IDistingMidiManager refreshedDisting,
    required String refreshedPresetName,
    required int slotIndex,
    required Slot refreshedSlot,
  });
  List<Slot> _preserveKnownSlotSpecificationsForRefresh({
    required DistingStateSynchronized previousState,
    required IDistingMidiManager refreshedDisting,
    required String refreshedPresetName,
    required List<Slot> refreshedSlots,
  });
}

class DistingCubit extends _DistingCubitBase
    with
        _DistingCubitPresetOps,
        _DistingCubitSlotOps,
        _DistingCubitAlgorithmOps {
  final AppDatabase database; // Renamed from _database to make it public
  late final MetadataDao _metadataDao; // Added
  final Future<SharedPreferences> _prefs;
  FirmwareVersion? _lastKnownFirmwareVersion;
  late final _OfflineDemoDelegate _offlineDemoDelegate = _OfflineDemoDelegate(
    this,
  );
  late final _ParameterFetchDelegate _parameterFetchDelegate =
      _ParameterFetchDelegate(this);
  late final _PluginDelegate _pluginDelegate = _PluginDelegate(this);
  late final _PluginVerifyDelegate _pluginVerifyDelegate =
      _PluginVerifyDelegate(this);
  late final _PluginSmokeTestDelegate _pluginSmokeTestDelegate =
      _PluginSmokeTestDelegate(this);
  late final _ConnectionDelegate _connectionDelegate = _ConnectionDelegate(
    this,
  );
  late final _ParameterRefreshDelegate _parameterRefreshDelegate =
      _ParameterRefreshDelegate(this);
  late final _MonitoringDelegate _monitoringDelegate = _MonitoringDelegate(
    this,
  );
  late final _MemoryDelegate _memoryDelegate = _MemoryDelegate(this);
  late final _SlotStateDelegate _slotStateDelegate = _SlotStateDelegate(this);
  late final _AlgorithmLibraryDelegate _algorithmLibraryDelegate =
      _AlgorithmLibraryDelegate(this);
  late final _SdCardDelegate _sdCardDelegate = _SdCardDelegate(this);
  late final _LuaReloadDelegate _luaReloadDelegate = _LuaReloadDelegate(this);
  late final _ParameterStringDelegate _parameterStringDelegate =
      _ParameterStringDelegate(this);
  late final _MappingDelegate _mappingDelegate = _MappingDelegate(this);
  late final _StateRefreshDelegate _stateRefreshDelegate =
      _StateRefreshDelegate(this);
  late final _SlotMaintenanceDelegate _slotMaintenanceDelegate =
      _SlotMaintenanceDelegate(this);
  late final _ParameterValueDelegate _parameterValueDelegate =
      _ParameterValueDelegate(this);
  late final _HardwareCommandsDelegate _hardwareCommandsDelegate =
      _HardwareCommandsDelegate(this);
  late final _RemoteDelegate _remoteDelegate = _RemoteDelegate(this);
  late final _ModuleSettingsDelegate _moduleSettingsDelegate =
      _ModuleSettingsDelegate(this);
  late final _StateHelpersDelegate _stateHelpersDelegate =
      _StateHelpersDelegate(this);
  late final _RefreshDelegate _refreshDelegate = _RefreshDelegate(this);
  late final _PerfPageDelegate _perfPageDelegate = _PerfPageDelegate(this);
  late final _BusNamesDelegate _busNamesDelegate = _BusNamesDelegate(this);
  late final _CcNotificationDelegate _ccNotificationDelegate =
      _CcNotificationDelegate(this);
  late final _CheckpointDelegate _checkpointDelegate = _CheckpointDelegate(
    this,
  );

  /// Service for checking firmware updates
  final FirmwareVersionService _firmwareVersionService =
      FirmwareVersionService();

  DistingCubit(
    this.database, {
    MidiCommand? midiCommand,
    MidiCommand Function()? midiCommandFactory,
    NtBridgeClient? bridgeClient,
    DistingTransport Function({
      required BridgeConnectionConfig config,
      required BridgeNtInfo ntInfo,
    })?
    bridgeTransportFactory,
    Duration bridgeReconnectPollInterval = const Duration(seconds: 2),
    Duration moveVerificationDelay = const Duration(seconds: 2),
    bool? isWindowsOverride,
    bool? isLinuxOverride,
    Future<void> Function(Duration)? pacingDelay,
  }) : _prefs = SharedPreferences.getInstance(),
       _midiCommandFactory = midiCommandFactory ?? createNativeMidiCommand,
       _bridgeClient = bridgeClient ?? NtBridgeClient(),
       _ownsBridgeClient = bridgeClient == null,
       _bridgeTransportFactory =
           bridgeTransportFactory ?? _defaultBridgeTransportFactory,
       _reconnectPollInterval = bridgeReconnectPollInterval,
       _algorithmMoveVerificationDelay = moveVerificationDelay,
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _isLinux = isLinuxOverride ?? Platform.isLinux,
       _pacingDelay = pacingDelay ?? Future<void>.delayed,
       super(const DistingState.initial()) {
    _metadataDao =
        database.metadataDao; // Initialize DAO using public database field
    _midiCommand = midiCommand ?? _midiCommandFactory();
  }

  static DistingTransport _defaultBridgeTransportFactory({
    required BridgeConnectionConfig config,
    required BridgeNtInfo ntInfo,
  }) => NtBridgeTransport(config: config, ntInfo: ntInfo);

  @override
  void onChange(Change<DistingState> change) {
    _invalidateRespecificationForState(change.nextState);
    _remoteDelegate.onDistingStateWillChange(change.nextState);
    _moduleSettingsDelegate.onDistingStateWillChange(change.nextState);
    super.onChange(change);
  }

  final MidiCommand Function() _midiCommandFactory;
  final NtBridgeClient _bridgeClient;
  final bool _ownsBridgeClient;
  final DistingTransport Function({
    required BridgeConnectionConfig config,
    required BridgeNtInfo ntInfo,
  })
  _bridgeTransportFactory;
  final Duration _reconnectPollInterval;
  @override
  final Duration _algorithmMoveVerificationDelay;
  final bool _isWindows;
  final bool _isLinux;
  final Future<void> Function(Duration) _pacingDelay;
  late MidiCommand _midiCommand;

  // MIDI setup change subscription for auto-detecting device connections
  StreamSubscription<MidiSetupChange>? _midiSetupSubscription;

  // Keep track of the offline manager instance when offline
  OfflineDistingMidiManager? _offlineManager;

  // Parameter update queue for consolidated parameter changes
  ParameterUpdateQueue? _parameterQueue;

  /// Wait for all queued parameter updates to be sent to hardware.
  Future<void> flushParameterQueue() async {
    await _parameterQueue?.flush();
  }

  /// Stream of CPU usage updates that polls every 10 seconds when listeners are active
  Stream<CpuUsage?> get cpuUsageStream => _monitoringDelegate.cpuUsageStream;

  /// Stream of video state updates from the cubit's state
  Stream<VideoStreamState?> get videoStreamState => stream.map(
    (state) => state is DistingStateSynchronized ? state.videoStream : null,
  );

  // Added: Store last known online connection details
  MidiDevice? _lastOnlineInputDevice;
  MidiDevice? _lastOnlineOutputDevice;
  int? _lastOnlineSysExId;
  BridgeConnectionConfig? _lastOnlineBridgeConfig;
  BridgeNtInfo? _lastOnlineBridgeNt;

  /// Whether the active online session is connected through an NT Bridge tunnel.
  bool get isBridgeConnection => switch (state) {
    DistingStateConnected(bridgeNt: final nt, offline: false) => nt != null,
    DistingStateSynchronized(bridgeNt: final nt, offline: false, demo: false) =>
      nt != null,
    _ => false,
  };

  @visibleForTesting
  Future<void> flushBridgePreferences() =>
      _connectionDelegate.flushBridgePreferences();

  @visibleForTesting
  bool get isTransportDisconnected =>
      _connectionDelegate.isTransportDisconnected;

  @override
  Future<void> close() async {
    _cancelRespecificationForConnectionChange();
    _algorithmLibraryDelegate.dispose();
    _connectionDelegate.dispose();
    await _remoteDelegate.dispose();
    await _moduleSettingsDelegate.dispose();
    _ccNotificationDelegate.stop();
    await _mappingDelegate.dispose();
    await _memoryDelegate.dispose();
    disting()?.dispose();
    _offlineManager?.dispose();
    _parameterQueue?.dispose();
    try {
      _midiCommand.teardown();
    } on MissingPluginException {
      // teardown() uses platform channels not available in tests
    }
    _midiCommand.dispose();

    _parameterRefreshDelegate.dispose();

    await _monitoringDelegate.dispose();

    _firmwareVersionService.dispose();
    if (_ownsBridgeClient) {
      _bridgeClient.dispose();
    }

    return super.close();
  }

  Future<void> initialize() async {
    return _connectionDelegate.initialize();
  }

  Future<void> onDemo() async {
    _checkpointDelegate.clearCheckpoints();
    _cancelRespecificationForConnectionChange();
    return _offlineDemoDelegate.onDemo();
  }

  // Helper to fetch AlgorithmInfo list from mock/offline manager
  Future<List<AlgorithmInfo>> _fetchMockAlgorithms(
    IDistingMidiManager manager,
  ) async {
    return _algorithmLibraryDelegate.fetchAlgorithmsWithPriority(manager);
  }

  Future<void> loadDevices() async {
    return _connectionDelegate.loadDevices();
  }

  void updateDeviceSelection({
    required MidiDevice? inputDevice,
    required MidiDevice? outputDevice,
    required int sysExId,
  }) {
    _connectionDelegate.updateDeviceSelection(
      inputDevice: inputDevice,
      outputDevice: outputDevice,
      sysExId: sysExId,
    );
  }

  void setConnectionMode(DistingConnectionMode mode) {
    _connectionDelegate.setConnectionMode(mode);
  }

  void updateBridgeSelection({
    String? url,
    String? token,
    String? selectedNtName,
  }) {
    _connectionDelegate.updateBridgeSelection(
      url: url,
      token: token,
      selectedNtName: selectedNtName,
    );
  }

  Future<void> discoverBridgeNts({String? url, String? token}) {
    return _connectionDelegate.discoverBridgeNts(url: url, token: token);
  }

  Future<void> syncBridgeSettingsFromService() {
    return _connectionDelegate.syncBridgeSettingsFromService();
  }

  void _stopMidiSetupListener() {
    _connectionDelegate.stopMidiSetupListener();
  }

  Future<Uint8List?> getHardwareScreenshot() async {
    return _hardwareCommandsDelegate.getHardwareScreenshot();
  }

  Future<void> updateScreenshot() async {
    return _hardwareCommandsDelegate.updateScreenshot();
  }

  Ntx8cvRouting? get ntx8cvRouting {
    final current = state;
    if (current is! DistingStateSynchronized ||
        current.offline ||
        current.demo ||
        !current.firmwareVersion.isModuleSettingsCandidate ||
        current.disting is! ModuleSettingsTransport ||
        !current.deviceIoProfile.hasSameBusLayout(
          DeviceIoProfile.distingExtended,
        )) {
      return null;
    }
    return Ntx8cvRouting.fromSettings(
          moduleSettingsState,
          current.deviceIoProfile,
        ) ??
        const Ntx8cvRouting.unresolved();
  }

  ModuleSettingsState get moduleSettingsState => _moduleSettingsDelegate.state;
  Stream<ModuleSettingsState> get moduleSettingsStream =>
      _moduleSettingsDelegate.stream;
  Future<void> loadModuleSettings({bool force = false}) =>
      _moduleSettingsDelegate.load(force: force);
  void editModuleSetting(int id, ModuleSettingValue value) =>
      _moduleSettingsDelegate.edit(id, value);
  void discardModuleSettingsDrafts() => _moduleSettingsDelegate.discardDrafts();
  Future<void> applyModuleSettingsGroup(int id) =>
      _moduleSettingsDelegate.applyGroup(id);
  Future<void> commitModuleSettings() => _moduleSettingsDelegate.action(0);
  Future<void> revertModuleSettings() => _moduleSettingsDelegate.action(2);

  /// Renames [bus] in the current preset (firmware 1.21+), then reads the
  /// names back; the result carries what the module stored. A blank [name]
  /// restores the default. Marks the preset as changed.
  Future<BusNameEditResult> renameBus(int bus, String name) =>
      _busNamesDelegate.rename(bus, name);

  Future<BusNameEditResult> resetBusName(int bus) =>
      _busNamesDelegate.rename(bus, '');

  /// Restores every customised bus to its default name, reading back once.
  Future<BusNameEditResult> resetAllBusNames() => _busNamesDelegate.resetAll();

  RemoteControlState get remoteControlState => _remoteDelegate.state;
  Stream<RemoteControlState> get remoteControlStateStream =>
      _remoteDelegate.stateStream;

  /// Acquires a connection-scoped host token without writing pot positions.
  String openRemoteSession() => _remoteDelegate.openSession();

  /// Completes on transport send only, never acknowledged hardware execution.
  Future<void> sendRemoteAction(String sessionId, RemoteAction action) =>
      _remoteDelegate.send(sessionId, action);

  Future<void> adjustRemotePot(String sessionId, int index, int adjustment) =>
      _remoteDelegate.adjustPot(sessionId, index, adjustment);

  /// Use for fold, hide, close or lost host focus; stale callbacks are rejected.
  Future<void> closeRemoteSession(String sessionId) =>
      _remoteDelegate.closeSession(sessionId);

  /// Gets the current CPU usage information from the Disting device.
  /// Returns null if the device is not connected or if the request fails.
  /// Only works when connected to a physical device (not in offline or demo mode).
  Future<CpuUsage?> getCpuUsage() async {
    return _monitoringDelegate.getCpuUsage();
  }

  /// The current connection-local state for display memory consumers.
  MemoryDisplayState get displayMemoryState => _memoryDelegate.state;

  /// State transitions for display memory consumers.
  Stream<MemoryDisplayState> get displayMemoryStateStream =>
      _memoryDelegate.stateStream;

  /// Whether the active physical connection's firmware supports memory queries.
  bool get supportsMemoryUsage => _memoryDelegate.isSupported;

  /// Refreshes display memory state without discarding a previous sample.
  Future<void> refreshDisplayMemory() => _memoryDelegate.refreshDisplay();

  @override
  void _refreshMemoryAfterDeviceMutation() =>
      _memoryDelegate.refreshAfterDeviceMutation();

  /// Requests fresh memory from the active connection without using the
  /// remembered display sample as a fallback.
  Future<MemoryUsage> requestFreshMemoryUsage() =>
      _memoryDelegate.requestFresh();

  void disconnect() {
    _checkpointDelegate.clearCheckpoints();
    _cancelRespecificationForConnectionChange();
    return _connectionDelegate.disconnect();
  }

  @override
  void _presetReplaced() => _busNamesDelegate.presetReplaced();

  // Private helper to perform the full synchronization and emit the state
  @override
  Future<void> _performSyncAndEmit({
    DistingStateSynchronized? preserveSlotSpecificationsFrom,
  }) async {
    await _connectionDelegate.performSyncAndEmit(
      preserveSlotSpecificationsFrom: preserveSlotSpecificationsFrom,
    );
  }

  Future<void> connectToDevices(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId,
  ) async {
    _cancelRespecificationForConnectionChange();
    return _connectionDelegate.connectToDevices(
      inputDevice,
      outputDevice,
      sysExId,
    );
  }

  Future<void> connectToBridge({
    required String url,
    String? token,
    required String ntName,
  }) async {
    _cancelRespecificationForConnectionChange();
    return _connectionDelegate.connectToBridge(
      url: url,
      token: token,
      ntName: ntName,
    );
  }

  // --- Offline Mode Handling ---

  Future<void> goOffline() async {
    _checkpointDelegate.clearCheckpoints();
    _cancelRespecificationForConnectionChange();
    return _offlineDemoDelegate.goOffline();
  }

  Future<void> goOnline() async {
    _cancelRespecificationForConnectionChange();
    return _offlineDemoDelegate.goOnline();
  }

  /// Leaves the current session (online, offline, or demo) and opens the
  /// device selection screen with saved preferences restored without
  /// automatically connecting to any MIDI device.
  Future<void> switchToDeviceSelection() async {
    _checkpointDelegate.clearCheckpoints();
    _cancelRespecificationForConnectionChange();
    return _connectionDelegate.switchToDeviceSelection();
  }

  Future<void> cancelSync() async {
    return _refreshDelegate.cancelSync();
  }

  Future<void> loadPresetOffline(FullPresetDetails presetDetails) async {
    _checkpointDelegate.clearCheckpoints();
    return _offlineDemoDelegate.loadPresetOffline(presetDetails);
  }

  @override
  void emit(DistingState state) {
    _algorithmLibraryDelegate.onStateWillChange(state);
    super.emit(state);
  }

  void _emitState(DistingState next) {
    _memoryDelegate.onDistingStateWillChange(next);
    emit(next);
  }

  @visibleForTesting
  int get pendingParameterRetryCount =>
      _parameterFetchDelegate.pendingRetryCount;

  // Helper to fetch algorithm metadata for offline mode
  Future<List<AlgorithmInfo>> _fetchOfflineAlgorithms() async {
    return _stateHelpersDelegate.fetchOfflineAlgorithms();
  }

  /// Refreshes the state from the current manager (online or offline).
  /// By default, performs a fast refresh of preset data only.
  /// Set [fullRefresh] to true to also re-download the algorithm library (online only).
  Future<void> refresh({bool fullRefresh = false}) async {
    return _refreshDelegate.refresh(fullRefresh: fullRefresh);
  }

  /// Restores specification values that the app supplied while creating
  /// slots. The device's slot query does not return these values, so a refresh
  /// can only retain them from app-owned state or a saved preset/template.
  void restoreSlotSpecificationValues(
    Iterable<FullPresetSlot> sourceSlots, {
    required int startingSlotIndex,
    required IDistingMidiManager expectedDisting,
    required String expectedPresetName,
  }) {
    _stateHelpersDelegate.restoreSlotSpecificationValues(
      sourceSlots,
      startingSlotIndex: startingSlotIndex,
      expectedDisting: expectedDisting,
      expectedPresetName: expectedPresetName,
    );
  }

  @override
  Slot _preserveKnownSlotSpecifications({
    required DistingStateSynchronized previousState,
    required IDistingMidiManager refreshedDisting,
    required String refreshedPresetName,
    required int slotIndex,
    required Slot refreshedSlot,
  }) => _stateHelpersDelegate.preserveKnownSlotSpecifications(
    previousState: previousState,
    refreshedDisting: refreshedDisting,
    refreshedPresetName: refreshedPresetName,
    slotIndex: slotIndex,
    refreshedSlot: refreshedSlot,
  );

  @override
  List<Slot> _preserveKnownSlotSpecificationsForRefresh({
    required DistingStateSynchronized previousState,
    required IDistingMidiManager refreshedDisting,
    required String refreshedPresetName,
    required List<Slot> refreshedSlots,
  }) => _stateHelpersDelegate.preserveKnownSlotSpecificationsForRefresh(
    previousState: previousState,
    refreshedDisting: refreshedDisting,
    refreshedPresetName: refreshedPresetName,
    refreshedSlots: refreshedSlots,
  );

  // Helper to create parameter queue for current manager
  void _createParameterQueue() {
    final manager = disting();
    if (manager != null) {
      _parameterQueue?.dispose();
      _parameterQueue = ParameterUpdateQueue(
        midiManager: manager,
        onParameterStringUpdated:
            _parameterStringDelegate.onParameterStringUpdated,
      );
    }
  }

  bool get canRefreshAlgorithmLibrary => _algorithmLibraryDelegate.isAvailable;

  Future<void> refreshAlgorithms() async {
    await _algorithmLibraryDelegate.refreshAlgorithms();
  }

  /// Whether a connection-owned catalog transaction is pending.
  /// The previous complete list remains available until atomic publication.
  bool get isAlgorithmLibraryLoading =>
      _algorithmLibraryDelegate.isLoadingInBackground;

  /// Sends rescan plugins command to hardware and refreshes algorithm list.
  /// Used by the Add Algorithm screen's manual rescan button.
  Future<void> rescanPlugins() async {
    return _algorithmLibraryDelegate.rescanPlugins();
  }

  @override
  IDistingMidiManager requireDisting() {
    final d = disting();
    if (d == null) {
      throw Exception("Disting not connected");
    }
    return d;
  }

  IDistingMidiManager? disting() {
    return switch (state) {
      DistingStateConnected(disting: final d) => d,
      DistingStateSynchronized(disting: final d) => d,
      _ => null,
    };
  }

  Map<String, dynamic> get ccNotificationDiagnostics =>
      _ccNotificationDelegate.diagnostics;

  List<T> replaceInList<T>(List<T> original, T element, {required int index}) {
    if (index < 0 || index >= original.length) {
      throw RangeError.index(index, original, "index out of bounds");
    }

    return [
      ...original.sublist(0, index),
      element,
      ...original.sublist(index + 1),
    ];
  }

  @override
  List<Slot> updateSlot(
    int algorithmIndex,
    List<Slot> slots,
    Slot Function(Slot) updateFunction,
  ) {
    return [
      ...slots.sublist(0, algorithmIndex),
      updateFunction(slots[algorithmIndex]),
      ...slots.sublist(algorithmIndex + 1),
    ];
  }

  Future<void> updateParameterValue({
    required int algorithmIndex,
    required int parameterNumber,
    required int value,
    required bool userIsChangingTheValue,
  }) async {
    return _parameterValueDelegate.updateParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      value: value,
      userIsChangingTheValue: userIsChangingTheValue,
    );
  }

  /// Schedules a debounced parameter refresh (requestAllParameterValues).
  /// If a refresh is already scheduled, the existing timer is cancelled and restarted.
  /// This ensures only one refresh request is sent after a batch of parameter edits.
  /// The actual refresh occurs 300ms after the last call to this method.
  void scheduleParameterRefresh(int algorithmIndex) {
    return _parameterRefreshDelegate.scheduleParameterRefresh(algorithmIndex);
  }

  Future<void> onAlgorithmSelected(
    AlgorithmInfo algorithm,
    List<int> specifications, {
    bool addBypassed = false,
  }) async {
    return onAlgorithmSelectedImpl(
      algorithm,
      specifications,
      addBypassed: addBypassed,
    );
  }

  Future<void> onRemoveAlgorithm(int algorithmIndex) async {
    return onRemoveAlgorithmImpl(algorithmIndex);
  }

  /// Removes the algorithm in [algorithmIndex] and waits until the device
  /// reports one slot fewer. Returns false, leaving state unchanged, when
  /// that is not confirmed after [pollAttempts] reads [pollInterval] apart.
  /// [onRemoveAlgorithm] does not wait.
  Future<bool> removeAlgorithmConfirmed(
    int algorithmIndex, {
    Duration pollInterval = const Duration(milliseconds: 500),
    int pollAttempts = 10,
    Duration requestTimeout = const Duration(seconds: 1),
  }) {
    return removeAlgorithmConfirmedImpl(
      algorithmIndex,
      pollInterval: pollInterval,
      pollAttempts: pollAttempts,
      requestTimeout: requestTimeout,
    );
  }

  PreparedAlgorithmRespecification prepareAlgorithmRespecification(
    int slotIndex,
  ) {
    return prepareAlgorithmRespecificationImpl(slotIndex);
  }

  Future<AlgorithmRespecificationStatus> respecifyAlgorithm(
    int slotIndex,
    List<Object?> proposedSpecifications,
  ) {
    return respecifyAlgorithmImpl(slotIndex, proposedSpecifications);
  }

  /// Submits values from an already-open editor while binding the mutation to
  /// the slot and algorithm identity that editor was prepared for.
  Future<AlgorithmRespecificationStatus> respecifyPreparedAlgorithm(
    PreparedAlgorithmRespecification preparation,
    List<Object?> proposedSpecifications,
  ) {
    return _respecifyPreparedAlgorithmImpl(preparation, proposedSpecifications);
  }

  void renamePreset(String newName) {
    renamePresetAndSave(newName).ignore();
  }

  /// Rename and persist the current preset, completing only after both device
  /// writes succeed. UI callers use [renamePreset], while tool/controller
  /// callers await this method so failures are observable.
  Future<void> renamePresetAndSave(String newName) {
    return renamePresetImpl(newName);
  }

  @override
  void ensureCvRoutingOrderChangeSafe({int? fromSlot, int? toSlot}) =>
      _stateHelpersDelegate.ensureCvRoutingOrderChangeSafe(
        fromSlot: fromSlot,
        toSlot: toSlot,
      );

  Future<int> moveAlgorithmUp(int algorithmIndex) async {
    return moveAlgorithmUpImpl(algorithmIndex);
  }

  Future<int> moveAlgorithmDown(int algorithmIndex) async {
    return moveAlgorithmDownImpl(algorithmIndex);
  }

  Future<void> newPreset() async {
    _checkpointDelegate.clearCheckpoints();
    return newPresetImpl();
  }

  /// Save the current preset to persistent device storage and clear
  /// the in-memory dirty flag on success. A failed save leaves the
  /// flag set so the user retains the unsaved-changes indicator.
  Future<void> savePreset() async {
    final s = state;
    if (s is! DistingStateSynchronized) return;
    final disting = s.disting;
    await disting.requestSavePreset();
    final after = state;
    if (after is DistingStateSynchronized) {
      _emitState(after.copyWith(isDirty: false));
    }
  }

  Future<void> loadPreset(String name, bool append) async {
    if (!append) _checkpointDelegate.clearCheckpoints();
    return loadPresetImpl(name, append);
  }

  Future<void> saveMapping(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) async {
    return _mappingDelegate.saveMapping(algorithmIndex, parameterNumber, data);
  }

  Future<void> saveMappingImmediately(
    int algorithmIndex,
    int parameterNumber,
    PackedMappingData data,
  ) async {
    return _mappingDelegate.saveMappingImmediately(
      algorithmIndex,
      parameterNumber,
      data,
    );
  }

  void renameSlot(int algorithmIndex, String newName) async {
    renameSlotImpl(algorithmIndex, newName);
  }

  Future<void> setAlgorithmVisualStyle(
    int algorithmIndex,
    AlgorithmVisualStyle style,
  ) {
    return setAlgorithmVisualStyleImpl(algorithmIndex, style);
  }

  /// Reorders multiple performance parameters by setting new perfPageIndex values.
  Future<void> reorderPerformanceParameters(
    List<({int slotIndex, int parameterNumber, int perfPageIndex})> assignments,
  ) async {
    return _mappingDelegate.reorderPerformanceParameters(assignments);
  }

  /// Sets the performance page assignment for a parameter.
  ///
  /// - [slotIndex]: Slot index (0-39)
  /// - [parameterNumber]: Parameter number within the algorithm
  /// - [perfPageIndex]: Performance page index (0-30, where 0 = not assigned)
  ///
  /// Uses optimistic update pattern:
  /// 1. Update local state immediately for instant UI feedback
  /// 2. Send update to hardware
  /// 3. Verify by reading back specific parameter mapping
  /// 4. If mismatch, hardware value wins and UI updates again
  Future<void> setPerformancePageMapping(
    int slotIndex,
    int parameterNumber,
    int perfPageIndex,
  ) async {
    return _mappingDelegate.setPerformancePageMapping(
      slotIndex,
      parameterNumber,
      perfPageIndex,
    );
  }

  /// Sets a performance page item (firmware v1.16+).
  Future<void> setPerfPageItem(PerformancePageItem item) async {
    return _perfPageDelegate.setPerfPageItem(item);
  }

  /// Removes a performance page item (firmware v1.16+).
  Future<void> removePerfPageItem(int itemIndex) async {
    return _perfPageDelegate.removePerfPageItem(itemIndex);
  }

  /// Reorders performance page items (firmware v1.16+).
  Future<void> reorderPerfPageItems(
    List<PerformancePageItem> reorderedItems,
  ) async {
    return _perfPageDelegate.reorderPerfPageItems(reorderedItems);
  }

  /// Re-fetches all 30 performance page items from hardware (firmware v1.16+).
  Future<void> refreshPerfPageItems() async {
    final currentState = state;
    if (currentState is! DistingStateSynchronized) return;
    if (!currentState.firmwareVersion.hasPerfPageItems) return;

    final disting = requireDisting();
    final items = await _perfPageDelegate.fetchAllPerfPageItems(disting);
    final refreshedState = state;
    if (refreshedState is DistingStateSynchronized) {
      _emitState(refreshedState.copyWith(perfPageItems: items));
    }
  }

  // --- Helper Methods ---

  // Helper to refresh state from the current manager (online or offline)
  @override
  Future<void> _refreshStateFromManager({
    Duration delay = const Duration(milliseconds: 50), // Shorter default delay
    bool refreshBusNames = false,
  }) async {
    return _stateRefreshDelegate.refreshStateFromManager(
      delay: delay,
      refreshBusNames: refreshBusNames,
    );
  }

  @override
  void _rebuildCcLookup() {
    _ccNotificationDelegate.rebuildLookup();
  }

  List<RoutingInformation> buildRoutingInformation() {
    return _stateHelpersDelegate.buildRoutingInformation();
  }

  bool _isProgramParameter(
    DistingStateSynchronized state,
    int algorithmIndex,
    int parameterNumber,
  ) => _stateHelpersDelegate.isProgramParameter(
    state,
    algorithmIndex,
    parameterNumber,
  );

  @override
  Slot _fixAlgorithmIndex(Slot slot, int algorithmIndex) {
    return _slotMaintenanceDelegate.fixAlgorithmIndex(slot, algorithmIndex);
  }

  // Simple program refresh queue with retry logic
  void _queueProgramRefresh(int algorithmIndex) {
    return _parameterRefreshDelegate.queueProgramRefresh(algorithmIndex);
  }

  Future<void> setDisplayMode(DisplayMode displayMode) {
    return _hardwareCommandsDelegate.setDisplayMode(displayMode);
  }

  /// Reboots the Disting NT module.
  /// This will cause the module to restart as if power cycled.
  Future<void> reboot() async {
    return _hardwareCommandsDelegate.reboot();
  }

  /// Remounts the SD card file system.
  /// This refreshes the file system without a full reboot.
  Future<void> remountSd() async {
    return _hardwareCommandsDelegate.remountSd();
  }

  Future<IDistingMidiManager> enterUsbMassStorageMode() =>
      _hardwareCommandsDelegate.enterUsbMassStorageMode();

  // --- Checkpoint API ---

  List<PresetCheckpoint> get checkpoints => _checkpointDelegate.checkpoints;

  PresetCheckpoint? createCheckpoint({String? label}) =>
      _checkpointDelegate.createCheckpoint(label: label);

  Future<int> restoreCheckpoint(
    PresetCheckpoint checkpoint, {
    void Function(int completed, int total)? onProgress,
  }) =>
      _checkpointDelegate.restoreCheckpoint(checkpoint, onProgress: onProgress);

  void removeCheckpoint(PresetCheckpoint checkpoint) =>
      _checkpointDelegate.removeCheckpoint(checkpoint);

  void clearCheckpoints() => _checkpointDelegate.clearCheckpoints();

  static List<MappedParameter> buildMappedParameterList(DistingState state) {
    switch (state) {
      case DistingStateSynchronized():
        // return a list of parameters that have performance page assignments
        // from the state.
        return state.slots.fold(List<MappedParameter>.empty(growable: true), (
          acc,
          slot,
        ) {
          acc.addAll(
            slot.mappings
                .where(
                  (mapping) =>
                      mapping.parameterNumber != -1 &&
                      mapping.packedMappingData.isPerformance(),
                )
                .map((mapping) {
                  var parameterNumber = mapping.parameterNumber;
                  return MappedParameter(
                    parameter: slot.parameters[parameterNumber],
                    value: slot.values[parameterNumber],
                    enums: slot.enums[parameterNumber],
                    valueString: slot.valueStrings[parameterNumber],
                    mapping: mapping,
                    algorithm: slot.algorithm,
                  );
                })
                .toList(),
          );
          return acc;
        });
      default:
        return [];
    }
  }

  // Starts polling for each mapped parameter.
  void startPollingMappedParameters() {
    return _parameterRefreshDelegate.startPollingMappedParameters();
  }

  // Stops all polling tasks.
  void stopPollingMappedParameters() {
    return _parameterRefreshDelegate.stopPollingMappedParameters();
  }

  Future<void> resetOutputs(Slot slot, int outputIndex) async {
    return _slotMaintenanceDelegate.resetOutputs(slot, outputIndex);
  }

  @override
  Future<List<Slot>> fetchSlots(
    int numAlgorithmsInPreset,
    IDistingMidiManager disting, {
    bool Function(int completed, int total)? onSlotProgress,
    bool requireComplete = false,
    PresetSlotRead? sync,
  }) async {
    return _parameterFetchDelegate.fetchSlots(
      numAlgorithmsInPreset,
      disting,
      onSlotProgress: onSlotProgress,
      requireComplete: requireComplete,
      sync: sync,
    );
  }

  /// Get output mode usage data for a parameter.
  /// Returns list of affected parameter numbers, or null if not available.
  List<int>? getOutputModeUsage(int slotIndex, int parameterNumber) {
    return _slotStateDelegate.getOutputModeUsage(slotIndex, parameterNumber);
  }

  /// Get all output mode usage data for a slot.
  Map<int, List<int>>? getSlotOutputModeUsage(int slotIndex) {
    return _slotStateDelegate.getSlotOutputModeUsage(slotIndex);
  }

  @override
  Future<Slot> fetchSlot(
    IDistingMidiManager disting,
    int algorithmIndex,
  ) async {
    return _parameterFetchDelegate.fetchSlot(disting, algorithmIndex);
  }

  @override
  Future<void> refreshRouting() async {
    await _slotStateDelegate.refreshRouting();
  }

  @override
  Future<bool> _refreshRoutingForRespecification(
    _RespecificationLifetime lifetime,
  ) {
    return _slotStateDelegate.refreshRouting(lifetime: lifetime);
  }

  @override
  void _discardParameterRetriesForRespecification(
    _RespecificationLifetime lifetime,
  ) {
    _parameterFetchDelegate.discardRetriesForRespecification(lifetime);
  }

  @override
  Future<_SlotRefreshStatus> _refreshSlotWithResult(
    int algorithmIndex, {
    _SlotHydrationExpectation? expectation,
  }) {
    return _slotMaintenanceDelegate.refreshSlot(
      algorithmIndex,
      expectation: expectation,
    );
  }

  Future<void> _refreshSlotAfterAnomaly(int algorithmIndex) async {
    return _slotMaintenanceDelegate.refreshSlotAfterAnomaly(algorithmIndex);
  }

  Future<List<String>> scanSdCardPresets() async {
    return _sdCardDelegate.scanSdCardPresets();
  }

  /// Scans the SD card on the connected disting for .json files.
  /// Returns a sorted list of relative paths (e.g., "presets/my_preset.json").
  /// Only available if firmware has SD card support.
  Future<List<String>> fetchSdCardPresets() async {
    return _sdCardDelegate.fetchSdCardPresets();
  }

  /// Scans for Lua script plugins in the /programs/lua directory.
  /// Returns a sorted list of .lua files found.
  Future<List<PluginInfo>> fetchLuaPlugins() async {
    return _pluginDelegate.fetchLuaPlugins();
  }

  /// Scans for 3pot plugins in the /programs/3pot directory.
  /// Returns a sorted list of .3pot files found.
  Future<List<PluginInfo>> fetch3potPlugins() async {
    return _pluginDelegate.fetch3potPlugins();
  }

  /// Scans for C++ plugins in the /programs/plug-ins directory.
  /// Returns a sorted list of .o files found.
  Future<List<PluginInfo>> fetchCppPlugins() async {
    return _pluginDelegate.fetchCppPlugins();
  }

  /// Refreshes parameter strings for a specific slot only
  Future<void> refreshSlotParameterStrings(int algorithmIndex) async {
    return _parameterStringDelegate.refreshSlotParameterStrings(algorithmIndex);
  }

  /// Refreshes a single slot's data from the module.
  Future<void> refreshSlot(int algorithmIndex) async {
    await _refreshSlotWithResult(algorithmIndex);
  }

  Future<void> updateParameterString({
    required int algorithmIndex,
    required int parameterNumber,
    required String value,
    bool requireConfirmation = false,
  }) async {
    return _parameterStringDelegate.updateParameterString(
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      value: value,
      requireConfirmation: requireConfirmation,
    );
  }

  /// Starts the USB video stream from the Disting NT device
  Future<void> startVideoStream() async {
    return _monitoringDelegate.startVideoStream();
  }

  /// Stops the USB video stream
  Future<void> stopVideoStream() async {
    return _monitoringDelegate.stopVideoStream();
  }

  /// Gets the current video stream state
  VideoStreamState? get currentVideoState =>
      _monitoringDelegate.currentVideoState;

  /// Gets the video manager for direct stream access
  UsbVideoManager? get videoManager => _monitoringDelegate.videoManager;

  /// Temporarily pause CPU usage polling (useful during sync operations)
  void pauseCpuMonitoring() {
    return _monitoringDelegate.pauseCpuMonitoring();
  }

  /// Resume CPU usage polling if there are listeners
  void resumeCpuMonitoring() {
    return _monitoringDelegate.resumeCpuMonitoring();
  }

  /// Sends a delete command for a plugin file on the SD card.
  /// This is a fire-and-forget operation that assumes success.
  /// Only works when connected to a physical device (not offline/demo mode).
  Future<void> deletePlugin(PluginInfo plugin) async {
    return _pluginDelegate.deletePlugin(plugin);
  }

  /// Uploads a plugin file to the appropriate directory on the SD card.
  /// Files are uploaded in 512-byte chunks to stay within SysEx message limits.
  /// Only works when connected to a physical device (not offline/demo mode).
  ///
  /// For gallery plugins, pass [galleryPluginId] and [galleryPluginVersion]
  /// to properly track the installation for update checking.
  ///
  /// Returns the outcome of removing a same-named, same-GUID duplicate from
  /// the root of `/programs/plug-ins` after a subfolder `.o` install.
  Future<PluginCleanupOutcome> installPlugin(
    String fileName,
    Uint8List fileData, {
    Function(double)? onProgress,
    String? galleryPluginId,
    String? galleryPluginVersion,
  }) async {
    return _pluginDelegate.installPlugin(
      fileName,
      fileData,
      onProgress: onProgress,
      galleryPluginId: galleryPluginId,
      galleryPluginVersion: galleryPluginVersion,
    );
  }

  /// Installs a sample file to a specific path on the SD card, if it doesn't already exist.
  ///
  /// Returns `true` if the file was installed, `false` if it was skipped (already exists).
  /// Throws an exception on failure.
  ///
  /// This is used by the gallery plugin installation to install sample dependencies.
  Future<bool> installSampleFile(
    String targetPath,
    Uint8List fileData, {
    Function(double)? onProgress,
  }) async {
    return _pluginDelegate.installSampleFile(
      targetPath,
      fileData,
      onProgress: onProgress,
    );
  }

  /// Installs a bundled preset `.json` file to [targetPath] on the SD card if
  /// no file already exists at that path (case-insensitive for FAT32).
  ///
  /// Returns `true` if the file was written, or `false` if skipped due to an
  /// existing file. Throws on device/SD errors or directory-at-path conflicts.
  Future<bool> installPresetFile(
    String targetPath,
    Uint8List fileData, {
    Function(double)? onProgress,
  }) async {
    return _pluginDelegate.installPresetFile(
      targetPath,
      fileData,
      onProgress: onProgress,
    );
  }

  /// Forces a Lua script reload while preserving all parameter state.
  /// This is specifically designed for development mode where a script file
  /// has been modified and needs to be reloaded without losing user settings.
  ///
  /// The process: Program=0 (unload) → Program=currentValue (reload) → restore all state
  Future<void> forceReloadLuaScriptWithStatePreservation(
    int algorithmIndex,
    int programParameterNumber,
    int currentProgramValue,
  ) async {
    return _luaReloadDelegate.forceReloadLuaScriptWithStatePreservation(
      algorithmIndex,
      programParameterNumber,
      currentProgramValue,
    );
  }

  /// Backs up all plugins from the Disting NT to a local directory.
  /// Maintains the directory structure (/programs/lua, /programs/three_pot, /programs/plug-ins).
  Future<void> backupPlugins(
    String backupDirectory, {
    void Function(double progress, String currentFile)? onProgress,
  }) async {
    return _pluginDelegate.backupPlugins(
      backupDirectory,
      onProgress: onProgress,
    );
  }

  /// Install multiple files from a preset package in batch
  Future<void> installPackageFiles(
    List<PackageFile> files,
    Map<String, Uint8List> fileData, {
    Function(String fileName, int completed, int total)? onFileStart,
    Function(String fileName, double progress)? onFileProgress,
    Function(String fileName)? onFileComplete,
    Function(String fileName, String error)? onFileError,
  }) async {
    return _pluginDelegate.installPackageFiles(
      files,
      fileData,
      onFileStart: onFileStart,
      onFileProgress: onFileProgress,
      onFileComplete: onFileComplete,
      onFileError: onFileError,
    );
  }

  /// Install a single file to a specific path on the SD card
  Future<void> installFileToPath(
    String targetPath,
    Uint8List fileData, {
    Function(double)? onProgress,
  }) async {
    return _pluginDelegate.installFileToPath(
      targetPath,
      fileData,
      onProgress: onProgress,
    );
  }

  /// Load a plugin using the dedicated 0x38 Load Plugin SysEx command
  /// and refresh the specific algorithm info with updated specifications
  Future<AlgorithmInfo?> loadPlugin(String guid) async {
    return _pluginDelegate.loadPlugin(guid);
  }

  /// Installs a `.o` or `.lua` plugin on live hardware and reports what the
  /// device shows afterwards: SD listing, algorithms after the rescan, and,
  /// when [load] is true, the outcome of loading each one.
  ///
  /// Throws [PluginInstallRefused] in demo or offline mode, when no device is
  /// synchronized, when the firmware cannot write to the SD card, or when a
  /// background algorithm-list load is still running after
  /// [libraryReadyTimeout]. [maxRescanAttempts] and [rescanPollInterval]
  /// bound the wait for the rescanned algorithm list.
  Future<PluginInstallReport> installPluginAndVerify(
    String fileName,
    Uint8List fileData, {
    bool load = false,
    int maxRescanAttempts = 5,
    Duration rescanPollInterval = const Duration(seconds: 1),
    Duration libraryReadyTimeout = const Duration(seconds: 10),
  }) {
    return _pluginVerifyDelegate.installPluginAndVerify(
      fileName,
      fileData,
      load: load,
      maxRescanAttempts: maxRescanAttempts,
      rescanPollInterval: rescanPollInterval,
      libraryReadyTimeout: libraryReadyTimeout,
    );
  }

  /// Smoke-tests the installed plug-in [guid] on live hardware: appends it
  /// to the end of the preset, checks that the slot answers and stays within
  /// the CPU limits in [options], and removes it again unless
  /// [PluginSmokeTestOptions.keep] is set and every check passed.
  ///
  /// Never saves the preset. Throws [PluginSmokeTestRefused] before the
  /// preset is touched; every later outcome, including a failed rollback,
  /// is returned in the report.
  Future<PluginSmokeTestReport> smokeTestPlugin(
    String guid,
    PluginSmokeTestOptions options,
  ) {
    return _pluginSmokeTestDelegate.smokeTestPlugin(guid, options);
  }

  /// Check for firmware updates in the background (non-blocking)
  ///
  /// Updates the state with available firmware update if one is found.
  /// Called automatically after successful connection on desktop platforms.
  Future<void> checkForFirmwareUpdate() async {
    final currentState = state;
    if (currentState is! DistingStateSynchronized) return;
    if (currentState.offline || currentState.demo) return;

    try {
      final versions = await _firmwareVersionService.fetchAvailableVersions();
      final currentVersion = currentState.firmwareVersion.toString();

      if (_firmwareVersionService.isUpdateAvailable(currentVersion, versions)) {
        final latest = _firmwareVersionService.getLatestVersion(versions);
        if (latest != null && state is DistingStateSynchronized) {
          // Re-check state to avoid race condition
          final syncState = state as DistingStateSynchronized;
          _emitState(syncState.copyWith(availableFirmwareUpdate: latest));
        }
      }
    } catch (e) {
      // Silently fail - firmware check is non-critical
    }
  }

  /// Get the firmware version service for UI access
  FirmwareVersionService get firmwareVersionService => _firmwareVersionService;

  /// Probes the firmware version from a device without affecting cubit state.
  /// Uses the cubit's own [_midiCommand] to avoid platform channel conflicts.
  /// Pauses the MIDI setup listener to prevent re-entrancy during connect/disconnect.
  /// Returns the version string or null on failure.
  Future<String?> probeFirmwareVersion(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId, {
    bool reportTimeout = false,
  }) async {
    return _connectionDelegate.probeFirmwareVersion(
      inputDevice,
      outputDevice,
      sysExId,
      reportTimeout: reportTimeout,
    );
  }

  int get firmwareSysExId => _connectionDelegate.firmwareSysExId;

  /// Re-enumerates intended endpoints and requests a fresh application version.
  Future<String?> probeFreshFirmwareVersion(
    String? inputName,
    String? outputName,
    int sysExId, {
    String? inputDeviceId,
    String? outputDeviceId,
  }) => _connectionDelegate.probeFreshFirmwareVersion(
    inputName,
    outputName,
    sysExId,
    inputDeviceId: inputDeviceId,
    outputDeviceId: outputDeviceId,
  );

  /// Creates a connected [IDistingMidiManager] for firmware operations.
  ///
  /// Pauses the MIDI setup listener during connection. The caller is
  /// responsible for calling [disposeFirmwareMidiManager] when done.
  Future<IDistingMidiManager> createFirmwareMidiManager(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId,
  ) => _connectionDelegate.createFirmwareMidiManager(
    inputDevice,
    outputDevice,
    sysExId,
  );

  /// Disposes a midi manager created by [createFirmwareMidiManager] and
  /// disconnects the devices.
  ///
  /// Device disconnection is wrapped in try-catch because the USB device may
  /// no longer exist after a firmware update reboot.
  void disposeFirmwareMidiManager(
    IDistingMidiManager manager,
    MidiDevice inputDevice,
    MidiDevice outputDevice,
  ) {
    _connectionDelegate.clearConnectionTracking();
    _ccNotificationDelegate.stop();
    _monitoringDelegate.pauseCpuMonitoring();
    if (identical(disting(), manager)) {
      _remoteDelegate.clearConnection();
      _moduleSettingsDelegate.clearConnection();
      _memoryDelegate.clearConnection();
    }
    _parameterQueue?.dispose();
    _parameterQueue = null;
    if (identical(disting(), manager)) {
      _emitState(const DistingState.initial());
    }
    try {
      _midiCommand.disconnectDevice(inputDevice);
    } catch (_) {}
    if (inputDevice.id != outputDevice.id) {
      try {
        _midiCommand.disconnectDevice(outputDevice);
      } catch (_) {}
    }
    try {
      manager.dispose();
    } catch (_) {}

    if (isClosed) return;
    if (_isWindows) {
      // WinMM owns a process-wide NativeCallable. Recreating MidiCommand can
      // leave the native callback pointing at a closed Dart address.
      _midiSetupSubscription?.resume();
    } else {
      // CoreMIDI and ALSA can retain a stale native client after the NT drops
      // off USB during flashing. Recreate the client before polling so every
      // snapshot and reconnection uses fresh platform state.
      _midiSetupSubscription?.cancel();
      _midiSetupSubscription = null;
      try {
        _midiCommand.dispose();
      } catch (_) {}
      _midiCommand = _midiCommandFactory();
      _connectionDelegate.startMidiSetupListener();
    }
  }

  /// Checks a fresh MIDI snapshot for the exact names from the last successful
  /// connection, falling back to the firmware screen's current selection when
  /// no preferences have been saved yet.
  Future<bool> firmwareMidiDevicesAvailable(
    String? fallbackInputName,
    String? fallbackOutputName,
  ) async {
    final prefs = await _prefs;
    final expectedInputName =
        prefs.getString('selectedInputMidiDevice') ?? fallbackInputName;
    final expectedOutputName =
        prefs.getString('selectedOutputMidiDevice') ?? fallbackOutputName;
    return _connectionDelegate.firmwareMidiDevicesAvailable(
      expectedInputName,
      expectedOutputName,
    );
  }

  /// Called after firmware installation and MIDI reacquisition complete.
  /// Clears cached version data and returns to a fresh device-selection list.
  Future<void> onFirmwareUpdateComplete() async {
    _firmwareVersionService.clearCache();

    await _connectionDelegate.loadDevices();
  }
}

extension DistingCubitGetters on DistingCubit {
  IDistingMidiManager? disting() {
    return switch (state) {
      DistingStateConnected(disting: final d) => d,
      DistingStateSynchronized(disting: final d) => d,
      _ => null,
    };
  }

  IDistingMidiManager requireDisting() {
    final d = disting();
    if (d == null) {
      throw Exception("Disting not connected");
    }
    return d;
  }
}
