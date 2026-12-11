import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:bloc/bloc.dart';
import 'package:nt_helper/cubit/firmware_update_state.dart';
import 'package:nt_helper/models/firmware_release.dart';
import 'package:nt_helper/models/flash_progress.dart';
import 'package:nt_helper/models/flash_stage.dart';
import 'package:nt_helper/services/firmware_version_service.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/services/flash_tool_bridge.dart';
import 'package:nt_helper/services/flash_tool_manager.dart';
import 'package:nt_helper/services/linux_udev_rules.dart';
import 'package:nt_helper/services/ipad_firmware_session.dart';
import 'package:nt_helper/services/firmware_update_provider.dart';

typedef LocalFirmwareFileReader = Future<List<int>?> Function(String path);

Future<List<int>?> _readLocalFirmwareFileFromDisk(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

/// Cubit for managing the firmware update workflow
class FirmwareUpdateCubit extends Cubit<FirmwareUpdateState> {
  final FirmwareVersionService _firmwareVersionService;
  final FirmwareUpdateProvider _provider;
  final FlashToolManager _flashToolManager;
  final FlashToolBridge _flashToolBridge;
  final bool _isDemo;
  final bool _isOffline;
  final bool recoverAttachedBootloader;
  final String _initialCurrentVersion;
  final FirmwareVersion? _firmwareVersion;
  IDistingMidiManager? _midiManager;
  final Future<IDistingMidiManager> Function()? _createMidiManager;
  final void Function(IDistingMidiManager)? _disposeMidiManager;
  final Future<bool> Function()? _checkMidiDevices;
  final FileFirmwareProvider _fileProvider;
  final Duration _midiPollInterval;
  final int _midiPollAttempts;
  final bool _isWindows;
  final bool _ownsServices;
  final IpadFirmwareSession? _ipadSession;
  final Future<String?> Function()? _probeFreshVersion;
  final bool Function()? _selectedStillLive;
  bool _ipadAvailable = false;
  PreparedFirmwarePackage? _preparedPackage;
  String? _nativeSessionId;
  StreamSubscription<IpadFirmwareEvent>? _nativeEvents;
  bool _nativeConsumed = false;
  bool get isNative => _ipadSession != null;
  bool get canVerifyVersion => _probeFreshVersion != null;
  bool get needsMidiPortSelection => isNative && !canVerifyVersion;
  bool get requiresApplicationVersion => isNative;
  PreparedFirmwarePackage? get preparedPackage => _preparedPackage;
  int overallPercent(FlashProgress progress) =>
      _provider.overallPercent(progress);
  // A supplied manager is borrowed until a deliberate firmware handoff.
  bool _ownsMidiManager = false;
  bool _closing = false;
  int _operationGeneration = 0;
  int _midiReacquisitionGeneration = 0;

  StreamSubscription<FlashProgress>? _flashSubscription;
  String? _currentFirmwarePath;
  String? _currentTargetVersion;

  FirmwareUpdateCubit({
    required FirmwareVersionService firmwareVersionService,
    required FlashToolManager flashToolManager,
    required FlashToolBridge flashToolBridge,
    FirmwareUpdateProvider? provider,
    required String currentVersion,
    required this._isDemo,
    required this._isOffline,
    this.recoverAttachedBootloader = false,
    this._firmwareVersion,
    this._midiManager,
    this._createMidiManager,
    this._disposeMidiManager,
    this._checkMidiDevices,
    LocalFirmwareFileReader? readLocalFirmwareFile,
    this._midiPollInterval = const Duration(seconds: 5),
    this._midiPollAttempts = 12,
    bool? isWindowsOverride,
    this._ownsServices = false,
    IpadFirmwareSession? ipadSession,
    this._probeFreshVersion,
    this._selectedStillLive,
    this._bootloaderSysExId = 0,
  }) : _firmwareVersionService = firmwareVersionService,
       _provider =
           provider ??
           (ipadSession == null
               ? DesktopFirmwareUpdateProvider(
                   toolManager: flashToolManager,
                   bridge: flashToolBridge,
                 )
               : IpadFirmwareUpdateProvider(session: ipadSession)),
       _flashToolManager = provider is DesktopFirmwareUpdateProvider
           ? provider.toolManager
           : flashToolManager,
       _flashToolBridge = provider is DesktopFirmwareUpdateProvider
           ? provider.bridge
           : flashToolBridge,
       _initialCurrentVersion = currentVersion,
       _fileProvider = FileFirmwareProvider(
         versionService: firmwareVersionService,
         read: readLocalFirmwareFile ?? _readLocalFirmwareFileFromDisk,
       ),
       _isWindows = isWindowsOverride ?? Platform.isWindows,
       _ipadSession = provider is IpadFirmwareUpdateProvider
           ? provider.session
           : provider is DesktopFirmwareUpdateProvider
           ? null
           : ipadSession,
       super(FirmwareUpdateState.initial(currentVersion: currentVersion));

  /// The SysEx ID nt-flash addresses when it asks the NT to enter its
  /// bootloader.
  final int _bootloaderSysExId;

  bool _isCurrent(int generation) =>
      !_closing && !isClosed && generation == _operationGeneration;

  bool get _canAutoEnterBootloader =>
      _firmwareVersion?.hasBootloaderSysEx == true &&
      (_midiManager != null || _createMidiManager != null);

  /// Whether firmware update is available (desktop only, not demo/offline)
  bool get isUpdateAvailable {
    if (_isDemo || _isOffline) return false;
    if (isNative) {
      if (recoverAttachedBootloader) return _ipadAvailable && !_nativeConsumed;
      return _ipadAvailable &&
          !_nativeConsumed &&
          _midiManager != null &&
          _canAutoEnterBootloader &&
          RegExp(
            r'^v?\d+\.\d+(?:\.\d+)?(?:-?beta(?:\.?\d+)?)?$',
            caseSensitive: false,
          ).hasMatch(_initialCurrentVersion.trim()) &&
          (_selectedStillLive?.call() ?? true);
    }
    if (!Platform.isMacOS && !Platform.isWindows && !Platform.isLinux) {
      return false;
    }
    return true;
  }

  /// Load available firmware versions from the server
  Future<void> loadAvailableVersions() async {
    if (_closing || isClosed || _isDemo || _isOffline) return;
    final generation = _operationGeneration;
    if (isNative && !_ipadAvailable) {
      try {
        final availability = await _ipadSession!.availability().timeout(
          const Duration(seconds: 3),
        );
        if (!_isCurrent(generation)) return;
        _ipadAvailable = availability.isIPad && availability.osEligible;
      } catch (_) {
        _ipadAvailable = false;
      }
    }
    if (!isUpdateAvailable) {
      if (isNative &&
          _isCurrent(generation) &&
          state is FirmwareUpdateStateInitial) {
        emit(
          (state as FirmwareUpdateStateInitial).copyWith(
            fetchError: 'Firmware updates require a supported development iPad and a live NT with known bootloader capability.',
          ),
        );
      }
      return;
    }

    final currentState = state;
    if (currentState is! FirmwareUpdateStateInitial) return;

    emit(currentState.copyWith(isLoadingVersions: true, fetchError: null));

    try {
      final versions = await _firmwareVersionService.fetchAvailableVersions();
      if (!_isCurrent(generation) || state is! FirmwareUpdateStateInitial) {
        return;
      }
      emit(
        currentState.copyWith(
          availableVersions: versions,
          isLoadingVersions: false,
        ),
      );
    } catch (e) {
      if (!_isCurrent(generation) || state is! FirmwareUpdateStateInitial) {
        return;
      }
      emit(
        currentState.copyWith(
          isLoadingVersions: false,
          fetchError: e.toString(),
        ),
      );
    }
  }

  /// Start the firmware update process for a specific version
  Future<void> startUpdate(FirmwareRelease version) async {
    if (_closing || isClosed || state is! FirmwareUpdateStateInitial) return;
    final generation = ++_operationGeneration;
    if (!isUpdateAvailable) {
      emit(
        FirmwareUpdateState.error(
          message: _isDemo
              ? 'Firmware updates not available in demo mode'
              : _isOffline
              ? 'Firmware updates not available in offline mode'
              : 'Firmware updates only available on desktop platforms',
        ),
      );
      return;
    }

    if (isNative &&
        !((state as FirmwareUpdateStateInitial).availableVersions ?? [])
            .contains(version)) {
      return;
    }
    emit(FirmwareUpdateState.downloading(version: version, progress: 0));

    try {
      final firmwarePath = await _firmwareVersionService.downloadFirmware(
        version,
        onProgress: (progress) {
          if (_isCurrent(generation) &&
              state is FirmwareUpdateStateDownloading) {
            emit(
              FirmwareUpdateState.downloading(
                version: version,
                progress: progress,
              ),
            );
          }
        },
      );

      if (!_isCurrent(generation)) {
        await _deleteTempFile(firmwarePath);
        return;
      }
      _currentFirmwarePath = firmwarePath;
      _currentTargetVersion = version.version;
      if (isNative) {
        final prepared = await _firmwareVersionService.prepareIpadPackage(
          version,
          firmwarePath,
        );
        if (!_isCurrent(generation)) {
          await File(prepared.packagePath).parent.delete(recursive: true);
          return;
        }
        _preparedPackage = prepared;
      }

      await _learnFlasherEntry();
      if (_closing || isClosed) return;
      emit(
        FirmwareUpdateState.waitingForBootloader(
          firmwarePath: firmwarePath,
          targetVersion: version.version,
          canAutoEnter: _canAutoEnterBootloader,
        ),
      );
    } on FirmwareDownloadException catch (e) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.error(
          message: e.message,
          errorType: FirmwareErrorType.download,
        ),
      );
    } catch (e) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.error(
          message: 'Download failed: $e',
          errorType: FirmwareErrorType.download,
        ),
      );
    }
  }

  /// Use a local firmware file instead of downloading
  Future<void> useLocalFile(String path) async {
    if (_closing || isClosed) return;
    final generation = ++_operationGeneration;
    if (!isUpdateAvailable) {
      emit(
        FirmwareUpdateState.error(message: 'Firmware updates not available'),
      );
      return;
    }

    if (isNative) {
      try {
        final prepared = await _fileProvider.prepareForIpad(path);
        if (!_isCurrent(generation)) {
          await File(prepared.packagePath).parent.delete(recursive: true);
          return;
        }
        _preparedPackage = prepared;
        _currentFirmwarePath = prepared.packagePath;
        _currentTargetVersion = prepared.version;
        await _learnFlasherEntry();
        if (_closing || isClosed) return;
        emit(
          FirmwareUpdateState.waitingForBootloader(
            firmwarePath: prepared.packagePath,
            targetVersion: prepared.version,
            canAutoEnter: _canAutoEnterBootloader,
          ),
        );
      } catch (error) {
        if (_isCurrent(generation)) {
          emit(
            FirmwareUpdateState.error(
              message: 'Invalid firmware file: $error',
              errorType: FirmwareErrorType.download,
            ),
          );
        }
      }
      return;
    }

    // Validate the file exists and is a valid ZIP
    try {
      final bytes = await _fileProvider.read(path);
      if (!_isCurrent(generation)) return;
      if (bytes == null) {
        emit(
          const FirmwareUpdateState.error(
            message: 'Selected file does not exist',
          ),
        );
        return;
      }

      // Validate it's a valid ZIP with firmware binary
      final archive = ZipDecoder().decodeBytes(bytes);

      if (archive.isEmpty) {
        emit(
          const FirmwareUpdateState.error(
            message: 'Selected ZIP archive is empty',
          ),
        );
        return;
      }

      final hasFirmware = archive.any(
        (f) =>
            f.name.toLowerCase().contains('disting') &&
            f.name.toLowerCase().endsWith('.bin'),
      );
      if (!hasFirmware) {
        emit(
          const FirmwareUpdateState.error(
            message:
                'ZIP does not contain expected firmware file (disting_NT.bin)',
          ),
        );
        return;
      }

      _currentFirmwarePath = path;
      _currentTargetVersion = 'local';

      await _learnFlasherEntry();
      if (_closing || isClosed) return;
      emit(
        FirmwareUpdateState.waitingForBootloader(
          firmwarePath: path,
          targetVersion: 'local',
          canAutoEnter: _canAutoEnterBootloader,
        ),
      );
    } catch (e) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.error(
          message: 'Invalid firmware file: $e',
          errorType: FirmwareErrorType.download,
        ),
      );
    }
  }

  /// User confirmed they want to proceed with the firmware update.
  /// If auto-enter is available, enters bootloader automatically; otherwise
  /// starts flashing directly (user already in bootloader mode).
  Future<void> confirmAndFlash() async {
    if (_closing || isClosed) return;
    final currentState = state;
    if (currentState is! FirmwareUpdateStateWaitingForBootloader) return;
    if (isNative) {
      await _startIpadUpdate();
      return;
    }

    if (currentState.canAutoEnter) {
      await _autoEnterBootloaderAndFlash(
        currentState.firmwarePath,
        currentState.targetVersion,
      );
    } else {
      await startFlashing();
    }
  }

  /// Start the flash process after user confirms bootloader mode.
  ///
  /// With [requestBootloader], nt-flash asks the running NT to enter its
  /// bootloader itself; only for nt-flash builds that support it.
  Future<void> startFlashing({bool requestBootloader = false}) async {
    if (_closing || isClosed || isNative) return;
    final currentState = state;
    final String firmwarePath;
    final String targetVersion;

    if (currentState is FirmwareUpdateStateWaitingForBootloader) {
      firmwarePath = currentState.firmwarePath;
      targetVersion = currentState.targetVersion;
    } else if (currentState is FirmwareUpdateStateEnteringBootloader) {
      firmwarePath = currentState.firmwarePath;
      targetVersion = currentState.targetVersion;
    } else {
      return;
    }

    final generation = ++_operationGeneration;

    // On Linux, install udev rules when they are missing, or when they are an
    // older release's rules that don't reach the bootloaders' hidraw nodes.
    if (Platform.isLinux) {
      final rulesCurrent = await _udevRulesCurrent();
      if (!_isCurrent(generation)) return;
      if (!rulesCurrent) {
        final installed = await _installUdevRulesInternal();
        if (!_isCurrent(generation)) return;
        if (!installed) {
          emit(
            FirmwareUpdateState.error(
              message:
                  'USB access rules are required for firmware updates. '
                  'Please authorize the installation when prompted.',
              errorType: FirmwareErrorType.udevMissing,
              firmwarePath: firmwarePath,
              targetVersion: targetVersion,
            ),
          );
          return;
        }
      }
    }

    // First ensure the flash tool is available
    try {
      await _flashToolManager.getToolPath();
    } catch (e) {
      if (!_isCurrent(generation)) return;
      _releaseOwnedMidiConnection();
      emit(
        FirmwareUpdateState.error(
          message: 'Failed to prepare flash tool: $e',
          errorType: FirmwareErrorType.general,
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
        ),
      );
      return;
    }

    if (!_isCurrent(generation)) return;
    // Older nt-flash releases exit on options they don't know, so pass the
    // bootloader options only to a build that lists them.
    final toolSupportsMidiEntry = await _flasherCanEnterBootloader();
    if (!_isCurrent(generation)) return;
    final bootloaderArguments = FlashToolBridge.bootloaderArguments(
      toolSupportsMidiEntry: toolSupportsMidiEntry,
      requestWithSysExId: requestBootloader ? _bootloaderSysExId : null,
    );
    await _flashSubscription?.cancel();
    _flashSubscription = null;
    if (!_isCurrent(generation)) return;

    // The desktop MIDI backends must release the selected ports before the
    // standalone flasher sends its request, resets and re-enumerates the NT.
    _releaseMidiConnection();

    FlashStage? currentStage;

    emit(
      FirmwareUpdateState.flashing(
        targetVersion: targetVersion,
        progress: requestBootloader
            ? const FlashProgress(
                stage: FlashStage.bootloader,
                percent: 0,
                message: 'Asking the NT to enter its bootloader...',
              )
            : const FlashProgress(
                stage: FlashStage.sdpConnect,
                percent: 0,
                message: 'Connecting to bootloader...',
              ),
      ),
    );

    try {
      final stream = _flashToolBridge.flash(
        firmwarePath,
        bootloaderArguments: bootloaderArguments,
      );

      _flashSubscription = stream.listen(
        (progress) {
          if (!_isCurrent(generation)) return;
          // An ERROR line carries no stage of its own; the failure belongs to
          // the last stage nt-flash reported.
          if (!progress.isError) currentStage = progress.stage;
          if (progress.isError &&
              progress.message.startsWith(_firmwareWrittenPrefix)) {
            // nt-flash wrote the firmware but couldn't confirm the reset.
            // Reflashing can't help; look for the NT's MIDI ports instead,
            // which leads to recovery advice if they don't come back.
            unawaited(_cleanupTempFiles());
            _startMidiReacquisition(targetVersion);
          } else if (progress.isError) {
            emit(
              FirmwareUpdateState.error(
                message: progress.message,
                errorType: progress.isSandboxError
                    ? FirmwareErrorType.sandboxRestriction
                    : _getErrorTypeForStage(currentStage),
                failedStage: currentStage,
                firmwarePath: firmwarePath,
                targetVersion: targetVersion,
              ),
            );
          } else if (progress.stage == FlashStage.complete &&
              progress.percent == 100) {
            unawaited(_cleanupTempFiles());
            _startMidiReacquisition(targetVersion);
          } else {
            emit(
              FirmwareUpdateState.flashing(
                targetVersion: targetVersion,
                progress: progress,
              ),
            );
          }
        },
        onError: (error) {
          if (!_isCurrent(generation)) return;
          emit(
            FirmwareUpdateState.error(
              message: 'Flash error: $error',
              errorType: _getErrorTypeForStage(currentStage),
              failedStage: currentStage,
              firmwarePath: firmwarePath,
              targetVersion: targetVersion,
            ),
          );
        },
        onDone: () {
          if (!_isCurrent(generation)) return;
          // Stream completed - check if we're still in flashing state
          // If so, something went wrong
          if (state is FirmwareUpdateStateFlashing) {
            emit(
              FirmwareUpdateState.error(
                message: 'Flash process ended unexpectedly',
                errorType: _getErrorTypeForStage(currentStage),
                failedStage: currentStage,
                firmwarePath: firmwarePath,
                targetVersion: targetVersion,
              ),
            );
          }
        },
      );
    } catch (e) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.error(
          message: 'Failed to start flash: $e',
          errorType: FirmwareErrorType.general,
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
        ),
      );
    }
  }

  Future<void> _startIpadUpdate() async {
    final package = _preparedPackage;
    if (!isUpdateAvailable || package == null || _nativeConsumed) return;
    _nativeConsumed = true; // Consent consumes this immutable prepared session.
    final generation = ++_operationGeneration;
    emit(
      FirmwareUpdateState.enteringBootloader(
        firmwarePath: package.packagePath,
        targetVersion: package.version,
      ),
    );
    try {
      final preparation = _ipadSession!.prepare(
        allowAttachedBootloader: recoverAttachedBootloader,
      );
      unawaited(
        preparation.then((_) {
          if (!_isCurrent(generation)) unawaited(_stopNative());
        }, onError: (Object _) {}),
      );
      final id = await preparation.timeout(const Duration(seconds: 5));
      if (!_isCurrent(generation)) return;
      _nativeSessionId = id;
      _nativeEvents = _ipadSession.events.listen(
        (event) {
          if (!_isCurrent(generation) ||
              event.sessionId != _nativeSessionId ||
              state is! FirmwareUpdateStateFlashing) {
            return;
          }
          if (event.phase == IpadProgrammingPhase.failed ||
              event.phase == IpadProgrammingPhase.canceled) {
            unawaited(_terminateNative(event.message ?? event.phase.label));
            return;
          }
          final stage = switch (event.phase) {
            IpadProgrammingPhase.waitingRom => FlashStage.sdpConnect,
            IpadProgrammingPhase.uploadingLoader ||
            IpadProgrammingPhase.jumping => FlashStage.sdpUpload,
            IpadProgrammingPhase.waitingLoader => FlashStage.blCheck,
            IpadProgrammingPhase.configuringNor ||
            IpadProgrammingPhase.erasing ||
            IpadProgrammingPhase.creatingFcb => FlashStage.configure,
            IpadProgrammingPhase.writingApplication => FlashStage.write,
            IpadProgrammingPhase.resetting => FlashStage.reset,
            _ => null,
          };
          if (stage == null) return; // Terminal events are not verification.
          emit(
            FirmwareUpdateState.flashing(
              targetVersion: package.version,
              progress: FlashProgress(
                stage: stage,
                percent: event.phase == IpadProgrammingPhase.jumping
                    ? 100
                    : event.total == null
                    ? 0
                    : (100 * (event.transferred ?? 0) ~/ event.total!),
                message: event.phase.label,
              ),
            ),
          );
        },
        onError: (Object error) {
          if (_isCurrent(generation)) {
            unawaited(
              _terminateNative('Native programming event stream failed'),
            );
          }
        },
        onDone: () {
          if (_isCurrent(generation) && state is FirmwareUpdateStateFlashing) {
            unawaited(
              _terminateNative('Native programming event stream closed'),
            );
          }
        },
      );
      if (!recoverAttachedBootloader) {
        if (_selectedStillLive?.call() == false) {
          throw StateError('Selected NT connection changed before handoff');
        }
        final manager = _midiManager!;
        _ownsMidiManager = true;
        try {
          await manager.requestEnterBootloader().timeout(
            const Duration(seconds: 5),
          );
        } finally {
          if (identical(_midiManager, manager)) _releaseOwnedMidiConnection();
        }
      }
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.flashing(
          targetVersion: package.version,
          progress: const FlashProgress(
            stage: FlashStage.sdpConnect,
            percent: 0,
            message: 'Waiting for ROM bootloader',
          ),
        ),
      );
      final result = await _ipadSession
          .start(
            sessionId: id,
            loader: package.loader,
            application: package.application,
          )
          .timeout(const Duration(minutes: 3));
      if (!_isCurrent(generation)) return;
      if (result.sessionId != id ||
          result.outcome != IpadProgrammingOutcome.programmed) {
        throw StateError(result.message ?? 'Programming did not complete');
      }
      await _stopNative();
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.flashing(
          targetVersion: package.version,
          progress: const FlashProgress(
            stage: FlashStage.programmingComplete,
            percent: 100,
            message:
                'Programming complete; application version not yet verified',
          ),
        ),
      );
      await _verifyIpadVersion(package.version, generation);
    } catch (error) {
      if (!_isCurrent(generation)) return;
      final failureGeneration = ++_operationGeneration;
      _releaseOwnedMidiConnection();
      await _stopNative();
      if (!_isCurrent(failureGeneration)) return;
      emit(FirmwareUpdateState.error(message: 'Update not verified: $error'));
    }
  }

  Future<void> _stopNative() async {
    _nativeSessionId = null;
    await _nativeEvents?.cancel();
    _nativeEvents = null;
    try {
      await _ipadSession?.close().timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Lifecycle interruption invalidates all continuations, including MIDI reads.
  Future<void> interrupt() async {
    if (!isNative ||
        _closing ||
        isClosed ||
        (state is! FirmwareUpdateStateEnteringBootloader &&
            state is! FirmwareUpdateStateFlashing &&
            state is! FirmwareUpdateStateVerifyingMidi)) {
      return;
    }
    await _terminateNative(
      'Update interrupted; application version not verified',
    );
  }

  Future<void> _terminateNative(String message) async {
    final generation = ++_operationGeneration;
    _releaseOwnedMidiConnection();
    await _stopNative();
    if (_isCurrent(generation)) {
      emit(FirmwareUpdateState.error(message: message));
    }
  }

  Future<void> _verifyIpadVersion(String target, int generation) async {
    if (!canVerifyVersion || target == 'local') {
      if (_isCurrent(generation)) {
        emit(
          FirmwareUpdateState.midiRecoveryRequired(
            newVersion: target,
            isWindows: false,
            verificationMessage: target == 'local'
                ? 'Programming complete; version not verified. The local file has no version in its name. Connect by MIDI to check the installed version.'
                : 'Programming complete; version not verified. No MIDI ports were selected. Select MIDI ports and connect to check the installed version.',
          ),
        );
      }
      return;
    }
    var reason = 'Application version unavailable';
    for (var attempt = 0; attempt < _midiPollAttempts; attempt++) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.verifyingMidi(
          newVersion: target,
          completedAttempts: attempt,
          totalAttempts: _midiPollAttempts,
          requiresVersion: true,
        ),
      );
      await Future<void>.delayed(_midiPollInterval);
      if (!_isCurrent(generation)) return;
      try {
        final reply =
            await (_probeFreshVersion?.call() ?? Future<String?>.value())
                .timeout(const Duration(seconds: 5));
        if (!_isCurrent(generation)) return;
        if (FirmwareVersionService.matchesApplicationVersion(reply, target)) {
          emit(FirmwareUpdateState.success(newVersion: target));
          return;
        }
        if (reply != null && reply.isNotEmpty) {
          reason =
              'Application version mismatch: expected $target; received $reply';
          break;
        }
      } on TimeoutException {
        reason = 'Application version request timed out';
      } catch (_) {
        reason = 'Application version unavailable';
      }
    }
    if (_isCurrent(generation)) {
      emit(
        FirmwareUpdateState.midiRecoveryRequired(
          newVersion: target,
          isWindows: false,
          verificationMessage: reason,
        ),
      );
    }
  }

  static const _bootloaderWaitDuration = Duration(seconds: 5);
  static const _bootloaderWaitTickInterval = Duration(milliseconds: 100);

  /// Send the enter-bootloader SysEx and wait for device to switch modes.
  /// nt-flash's `ERROR:` text when the firmware is written but the reset
  /// command failed (see nt-flash's MACHINE.md).
  static const _firmwareWrittenPrefix = 'Firmware written';

  /// Learned while the update is prepared, so confirming it starts the MIDI
  /// handoff without first waiting on the tool.
  bool? _flasherEntersBootloader;

  Future<void> _learnFlasherEntry() async {
    if (!_canAutoEnterBootloader || _flasherEntersBootloader != null) return;
    _flasherEntersBootloader = await _flasherCanEnterBootloader();
  }

  /// Whether the nt-flash in use can send the bootloader request itself. A
  /// tool that can't be found or asked is treated as an older release.
  Future<bool> _flasherCanEnterBootloader() async {
    try {
      return await _flashToolManager.supportsMidiBootloaderEntry();
    } catch (_) {
      return false;
    }
  }

  Future<void> _autoEnterBootloaderAndFlash(
    String firmwarePath,
    String targetVersion,
  ) async {
    final generation = ++_operationGeneration;
    emit(
      FirmwareUpdateState.enteringBootloader(
        firmwarePath: firmwarePath,
        targetVersion: targetVersion,
      ),
    );

    // A current nt-flash sends the request itself and waits for the NT to
    // re-enumerate in its bootloader, instead of a fixed wait here.
    final flasherEnters =
        _flasherEntersBootloader ?? await _flasherCanEnterBootloader();
    if (!_isCurrent(generation)) return;
    if (flasherEnters) {
      await startFlashing(requestBootloader: true);
      return;
    }

    try {
      if (_midiManager == null && _createMidiManager != null) {
        final manager = await _createMidiManager();
        if (!_isCurrent(generation)) {
          _disposeManager(manager);
          return;
        }
        _midiManager = manager;
      }
      // A bootloader command deliberately consumes even a borrowed manager.
      _ownsMidiManager = true;
      final manager = _midiManager!;
      try {
        await manager.requestEnterBootloader();
      } finally {
        // A late command completion must not release a newer retry's manager.
        if (identical(_midiManager, manager)) _releaseOwnedMidiConnection();
      }
    } catch (e) {
      if (!_isCurrent(generation)) return;
      emit(
        FirmwareUpdateState.error(
          message: 'Failed to enter bootloader: $e',
          errorType: FirmwareErrorType.bootloaderConnection,
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
        ),
      );
      return;
    }
    if (!_isCurrent(generation)) return;

    // Wait for the device to switch to bootloader mode, updating progress.
    final totalTicks =
        _bootloaderWaitDuration.inMilliseconds ~/
        _bootloaderWaitTickInterval.inMilliseconds;
    for (var tick = 1; tick <= totalTicks; tick++) {
      await Future<void>.delayed(_bootloaderWaitTickInterval);
      if (!_isCurrent(generation) ||
          state is! FirmwareUpdateStateEnteringBootloader) {
        return;
      }
      emit(
        FirmwareUpdateState.enteringBootloader(
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
          progress: tick / totalTicks,
        ),
      );
    }

    if (_isCurrent(generation) &&
        state is FirmwareUpdateStateEnteringBootloader) {
      await startFlashing();
    }
  }

  void _releaseOwnedMidiConnection() {
    if (_ownsMidiManager) _releaseMidiConnection();
  }

  void _releaseMidiConnection() {
    final manager = _midiManager;
    if (manager == null) return;
    _midiManager = null;
    _ownsMidiManager = false;
    _disposeManager(manager);
  }

  void _disposeManager(IDistingMidiManager manager) {
    try {
      final dispose = _disposeMidiManager;
      if (dispose != null) {
        dispose(manager);
      } else {
        manager.dispose();
      }
    } catch (_) {
      // The NT may disappear while its handles are being closed. The release
      // remains complete from this cubit's perspective and must not be retried.
    }
  }

  void _startMidiReacquisition(String newVersion) {
    final checkMidiDevices = _checkMidiDevices;
    if (checkMidiDevices == null) {
      // Keep direct Cubit users backwards compatible. The firmware screen
      // always supplies a fresh platform-enumeration callback.
      emit(FirmwareUpdateState.success(newVersion: newVersion));
      return;
    }

    final generation = ++_midiReacquisitionGeneration;
    emit(
      FirmwareUpdateState.verifyingMidi(
        newVersion: newVersion,
        totalAttempts: _midiPollAttempts,
      ),
    );
    unawaited(
      _pollForMidiDevices(
        newVersion: newVersion,
        generation: generation,
        checkMidiDevices: checkMidiDevices,
      ),
    );
  }

  Future<void> _pollForMidiDevices({
    required String newVersion,
    required int generation,
    required Future<bool> Function() checkMidiDevices,
  }) async {
    for (var attempt = 1; attempt <= _midiPollAttempts; attempt++) {
      await Future<void>.delayed(_midiPollInterval);
      if (_closing || isClosed || generation != _midiReacquisitionGeneration) {
        return;
      }

      var found = false;
      try {
        found = await checkMidiDevices();
      } catch (_) {
        // Enumeration can fail transiently while the NT is rebooting. Keep
        // retrying through the full timeout.
      }

      if (_closing || isClosed || generation != _midiReacquisitionGeneration) {
        return;
      }
      if (found) {
        emit(FirmwareUpdateState.success(newVersion: newVersion));
        return;
      }

      if (attempt < _midiPollAttempts) {
        emit(
          FirmwareUpdateState.verifyingMidi(
            newVersion: newVersion,
            completedAttempts: attempt,
            totalAttempts: _midiPollAttempts,
          ),
        );
      }
    }

    emit(
      FirmwareUpdateState.midiRecoveryRequired(
        newVersion: newVersion,
        isWindows: _isWindows,
      ),
    );
  }

  /// Retry the complete five-second/one-minute MIDI detection cycle.
  Future<void> checkMidiAgain() async {
    if (_closing || isClosed) return;
    if (isNative) {
      final current = state;
      if (current is FirmwareUpdateStateMidiRecoveryRequired) {
        await _verifyIpadVersion(current.newVersion, ++_operationGeneration);
      }
      return;
    }
    final currentState = state;
    final checkMidiDevices = _checkMidiDevices;
    if (currentState is! FirmwareUpdateStateMidiRecoveryRequired ||
        checkMidiDevices == null) {
      return;
    }

    final generation = ++_midiReacquisitionGeneration;
    emit(
      FirmwareUpdateState.verifyingMidi(
        newVersion: currentState.newVersion,
        totalAttempts: _midiPollAttempts,
      ),
    );
    await _pollForMidiDevices(
      newVersion: currentState.newVersion,
      generation: generation,
      checkMidiDevices: checkMidiDevices,
    );
  }

  /// Get the error type based on which stage failed
  FirmwareErrorType _getErrorTypeForStage(FlashStage? stage) {
    if (stage == null) return FirmwareErrorType.general;
    switch (stage) {
      case FlashStage.bootloader:
      case FlashStage.sdpConnect:
      case FlashStage.blCheck:
        return FirmwareErrorType.bootloaderConnection;
      case FlashStage.sdpUpload:
      case FlashStage.write:
        return FirmwareErrorType.flashWrite;
      case FlashStage.configure:
      case FlashStage.reset:
      case FlashStage.complete:
      case FlashStage.programmingComplete:
        return FirmwareErrorType.general;
    }
  }

  /// Cancel the current operation
  Future<void> cancel() async {
    if (_closing || isClosed) return;
    final generation = ++_operationGeneration;
    _midiReacquisitionGeneration++;
    final subscription = _flashSubscription;
    _flashSubscription = null;
    if (isNative) {
      _releaseOwnedMidiConnection();
    } else {
      _releaseMidiConnection();
    }
    final cleanup = _cleanupTempFiles();
    final cancellation = isNative ? _stopNative() : _flashToolBridge.cancel();
    await subscription?.cancel();
    await cancellation;
    await cleanup;
    if (!_isCurrent(generation)) return;

    final currentState = state;
    if (currentState is FirmwareUpdateStateInitial) {
      // Already in initial state, nothing to do
    } else {
      // Get the current version from any state that has it
      emit(FirmwareUpdateState.initial(currentVersion: _getCurrentVersion()));
      // Reload available versions
      await loadAvailableVersions();
    }
  }

  /// Clean up temporary files (called on success, cancel, or error dismiss)
  Future<void> cleanupAndReset() async {
    if (_closing || isClosed) return;
    final generation = ++_operationGeneration;
    _midiReacquisitionGeneration++;
    final subscription = _flashSubscription;
    _flashSubscription = null;
    _releaseOwnedMidiConnection();
    final cleanup = _cleanupTempFiles();
    await subscription?.cancel();
    await cleanup;
    if (!_isCurrent(generation)) return;
    emit(FirmwareUpdateState.initial(currentVersion: _getCurrentVersion()));
    // Reload available versions
    await loadAvailableVersions();
  }

  /// Return to bootloader instructions (from error state)
  /// Used when user needs to re-enter bootloader mode
  void returnToBootloaderInstructions() {
    if (_closing || isClosed || isNative) return;
    _operationGeneration++;
    _midiReacquisitionGeneration++;
    final currentState = state;
    String? firmwarePath;
    String? targetVersion;

    if (currentState is FirmwareUpdateStateError) {
      firmwarePath = currentState.firmwarePath;
      targetVersion = currentState.targetVersion;
    }

    // Fall back to stored values if not in error state
    firmwarePath ??= _currentFirmwarePath;
    targetVersion ??= _currentTargetVersion;

    if (firmwarePath != null && targetVersion != null) {
      emit(
        FirmwareUpdateState.waitingForBootloader(
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
          canAutoEnter: _canAutoEnterBootloader,
        ),
      );
    } else {
      // Can't return to bootloader without firmware path, reset instead
      emit(FirmwareUpdateState.initial(currentVersion: _getCurrentVersion()));
    }
  }

  /// Retry the flash process (from error state)
  /// Used when the flash failed during upload/write
  Future<void> retryFlash() async {
    if (_closing || isClosed || isNative) return;
    _operationGeneration++;
    _midiReacquisitionGeneration++;
    final currentState = state;
    String? firmwarePath;
    String? targetVersion;

    if (currentState is FirmwareUpdateStateError) {
      firmwarePath = currentState.firmwarePath;
      targetVersion = currentState.targetVersion;
    }

    // Fall back to stored values
    firmwarePath ??= _currentFirmwarePath;
    targetVersion ??= _currentTargetVersion;

    if (firmwarePath != null && targetVersion != null) {
      emit(
        FirmwareUpdateState.waitingForBootloader(
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
          canAutoEnter: _canAutoEnterBootloader,
        ),
      );
    } else {
      // Can't retry without firmware path, reset instead
      emit(FirmwareUpdateState.initial(currentVersion: _getCurrentVersion()));
    }
  }

  /// Install udev rules on Linux using pkexec for elevated privileges
  /// Called from error state when user wants to retry after failed auto-install
  Future<bool> installUdevRules() async {
    if (_closing || isClosed) return false;
    final generation = _operationGeneration;
    if (!Platform.isLinux) return false;

    final currentState = state;
    if (currentState is! FirmwareUpdateStateError ||
        currentState.errorType != FirmwareErrorType.udevMissing) {
      return false;
    }

    final installed = await _installUdevRulesInternal();
    if (!_isCurrent(generation)) return false;
    if (installed) {
      // Success - return to bootloader waiting state and retry
      final firmwarePath = currentState.firmwarePath ?? _currentFirmwarePath;
      final targetVersion = currentState.targetVersion ?? _currentTargetVersion;

      if (firmwarePath != null && targetVersion != null) {
        emit(
          FirmwareUpdateState.waitingForBootloader(
            firmwarePath: firmwarePath,
            targetVersion: targetVersion,
          ),
        );
        // Automatically retry flashing
        await startFlashing();
        return true;
      }
    }

    return false;
  }

  /// Internal helper to install udev rules using pkexec
  /// Returns true if successful, false if user cancelled or error occurred
  Future<bool> _udevRulesCurrent() async {
    final file = File(LinuxUdevRules.path);
    try {
      if (!await file.exists()) return false;
      return LinuxUdevRules.covers(await file.readAsString());
    } on FileSystemException {
      return false;
    }
  }

  Future<bool> _installUdevRulesInternal() async {
    try {
      // Create temp file with udev rules content
      final tempDir = Directory.systemTemp;
      final tempRulesFile = File('${tempDir.path}/99-disting-nt.rules');

      await tempRulesFile.writeAsString(LinuxUdevRules.content);

      // Use pkexec to install the rules with a shell script
      final result = await Process.run('pkexec', [
        'sh',
        '-c',
        'cp "${tempRulesFile.path}" ${LinuxUdevRules.path} && '
            'udevadm control --reload-rules && '
            'udevadm trigger',
      ]);

      // Clean up temp file
      try {
        await tempRulesFile.delete();
      } catch (_) {}

      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Clean up downloaded firmware files
  Future<void> _cleanupTempFiles() async {
    final path = _currentFirmwarePath;
    _currentFirmwarePath = null;
    _currentTargetVersion = null;
    final prepared = _preparedPackage;
    _preparedPackage = null;
    if (prepared != null) {
      try {
        await File(prepared.packagePath).parent.delete(recursive: true);
      } catch (_) {}
    }
    if (path != null) await _deleteTempFile(path);
  }

  Future<void> _deleteTempFile(String path) async {
    // Retain user-selected files; only remove downloaded firmware packages.
    if (!path.contains('distingNT_')) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Ignore cleanup errors.
    }
  }

  /// Get the stored current version (persists across state changes)
  String _getCurrentVersion() => _initialCurrentVersion;

  @override
  Future<void> close() async {
    final disposeServices = !_closing && _ownsServices;
    _closing = true;
    _operationGeneration++;
    _midiReacquisitionGeneration++;
    _releaseOwnedMidiConnection();
    if (disposeServices) {
      _firmwareVersionService.dispose();
      _flashToolManager.dispose();
    }
    await _stopNative();
    await _flashSubscription?.cancel();
    _flashSubscription = null;
    await _cleanupTempFiles();
    return super.close();
  }
}
