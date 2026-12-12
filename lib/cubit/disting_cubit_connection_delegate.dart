part of 'disting_cubit.dart';

/// Whether a MIDI snapshot contains the expected NT input and output.
///
/// Expected names are matched case-insensitively. The Disting-name fallback is
/// used only when that endpoint's pre-flash name was unavailable.
@visibleForTesting
bool firmwareMidiEndpointsAvailable(
  List<MidiDevice> devices,
  String? expectedInputName,
  String? expectedOutputName,
) {
  bool matches(MidiDevice device, String? expectedName, {required bool input}) {
    final hasDirection = input
        ? device.inputPorts.isNotEmpty
        : device.outputPorts.isNotEmpty;
    if (!hasDirection) return false;

    final normalizedExpected = expectedName?.trim().toLowerCase();
    final normalizedActual = device.name.trim().toLowerCase();
    if (normalizedExpected != null && normalizedExpected.isNotEmpty) {
      return normalizedActual == normalizedExpected;
    }
    return normalizedActual.contains('disting');
  }

  final hasInput = devices.any(
    (device) => matches(device, expectedInputName, input: true),
  );
  final hasOutput = devices.any(
    (device) => matches(device, expectedOutputName, input: false),
  );
  return hasInput && hasOutput;
}

const _kPrefSelectedInputName = 'selectedInputMidiDevice';
const _kPrefSelectedInputId = 'selectedInputMidiDeviceId';
const _kPrefSelectedOutputName = 'selectedOutputMidiDevice';
const _kPrefSelectedOutputId = 'selectedOutputMidiDeviceId';
const _kPrefSelectedSysExId = 'selectedSysExId';
const _kPrefConnectionMode = 'selectedConnectionMode';
const _kPrefSelectedBridgeNtName = 'selectedBridgeNtName';
const _kPrefBridgeUrl = 'nt_bridge_url';
const _kPrefBridgeToken = 'nt_bridge_token';

class _DesiredMidiEndpoint {
  const _DesiredMidiEndpoint({this.id, this.name});

  final String? id;
  final String? name;

  bool get isEmpty =>
      (id == null || id!.isEmpty) && (name == null || name!.trim().isEmpty);
}

class _DesiredDeviceSelection {
  const _DesiredDeviceSelection({this.input, this.output, this.sysExId = 0});

  final _DesiredMidiEndpoint? input;
  final _DesiredMidiEndpoint? output;
  final int sysExId;
}

class _DeviceListSnapshot {
  const _DeviceListSnapshot({
    required this.allDevices,
    required this.inputDevices,
    required this.outputDevices,
  });

  final List<MidiDevice> allDevices;
  final List<MidiDevice> inputDevices;
  final List<MidiDevice> outputDevices;
}

class _SelectedMidiTarget {
  const _SelectedMidiTarget({
    required this.inputId,
    required this.inputName,
    required this.outputId,
    required this.outputName,
    required this.sysExId,
    this.autoReconnect = true,
  });

  final String inputId;
  final String inputName;
  final String outputId;
  final String outputName;
  final int sysExId;
  final bool autoReconnect;

  _SelectedMidiTarget copyWith({bool? autoReconnect}) => _SelectedMidiTarget(
    inputId: inputId,
    inputName: inputName,
    outputId: outputId,
    outputName: outputName,
    sysExId: sysExId,
    autoReconnect: autoReconnect ?? this.autoReconnect,
  );
}

class _SelectedBridgeTarget {
  const _SelectedBridgeTarget({required this.config, required this.ntInfo});

  final BridgeConnectionConfig config;
  final BridgeNtInfo ntInfo;
}

class _ConnectionDelegate {
  _ConnectionDelegate(this._cubit);

  final DistingCubit _cubit;
  int _syncGeneration = 0;
  int _connectionSessionToken = 0;
  int _deviceListGeneration = 0;
  int _selectionRevision = 0;
  _DesiredDeviceSelection? _desiredSelection;
  Future<void> _persistChain = Future<void>.value();
  int? _activeOpenToken;
  String? _openingInputId;
  String? _openingOutputId;
  bool _firmwareProbeBusy = false;
  bool _setupCheckInFlight = false;
  bool _setupCheckPending = false;
  bool _pendingSetupCheckCanRetrySamePair = false;
  (String, String)? _failedPairToSkipNextCheck;
  bool _activeDeviceDisconnected = false;
  MidiCommand? _subscribedMidiCommand;
  _SelectedMidiTarget? _activeTarget;
  _SelectedMidiTarget? _lastOnlineTarget;
  _SelectedMidiTarget? _pendingReconnectTarget;
  StreamSubscription<MidiConnectionState>? _inputDeviceStateSub;
  StreamSubscription<MidiConnectionState>? _outputDeviceStateSub;

  // NT Bridge connection & discovery state
  DistingTransport? _activeBridgeTransport;
  StreamSubscription<DistingTransportState>? _bridgeTransportStateSub;
  _SelectedBridgeTarget? _activeBridgeTarget;
  _SelectedBridgeTarget? _pendingBridgeReconnectTarget;
  Timer? _bridgeReconnectTimer;
  bool _bridgeReconnectCheckInFlight = false;
  int _bridgeDiscoveryGeneration = 0;
  DistingConnectionMode _connectionMode = DistingConnectionMode.midi;
  String _bridgeUrl = SettingsService.defaultBridgeUrl;
  String _bridgeToken = SettingsService.defaultBridgeToken;
  List<BridgeNtInfo> _bridgeNts = const [];
  String? _selectedBridgeNtName;
  bool _bridgeLoading = false;
  bool _bridgeConnecting = false;
  String? _bridgeError;
  int _bridgePersistRevision = 0;
  Future<void> _bridgePersistChain = Future<void>.value();

  bool get _openingConnection =>
      _activeOpenToken != null && _activeOpenToken == _connectionSessionToken;

  bool get hasPendingReconnect =>
      _pendingReconnectTarget != null || _pendingBridgeReconnectTarget != null;

  bool get isTransportDisconnected {
    final state = _cubit.state;
    if (state is DistingStateSynchronized && !state.offline && !state.demo) {
      return _pendingReconnectTarget != null ||
          _pendingBridgeReconnectTarget != null ||
          (_openingConnection &&
              _activeTarget == null &&
              _activeBridgeTarget == null);
    }
    return _pendingReconnectTarget != null ||
        _pendingBridgeReconnectTarget != null;
  }

  int get firmwareSysExId {
    final manager = _cubit.disting();
    if (manager is DistingMidiManager) return manager.sysExId;
    final state = _cubit.state;
    return state is DistingStateSelectDevice ? state.selectedSysExId : 0;
  }

  void dispose() {
    clearConnectionTracking();
    stopMidiSetupListener();
  }

  void clearConnectionTracking() {
    _connectionSessionToken++;
    _syncGeneration++;
    _clearActiveDeviceListeners();
    _clearBridgeTracking();
    _activeTarget = null;
    _pendingReconnectTarget = null;
    _activeDeviceDisconnected = false;
    _setupCheckPending = false;
    _pendingSetupCheckCanRetrySamePair = false;
    _failedPairToSkipNextCheck = null;
  }

  void _clearBridgeTracking() {
    _bridgeReconnectTimer?.cancel();
    _bridgeReconnectTimer = null;
    _bridgeReconnectCheckInFlight = false;
    _pendingBridgeReconnectTarget = null;
    _bridgeConnecting = false;
    disconnectActiveBridgeTransport();
  }

  void _cancelPendingBridgeOpen() {
    if (_openingConnection && _bridgeConnecting) {
      _connectionSessionToken++;
      _activeOpenToken = null;
      _bridgeConnecting = false;
    }
  }

  void disconnectActiveBridgeTransport() {
    _bridgeTransportStateSub?.cancel();
    _bridgeTransportStateSub = null;
    _activeBridgeTarget = null;
    final transport = _activeBridgeTransport;
    _activeBridgeTransport = null;
    if (transport != null) {
      unawaited(
        transport
            .disconnect()
            .catchError((Object _) {})
            .whenComplete(transport.dispose),
      );
    }
  }

  void _disconnectMidiDevice(MidiDevice device) {
    try {
      _cubit._midiCommand.disconnectDevice(device);
    } catch (_) {}
  }

  bool _isDeviceOwnedByAnotherSession(
    String deviceId, {
    required int excludingOpenToken,
  }) {
    if (_cubit.isClosed) return false;
    if (_activeOpenToken != null &&
        _activeOpenToken != excludingOpenToken &&
        (_openingInputId == deviceId || _openingOutputId == deviceId)) {
      return true;
    }
    final activeTarget = _activeTarget;
    if (activeTarget != null &&
        (activeTarget.inputId == deviceId ||
            activeTarget.outputId == deviceId)) {
      return true;
    }
    return false;
  }

  void _cleanupDiscardedOpen({
    required int openToken,
    required MidiDevice inputDevice,
    required MidiDevice outputDevice,
    required bool openedInput,
    required bool openedOutput,
    required DistingMidiManager? manager,
  }) {
    try {
      manager?.dispose();
    } catch (_) {}
    if (openedInput &&
        !_isDeviceOwnedByAnotherSession(
          inputDevice.id,
          excludingOpenToken: openToken,
        )) {
      _disconnectMidiDevice(inputDevice);
    }
    if (openedOutput &&
        outputDevice.id != inputDevice.id &&
        !_isDeviceOwnedByAnotherSession(
          outputDevice.id,
          excludingOpenToken: openToken,
        )) {
      _disconnectMidiDevice(outputDevice);
    }
  }

  void _clearActiveDeviceListeners() {
    _inputDeviceStateSub?.cancel();
    _inputDeviceStateSub = null;
    _outputDeviceStateSub?.cancel();
    _outputDeviceStateSub = null;
  }

  void _watchActiveDevices(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    IDistingMidiManager manager,
  ) {
    _clearActiveDeviceListeners();
    _activeDeviceDisconnected = false;

    void onConnectionState(MidiConnectionState state) {
      if (state != MidiConnectionState.disconnected) return;
      if (_cubit.isClosed || _openingConnection) return;
      if (!identical(_cubit.disting(), manager)) return;
      _activeDeviceDisconnected = true;
      _triggerSetupCheck();
    }

    _inputDeviceStateSub = inputDevice.onConnectionStateChanged.listen(
      onConnectionState,
    );
    if (outputDevice.id != inputDevice.id) {
      _outputDeviceStateSub = outputDevice.onConnectionStateChanged.listen(
        onConnectionState,
      );
    }
  }

  int _normalizeSysExId(int? value) =>
      value != null && value >= 0 && value <= 127 ? value : 0;

  _DesiredMidiEndpoint? _desiredEndpointFrom({String? id, String? name}) {
    final hasId = id != null && id.trim().isNotEmpty;
    final hasName = name != null && name.trim().isNotEmpty;
    if (!hasId && !hasName) return null;
    return _DesiredMidiEndpoint(
      id: hasId ? id : null,
      name: hasName ? name : null,
    );
  }

  Future<_DesiredDeviceSelection> _readDesiredSelectionFromPrefs() async {
    final prefs = await _cubit._prefs;
    return _DesiredDeviceSelection(
      input: _desiredEndpointFrom(
        id: prefs.getString(_kPrefSelectedInputId),
        name: prefs.getString(_kPrefSelectedInputName),
      ),
      output: _desiredEndpointFrom(
        id: prefs.getString(_kPrefSelectedOutputId),
        name: prefs.getString(_kPrefSelectedOutputName),
      ),
      sysExId: _normalizeSysExId(prefs.getInt(_kPrefSelectedSysExId)),
    );
  }

  Future<void> _writeDesiredSelectionToPrefs(
    _DesiredDeviceSelection selection, {
    int? expectedRevision,
  }) async {
    final prefs = await _cubit._prefs;
    if (expectedRevision != null && _selectionRevision != expectedRevision) {
      return;
    }

    Future<void> writeStringOrRemove(String key, String? value) async {
      if (value == null || value.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, value);
      }
    }

