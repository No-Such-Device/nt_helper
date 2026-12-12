import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';
import 'package:nt_helper/core/routing/routing_service_locator.dart';
import 'package:nt_helper/services/key_binding_service.dart';
import 'package:nt_helper/services/app_update_service.dart';
import 'package:nt_helper/ui/widgets/app_update_action.dart';
import 'package:nt_helper/ui/widgets/digit_shortcut_blocker.dart';
import 'package:nt_helper/services/mcp_server_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/services/video_popup_window_service.dart';
import 'package:nt_helper/services/zoom_hotkey_service.dart';
import 'package:nt_helper/ui/firmware/firmware_update_screen.dart';
import 'package:nt_helper/ui/synchronized_screen.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/widgets/contextual_help_tooltip_scope.dart';
import 'package:nt_helper/ui/template_manager/template_manager_screen.dart';
import 'package:nt_helper/utils/build_config.dart';
import 'package:nt_helper/services/ipad_firmware_session.dart';
import 'package:nt_helper/ui/midi_listener/midi_listener_cubit.dart';

@visibleForTesting
bool isFirmwareUpdateAvailable({
  required bool isPlayStoreBuild,
  required bool isMacOS,
  required bool isWindows,
  required bool isLinux,
}) => !isPlayStoreBuild && (isMacOS || isWindows || isLinux);

class DistingApp extends StatefulWidget {
  static const templateManagerRoute = '/template-manager';

  const DistingApp({super.key, this.startupPage});

  /// Database-independent content shown inside the normal application shell
  /// while startup admission is pending. Normal routes are not built yet.
  final Widget? startupPage;

  static Map<String, WidgetBuilder> buildRoutes() {
    return {
      '/': (context) => MultiBlocProvider(
        providers: [
          BlocProvider(
            create: (context) {
              // Get the AppDatabase instance from the context
              final database = context.read<AppDatabase>();

              // Create DistingCubit and pass the database instance
              final cubit = DistingCubit(database); // Pass database here
              final videoPopupService = VideoPopupWindowService.instance;
              if (videoPopupService.isSupported) {
                unawaited(videoPopupService.registerMainCubit(cubit));
              }
              cubit.initialize(); // Load available devices for manual selection
              return cubit;
            },
          ),
        ],
        child: Material(child: DistingPage()),
      ),
      templateManagerRoute: (context) => const TemplateManagerScreen(),
    };
  }

  @override
  State<DistingApp> createState() => _DistingAppState();
}

class _DistingAppState extends State<DistingApp> {
  late final AppLifecycleListener _lifecycleListener;
  final KeyBindingService _keyBindingService = KeyBindingService();
  StreamSubscription<ZoomHotkeyAction>? _zoomHotkeySubscription;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: _onExitRequested,
    );
    _zoomHotkeySubscription = ZoomHotkeyService.instance.stream.listen(
      _handleZoomHotkeyAction,
    );
    if (Platform.isWindows) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Delay slightly to ensure the window is shown and initial rendering attempted
        Future.delayed(const Duration(milliseconds: 100), () {
          if (mounted) {
            setState(() {}); // Trigger a rebuild to force repaint
          }
        });
      });
    }
  }

  void _handleZoomHotkeyAction(ZoomHotkeyAction action) {
    final settings = SettingsService();
    switch (action) {
      case ZoomHotkeyAction.zoomIn:
        settings.zoomInUi();
        break;
      case ZoomHotkeyAction.zoomOut:
        settings.zoomOutUi();
        break;
      case ZoomHotkeyAction.resetZoom:
        settings.resetUiScale();
        break;
    }
  }

  Future<AppExitResponse> _onExitRequested() async {
    try {
      final db = context.read<AppDatabase>();
      await db.close();
    } catch (_) {}
    try {
      await RoutingServiceLocator.reset();
    } catch (_) {}
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _zoomHotkeySubscription?.cancel();
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();
    return ValueListenableBuilder<Color>(
      valueListenable: settings.themeSeedColorNotifier,
      builder: (context, seedColor, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(
            seedColor: seedColor,
            brightness: Brightness.light,
          ),
          darkTheme: AppTheme.build(
            seedColor: seedColor,
            brightness: Brightness.dark,
          ),
          highContrastTheme: AppTheme.build(
            seedColor: seedColor,
            brightness: Brightness.light,
            contrastLevel: 1,
          ),
          highContrastDarkTheme: AppTheme.build(
            seedColor: seedColor,
            brightness: Brightness.dark,
            contrastLevel: 1,
          ),
          themeMode: ThemeMode.system,
          builder: (context, child) {
            return ValueListenableBuilder<double>(
              valueListenable: settings.uiScaleNotifier,
              builder: (context, scale, _) {
                final mediaQuery = MediaQuery.of(context);
                return ContextualHelpTooltipScope(
                  child: MediaQuery(
                    data: mediaQuery.copyWith(
                      textScaler: TextScaler.linear(scale),
                    ),
                    child: Shortcuts(
                      shortcuts: _keyBindingService.desktopZoomShortcuts,
                      child: Actions(
                        actions: _keyBindingService.buildZoomActions(
                          onZoomIn: settings.zoomInUi,
                          onZoomOut: settings.zoomOutUi,
                          onResetZoom: settings.resetUiScale,
                        ),
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  ),
                );
              },
            );
          },
          initialRoute: '/',
          routes: widget.startupPage == null
              ? DistingApp.buildRoutes()
              : {'/': (_) => widget.startupPage!},
        );
      },
    );
  }
}

class DistingPage extends StatefulWidget {
  @visibleForTesting
  final FirmwareUpdateScreenDependencies? firmwareUpdateDependencies;

  final AppUpdateService? appUpdateService;

  const DistingPage({
    super.key,
    this.firmwareUpdateDependencies,
    this.appUpdateService,
  });

  @override
  State<DistingPage> createState() => _DistingPageState();
}

class _DistingPageState extends State<DistingPage> {
  late final AppUpdateService _appUpdateService =
      widget.appUpdateService ?? AppUpdateService();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (mounted) {
        try {
          final distingCubit = context.read<DistingCubit>();
          McpServerService.initialize(distingCubit: distingCubit);
          await McpServerService.instance.applySettings();
        } catch (e) {
          // Intentionally empty
        }
      }
    });
  }

  Future<void> _handleSettingsDialog(BuildContext context) async {
    final mcpInstance = McpServerService.instance;

    // Get the midi manager and algorithms for RTT stats if connected
    IDistingMidiManager? midiManager;
    List<AlgorithmInfo>? algorithms;
    Map<String, dynamic>? ccDiag;
    try {
      final cubit = context.read<DistingCubit>();
      final state = cubit.state;
      if (state is DistingStateSynchronized && !state.offline) {
        midiManager = cubit.requireDisting();
        algorithms = state.algorithms;
      }
      ccDiag = cubit.ccNotificationDiagnostics;
    } catch (_) {
      // Cubit not available
    }

    final result = await context.showSettingsDialog(
      midiManager: midiManager,
      algorithms: algorithms,
      ccNotificationDiagnostics: ccDiag,
    );

    if (result == true) {
      await mcpInstance.applySettings();
      if (context.mounted) {
        try {
          await context.read<DistingCubit>().syncBridgeSettingsFromService();
        } catch (_) {}
      }
    } else {}
  }

  @override
  void dispose() {
    if (widget.appUpdateService == null) _appUpdateService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: BlocProvider(
        create: (context) => MidiListenerCubit(),
        child: BlocBuilder<DistingCubit, DistingState>(
          buildWhen: synchronizedScaffoldShouldRebuild,
          builder: (context, state) {
            if (state is DistingStateInitial) {
              return Center(
                child: Semantics(
                  hint: 'Scan for connected MIDI devices',
                  child: ElevatedButton(
                    onPressed: () {
                      context.read<DistingCubit>().loadDevices();
                    },
                    child: Text("Load Devices"),
                  ),
                ),
              );
            } else if (state is DistingStateSelectDevice) {
              return _DeviceSelectionView(
                appUpdateService: _appUpdateService,
                inputDevices: state.inputDevices,
                outputDevices: state.outputDevices,
                selectedInputDevice: state.selectedInputDevice,
                selectedOutputDevice: state.selectedOutputDevice,
                selectedSysExId: state.selectedSysExId,
                connectionMode: state.connectionMode,
                bridgeUrl: state.bridgeUrl,
                bridgeToken: state.bridgeToken,
                bridgeNts: state.bridgeNts,
                selectedBridgeNtName: state.selectedBridgeNtName,
                bridgeLoading: state.bridgeLoading,
                bridgeConnecting: state.bridgeConnecting,
                bridgeError: state.bridgeError,
                onConnectionModeChanged: (mode) {
                  context.read<DistingCubit>().setConnectionMode(mode);
                },
                onBridgeSelectionChanged: ({url, token, selectedNtName}) {
                  context.read<DistingCubit>().updateBridgeSelection(
                    url: url,
                    token: token,
                    selectedNtName: selectedNtName,
                  );
                },
                onBridgeDiscover: (url, token) {
                  context.read<DistingCubit>().discoverBridgeNts(
                    url: url,
                    token: token,
                  );
                },
                onBridgeConnect: (url, token, ntName) {
                  context.read<DistingCubit>().connectToBridge(
                    url: url,
                    token: token,
                    ntName: ntName,
                  );
                },
                onSelectionChanged: (inputDevice, outputDevice, sysExId) {
                  context.read<DistingCubit>().updateDeviceSelection(
                    inputDevice: inputDevice,
                    outputDevice: outputDevice,
                    sysExId: sysExId,
                  );
                },
                onDeviceSelected: (inputDevice, outputDevice, sysExId) {
                  context.read<DistingCubit>().connectToDevices(
                    inputDevice,
                    outputDevice,
                    sysExId,
                  );
                },
                onRefresh: () {
                  context.read<DistingCubit>().loadDevices();
                },
                onSettingsPressed: () async {
                  await _handleSettingsDialog(context);
                },
                onDemoPressed: () async {
                  context.read<DistingCubit>().onDemo();
                },
                onOfflinePressed: () async {
                  context.read<DistingCubit>().goOffline();
                },
                onFirmwarePressed:
                    (ipadFirmwareV2Enabled ||
                        isFirmwareUpdateAvailable(
                          isPlayStoreBuild: kPlayStoreBuild,
                          isMacOS: Platform.isMacOS,
                          isWindows: Platform.isWindows,
                          isLinux: Platform.isLinux,
                        ))
                    ? (
                        String? probedVersion,
                        MidiDevice? inputDevice,
                        MidiDevice? outputDevice,
                        int? sysExId,
                      ) {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => FirmwareUpdateScreen(
                              distingCubit: context.read<DistingCubit>(),
                              currentVersionOverride: probedVersion,
                              inputDevice: inputDevice,
                              outputDevice: outputDevice,
                              sysExId: sysExId,
                              dependencies: widget.firmwareUpdateDependencies,
                            ),
                          ),
                        );
                      }
                    : null,
                canWorkOffline: state.canWorkOffline,
              );
            } else if (state is DistingStateConnected) {
              final isTimeout =
                  state.syncStatus?.contains('timed out') ?? false;
              return Center(
                child: SingleChildScrollView(
                  child: Semantics(
                    liveRegion: true,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          isTimeout
                              ? "Synchronization Failed"
                              : "Synchronizing...",
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        if (state.syncStatus != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8.0),
                            child: Text(
                              state.syncStatus!,
                              style: Theme.of(context).textTheme.bodyMedium,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: isTimeout
                              ? Icon(
                                  Icons.error_outline,
                                  size: 48,
                                  color: Theme.of(context).colorScheme.error,
                                )
                              : CircularProgressIndicator(
                                  value: state.syncProgress,
                                  semanticsLabel:
                                      state.syncStatus ??
                                      'Synchronizing with Disting NT',
                                ),
                        ),
                        OutlinedButton(
                          onPressed: () {
                            context.read<DistingCubit>().cancelSync();
                          },
                          child: Text(isTimeout ? "Back" : "Cancel"),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            } else if (state is DistingStateSynchronized) {
              return SynchronizedScreen(
                appUpdateService: _appUpdateService,
                slots: state.slots,
                algorithms: state.algorithms,
                units: state.unitStrings,
                distingVersion: state.distingVersion,
                presetName: state.presetName,
                isDirty: state.isDirty,
                screenshot: state.screenshot,
                loading: state.loading,
                firmwareVersion: state.firmwareVersion,
                firmwareUpdateDependencies: widget.firmwareUpdateDependencies,
              );
            } else {
              // Simple fallback - just restart the device selection
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (context.mounted) {
                  context.read<DistingCubit>().loadDevices();
                }
              });
              return const Center(child: CircularProgressIndicator());
            }
          },
        ),
      ),
    );
  }
}