    await writeStringOrRemove(_kPrefSelectedInputName, selection.input?.name);
    if (expectedRevision != null && _selectionRevision != expectedRevision) {
      return;
    }
    await writeStringOrRemove(_kPrefSelectedInputId, selection.input?.id);
    if (expectedRevision != null && _selectionRevision != expectedRevision) {
      return;
    }
    await writeStringOrRemove(_kPrefSelectedOutputName, selection.output?.name);
    if (expectedRevision != null && _selectionRevision != expectedRevision) {
      return;
    }
    await writeStringOrRemove(_kPrefSelectedOutputId, selection.output?.id);
    if (expectedRevision != null && _selectionRevision != expectedRevision) {
      return;
    }
    await prefs.setInt(
      _kPrefSelectedSysExId,
      _normalizeSysExId(selection.sysExId),
    );
  }

  Future<void> _schedulePersistDesiredSelection(
    _DesiredDeviceSelection selection,
    int revision,
  ) {
    final writeFuture = _persistChain
        .then((_) async {
          if (_selectionRevision != revision) return;
          await _writeDesiredSelectionToPrefs(
            selection,
            expectedRevision: revision,
          );
        })
        .catchError((Object _) {});
    _persistChain = writeFuture;
    return writeFuture;
  }

  ({MidiDevice? device, bool ambiguous}) _matchReturningEndpoint(
    List<MidiDevice> devices, {
    required String expectedId,
    required String expectedName,
    required bool input,
  }) {
    final directional = devices.where(
      (device) =>
          input ? device.inputPorts.isNotEmpty : device.outputPorts.isNotEmpty,
    );

    if (expectedId.isNotEmpty) {
      final idMatches = directional
          .where((device) => device.id == expectedId)
          .toList();
      if (idMatches.length == 1) {
        return (device: idMatches.single, ambiguous: false);
      }
      if (idMatches.length > 1) {
        return (device: null, ambiguous: true);
      }
      if (devices.any((device) => device.id == expectedId)) {
        return (device: null, ambiguous: false);
      }
    }

    final normalizedExpected = expectedName.trim().toLowerCase();
    if (normalizedExpected.isEmpty) {
      return (device: null, ambiguous: false);
    }
    final nameMatches = directional
        .where(
          (device) => device.name.trim().toLowerCase() == normalizedExpected,
        )
        .toList();
    if (nameMatches.length == 1) {
      return (device: nameMatches.single, ambiguous: false);
    }
    return (device: null, ambiguous: nameMatches.length > 1);
  }

  MidiDevice? _resolveDesiredEndpoint(
    List<MidiDevice> allDevices,
    List<MidiDevice> directionalDevices,
    _DesiredMidiEndpoint? desired, {
    required bool input,
  }) {
    if (desired != null && !desired.isEmpty) {
      return _matchReturningEndpoint(
        allDevices,
        expectedId: desired.id ?? '',
        expectedName: desired.name ?? '',
        input: input,
      ).device;
    }
    // Without a saved preference for this direction, suggest only a sole
    // unambiguous endpoint. Selection does not open MIDI or start sync.
    return directionalDevices.length == 1 ? directionalDevices.single : null;
  }

  void updateDeviceSelection({
    required MidiDevice? inputDevice,
    required MidiDevice? outputDevice,
    required int sysExId,
  }) {
    final currentState = _cubit.state;
    if (currentState is! DistingStateSelectDevice) return;
    _connectionSessionToken++;
    _pendingReconnectTarget = null;
    _setupCheckPending = false;
    _pendingSetupCheckCanRetrySamePair = false;
    _failedPairToSkipNextCheck = null;

    final normalizedSysExId = _normalizeSysExId(sysExId);
    final previousDesired =
        _desiredSelection ?? const _DesiredDeviceSelection();
    final nextDesiredInput = inputDevice != null
        ? _desiredEndpointFrom(id: inputDevice.id, name: inputDevice.name)
        : (currentState.selectedInputDevice != null
              ? null
              : previousDesired.input);
    final nextDesiredOutput = outputDevice != null
        ? _desiredEndpointFrom(id: outputDevice.id, name: outputDevice.name)
        : (currentState.selectedOutputDevice != null
              ? null
              : previousDesired.output);
    final nextDesired = _DesiredDeviceSelection(
      input: nextDesiredInput,
      output: nextDesiredOutput,
      sysExId: normalizedSysExId,
    );
    _desiredSelection = nextDesired;
    final revision = ++_selectionRevision;
    _schedulePersistDesiredSelection(nextDesired, revision);

    _cubit._emitState(
      currentState.copyWith(
        selectedInputDevice: inputDevice,
        selectedOutputDevice: outputDevice,
        selectedSysExId: normalizedSysExId,
      ),
    );
  }

  Future<void> initialize() async {
    StartupLogService.log(
      'DistingCubit.initialize: starting MIDI discovery. '
      'The app can start without a Disting NT connected; missing hardware '
      'should leave the app on device selection or offline mode.',
    );

    final listGeneration = ++_deviceListGeneration;
    final startRevision = _selectionRevision;

    // Check for offline capability first
    bool canWorkOffline = false; // Default to false
    try {
      canWorkOffline = await _cubit._metadataDao.hasCachedAlgorithms();
      StartupLogService.log(
        'DistingCubit.initialize: cached offline algorithms available=$canWorkOffline',
      );
    } catch (e, stackTrace) {
      StartupLogService.logError(
        'DistingCubit.initialize: failed to check offline cache',
        e,
        stackTrace,
      );
      debugPrintStack(stackTrace: stackTrace);
      // Proceed with canWorkOffline as false
    }

    final snapshot = await _fetchDeviceLists();
    final prefsSelection = await _readDesiredSelectionFromPrefs();
    await _readBridgePreferences();
    if (_cubit.isClosed || listGeneration != _deviceListGeneration) {
      return;
    }
    if (_selectionRevision == startRevision) {
      _desiredSelection = prefsSelection;
    }
    final currentState = _cubit.state;
    if (currentState is! DistingStateInitial &&
        currentState is! DistingStateSelectDevice) {
      return;
    }

    final desired = _desiredSelection ?? prefsSelection;
    final selectedInputDevice = _resolveDesiredEndpoint(
      snapshot.allDevices,
      snapshot.inputDevices,
      desired.input,
      input: true,
    );
    final selectedOutputDevice = _resolveDesiredEndpoint(
      snapshot.allDevices,
      snapshot.outputDevices,
      desired.output,
      input: false,
    );
    final savedPairAvailable =
        selectedInputDevice != null && selectedOutputDevice != null;
    _cubit._emitState(
      DistingState.selectDevice(
        inputDevices: snapshot.inputDevices,
        outputDevices: snapshot.outputDevices,
        canWorkOffline: canWorkOffline,
        selectedInputDevice: selectedInputDevice,
        selectedOutputDevice: selectedOutputDevice,
        selectedSysExId: desired.sysExId,
        connectionMode: _connectionMode,
        bridgeUrl: _bridgeUrl,
        bridgeToken: _bridgeToken,
        bridgeNts: _bridgeNts,
        selectedBridgeNtName: _selectedBridgeNtName,
        bridgeLoading: _bridgeLoading,
        bridgeConnecting: _bridgeConnecting,
        bridgeError: _bridgeError,
      ),
    );
    StartupLogService.log(
      'DistingCubit.initialize: showing device selection; '
      'manual MIDI connection required; '
      'saved pair available=$savedPairAvailable',
    );
    startMidiSetupListener();
    if (_connectionMode == DistingConnectionMode.ntBridge &&
        _bridgeUrl.trim().isNotEmpty) {
      unawaited(discoverBridgeNts());
    }
  }

  Future<void> switchToDeviceSelection() async {
    _cubit._offlineManager?.dispose();
    _cubit._offlineManager = null;
    disconnect();
    await loadDevices();
  }

  Future<void> loadDevices({int? sessionToken}) async {
    StartupLogService.log(
      'DistingCubit.loadDevices: refreshing MIDI device list',
    );
    final previousState = _cubit.state;
    final listGeneration = ++_deviceListGeneration;
    final startRevision = _selectionRevision;
    try {
      if (previousState is! DistingStateSelectDevice) {
        _cubit._emitState(const DistingState.initial());
      }

      // Fetch devices using the helper
      final snapshot = await _fetchDeviceLists();

      // Re-check offline capability here for manual refresh accuracy
      final bool canWorkOffline = await _cubit._metadataDao
          .hasCachedAlgorithms();

      if (_desiredSelection == null) {
        final prefsSelection = await _readDesiredSelectionFromPrefs();
        if (_selectionRevision == startRevision && _desiredSelection == null) {
          _desiredSelection = prefsSelection;
        }
      }

      if (_cubit.isClosed ||
          listGeneration != _deviceListGeneration ||
          (sessionToken != null && _connectionSessionToken != sessionToken)) {
        return;
      }

      final currentState = _cubit.state;
      if (previousState is DistingStateSelectDevice &&
          currentState is! DistingStateSelectDevice) {
        return;
      }
      if (previousState is! DistingStateSelectDevice &&
          currentState is! DistingStateInitial) {
        return;
      }
      final desired = _desiredSelection ?? const _DesiredDeviceSelection();
      final selectedInputDevice = _resolveDesiredEndpoint(
        snapshot.allDevices,
        snapshot.inputDevices,
        desired.input,
        input: true,
      );
      final selectedOutputDevice = _resolveDesiredEndpoint(
        snapshot.allDevices,
        snapshot.outputDevices,
        desired.output,
        input: false,
      );

      // Transition to the select device state, preserving desired choices
      // across explicit and MIDI-triggered refreshes even while absent.
      _cubit._emitState(
        DistingState.selectDevice(
          inputDevices: snapshot.inputDevices,
          outputDevices: snapshot.outputDevices,
          canWorkOffline: canWorkOffline,
          selectedInputDevice: selectedInputDevice,
          selectedOutputDevice: selectedOutputDevice,
          selectedSysExId: desired.sysExId,
          connectionMode: _connectionMode,
          bridgeUrl: _bridgeUrl,
          bridgeToken: _bridgeToken,
          bridgeNts: _bridgeNts,
          selectedBridgeNtName: _selectedBridgeNtName,
          bridgeLoading: _bridgeLoading,
          bridgeConnecting: _bridgeConnecting,
          bridgeError: _bridgeError,
        ),
      );
      StartupLogService.log(
        'DistingCubit.loadDevices: device selection updated; '
        'inputs=${snapshot.inputDevices.length}, '
        'outputs=${snapshot.outputDevices.length}, '
        'canWorkOffline=$canWorkOffline',
      );

      // Start listening for MIDI device connection changes
      _ensureMidiSetupListener();
    } catch (e, stackTrace) {
      StartupLogService.logError(
        'DistingCubit.loadDevices: failed to refresh MIDI device list',
        e,
        stackTrace,
      );
      debugPrintStack(stackTrace: stackTrace);
      if (_cubit.isClosed ||
          listGeneration != _deviceListGeneration ||
          (sessionToken != null && _connectionSessionToken != sessionToken)) {
        return;
      }
      final currentState = _cubit.state;
      if (previousState is DistingStateSelectDevice) {
        if (currentState is DistingStateSelectDevice) {
          _ensureMidiSetupListener();
        }
        return;
      }
      if (currentState is! DistingStateInitial) {
        return;
      }
      _cubit._emitState(
        DistingState.selectDevice(
          inputDevices: const [],
          outputDevices: const [],
          canWorkOffline: false,
          selectedSysExId: _desiredSelection?.sysExId ?? 0,
          connectionMode: _connectionMode,
          bridgeUrl: _bridgeUrl,
          bridgeToken: _bridgeToken,
          bridgeNts: _bridgeNts,
          selectedBridgeNtName: _selectedBridgeNtName,
          bridgeLoading: _bridgeLoading,
          bridgeConnecting: _bridgeConnecting,
          bridgeError: _bridgeError,
        ),
      );

      // Still start listening even on error
      _ensureMidiSetupListener();
    }
  }

  /// Starts listening for MIDI setup changes (device connections/disconnections).
  void startMidiSetupListener() {
    // Cancel any existing subscription to avoid duplicates
    _cubit._midiSetupSubscription?.cancel();
    _cubit._midiSetupSubscription = null;
    _subscribedMidiCommand = null;

    if (_cubit.isClosed) return;

    // Subscribe to MIDI setup changes
    final command = _cubit._midiCommand;
    _cubit._midiSetupSubscription = command.onMidiSetupChanged?.listen((
      change,
    ) {
      if (change == MidiSetupChange.deviceConnected) {
        return;
      }
      if (change == MidiSetupChange.deviceDisconnected &&
          _activeTarget == null) {
        return;
      }
      StartupLogService.log('DistingCubit: MIDI setup changed');
      _triggerSetupCheck(
        canRetrySamePair: change != MidiSetupChange.deviceAppeared,
      );
    });
    if (_cubit._midiSetupSubscription != null) {
      _subscribedMidiCommand = command;
    }
    StartupLogService.log(
      'DistingCubit: MIDI setup listener '
      '${_cubit._midiSetupSubscription == null ? 'not available' : 'started'}',
    );
  }

  void _ensureMidiSetupListener() {
    if (_cubit.isClosed) return;
    if (_cubit._midiSetupSubscription != null &&
        identical(_subscribedMidiCommand, _cubit._midiCommand)) {
      return;
    }
    startMidiSetupListener();
  }

  /// Stops listening for MIDI setup changes.
  void stopMidiSetupListener() {
    _cubit._midiSetupSubscription?.cancel();
    _cubit._midiSetupSubscription = null;
    _subscribedMidiCommand = null;
  }

  void _triggerSetupCheck({bool canRetrySamePair = false}) {
    if (_cubit.isClosed) return;
    if (_setupCheckInFlight || _openingConnection) {
      _setupCheckPending = true;
      if (canRetrySamePair) {
        _pendingSetupCheckCanRetrySamePair = true;
      }
      return;
    }
    unawaited(_drainSetupChecks());
  }

  Future<void> _drainSetupChecks() async {
    if (_setupCheckInFlight) return;
    _setupCheckInFlight = true;
    try {
      do {
        _setupCheckPending = false;
        if (_cubit.isClosed || _openingConnection) return;
        await _handleMidiSetupChange();
      } while (_setupCheckPending && !_cubit.isClosed && !_openingConnection);
    } finally {
      _setupCheckInFlight = false;
    }
  }

  bool _isSilentReconnectEligibleState(DistingState state) =>
      (state is DistingStateSynchronized && !state.offline && !state.demo) ||
      (state is DistingStateConnected && !state.offline);

  Future<void> _handleMidiSetupChange() async {
    if (_cubit.isClosed || _openingConnection) return;
    final state = _cubit.state;

    final pendingTarget = _pendingReconnectTarget;
    if (pendingTarget != null) {
      if (_isSilentReconnectEligibleState(state)) {
        await _checkPendingReconnect(pendingTarget);
        return;
      }
      _pendingReconnectTarget = null;
    }

    if (state is DistingStateInitial || state is DistingStateSelectDevice) {
      await loadDevices();
      return;
    }

    MidiDevice? inputDevice;
    MidiDevice? outputDevice;
    IDistingMidiManager? manager;
    if (state is DistingStateConnected && !state.offline) {
      inputDevice = state.inputDevice;
      outputDevice = state.outputDevice;
      manager = state.disting;
    } else if (state is DistingStateSynchronized &&
        !state.offline &&
        !state.demo) {
      inputDevice = state.inputDevice;
      outputDevice = state.outputDevice;
      manager = state.disting;
    } else {
      return;
    }

    if (inputDevice == null || outputDevice == null) return;

    final target =
        _activeTarget ??
        _SelectedMidiTarget(
          inputId: inputDevice.id,
          inputName: inputDevice.name,
          outputId: outputDevice.id,
          outputName: outputDevice.name,
          sysExId: manager is DistingMidiManager
              ? manager.sysExId
              : (_cubit._lastOnlineSysExId ?? 0),
        );

    final sessionToken = _connectionSessionToken;
    final List<MidiDevice> rawDevices;
    try {
      final devices = await _cubit._midiCommand.devices;
      if (devices == null) return;
      rawDevices = devices;
    } catch (_) {
      return;
    }
    if (_cubit.isClosed ||
        _openingConnection ||
        _connectionSessionToken != sessionToken ||
        !identical(_cubit.disting(), manager)) {
      return;
    }

    final hasInput = rawDevices.any(
      (device) => device.id == inputDevice!.id && device.inputPorts.isNotEmpty,
    );
    final hasOutput = rawDevices.any(
      (device) =>
          device.id == outputDevice!.id && device.outputPorts.isNotEmpty,
    );
    final lost = _activeDeviceDisconnected || !hasInput || !hasOutput;
    if (!lost) return;

    // On Linux (flutter_midi_command_linux 1.4.0), disconnectDevice returns
    // void and invokes unawaited(linuxDevice.disconnect()) before ALSA route
    // teardown finishes. Never immediately auto-reopen a surviving Linux
    // endpoint against that unobservable close, and never reuse pre-teardown
    // snapshot objects.
    final hadSurvivingEndpoint = hasInput || hasOutput;
    final darwinEndpointsRemoved =
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        inputDevice.type == MidiDeviceType.serial &&
        outputDevice.type == MidiDeviceType.serial &&
        !rawDevices.any(
          (device) =>
              device.id == target.inputId || device.id == target.outputId,
        );

    _pendingReconnectTarget = target;
    _teardownOnlineConnection(
      inputDevice: inputDevice,
      outputDevice: outputDevice,
      manager: manager,
      preserveCheckpoints: state is DistingStateSynchronized,
      darwinEndpointsRemoved: darwinEndpointsRemoved,
    );
    final teardownToken = ++_connectionSessionToken;
    _setupCheckPending = false;

    List<MidiDevice> postTeardownDevices = const [];
    try {
      postTeardownDevices = await _cubit._midiCommand.devices ?? <MidiDevice>[];
    } catch (_) {}
    if (_cubit.isClosed ||
        _openingConnection ||
        _connectionSessionToken != teardownToken ||
        !_isSilentReconnectEligibleState(_cubit.state)) {
      if (identical(_pendingReconnectTarget, target) &&
          !_isSilentReconnectEligibleState(_cubit.state)) {
        _pendingReconnectTarget = null;
      }
      return;
    }

    final matchedInput = _matchReturningEndpoint(
      postTeardownDevices,
      expectedId: target.inputId,
      expectedName: target.inputName,
      input: true,
    );
    final matchedOutput = _matchReturningEndpoint(
      postTeardownDevices,
      expectedId: target.outputId,
      expectedName: target.outputName,
      input: false,
    );

    if (_cubit._isLinux && hadSurvivingEndpoint) {
      final survivingStillPresent = postTeardownDevices.any(
        (device) => device.id == target.inputId || device.id == target.outputId,
      );
      _pendingReconnectTarget = target.copyWith(
        autoReconnect: !survivingStillPresent,
      );
      _ensureMidiSetupListener();
      return;
    }

    if (matchedInput.device != null && matchedOutput.device != null) {
      unawaited(
        _silentReconnectToDevices(
          matchedInput.device!,
          matchedOutput.device!,
          target,
        ),
      );
      return;
    }

    _pendingReconnectTarget = target;
    _ensureMidiSetupListener();
  }

  Future<void> _checkPendingReconnect(_SelectedMidiTarget target) async {
    if (_cubit.isClosed || _openingConnection) return;
    final checkToken = _connectionSessionToken;
    final List<MidiDevice> rawDevices;
    try {
      rawDevices = await _cubit._midiCommand.devices ?? <MidiDevice>[];
    } catch (_) {
      _ensureMidiSetupListener();
      return;
    }
    if (_cubit.isClosed ||
        _openingConnection ||
        _connectionSessionToken != checkToken ||
        !identical(_pendingReconnectTarget, target)) {
      return;
    }
    if (!_isSilentReconnectEligibleState(_cubit.state)) {
      _failedPairToSkipNextCheck = null;
      return;
    }

    final skipPair = _failedPairToSkipNextCheck;
    _failedPairToSkipNextCheck = null;

    final matchedInput = _matchReturningEndpoint(
      rawDevices,
      expectedId: target.inputId,
      expectedName: target.inputName,
      input: true,
    );
    final matchedOutput = _matchReturningEndpoint(
      rawDevices,
      expectedId: target.outputId,
      expectedName: target.outputName,
      input: false,
    );

    if (!target.autoReconnect) {
      final survivingStillPresent = rawDevices.any(
        (device) => device.id == target.inputId || device.id == target.outputId,
      );
      if (!survivingStillPresent &&
          matchedInput.device == null &&
          matchedOutput.device == null) {
        _pendingReconnectTarget = target.copyWith(autoReconnect: true);
      }
      _ensureMidiSetupListener();
      return;
    }

    if (matchedInput.device != null && matchedOutput.device != null) {
      if (skipPair != null &&
          matchedInput.device!.id == skipPair.$1 &&
          matchedOutput.device!.id == skipPair.$2) {
        _ensureMidiSetupListener();
        return;
      }
      unawaited(
        _silentReconnectToDevices(
          matchedInput.device!,
          matchedOutput.device!,
          target,
        ),
      );
      return;
    }

    _ensureMidiSetupListener();
  }

  Future<bool> tryReconnectPendingForUserRefresh() async {
    final bridgeTarget = _pendingBridgeReconnectTarget;
    if (bridgeTarget != null) {
      if (_cubit.isClosed || _openingConnection) {
        return !isTransportDisconnected;
      }
      await _checkPendingBridgeReconnect();
      return !isTransportDisconnected;
    }
    final target = _pendingReconnectTarget;
    if (target == null || _cubit.isClosed || _openingConnection) {
      return !isTransportDisconnected;
    }
    final checkToken = _connectionSessionToken;
    final List<MidiDevice> rawDevices;
    try {
      rawDevices = await _cubit._midiCommand.devices ?? <MidiDevice>[];
    } catch (_) {
      return false;
    }
    if (_cubit.isClosed ||
        _openingConnection ||
        _connectionSessionToken != checkToken ||
        !identical(_pendingReconnectTarget, target) ||
        !_isSilentReconnectEligibleState(_cubit.state)) {
      return false;
    }
    final matchedInput = _matchReturningEndpoint(
      rawDevices,
      expectedId: target.inputId,
      expectedName: target.inputName,
      input: true,
    );
    final matchedOutput = _matchReturningEndpoint(
      rawDevices,
      expectedId: target.outputId,
      expectedName: target.outputName,
      input: false,
    );
    if (matchedInput.device == null || matchedOutput.device == null) {
      return false;
    }
    await _silentReconnectToDevices(
      matchedInput.device!,
      matchedOutput.device!,
      target,
    );
    return !isTransportDisconnected;
  }

  void _teardownOnlineConnection({
    required MidiDevice? inputDevice,
    required MidiDevice? outputDevice,
    required IDistingMidiManager? manager,
    bool preserveCheckpoints = false,
    bool darwinEndpointsRemoved = false,
  }) {
    _syncGeneration++;
    _clearActiveDeviceListeners();
    _bridgeTransportStateSub?.cancel();
    _bridgeTransportStateSub = null;
    _bridgeReconnectTimer?.cancel();
    _bridgeReconnectTimer = null;
    _activeTarget = null;
    _activeBridgeTarget = null;
    _activeDeviceDisconnected = false;
    _cubit._algorithmLibraryDelegate.dispose(clearStatus: true);
    _cubit._remoteDelegate.clearConnection();
    _cubit._moduleSettingsDelegate.clearConnection();
    _cubit._memoryDelegate.clearConnection();
    _cubit._mappingDelegate.discardPendingForConnectionLoss();
    _cubit._cancelRespecificationForConnectionChange();
    if (!preserveCheckpoints) {
      _cubit._checkpointDelegate.clearCheckpoints();
    }
    _cubit._ccNotificationDelegate.stop();
    _cubit._monitoringDelegate.pauseCpuMonitoring();
    _cubit._parameterRefreshDelegate.dispose();
    _cubit._parameterQueue?.dispose();
    _cubit._parameterQueue = null;

    disconnectActiveBridgeTransport();

    if (inputDevice != null) {
      _disconnectMidiDevice(inputDevice);
    }
    if (outputDevice != null && outputDevice.id != inputDevice?.id) {
      _disconnectMidiDevice(outputDevice);
    }
    try {
      if (darwinEndpointsRemoved && manager is DistingMidiManager) {
        manager.disposeAfterDarwinEndpointRemoval();
      } else {
        manager?.dispose();
      }
    } catch (_) {}
  }

  Future<IDistingMidiManager> createFirmwareMidiManager(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId,
  ) async {
    _cubit._midiSetupSubscription?.pause();
    final connected = <MidiDevice>[];
    final command = _cubit._midiCommand;
    Future<void> connect(MidiDevice device) async {
      var expired = false;
      void release() {
        try {
          command.disconnectDevice(device);
        } catch (_) {}
      }

      final connection = command.connectToDevice(device);
      unawaited(
        connection.then((_) {
          if (expired) release();
        }, onError: (Object _) {}),
      );
      await connection.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          expired = true;
          release();
          throw TimeoutException('Firmware MIDI connection timed out');
        },
      );
      connected.add(device);
    }

    try {
      await connect(inputDevice);
      if (inputDevice.id != outputDevice.id) {
        await connect(outputDevice);
      }
      return DistingMidiManager(
        midiCommand: _cubit._midiCommand,
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        sysExId: sysExId,
      );
    } catch (_) {
      for (final device in connected) {
        try {
          _cubit._midiCommand.disconnectDevice(device);
        } catch (_) {}
      }
      _cubit._midiSetupSubscription?.resume();
      rethrow;
    }
  }

  void disconnect() {
    _connectionSessionToken++;
    _pendingReconnectTarget = null;
    _pendingBridgeReconnectTarget = null;
    _bridgeReconnectTimer?.cancel();
    _bridgeReconnectTimer = null;

    MidiDevice? inputDevice;
    MidiDevice? outputDevice;
    IDistingMidiManager? manager;

    switch (_cubit.state) {
      case DistingStateInitial():
      case DistingStateSelectDevice():
        break;
      case DistingStateConnected connectedState:
        inputDevice = connectedState.inputDevice;
        outputDevice = connectedState.outputDevice;
        manager = connectedState.disting;
        break;
      case DistingStateSynchronized syncstate:
        inputDevice = syncstate.inputDevice;
        outputDevice = syncstate.outputDevice;
        manager = syncstate.disting;
        break;
    }

    // Do not dispose MidiCommand here: in flutter_midi_command 1.4.x its
    // dispose() calls platform teardown(), which permanently closes RX/setup
    // streams on Linux/Windows and unregisters Android's device callback.
    _teardownOnlineConnection(
      inputDevice: inputDevice,
      outputDevice: outputDevice,
      manager: manager,
    );
  }

  static const _syncIdleTimeout = Duration(minutes: 3);

  void _emitSyncProgress(
    String status, {
    double? progress,
    int? syncGeneration,
  }) {
    if (syncGeneration != null && syncGeneration != _syncGeneration) return;
    final currentState = _cubit.state;
    if (currentState is DistingStateConnected) {
      _cubit._emitState(
        currentState.copyWith(syncStatus: status, syncProgress: progress),
      );
    }
  }

  Future<bool> performSyncAndEmit({
    DistingStateSynchronized? preserveSlotSpecificationsFrom,
    bool keepBridgeReconnectOnFailure = false,
  }) async {
    StartupLogService.log(
      'DistingCubit.performSyncAndEmit: starting Disting NT sync',
    );
    final currentState = _cubit.state;
    final generation = ++_syncGeneration;
    _cubit._presetReplaced();
    final session = _cubit._algorithmLibraryDelegate.session;
    var syncCommitted = false;
    MidiDevice? inputDevice; // Variables to hold devices from state
    MidiDevice? outputDevice;
    BridgeNtInfo? bridgeNt;
    String? bridgeUrl;

    if (currentState is DistingStateConnected) {
      inputDevice = currentState.inputDevice;
      outputDevice = currentState.outputDevice;
      bridgeNt = currentState.bridgeNt;
      bridgeUrl = currentState.bridgeUrl;
    } else if (currentState is DistingStateSynchronized &&
        !currentState.offline) {
      inputDevice = currentState.inputDevice;
      outputDevice = currentState.outputDevice;
      bridgeNt = currentState.bridgeNt;
      bridgeUrl = currentState.bridgeUrl;
    } else {
      StartupLogService.log(
        'DistingCubit.performSyncAndEmit: skipped because no online Disting NT connection is active',
      );
      return false;
    }

    // Append retains construction metadata for unchanged existing slots, while
    // the sync itself runs in Connected state so old slot updates cannot race it.
    final specificationSource =
        preserveSlotSpecificationsFrom ??
        (currentState is DistingStateSynchronized ? currentState : null);

    // Now state is confirmed, get manager
    final IDistingMidiManager distingManager = _cubit.requireDisting();

    bool isCurrent() =>
        _isCurrentSync(generation, session, currentState, distingManager);

    final stalled = Completer<void>();
    final watchdog = RestartableTimer(_syncIdleTimeout, () {
      stalled.completeError(
        TimeoutException(
          'Preset synchronization made no progress',
          _syncIdleTimeout,
        ),
      );
    });

    void reportProgress(String status, {required double progress}) {
      watchdog.reset();
      _emitSyncProgress(status, progress: progress, syncGeneration: generation);
    }

    try {
      final sync = Future(() async {
        if (!isCurrent()) return;
        reportProgress('Querying device...', progress: 0.0);

        // Only the current connection's last good list may be provisional.
        final algorithms =
            identical(specificationSource?.disting, distingManager) &&
                specificationSource?.offline == false &&
                specificationSource?.demo == false
            ? specificationSource!.algorithms
            : <AlgorithmInfo>[];
        final slotCountInfo = await distingManager.requestSlotCountInfo();
        if (slotCountInfo == null) {
          throw StateError('Missing preset slot count');
        }
        final numInPreset = slotCountInfo.slotCount;
        if (!isCurrent()) {
          return;
        }

        reportProgress('Reading firmware version...', progress: 0.15);

        final versionResponse =
            await distingManager.requestVersionString() ?? "";
        if (!isCurrent()) return;
        final versionParts = versionResponse.split('\n');
        final distingVersion = versionParts[0];
        final firmwareDate = versionParts.length > 1 ? versionParts[1] : null;
        final firmwareVersion = FirmwareVersion(
          distingVersion,
          date: firmwareDate,
        );
        final deviceIoProfile = DeviceIoProfile.resolve(
          slotCountInfo: slotCountInfo,
          firmwareVersion: firmwareVersion,
        );
        final slotRead = PresetSlotRead._(isCurrent, firmwareVersion);

        reportProgress('Reading preset...', progress: 0.25);
        final presetName =
            await distingManager.requestPresetName() ?? "Default";

        if (!isCurrent()) return;
        reportProgress('Loading unit strings...', progress: 0.30);
        var unitStrings = await distingManager.requestUnitStrings() ?? [];
        if (!isCurrent()) {
          return;
        }

        reportProgress('Loading slots...', progress: 0.35);
        List<Slot> slots = await _cubit.fetchSlots(
          numInPreset,
          distingManager,
          requireComplete: true,
          sync: slotRead,
          onSlotProgress: (completed, total) {
            if (!isCurrent()) return false;
            reportProgress(
              'Loading slot $completed of $total...',
              progress: 0.35 + (completed / total) * 0.55,
            );
            return true;
          },
        );
        if (!isCurrent()) {
          return;
        }
        if (specificationSource != null) {
          slots = _cubit._preserveKnownSlotSpecificationsForRefresh(
            previousState: specificationSource,
            refreshedDisting: distingManager,
            refreshedPresetName: presetName,
            refreshedSlots: slots,
          );
        }

        // Fetch performance page items if firmware supports them (v1.16+)
        List<PerformancePageItem> perfPageItems = [];
        if (firmwareVersion.hasPerfPageItems) {
          reportProgress('Loading performance pages...', progress: 0.90);
          perfPageItems = await _cubit._perfPageDelegate.fetchAllPerfPageItems(
            distingManager,
            isCurrent: isCurrent,
          );
        }

        if (!isCurrent()) {
          return;
        }

        if (firmwareVersion.hasPresetData) {
          reportProgress('Reading bus names...', progress: 0.93);
        }
        final namedDeviceIoProfile = await _cubit._busNamesDelegate
            .withDeviceBusNames(distingManager, deviceIoProfile);
        if (!isCurrent()) {
          return;
        }

        reportProgress('Finalizing...', progress: 0.95);

        // Catalog work is independent of this preset transaction.
        final latest = _cubit.state;
        final catalog = latest is DistingStateSynchronized ? latest : null;
        _cubit._lastKnownFirmwareVersion = firmwareVersion;
        ParameterEditorRegistry.setFirmwareVersion(firmwareVersion);
        _cubit._slotStateDelegate.replacePresetOutputModeUsage(slots);
        _cubit._parameterFetchDelegate.enqueuePresetReadRetries(slotRead);
        _cubit._emitState(
          DistingState.synchronized(
            disting: distingManager,
            distingVersion: distingVersion,
            firmwareVersion: firmwareVersion,
            deviceIoProfile: namedDeviceIoProfile,
            presetName: presetName,
            algorithms: catalog?.algorithms ?? algorithms,
            algorithmLibraryLoading: catalog?.algorithmLibraryLoading ?? false,
            algorithmLibraryError: catalog?.algorithmLibraryError,
            slots: slots,
            unitStrings: unitStrings,
            inputDevice: inputDevice,
            outputDevice: outputDevice,
            bridgeNt: bridgeNt,
            bridgeUrl: bridgeUrl,
            loading: false,
            offline: false,
            perfPageItems: perfPageItems,
          ),
        );
        syncCommitted = true;
        StartupLogService.log(
          'DistingCubit.performSyncAndEmit: Disting NT sync complete; '
          'firmware="$distingVersion", preset="$presetName", slots=${slots.length}',
        );

        // Start CC notification processing for push updates
        _cubit._ccNotificationDelegate.start();

        unawaited(
          _cubit._algorithmLibraryDelegate.refreshAlgorithmsInBackground(),
        );

        // Start background retry processing for any failed parameter requests
        if (_cubit._parameterFetchDelegate.hasQueuedRetries) {
          _cubit._parameterFetchDelegate
              .processParameterRetryQueue(distingManager)
              .catchError((e) {});
        }

        // Check for firmware updates in background (non-blocking, desktop USB only).
        // Firmware flashing requires direct USB and is unsupported over NT Bridge.
        if (bridgeNt == null &&
            (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
          _cubit.checkForFirmwareUpdate();
        }
      });
      await Future.any([sync, stalled.future]);
      return syncCommitted;
    } on DistingRequestCancelledException {
      return false;
    } on TimeoutException catch (e, stackTrace) {
      if (!_invalidateSync(generation)) return false;
      StartupLogService.logError(
        'DistingCubit.performSyncAndEmit: sync timed out while querying Disting NT',
        e,
        stackTrace,
      );
      _emitSyncProgress(
        bridgeNt != null
            ? 'Synchronization timed out. The device may not be responding.\n'
                  'Please check your NT Bridge connection and try again.'
            : 'Synchronization timed out. The device may not be responding.\n'
                  'Please check your MIDI connections and try again.',
      );
      return false;
    } catch (e, stackTrace) {
      if (!_invalidateSync(generation)) return false;
      StartupLogService.logError(
        'DistingCubit.performSyncAndEmit: sync failed while querying Disting NT',
        e,
        stackTrace,
      );
      debugPrintStack(stackTrace: stackTrace);
      // Release the failed connection before refreshing device selection so no
      // manager or native stream subscription leaks.
      _teardownOnlineConnection(
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        manager: distingManager,
      );
      if (keepBridgeReconnectOnFailure) {
        return false;
      }
      if (bridgeNt != null) {
        _bridgeError = 'Synchronization failed: $e';
      }
      // Do NOT store connection details if sync fails
      await loadDevices();
      return false;
    } finally {
      watchdog.cancel();
    }
  }

  bool _invalidateSync(int generation) {
    if (generation != _syncGeneration) return false;
    _syncGeneration++;
    return true;
  }

  bool _isCurrentSync(
    int generation,
    int session,
    DistingState startingState,
    IDistingMidiManager disting,
  ) {
    if (_cubit.isClosed ||
        generation != _syncGeneration ||
        session != _cubit._algorithmLibraryDelegate.session) {
      return false;
    }
    final currentState = _cubit.state;
    return switch (startingState) {
      DistingStateSynchronized() =>
        currentState is DistingStateSynchronized &&
            identical(currentState.disting, disting) &&
            currentState.copyWith(
                  algorithms: startingState.algorithms,
                  algorithmLibraryLoading:
                      startingState.algorithmLibraryLoading,
                  algorithmLibraryError: startingState.algorithmLibraryError,
                ) ==
                startingState,
      DistingStateConnected() =>
        currentState is DistingStateConnected &&
            identical(currentState.disting, disting),
      _ => false,
    };
  }

  Future<void> _silentReconnectToDevices(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    _SelectedMidiTarget reconnectTarget,
  ) async {
    if (_openingConnection || _cubit.isClosed) return;
    final openToken = ++_connectionSessionToken;
    final startRevision = _selectionRevision;
    _activeOpenToken = openToken;
    _openingInputId = inputDevice.id;
    _openingOutputId = outputDevice.id;
    _pendingReconnectTarget = null;
    _setupCheckPending = false;
    _pendingSetupCheckCanRetrySamePair = false;
    _failedPairToSkipNextCheck = null;

    bool isCurrentSession() =>
        !_cubit.isClosed && _connectionSessionToken == openToken;
    bool isCurrentOpen() => isCurrentSession() && _activeOpenToken == openToken;

    final target = _SelectedMidiTarget(
      inputId: inputDevice.id,
      inputName: reconnectTarget.inputName,
      outputId: outputDevice.id,
      outputName: reconnectTarget.outputName,
      sysExId: reconnectTarget.sysExId,
    );

    var openedInput = false;
    var openedOutput = false;
    var openFailed = false;
    var needsInitialSync = false;
    DistingMidiManager? newDistingManager;

    try {
      await _cubit._midiCommand.connectToDevice(inputDevice);
      openedInput = true;
      if (!isCurrentOpen() || !_isSilentReconnectEligibleState(_cubit.state)) {
        _cleanupDiscardedOpen(
          openToken: openToken,
          inputDevice: inputDevice,
          outputDevice: outputDevice,
          openedInput: openedInput,
          openedOutput: openedOutput,
          manager: newDistingManager,
        );
        return;
      }

      if (inputDevice.id != outputDevice.id) {
        await _cubit._midiCommand.connectToDevice(outputDevice);
        openedOutput = true;
        if (!isCurrentOpen() ||
            !_isSilentReconnectEligibleState(_cubit.state)) {
          _cleanupDiscardedOpen(
            openToken: openToken,
            inputDevice: inputDevice,
            outputDevice: outputDevice,
            openedInput: openedInput,
            openedOutput: openedOutput,
            manager: newDistingManager,
          );
          return;
        }
      }

      final currentState = _cubit.state;
      newDistingManager = DistingMidiManager(
        midiCommand: _cubit._midiCommand,
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        sysExId: target.sysExId,
      );

      _activeTarget = target;
      _lastOnlineTarget = target;
      _cubit._lastOnlineInputDevice = inputDevice;
      _cubit._lastOnlineOutputDevice = outputDevice;
      _cubit._lastOnlineSysExId = target.sysExId;
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
      _bridgeDiscoveryGeneration++;
      _bridgeLoading = false;
      _bridgeConnecting = false;
      _connectionMode = DistingConnectionMode.midi;
      unawaited(_schedulePersistBridgeSnapshot());

      if (currentState is DistingStateSynchronized &&
          !currentState.offline &&
          !currentState.demo) {
        if (_selectionRevision == startRevision) {
          final nextDesired = _DesiredDeviceSelection(
            input: _desiredEndpointFrom(
              id: target.inputId,
              name: target.inputName,
            ),
            output: _desiredEndpointFrom(
              id: target.outputId,
              name: target.outputName,
            ),
            sysExId: target.sysExId,
          );
          _desiredSelection = nextDesired;
          final revision = ++_selectionRevision;
          _schedulePersistDesiredSelection(nextDesired, revision);
        }
        _cubit._emitState(
          currentState.copyWith(
            disting: newDistingManager,
            inputDevice: inputDevice,
            outputDevice: outputDevice,
          ),
        );
        _cubit._createParameterQueue();
        _watchActiveDevices(inputDevice, outputDevice, newDistingManager);
        _ensureMidiSetupListener();
        _cubit._ccNotificationDelegate.start();
        _cubit._monitoringDelegate.resumeCpuMonitoring();
      } else if (currentState is DistingStateConnected &&
          !currentState.offline) {
        if (_selectionRevision == startRevision) {
          final nextDesired = _DesiredDeviceSelection(
            input: _desiredEndpointFrom(
              id: target.inputId,
              name: target.inputName,
            ),
            output: _desiredEndpointFrom(
              id: target.outputId,
              name: target.outputName,
            ),
            sysExId: target.sysExId,
          );
          _desiredSelection = nextDesired;
          final revision = ++_selectionRevision;
          _schedulePersistDesiredSelection(nextDesired, revision);
        }
        needsInitialSync = true;
        _cubit._emitState(
          DistingState.connected(
            disting: newDistingManager,
            inputDevice: inputDevice,
            outputDevice: outputDevice,
            offline: false,
          ),
        );
        _cubit._createParameterQueue();
        _watchActiveDevices(inputDevice, outputDevice, newDistingManager);
        _ensureMidiSetupListener();
      } else {
        _activeTarget = null;
        _cleanupDiscardedOpen(
          openToken: openToken,
          inputDevice: inputDevice,
          outputDevice: outputDevice,
          openedInput: openedInput,
          openedOutput: openedOutput,
          manager: newDistingManager,
        );
        return;
      }
    } catch (_) {
      final stillCurrent = isCurrentOpen();
      _cleanupDiscardedOpen(
        openToken: openToken,
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        openedInput: openedInput,
        openedOutput: openedOutput,
        manager: newDistingManager,
      );
      if (!stillCurrent) return;

      _clearActiveDeviceListeners();
      _activeTarget = null;
      _activeDeviceDisconnected = false;
      if (_isSilentReconnectEligibleState(_cubit.state)) {
        openFailed = true;
        _pendingReconnectTarget = reconnectTarget;
        _ensureMidiSetupListener();
      }
      return;
    } finally {
      if (_activeOpenToken == openToken) {
        _activeOpenToken = null;
        _openingInputId = null;
        _openingOutputId = null;
        final canRetrySamePair = _pendingSetupCheckCanRetrySamePair;
        _pendingSetupCheckCanRetrySamePair = false;
        if (_setupCheckPending &&
            isCurrentSession() &&
            _cubit._midiSetupSubscription != null) {
          if (openFailed && !canRetrySamePair) {
            _failedPairToSkipNextCheck = (inputDevice.id, outputDevice.id);
          }
          _triggerSetupCheck();
        }
      }
    }

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }
    if (!needsInitialSync) {
      // The kept editor state is not re-read, but the new manager's firmware
      // gates (bus names, screenshot encoding) need its version.
      try {
        await newDistingManager.requestVersionString();
      } catch (_) {}
      return;
    }

    final syncSucceeded = await performSyncAndEmit();
    if (syncSucceeded &&
        isCurrentSession() &&
        identical(_cubit.disting(), newDistingManager)) {
      _cubit._monitoringDelegate.resumeCpuMonitoring();
    }
  }

  Future<void> connectToDevices(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId,
  ) => _connectToDevices(inputDevice, outputDevice, sysExId);

  Future<void> _connectToDevices(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId,
  ) async {
    if (_openingConnection || _cubit.isClosed) return;
    final openToken = ++_connectionSessionToken;
    _activeOpenToken = openToken;
    _openingInputId = inputDevice.id;
    _openingOutputId = outputDevice.id;
    _pendingReconnectTarget = null;
    _setupCheckPending = false;
    _pendingSetupCheckCanRetrySamePair = false;
    _failedPairToSkipNextCheck = null;

    bool isCurrentSession() =>
        !_cubit.isClosed && _connectionSessionToken == openToken;
    bool isCurrentOpen() => isCurrentSession() && _activeOpenToken == openToken;

    final normalizedSysExId = _normalizeSysExId(sysExId);
    final target = _SelectedMidiTarget(
      inputId: inputDevice.id,
      inputName:
          identical(inputDevice, _cubit._lastOnlineInputDevice) &&
              _lastOnlineTarget?.inputId == inputDevice.id
          ? _lastOnlineTarget!.inputName
          : inputDevice.name,
      outputId: outputDevice.id,
      outputName:
          identical(outputDevice, _cubit._lastOnlineOutputDevice) &&
              _lastOnlineTarget?.outputId == outputDevice.id
          ? _lastOnlineTarget!.outputName
          : outputDevice.name,
      sysExId: normalizedSysExId,
    );

    StartupLogService.log(
      'DistingCubit.connectToDevices: attempting connection to '
      'input="${target.inputName}" (${inputDevice.id}), '
      'output="${target.outputName}" (${outputDevice.id}), sysExId=$sysExId',
    );

    final currentState = _cubit.state;
    MidiDevice? existingInputDevice;
    MidiDevice? existingOutputDevice;
    if (currentState is DistingStateConnected) {
      existingInputDevice = currentState.inputDevice;
      existingOutputDevice = currentState.outputDevice;
    } else if (currentState is DistingStateSynchronized) {
      existingInputDevice = currentState.inputDevice;
      existingOutputDevice = currentState.outputDevice;
    }
    final existingManager = _cubit.disting();

    var openedInput = false;
    var openedOutput = false;
    DistingMidiManager? newDistingManager;

    try {
      _teardownOnlineConnection(
        inputDevice: existingInputDevice,
        outputDevice: existingOutputDevice,
        manager: existingManager,
      );
      _cubit._offlineManager?.dispose();
      _cubit._offlineManager = null;

      StartupLogService.log(
        'DistingCubit.connectToDevices: opening input MIDI device "${target.inputName}"',
      );
      await _cubit._midiCommand.connectToDevice(inputDevice);
      openedInput = true;
      if (!isCurrentOpen()) {
        _cleanupDiscardedOpen(
          openToken: openToken,
          inputDevice: inputDevice,
          outputDevice: outputDevice,
          openedInput: openedInput,
          openedOutput: openedOutput,
          manager: newDistingManager,
        );
        return;
      }

      if (inputDevice.id != outputDevice.id) {
        StartupLogService.log(
          'DistingCubit.connectToDevices: opening output MIDI device "${target.outputName}"',
        );
        await _cubit._midiCommand.connectToDevice(outputDevice);
        openedOutput = true;
        if (!isCurrentOpen()) {
          _cleanupDiscardedOpen(
            openToken: openToken,
            inputDevice: inputDevice,
            outputDevice: outputDevice,
            openedInput: openedInput,
            openedOutput: openedOutput,
            manager: newDistingManager,
          );
          return;
        }
      }

      final nextDesired = _DesiredDeviceSelection(
        input: _desiredEndpointFrom(id: target.inputId, name: target.inputName),
        output: _desiredEndpointFrom(
          id: target.outputId,
          name: target.outputName,
        ),
        sysExId: target.sysExId,
      );
      _desiredSelection = nextDesired;
      final persistRevision = ++_selectionRevision;
      await _schedulePersistDesiredSelection(nextDesired, persistRevision);
      if (!isCurrentOpen()) {
        _cleanupDiscardedOpen(
          openToken: openToken,
          inputDevice: inputDevice,
          outputDevice: outputDevice,
          openedInput: openedInput,
          openedOutput: openedOutput,
          manager: newDistingManager,
        );
        return;
      }

      newDistingManager = DistingMidiManager(
        midiCommand: _cubit._midiCommand,
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        sysExId: target.sysExId,
      );

      _activeTarget = target;
      _lastOnlineTarget = target;
      _cubit._lastOnlineInputDevice = inputDevice;
      _cubit._lastOnlineOutputDevice = outputDevice;
      _cubit._lastOnlineSysExId = target.sysExId;
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
      _bridgeDiscoveryGeneration++;
      _bridgeLoading = false;
      _bridgeConnecting = false;
      _connectionMode = DistingConnectionMode.midi;
      unawaited(_schedulePersistBridgeSnapshot());

      _cubit._emitState(
        DistingState.connected(
          disting: newDistingManager,
          inputDevice: inputDevice,
          outputDevice: outputDevice,
          offline: false,
        ),
      );
      StartupLogService.log(
        'DistingCubit.connectToDevices: MIDI ports opened; querying Disting NT next',
      );

      _cubit._createParameterQueue();
      _watchActiveDevices(inputDevice, outputDevice, newDistingManager);
      _ensureMidiSetupListener();
    } catch (e, stackTrace) {
      final stillCurrent = isCurrentOpen();
      StartupLogService.logError(
        'DistingCubit.connectToDevices: connection failed',
        e,
        stackTrace,
      );
      debugPrintStack(stackTrace: stackTrace);
      _cleanupDiscardedOpen(
        openToken: openToken,
        inputDevice: inputDevice,
        outputDevice: outputDevice,
        openedInput: openedInput,
        openedOutput: openedOutput,
        manager: newDistingManager,
      );
      if (!stillCurrent) return;

      _clearActiveDeviceListeners();
      _activeTarget = null;
      _activeDeviceDisconnected = false;
      _setupCheckPending = false;
      _cubit._lastOnlineInputDevice = null;
      _cubit._lastOnlineOutputDevice = null;
      _cubit._lastOnlineSysExId = null;
      _lastOnlineTarget = null;
      await loadDevices(sessionToken: openToken);
      return;
    } finally {
      if (_activeOpenToken == openToken) {
        _activeOpenToken = null;
        _openingInputId = null;
        _openingOutputId = null;
        if (_setupCheckPending &&
            isCurrentSession() &&
            _cubit._midiSetupSubscription != null) {
          _triggerSetupCheck();
        }
      }
    }

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }

    // Synchronize device clock with local time
    // The device has no timezone info — it stamps FAT files directly from
    // the value we send, so we must send local time, not UTC.
    try {
      final now = DateTime.now();
      final localAsUtc = DateTime.utc(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
        now.second,
      );
      final localEpoch = localAsUtc.millisecondsSinceEpoch ~/ 1000;
      await newDistingManager.requestSetRealTimeClock(localEpoch);
      StartupLogService.log(
        'DistingCubit.connectToDevices: device clock synchronized',
      );
    } catch (e, stackTrace) {
      StartupLogService.logError(
        'DistingCubit.connectToDevices: device clock sync failed; continuing',
        e,
        stackTrace,
      );
      // Continue with connection even if clock sync fails
    }

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }

    final syncSucceeded = await performSyncAndEmit();
    if (syncSucceeded &&
        isCurrentSession() &&
        identical(_cubit.disting(), newDistingManager)) {
      _cubit._monitoringDelegate.resumeCpuMonitoring();
    }
    StartupLogService.log(
      'DistingCubit.connectToDevices: connection flow completed; '
      'syncSucceeded=$syncSucceeded',
    );
  }

  Future<_DeviceListSnapshot> _fetchDeviceLists() async {
    final devices = List<MidiDevice>.of(
      await _cubit._midiCommand.devices ?? const <MidiDevice>[],
    );
    devices.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    final inputDevices = devices
        .where((it) => it.inputPorts.isNotEmpty)
        .toList();
    final outputDevices = devices
        .where((it) => it.outputPorts.isNotEmpty)
        .toList();
    StartupLogService.log(
      'DistingCubit._fetchDeviceLists: visible MIDI devices: '
      '${_describeDevices(devices)}; inputs=${inputDevices.length}, '
      'outputs=${outputDevices.length}',
    );
    if (inputDevices.isEmpty || outputDevices.isEmpty) {
      StartupLogService.log(
        'DistingCubit._fetchDeviceLists: no usable MIDI '
        '${inputDevices.isEmpty ? 'inputs' : ''}'
        '${inputDevices.isEmpty && outputDevices.isEmpty ? ' or ' : ''}'
        '${outputDevices.isEmpty ? 'outputs' : ''} found. '
        'If the Disting NT is expected, check USB cable, power, OS MIDI '
        'permissions/drivers, and whether the device appears in the system MIDI utility.',
      );
    }
    return _DeviceListSnapshot(
      allDevices: devices,
      inputDevices: inputDevices,
      outputDevices: outputDevices,
    );
  }

  Future<String?> probeFirmwareVersion(
    MidiDevice inputDevice,
    MidiDevice outputDevice,
    int sysExId, {
    bool reportTimeout = false,
  }) async {
    if (_firmwareProbeBusy) return null;
    _firmwareProbeBusy = true;
    var abandoned = false;
    try {
      final connection = _cubit.createFirmwareMidiManager(
        inputDevice,
        outputDevice,
        sysExId,
      );
      unawaited(
        connection.then(
          (manager) {
            if (abandoned) {
              _cubit.disposeFirmwareMidiManager(
                manager,
                inputDevice,
                outputDevice,
              );
              _firmwareProbeBusy = false;
            }
          },
          onError: (Object _) {
            if (abandoned) _firmwareProbeBusy = false;
          },
        ),
      );
      final manager = await connection.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          abandoned = true;
          throw TimeoutException('Firmware MIDI connection timed out');
        },
      );
      try {
        return await manager.requestVersionString().timeout(
          const Duration(seconds: 3),
        );
      } finally {
        _cubit.disposeFirmwareMidiManager(manager, inputDevice, outputDevice);
      }
    } on TimeoutException {
      if (reportTimeout) rethrow;
      return null;
    } catch (_) {
      return null;
    } finally {
      if (!abandoned) _firmwareProbeBusy = false;
    }
  }

  Future<String?> probeFreshFirmwareVersion(
    String? inputName,
    String? outputName,
    int sysExId, {
    String? inputDeviceId,
    String? outputDeviceId,
  }) async {
    if (inputName == null || outputName == null) return null;
    // Packet metadata can rename cached MidiDevice objects after connection.
    // Saved discovery names are applicable only to that same selected pair,
    // never to a manually selected different module.
    var canonicalInput = inputName;
    var canonicalOutput = outputName;
    final knownInput =
        inputDeviceId != null &&
        inputDeviceId == _cubit._lastOnlineInputDevice?.id;
    final knownOutput =
        outputDeviceId != null &&
        outputDeviceId == _cubit._lastOnlineOutputDevice?.id;
    if (knownInput || knownOutput) {
      final prefs = await _cubit._prefs;
      if (knownInput) {
        canonicalInput =
            prefs.getString('selectedInputMidiDevice') ?? inputName;
      }
      if (knownOutput) {
        canonicalOutput =
            prefs.getString('selectedOutputMidiDevice') ?? outputName;
      }
    }
    final devices =
        await _cubit._midiCommand.devices.timeout(const Duration(seconds: 2)) ??
        [];
    List<MidiDevice> resolve(String name, String? id, {required bool input}) {
      final directional = devices.where(
        (device) => input
            ? device.inputPorts.isNotEmpty
            : device.outputPorts.isNotEmpty,
      );
      if (id != null && devices.any((device) => device.id == id)) {
        return directional.where((device) => device.id == id).toList();
      }
      return directional
          .where(
            (device) =>
                device.name.trim().toLowerCase() == name.trim().toLowerCase(),
          )
          .toList();
    }

    final inputs = resolve(canonicalInput, inputDeviceId, input: true);
    final outputs = resolve(canonicalOutput, outputDeviceId, input: false);
    if (inputs.length != 1 || outputs.length != 1) return null;
    return _cubit.probeFirmwareVersion(
      inputs.single,
      outputs.single,
      sysExId,
      reportTimeout: true,
    );
  }

  /// Takes a fresh platform MIDI snapshot and checks the expected directions.
  Future<bool> firmwareMidiDevicesAvailable(
    String? expectedInputName,
    String? expectedOutputName,
  ) async {
    final devices = await _cubit._midiCommand.devices ?? [];
    final available = firmwareMidiEndpointsAvailable(
      devices,
      expectedInputName,
      expectedOutputName,
    );
    StartupLogService.log(
      'DistingCubit.firmwareMidiDevicesAvailable: '
      'expectedInput="$expectedInputName", '
      'expectedOutput="$expectedOutputName", available=$available; '
      'snapshot=${_describeDevices(devices)}',
    );
    return available;
  }

  // ---------------------------------------------------------------------------
  // NT Bridge discovery, connection, and silent reconnection
  // ---------------------------------------------------------------------------

  Future<void> _readBridgePreferences() async {
    final prefs = await _cubit._prefs;
    final modeRaw = prefs.getString(_kPrefConnectionMode);
    _connectionMode = modeRaw == DistingConnectionMode.ntBridge.name
        ? DistingConnectionMode.ntBridge
        : DistingConnectionMode.midi;
    _bridgeUrl =
        prefs.getString(_kPrefBridgeUrl) ?? SettingsService.defaultBridgeUrl;
    _bridgeToken =
        prefs.getString(_kPrefBridgeToken) ??
        SettingsService.defaultBridgeToken;
    _selectedBridgeNtName = prefs.getString(_kPrefSelectedBridgeNtName);
  }

  Future<void> _writeBridgeSnapshotToPrefs({
    required DistingConnectionMode mode,
    required String url,
    required String token,
    required String? selectedNtName,
    required int expectedRevision,
  }) async {
    final prefs = await _cubit._prefs;
    if (_bridgePersistRevision != expectedRevision) return;

    Future<void> writeStringOrRemove(String key, String? value) async {
      final current = prefs.getString(key);
      if (value == null || value.isEmpty) {
        if (current != null) {
          await prefs.remove(key);
        }
      } else if (current != value) {
        await prefs.setString(key, value);
      }
    }

    await writeStringOrRemove(_kPrefConnectionMode, mode.name);
    if (_bridgePersistRevision != expectedRevision) return;

    await writeStringOrRemove(_kPrefBridgeUrl, url.trim());
    if (_bridgePersistRevision != expectedRevision) return;

    await writeStringOrRemove(_kPrefBridgeToken, token.trim());
    if (_bridgePersistRevision != expectedRevision) return;

    await writeStringOrRemove(_kPrefSelectedBridgeNtName, selectedNtName);
  }

  Future<void> flushBridgePreferences() => _bridgePersistChain;

  Future<void> _persistBridgeSnapshotAfter({
    required Future<void> previousWrite,
    required DistingConnectionMode mode,
    required String url,
    required String token,
    required String? selectedNtName,
    required int revision,
  }) async {
    try {
      await previousWrite;
    } catch (_) {}
    if (_bridgePersistRevision != revision) return;
    try {
      await _writeBridgeSnapshotToPrefs(
        mode: mode,
        url: url,
        token: token,
        selectedNtName: selectedNtName,
        expectedRevision: revision,
      );
    } catch (_) {}
  }

  Future<void> _schedulePersistBridgeSnapshot() {
    final revision = ++_bridgePersistRevision;
    final previousWrite = _bridgePersistChain;
    final writeFuture = _persistBridgeSnapshotAfter(
      previousWrite: previousWrite,
      mode: _connectionMode,
      url: _bridgeUrl,
      token: _bridgeToken,
      selectedNtName: _selectedBridgeNtName,
      revision: revision,
    );
    _bridgePersistChain = writeFuture;
    return writeFuture;
  }

  void _emitBridgeFieldsOnSelectDevice() {
    final currentState = _cubit.state;
    if (currentState is! DistingStateSelectDevice || _cubit.isClosed) return;
    _cubit._emitState(
      currentState.copyWith(
        connectionMode: _connectionMode,
        bridgeUrl: _bridgeUrl,
        bridgeToken: _bridgeToken,
        bridgeNts: _bridgeNts,
        selectedBridgeNtName: _selectedBridgeNtName,
        bridgeLoading: _bridgeLoading,
        bridgeConnecting: _bridgeConnecting,
        bridgeError: _bridgeError,
      ),
    );
  }

  void setConnectionMode(DistingConnectionMode mode) {
    if (_cubit.isClosed) return;
    if (mode != _connectionMode) {
      _bridgeDiscoveryGeneration++;
      _bridgeLoading = false;
      _cancelPendingBridgeOpen();
    }
    _connectionMode = mode;
    unawaited(_schedulePersistBridgeSnapshot());
    _emitBridgeFieldsOnSelectDevice();
    if (mode == DistingConnectionMode.ntBridge &&
        _bridgeNts.isEmpty &&
        !_bridgeLoading &&
        _bridgeUrl.trim().isNotEmpty) {
      unawaited(discoverBridgeNts());
    }
  }

  bool _bridgeEndpointMatchesCurrentConfig(BridgeConnectionConfig config) {
    try {
      final current = BridgeConnectionConfig.parse(
        _bridgeUrl,
        token: _bridgeToken,
      );
      return current.baseUrl == config.baseUrl && current.token == config.token;
    } on NtBridgeException {
      return false;
    }
  }

  bool isBridgeAutomaticReturnTargetValid(BridgeConnectionConfig config) {
    return _bridgeEndpointMatchesCurrentConfig(config);
  }

  void updateBridgeSelection({
    String? url,
    String? token,
    String? selectedNtName,
  }) {
    if (_cubit.isClosed) return;
    final urlChanged = url != null && url != _bridgeUrl;
    final tokenChanged = token != null && token != _bridgeToken;
    final endpointChanged = urlChanged || tokenChanged;
    if (url != null) _bridgeUrl = url;
    if (token != null) _bridgeToken = token;
    if (endpointChanged) {
      _bridgeDiscoveryGeneration++;
      _cancelPendingBridgeOpen();
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
      _bridgeLoading = false;
      _bridgeError = null;
    } else if (selectedNtName != null) {
      _selectedBridgeNtName = selectedNtName;
    }
    unawaited(_schedulePersistBridgeSnapshot());
    _emitBridgeFieldsOnSelectDevice();
  }

  Future<void> syncBridgeSettingsFromService() async {
    if (_cubit.isClosed) return;
    final settings = SettingsService();
    final nextUrl = settings.bridgeUrl;
    final nextToken = settings.bridgeToken;
    final changed = nextUrl != _bridgeUrl || nextToken != _bridgeToken;
    _bridgeUrl = nextUrl;
    _bridgeToken = nextToken;
    final lastConfig = _cubit._lastOnlineBridgeConfig;
    if (changed ||
        (lastConfig != null &&
            !_bridgeEndpointMatchesCurrentConfig(lastConfig))) {
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
    }
    if (changed) {
      _bridgeDiscoveryGeneration++;
      _cancelPendingBridgeOpen();
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
      _bridgeLoading = false;
      _bridgeError = null;
      unawaited(_schedulePersistBridgeSnapshot());
    }
    _emitBridgeFieldsOnSelectDevice();
    if (changed &&
        _connectionMode == DistingConnectionMode.ntBridge &&
        _cubit.state is DistingStateSelectDevice &&
        _bridgeUrl.trim().isNotEmpty) {
      await discoverBridgeNts();
    }
  }

  Future<void> discoverBridgeNts({String? url, String? token}) async {
    if (_cubit.isClosed) return;
    final urlChanged = url != null && url != _bridgeUrl;
    final tokenChanged = token != null && token != _bridgeToken;
    if (url != null) _bridgeUrl = url;
    if (token != null) _bridgeToken = token;
    if (urlChanged || tokenChanged) {
      _cancelPendingBridgeOpen();
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
    }

    final generation = ++_bridgeDiscoveryGeneration;
    final BridgeConnectionConfig config;
    try {
      config = BridgeConnectionConfig.parse(_bridgeUrl, token: _bridgeToken);
    } on NtBridgeException catch (e) {
      _bridgeLoading = false;
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
      _bridgeError = e.message;
      _emitBridgeFieldsOnSelectDevice();
      return;
    }

    _bridgeUrl = config.baseUrl;
    _bridgeLoading = true;
    _bridgeError = null;
    _emitBridgeFieldsOnSelectDevice();
    unawaited(_schedulePersistBridgeSnapshot());

    try {
      final nts = await _cubit._bridgeClient.listNts(config);
      if (_cubit.isClosed ||
          generation != _bridgeDiscoveryGeneration ||
          _connectionMode != DistingConnectionMode.ntBridge) {
        return;
      }
      _bridgeNts = List<BridgeNtInfo>.unmodifiable(nts);
      _selectedBridgeNtName = _resolveSelectedBridgeNtName(
        nts,
        _selectedBridgeNtName,
      );
      _bridgeLoading = false;
      _bridgeError = null;
      unawaited(_schedulePersistBridgeSnapshot());
      _emitBridgeFieldsOnSelectDevice();
    } on NtBridgeException catch (e) {
      if (_cubit.isClosed ||
          generation != _bridgeDiscoveryGeneration ||
          _connectionMode != DistingConnectionMode.ntBridge) {
        return;
      }
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
      _bridgeLoading = false;
      _bridgeError = e.message;
      _emitBridgeFieldsOnSelectDevice();
    } catch (e) {
      if (_cubit.isClosed ||
          generation != _bridgeDiscoveryGeneration ||
          _connectionMode != DistingConnectionMode.ntBridge) {
        return;
      }
      _bridgeNts = const [];
      _selectedBridgeNtName = null;
      _bridgeLoading = false;
      _bridgeError = 'Could not discover NTs on bridge: $e';
      _emitBridgeFieldsOnSelectDevice();
    }
  }

  String? _resolveSelectedBridgeNtName(
    List<BridgeNtInfo> nts,
    String? preferredName,
  ) {
    if (nts.isEmpty) return null;
    if (preferredName != null && nts.any((nt) => nt.name == preferredName)) {
      return preferredName;
    }
    final connectable = nts.where((nt) => nt.status.canConnect).toList();
    if (connectable.length == 1) {
      return connectable.single.name;
    }
    return nts.length == 1 ? nts.single.name : null;
  }

  Future<void> connectToBridge({
    required String url,
    String? token,
    required String ntName,
    String? expectedIdentity,
  }) async {
    if (_openingConnection || _cubit.isClosed) return;
    final openToken = ++_connectionSessionToken;
    _activeOpenToken = openToken;
    _openingInputId = null;
    _openingOutputId = null;
    _pendingReconnectTarget = null;
    _pendingBridgeReconnectTarget = null;
    _bridgeReconnectTimer?.cancel();
    _bridgeReconnectTimer = null;
    _setupCheckPending = false;
    _pendingSetupCheckCanRetrySamePair = false;
    _failedPairToSkipNextCheck = null;

    bool isCurrentSession() =>
        !_cubit.isClosed && _connectionSessionToken == openToken;
    bool isCurrentOpen() => isCurrentSession() && _activeOpenToken == openToken;

    _connectionMode = DistingConnectionMode.ntBridge;
    _bridgeConnecting = true;
    _bridgeError = null;

    final currentState = _cubit.state;
    MidiDevice? existingInputDevice;
    MidiDevice? existingOutputDevice;
    if (currentState is DistingStateConnected) {
      existingInputDevice = currentState.inputDevice;
      existingOutputDevice = currentState.outputDevice;
    } else if (currentState is DistingStateSynchronized) {
      existingInputDevice = currentState.inputDevice;
      existingOutputDevice = currentState.outputDevice;
    }
    final existingManager = _cubit.disting();

    DistingTransport? transport;
    DistingMidiManager? newDistingManager;
    var transportReleased = false;

    void releaseUnownedTransport() {
      final t = transport;
      if (transportReleased ||
          t == null ||
          identical(t, _activeBridgeTransport)) {
        return;
      }
      transportReleased = true;
      unawaited(
        t.disconnect().catchError((Object _) {}).whenComplete(t.dispose),
      );
    }

    try {
      final config = BridgeConnectionConfig.parse(url, token: token);
      final normalizedToken = token?.trim() ?? '';
      final discoveredIdentity = _bridgeNts
          .where((nt) => nt.name == ntName)
          .map((nt) => nt.identity.trim())
          .firstOrNull;
      final resolvedExpectedIdentity =
          (expectedIdentity != null && expectedIdentity.trim().isNotEmpty)
          ? expectedIdentity.trim()
          : discoveredIdentity;
      _bridgeUrl = config.baseUrl;
      _bridgeToken = normalizedToken;
      _selectedBridgeNtName = ntName;
      _emitBridgeFieldsOnSelectDevice();

      _teardownOnlineConnection(
        inputDevice: existingInputDevice,
        outputDevice: existingOutputDevice,
        manager: existingManager,
      );
      _cubit._offlineManager?.dispose();
      _cubit._offlineManager = null;

      final detail = await _cubit._bridgeClient.getNtDetail(config, ntName);
      if (!isCurrentOpen()) return;

      if (resolvedExpectedIdentity != null &&
          resolvedExpectedIdentity.isNotEmpty &&
          detail.identity.trim() != resolvedExpectedIdentity) {
        _bridgeNts = const [];
        _selectedBridgeNtName = null;
        throw NtBridgeException(
          code: 'identity_mismatch',
          message:
              'NT "${detail.name}" resolved to a different unit (${detail.identity} instead of $resolvedExpectedIdentity). Refresh discovery and try again.',
        );
      }

      if (detail.status == BridgeNtStatus.absent) {
        throw NtBridgeException(
          code: 'nt_absent',
          message:
              'NT "${detail.name}" is currently absent (disconnected from the Bridge).',
        );
      }

      transport = _cubit._bridgeTransportFactory(
        config: config,
        ntInfo: detail,
      );
      await transport.connect();
      if (!isCurrentOpen()) {
        releaseUnownedTransport();
        return;
      }
      if (!transport.isConnected) {
        throw const NtBridgeException(
          code: 'disconnected',
          message: 'NT Bridge tunnel closed during connection.',
        );
      }

      _connectionMode = DistingConnectionMode.ntBridge;
      _bridgeUrl = config.baseUrl;
      _bridgeToken = normalizedToken;
      _selectedBridgeNtName = detail.name;
      await _schedulePersistBridgeSnapshot();
      if (!isCurrentOpen()) {
        releaseUnownedTransport();
        return;
      }
      if (!transport.isConnected) {
        throw const NtBridgeException(
          code: 'disconnected',
          message: 'NT Bridge tunnel closed during connection.',
        );
      }

      final sysExId = _normalizeSysExId(detail.sysexId);
      newDistingManager = DistingMidiManager.fromTransport(
        transport: transport,
        sysExId: sysExId,
      );

      final target = _SelectedBridgeTarget(config: config, ntInfo: detail);
      _activeBridgeTransport = transport;
      _activeBridgeTarget = target;
      _bridgeConnecting = false;
      _cubit._lastOnlineBridgeConfig = config;
      _cubit._lastOnlineBridgeNt = detail;
      _cubit._lastOnlineInputDevice = null;
      _cubit._lastOnlineOutputDevice = null;
      _cubit._lastOnlineSysExId = null;

      _cubit._emitState(
        DistingState.connected(
          disting: newDistingManager,
          bridgeNt: detail,
          bridgeUrl: config.baseUrl,
          offline: false,
        ),
      );

      _cubit._createParameterQueue();
      _watchActiveBridgeTransport(transport, newDistingManager, target);
    } catch (e) {
      final stillCurrent = isCurrentOpen();
      try {
        newDistingManager?.dispose();
      } catch (_) {}
      releaseUnownedTransport();
      if (!stillCurrent) return;

      _clearBridgeTracking();
      _cubit._lastOnlineBridgeConfig = null;
      _cubit._lastOnlineBridgeNt = null;
      _bridgeError = e is NtBridgeException
          ? e.message
          : 'Connection failed: $e';
      await loadDevices(sessionToken: openToken);
      return;
    } finally {
      if (_activeOpenToken == openToken) {
        _activeOpenToken = null;
        _bridgeConnecting = false;
      }
    }

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }

    try {
      final now = DateTime.now();
      final localAsUtc = DateTime.utc(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
        now.second,
      );
      final localEpoch = localAsUtc.millisecondsSinceEpoch ~/ 1000;
      await newDistingManager.requestSetRealTimeClock(localEpoch);
    } catch (_) {}

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }

    final syncSucceeded = await performSyncAndEmit();
    if (syncSucceeded &&
        isCurrentSession() &&
        identical(_cubit.disting(), newDistingManager)) {
      _cubit._monitoringDelegate.resumeCpuMonitoring();
    }
  }

  void _watchActiveBridgeTransport(
    DistingTransport transport,
    IDistingMidiManager manager,
    _SelectedBridgeTarget target,
  ) {
    _bridgeTransportStateSub?.cancel();
    _bridgeTransportStateSub = transport.onConnectionStateChanged.listen((
      state,
    ) {
      if (state != DistingTransportState.disconnected) return;
      if (_cubit.isClosed || _openingConnection) return;
      if (!identical(_cubit.disting(), manager)) return;
      _handleBridgeDisconnect(manager, target);
    });
    if (!transport.isConnected) {
      scheduleMicrotask(() {
        if (!_cubit.isClosed &&
            !_openingConnection &&
            identical(_cubit.disting(), manager) &&
            !transport.isConnected) {
          _handleBridgeDisconnect(manager, target);
        }
      });
    }
  }

  void _handleBridgeDisconnect(
    IDistingMidiManager manager,
    _SelectedBridgeTarget target,
  ) {
    final currentState = _cubit.state;
    if (!_isSilentReconnectEligibleState(currentState)) return;

    _pendingBridgeReconnectTarget = target;
    _teardownOnlineConnection(
      inputDevice: null,
      outputDevice: null,
      manager: manager,
      preserveCheckpoints: currentState is DistingStateSynchronized,
    );
    _connectionSessionToken++;
    _scheduleBridgeReconnectPoll();
  }

  void _scheduleBridgeReconnectPoll() {
    _bridgeReconnectTimer?.cancel();
    if (_cubit.isClosed || _pendingBridgeReconnectTarget == null) return;
    _bridgeReconnectTimer = Timer.periodic(
      _cubit._reconnectPollInterval,
      (_) => unawaited(_checkPendingBridgeReconnect()),
    );
  }

  bool _bridgeIdentityMatches(BridgeNtInfo expected, BridgeNtInfo actual) {
    final expectedId = expected.identity.trim();
    final actualId = actual.identity.trim();
    if (expectedId.isEmpty) return true;
    return actualId.isNotEmpty && actualId == expectedId;
  }

  Future<void> _refuseBridgeIdentityReplacement(
    _SelectedBridgeTarget target,
    BridgeNtInfo actual,
  ) async {
    _clearBridgeTracking();
    _cubit._lastOnlineBridgeConfig = null;
    _cubit._lastOnlineBridgeNt = null;
    _connectionMode = DistingConnectionMode.ntBridge;
    _bridgeNts = const [];
    _selectedBridgeNtName = null;
    _bridgeError =
        'NT "${target.ntInfo.name}" was replaced by a different unit '
        '(${actual.identity} instead of ${target.ntInfo.identity}).';
    await loadDevices();
  }

  Future<void> _checkPendingBridgeReconnect() async {
    final target = _pendingBridgeReconnectTarget;
    if (target == null ||
        _cubit.isClosed ||
        _openingConnection ||
        _bridgeReconnectCheckInFlight) {
      return;
    }
    if (!_isSilentReconnectEligibleState(_cubit.state)) {
      _pendingBridgeReconnectTarget = null;
      _bridgeReconnectTimer?.cancel();
      _bridgeReconnectTimer = null;
      return;
    }

    _bridgeReconnectCheckInFlight = true;
    final checkToken = _connectionSessionToken;
    try {
      final detail = await _cubit._bridgeClient.getNtDetail(
        target.config,
        target.ntInfo.name,
      );
      if (_cubit.isClosed ||
          _openingConnection ||
          _connectionSessionToken != checkToken ||
          !identical(_pendingBridgeReconnectTarget, target) ||
          !_isSilentReconnectEligibleState(_cubit.state)) {
        return;
      }
      if (!_bridgeIdentityMatches(target.ntInfo, detail)) {
        await _refuseBridgeIdentityReplacement(target, detail);
        return;
      }
      if (!detail.status.canConnect) return;
      await _silentReconnectToBridge(target, detail);
    } catch (_) {
      // Bridge or NT still unavailable; keep polling until it returns.
    } finally {
      _bridgeReconnectCheckInFlight = false;
    }
  }

  Future<void> _silentReconnectToBridge(
    _SelectedBridgeTarget originalTarget,
    BridgeNtInfo detail,
  ) async {
    if (_openingConnection || _cubit.isClosed) return;
    if (!_bridgeIdentityMatches(originalTarget.ntInfo, detail)) {
      await _refuseBridgeIdentityReplacement(originalTarget, detail);
      return;
    }
    final config = originalTarget.config;
    final openToken = ++_connectionSessionToken;
    _activeOpenToken = openToken;
    _pendingBridgeReconnectTarget = null;
    _bridgeReconnectTimer?.cancel();
    _bridgeReconnectTimer = null;

    bool isCurrentSession() =>
        !_cubit.isClosed && _connectionSessionToken == openToken;
    bool isCurrentOpen() => isCurrentSession() && _activeOpenToken == openToken;

    final target = _SelectedBridgeTarget(config: config, ntInfo: detail);
    DistingTransport? transport;
    DistingMidiManager? newDistingManager;
    DistingStateSynchronized? previousSyncState;
    var transportReleased = false;

    void releaseUnownedTransport() {
      final t = transport;
      if (transportReleased ||
          t == null ||
          identical(t, _activeBridgeTransport)) {
        return;
      }
      transportReleased = true;
      unawaited(
        t.disconnect().catchError((Object _) {}).whenComplete(t.dispose),
      );
    }

    try {
      transport = _cubit._bridgeTransportFactory(
        config: config,
        ntInfo: detail,
      );
      await transport.connect();
      if (!isCurrentOpen() || !_isSilentReconnectEligibleState(_cubit.state)) {
        releaseUnownedTransport();
        return;
      }
      if (!transport.isConnected) {
        throw const NtBridgeException(
          code: 'disconnected',
          message: 'NT Bridge tunnel closed during reconnect.',
        );
      }

      newDistingManager = DistingMidiManager.fromTransport(
        transport: transport,
        sysExId: _normalizeSysExId(detail.sysexId),
      );
      final version = await newDistingManager.requestVersionString();
      if (!isCurrentOpen() || !_isSilentReconnectEligibleState(_cubit.state)) {
        newDistingManager.dispose();
        releaseUnownedTransport();
        return;
      }
      if (version == null || version.trim().isEmpty || !transport.isConnected) {
        throw const NtBridgeException(
          code: 'unresponsive',
          message: 'NT did not answer version check during reconnect.',
        );
      }

      final currentState = _cubit.state;
      if (currentState is DistingStateSynchronized &&
          !currentState.offline &&
          !currentState.demo) {
        previousSyncState = currentState;
      } else if (currentState is! DistingStateConnected ||
          currentState.offline) {
        newDistingManager.dispose();
        releaseUnownedTransport();
        return;
      }

      _activeBridgeTransport = transport;
      _activeBridgeTarget = target;
      if (_bridgeEndpointMatchesCurrentConfig(config)) {
        _cubit._lastOnlineBridgeConfig = config;
        _cubit._lastOnlineBridgeNt = detail;
      } else {
        _cubit._lastOnlineBridgeConfig = null;
        _cubit._lastOnlineBridgeNt = null;
      }

      // Transition through Connected so edits stay blocked until actual device
      // preset/slot state is freshly synchronized from hardware.
      _cubit._emitState(
        DistingState.connected(
          disting: newDistingManager,
          bridgeNt: detail,
          bridgeUrl: config.baseUrl,
          offline: false,
          loading: true,
          syncStatus: 'Reconnecting to ${detail.name}...',
        ),
      );
      _cubit._createParameterQueue();
      _watchActiveBridgeTransport(transport, newDistingManager, target);
    } catch (_) {
      final stillCurrent = isCurrentOpen();
      try {
        newDistingManager?.dispose();
      } catch (_) {}
      releaseUnownedTransport();
      if (!stillCurrent) return;
      _activeBridgeTarget = null;
      if (_isSilentReconnectEligibleState(_cubit.state)) {
        _pendingBridgeReconnectTarget = originalTarget;
        _scheduleBridgeReconnectPoll();
      }
      return;
    } finally {
      if (_activeOpenToken == openToken) {
        _activeOpenToken = null;
      }
    }

    if (!isCurrentSession() ||
        !identical(_cubit.disting(), newDistingManager)) {
      return;
    }

    final syncSucceeded = await performSyncAndEmit(
      preserveSlotSpecificationsFrom: previousSyncState,
      keepBridgeReconnectOnFailure: true,
    );
    if (!isCurrentSession()) return;
    if (syncSucceeded && identical(_cubit.disting(), newDistingManager)) {
      _cubit._monitoringDelegate.resumeCpuMonitoring();
    } else if (!syncSucceeded &&
        _isSilentReconnectEligibleState(_cubit.state)) {
      _pendingBridgeReconnectTarget = originalTarget;
      _teardownOnlineConnection(
        inputDevice: null,
        outputDevice: null,
        manager: newDistingManager,
        preserveCheckpoints: previousSyncState != null,
      );
      _connectionSessionToken++;
      _scheduleBridgeReconnectPoll();
    }
  }

  String _describeDevices(List<MidiDevice>? devices) {
    if (devices == null) return 'unavailable';
    if (devices.isEmpty) return 'none';
    return devices
        .map(
          (device) =>
              '"${device.name}" id=${device.id} '
              'inputs=${device.inputPorts.length} outputs=${device.outputPorts.length}',
        )
        .join('; ');
  }
}