class _DeviceSelectionView extends StatefulWidget {
  final AppUpdateService appUpdateService;
  final List<MidiDevice> inputDevices;
  final List<MidiDevice> outputDevices;
  final MidiDevice? selectedInputDevice;
  final MidiDevice? selectedOutputDevice;
  final int selectedSysExId;
  final DistingConnectionMode connectionMode;
  final String bridgeUrl;
  final String bridgeToken;
  final List<BridgeNtInfo> bridgeNts;
  final String? selectedBridgeNtName;
  final bool bridgeLoading;
  final bool bridgeConnecting;
  final String? bridgeError;
  final ValueChanged<DistingConnectionMode> onConnectionModeChanged;
  final void Function({String? url, String? token, String? selectedNtName})
  onBridgeSelectionChanged;
  final void Function(String url, String token) onBridgeDiscover;
  final void Function(String url, String token, String ntName) onBridgeConnect;
  final void Function(MidiDevice?, MidiDevice?, int) onSelectionChanged;
  final void Function(MidiDevice, MidiDevice, int) onDeviceSelected;
  final VoidCallback onRefresh;
  final VoidCallback onSettingsPressed;
  final VoidCallback onDemoPressed;
  final VoidCallback onOfflinePressed;
  final void Function(
    String? probedVersion,
    MidiDevice? inputDevice,
    MidiDevice? outputDevice,
    int? sysExId,
  )?
  onFirmwarePressed;
  final bool canWorkOffline;

  const _DeviceSelectionView({
    required this.appUpdateService,
    required this.inputDevices,
    required this.outputDevices,
    required this.selectedInputDevice,
    required this.selectedOutputDevice,
    required this.selectedSysExId,
    required this.connectionMode,
    required this.bridgeUrl,
    required this.bridgeToken,
    required this.bridgeNts,
    required this.selectedBridgeNtName,
    required this.bridgeLoading,
    required this.bridgeConnecting,
    required this.bridgeError,
    required this.onConnectionModeChanged,
    required this.onBridgeSelectionChanged,
    required this.onBridgeDiscover,
    required this.onBridgeConnect,
    required this.onSelectionChanged,
    required this.onDeviceSelected,
    required this.onRefresh,
    required this.onSettingsPressed,
    required this.onDemoPressed,
    required this.onOfflinePressed,
    this.onFirmwarePressed,
    required this.canWorkOffline,
  });

  @override
  State<_DeviceSelectionView> createState() => _DeviceSelectionViewState();
}

class _DeviceSelectionViewState extends State<_DeviceSelectionView> {
  late final TextEditingController _inputController;
  late final TextEditingController _outputController;
  late final TextEditingController _sysExIdController;
  late final TextEditingController _bridgeUrlController;
  late final TextEditingController _bridgeTokenController;
  late final TextEditingController _bridgeNtController;
  bool _obscureBridgeToken = true;

  MidiDevice? _deviceWithId(List<MidiDevice> devices, String? id) => id == null
      ? null
      : devices.where((device) => device.id == id).firstOrNull;

  MidiDevice? get _currentInputDevice =>
      _deviceWithId(widget.inputDevices, widget.selectedInputDevice?.id);

  MidiDevice? get _currentOutputDevice =>
      _deviceWithId(widget.outputDevices, widget.selectedOutputDevice?.id);

  BridgeNtInfo? get _currentBridgeNt {
    final name = widget.selectedBridgeNtName;
    if (name == null) return null;
    return widget.bridgeNts.where((nt) => nt.name == name).firstOrNull;
  }

  void _syncControllerText(TextEditingController controller, String text) {
    if (controller.text == text) return;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController(
      text: _currentInputDevice?.name ?? '',
    );
    _outputController = TextEditingController(
      text: _currentOutputDevice?.name ?? '',
    );
    _sysExIdController = TextEditingController(
      text: widget.selectedSysExId.toString(),
    );
    _bridgeUrlController = TextEditingController(text: widget.bridgeUrl);
    _bridgeTokenController = TextEditingController(text: widget.bridgeToken);
    _bridgeNtController = TextEditingController(
      text: _currentBridgeNt?.dropdownLabel ?? '',
    );
  }

  @override
  void didUpdateWidget(covariant _DeviceSelectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncControllerText(_inputController, _currentInputDevice?.name ?? '');
    _syncControllerText(_outputController, _currentOutputDevice?.name ?? '');
    _syncControllerText(_sysExIdController, widget.selectedSysExId.toString());
    if (oldWidget.bridgeUrl != widget.bridgeUrl) {
      _syncControllerText(_bridgeUrlController, widget.bridgeUrl);
    }
    if (oldWidget.bridgeToken != widget.bridgeToken) {
      _syncControllerText(_bridgeTokenController, widget.bridgeToken);
    }
    _syncControllerText(
      _bridgeNtController,
      _currentBridgeNt?.dropdownLabel ?? '',
    );
  }

  @override
  void dispose() {
    _inputController.dispose();
    _outputController.dispose();
    _sysExIdController.dispose();
    _bridgeUrlController.dispose();
    _bridgeTokenController.dispose();
    _bridgeNtController.dispose();
    super.dispose();
  }

  String _bridgeStatusMessage(BridgeNtInfo? selectedNt) {
    if (widget.bridgeConnecting) {
      final target = selectedNt?.name ?? widget.selectedBridgeNtName ?? 'NT';
      return 'Connecting to $target...';
    }
    if (widget.bridgeLoading) {
      return 'Discovering disting NTs on bridge...';
    }
    if (widget.bridgeError != null && widget.bridgeError!.isNotEmpty) {
      return widget.bridgeError!;
    }
    if (selectedNt != null) {
      if (selectedNt.status == BridgeNtStatus.absent) {
        return '${selectedNt.name} is absent (disconnected from the bridge).';
      }
      if (selectedNt.status == BridgeNtStatus.unsupported) {
        return '${selectedNt.name} (fw ${selectedNt.firmware}) — raw MIDI tunnel available.';
      }
      if (selectedNt.status == BridgeNtStatus.unresponsive) {
        return '${selectedNt.name} is connected on USB but not answering SysEx.';
      }
      return '${selectedNt.name} ready (serial ${selectedNt.identity}, fw ${selectedNt.firmware}).';
    }
    if (widget.bridgeNts.isNotEmpty) {
      return 'Found ${widget.bridgeNts.length} disting NT(s). Select one to connect.';
    }
    return 'Enter bridge URL and refresh to discover disting NTs.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isBridgeMode =
        widget.connectionMode == DistingConnectionMode.ntBridge;
    final currentInputDevice = _currentInputDevice;
    final currentOutputDevice = _currentOutputDevice;
    final currentBridgeNt = _currentBridgeNt;
    final canConnectMidi =
        currentInputDevice != null && currentOutputDevice != null;
    final canConnectBridge =
        !widget.bridgeLoading &&
        !widget.bridgeConnecting &&
        currentBridgeNt != null &&
        currentBridgeNt.status.canConnect &&
        _bridgeUrlController.text.trim().isNotEmpty;
    final canConnect = isBridgeMode ? canConnectBridge : canConnectMidi;
    final bridgeStatus = _bridgeStatusMessage(currentBridgeNt);
    final isBridgeError =
        !widget.bridgeLoading &&
        !widget.bridgeConnecting &&
        ((widget.bridgeError != null && widget.bridgeError!.isNotEmpty) ||
            currentBridgeNt?.status == BridgeNtStatus.absent);

    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const actionButtonSpace = 56.0;
                final maxRowFieldWidth = math.max(
                  120.0,
                  constraints.maxWidth - actionButtonSpace,
                );
                final midiFieldWidth = math.min(250.0, maxRowFieldWidth);
                final bridgeFieldWidth = math.min(300.0, maxRowFieldWidth);

                return FocusTraversalGroup(
                  policy: OrderedTraversalPolicy(),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                isBridgeMode
                                    ? 'Connect to a Disting NT via NT Bridge.'
                                    : 'Select MIDI input and output ports, then connect.',
                                style: theme.textTheme.headlineSmall,
                              ),
                            ),
                          ),
                          AppUpdateAction(
                            updateService: widget.appUpdateService,
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.settings,
                              semanticLabel: 'Settings',
                            ),
                            tooltip: 'Settings',
                            onPressed: widget.onSettingsPressed,
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SegmentedButton<DistingConnectionMode>(
                          key: const ValueKey('connection-mode-selector'),
                          segments: const [
                            ButtonSegment<DistingConnectionMode>(
                              value: DistingConnectionMode.midi,
                              label: Text('MIDI'),
                              icon: Icon(Icons.cable),
                            ),
                            ButtonSegment<DistingConnectionMode>(
                              value: DistingConnectionMode.ntBridge,
                              label: Text('Network Bridge'),
                              icon: Icon(Icons.lan),
                            ),
                          ],
                          selected: {widget.connectionMode},
                          onSelectionChanged: (selection) {
                            if (selection.isEmpty) return;
                            widget.onConnectionModeChanged(selection.first);
                          },
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (!isBridgeMode) ...[
                        Row(
                          children: [
                            DropdownMenu<String>(
                              key: const ValueKey('input-midi-device-dropdown'),
                              width: midiFieldWidth,
                              controller: _inputController,
                              selectOnly: true,
                              initialSelection: currentInputDevice?.id,
                              enabled: true,
                              label: const Text('Input MIDI Device'),
                              dropdownMenuEntries: widget.inputDevices.map((
                                device,
                              ) {
                                return DropdownMenuEntry<String>(
                                  value: device.id,
                                  label: device.name,
                                );
                              }).toList(),
                              onSelected: (id) {
                                widget.onSelectionChanged(
                                  _deviceWithId(widget.inputDevices, id),
                                  currentOutputDevice,
                                  widget.selectedSysExId,
                                );
                              },
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              icon: const Icon(
                                Icons.refresh,
                                semanticLabel: 'Refresh devices',
                              ),
                              tooltip: 'Refresh devices',
                              onPressed: widget.onRefresh,
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: DropdownMenu<String>(
                            key: const ValueKey('output-midi-device-dropdown'),
                            width: midiFieldWidth,
                            controller: _outputController,
                            selectOnly: true,
                            initialSelection: currentOutputDevice?.id,
                            enabled: true,
                            label: const Text('Output MIDI Device'),
                            dropdownMenuEntries: widget.outputDevices.map((
                              device,
                            ) {
                              return DropdownMenuEntry<String>(
                                value: device.id,
                                label: device.name,
                              );
                            }).toList(),
                            onSelected: (id) {
                              widget.onSelectionChanged(
                                currentInputDevice,
                                _deviceWithId(widget.outputDevices, id),
                                widget.selectedSysExId,
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: DropdownMenu<int>(
                            width: midiFieldWidth,
                            controller: _sysExIdController,
                            // Search text is not a committed SysEx ID. Show selections only.
                            selectOnly: true,
                            initialSelection: widget.selectedSysExId,
                            label: const Text("Device ID"),
                            dropdownMenuEntries: List.generate(128, (index) {
                              return DropdownMenuEntry<int>(
                                value: index,
                                label: index.toString(),
                              );
                            }),
                            onSelected: (id) {
                              if (id == null) return;
                              widget.onSelectionChanged(
                                currentInputDevice,
                                currentOutputDevice,
                                id,
                              );
                            },
                          ),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            SizedBox(
                              width: bridgeFieldWidth,
                              child: DigitShortcutBlocker(
                                child: TextField(
                                  key: const ValueKey('bridge-url-field'),
                                  controller: _bridgeUrlController,
                                  decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    labelText: 'Bridge URL',
                                    hintText: SettingsService.defaultBridgeUrl,
                                  ),
                                  keyboardType: TextInputType.url,
                                  onChanged: (value) {
                                    widget.onBridgeSelectionChanged(url: value);
                                  },
                                  onSubmitted: (_) {
                                    widget.onBridgeDiscover(
                                      _bridgeUrlController.text,
                                      _bridgeTokenController.text,
                                    );
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              key: const ValueKey('bridge-discover-button'),
                              tooltip: widget.bridgeLoading
                                  ? 'Discovering NTs...'
                                  : 'Discover NTs',
                              onPressed:
                                  widget.bridgeLoading ||
                                      widget.bridgeConnecting
                                  ? null
                                  : () => widget.onBridgeDiscover(
                                      _bridgeUrlController.text,
                                      _bridgeTokenController.text,
                                    ),
                              icon: SizedBox(
                                width: 20,
                                height: 20,
                                child: widget.bridgeLoading
                                    ? const CircularProgressIndicator(
                                        strokeWidth: 2,
                                        semanticsLabel: 'Discovering NTs',
                                      )
                                    : const Icon(
                                        Icons.refresh,
                                        semanticLabel: 'Discover NTs',
                                      ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: bridgeFieldWidth,
                            child: DigitShortcutBlocker(
                              child: TextField(
                                key: const ValueKey('bridge-token-field'),
                                controller: _bridgeTokenController,
                                obscureText: _obscureBridgeToken,
                                decoration: InputDecoration(
                                  border: const OutlineInputBorder(),
                                  labelText: 'Bearer Token (optional)',
                                  hintText: 'Required for remote bridges',
                                  suffixIcon: IconButton(
                                    icon: Icon(
                                      _obscureBridgeToken
                                          ? Icons.visibility
                                          : Icons.visibility_off,
                                      semanticLabel: _obscureBridgeToken
                                          ? 'Show bearer token'
                                          : 'Hide bearer token',
                                    ),
                                    tooltip: _obscureBridgeToken
                                        ? 'Show token'
                                        : 'Hide token',
                                    onPressed: () {
                                      setState(() {
                                        _obscureBridgeToken =
                                            !_obscureBridgeToken;
                                      });
                                    },
                                  ),
                                ),
                                onChanged: (value) {
                                  widget.onBridgeSelectionChanged(token: value);
                                },
                                onSubmitted: (_) {
                                  widget.onBridgeDiscover(
                                    _bridgeUrlController.text,
                                    _bridgeTokenController.text,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: DropdownMenu<String>(
                            key: const ValueKey('bridge-nt-dropdown'),
                            width: bridgeFieldWidth,
                            controller: _bridgeNtController,
                            selectOnly: true,
                            initialSelection: currentBridgeNt?.name,
                            enabled:
                                widget.bridgeNts.isNotEmpty &&
                                !widget.bridgeConnecting,
                            label: const Text('Bridge NT'),
                            dropdownMenuEntries: widget.bridgeNts.map((nt) {
                              return DropdownMenuEntry<String>(
                                value: nt.name,
                                label: nt.dropdownLabel,
                                enabled: nt.status.canConnect,
                              );
                            }).toList(),
                            onSelected: (name) {
                              if (name == null) return;
                              widget.onBridgeSelectionChanged(
                                selectedNtName: name,
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 24,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Semantics(
                              liveRegion: true,
                              child: Tooltip(
                                message: bridgeStatus,
                                child: Text(
                                  bridgeStatus,
                                  key: const ValueKey('bridge-status-text'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: isBridgeError
                                        ? colorScheme.error
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          FilledButton.icon(
                            icon: SizedBox(
                              width: 18,
                              height: 18,
                              child: isBridgeMode && widget.bridgeConnecting
                                  ? const CircularProgressIndicator(
                                      strokeWidth: 2,
                                      semanticsLabel: 'Connecting to bridge NT',
                                    )
                                  : const Icon(Icons.link, size: 18),
                            ),
                            label: const Text('Connect'),
                            onPressed: canConnect
                                ? () {
                                    if (isBridgeMode) {
                                      widget.onBridgeConnect(
                                        _bridgeUrlController.text,
                                        _bridgeTokenController.text,
                                        currentBridgeNt!.name,
                                      );
                                    } else {
                                      widget.onDeviceSelected(
                                        currentInputDevice!,
                                        currentOutputDevice!,
                                        widget.selectedSysExId,
                                      );
                                    }
                                  }
                                : null,
                          ),
                          if (widget.onFirmwarePressed != null)
                            Tooltip(
                              message: isBridgeMode
                                  ? 'Firmware updates require a direct USB connection'
                                  : '',
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.system_update),
                                label: const Text('Firmware'),
                                onPressed: isBridgeMode
                                    ? null
                                    : () => widget.onFirmwarePressed?.call(
                                        null,
                                        currentInputDevice,
                                        currentOutputDevice,
                                        widget.selectedSysExId,
                                      ),
                              ),
                            ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.cloud_off),
                            label: const Text('Offline'),
                            onPressed: widget.canWorkOffline
                                ? widget.onOfflinePressed
                                : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const Divider(),
                      const SizedBox(height: 16),
                      Semantics(
                        header: true,
                        child: Text(
                          "No Disting? Try the demo:",
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Semantics(
                        hint: 'Try the app with simulated algorithms, no hardware needed',
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.play_arrow),
                          onPressed: widget.onDemoPressed,
                          label: const Text('Demo Mode'),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
