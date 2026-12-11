import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:fake_async/fake_async.dart';
import 'package:nt_helper/services/ipad_firmware_session.dart';
import '../test_helpers/ipad_firmware.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_midi_command_platform_interface/midi_port.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/cubit/firmware_update_cubit.dart';
import 'package:nt_helper/cubit/firmware_update_state.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_release.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/flash_progress.dart';
import 'package:nt_helper/models/flash_stage.dart';
import 'package:nt_helper/services/firmware_version_service.dart';
import 'package:nt_helper/services/flash_tool_bridge.dart';
import 'package:nt_helper/services/flash_tool_manager.dart';
import 'package:nt_helper/ui/firmware/firmware_error_widget.dart';

import '../test_helpers/firmware_usb_access.dart';

class MockFirmwareVersionService extends Mock
    implements FirmwareVersionService {}

class MockFlashToolManager extends Mock implements FlashToolManager {}

class MockFlashToolBridge extends Mock implements FlashToolBridge {}

class MockDistingMidiManager extends Mock implements IDistingMidiManager {}

class _UnavailableUdevFile extends Mock implements File {}

final class _UnavailableUsbAccess extends IOOverrides {
  _UnavailableUsbAccess() {
    when(() => _file.exists()).thenAnswer((_) async => false);
    // Fail before Process.run so this test can never invoke host pkexec.
    when(() => _file.writeAsString(any())).thenThrow(
      const FileSystemException('Test USB rules installation denied'),
    );
  }

  final _file = _UnavailableUdevFile();

  @override
  File createFile(String path) =>
      path == '/etc/udev/rules.d/99-disting-nt.rules' ||
          path == '${Directory.systemTemp.path}/99-disting-nt.rules'
      ? _file
      : super.createFile(path);
}

void main() {
  setUpFirmwareUsbAccess();
  group('native prepared workflow', () {
    late ControlledIpadSession native;
    late IpadPackageAcquisition acquisition;
    late MockDistingMidiManager midi;
    late MockFlashToolBridge desktop;
    FirmwareUpdateCubit? workflow;
    Future<String?> Function() probe = () async => '1.19.0';
    setUp(() {
      native = ControlledIpadSession();
      acquisition = IpadPackageAcquisition();
      midi = MockDistingMidiManager();
      desktop = MockFlashToolBridge();
      when(() => midi.requestEnterBootloader()).thenAnswer((_) async {});
      probe = () async => '1.19.0';
    });
    tearDown(() async {
      await workflow?.close();
      await native.dispose();
      acquisition.dispose();
    });
    FirmwareUpdateCubit create({
      bool demo = false,
      bool offline = false,
      String version = '1.18.0',
      bool recovery = false,
      bool portsSelected = true,
      LocalFirmwareFileReader? localReader,
    }) {
      return workflow = FirmwareUpdateCubit(
        firmwareVersionService: acquisition,
        flashToolManager: MockFlashToolManager(),
        flashToolBridge: desktop,
        currentVersion: version,
        firmwareVersion: FirmwareVersion(version),
        isDemo: demo,
        isOffline: offline,
        recoverAttachedBootloader: recovery,
        readLocalFirmwareFile: localReader,
        midiManager: midi,
        ipadSession: native,
        probeFreshVersion: portsSelected ? () => probe() : null,
        midiPollInterval: const Duration(seconds: 1),
        midiPollAttempts: 2,
      );
    }

    test(
      'attached ROM recovery requests explicit preparation and skips MIDI bootloader command',
      () async {
        final cubit = create(version: 'Unknown', recovery: true);
        await cubit.loadAvailableVersions();
        expect(cubit.isUpdateAvailable, isTrue);
        await cubit.startUpdate(ipadRelease);
        final operation = cubit.confirmAndFlash();
        await native.started.future;
        expect(native.recoveryRequested, isTrue);
        verifyNever(() => midi.requestEnterBootloader());
        verifyNever(() => midi.dispose());
        native.finish(IpadProgrammingOutcome.failed);
        await operation;
        expect(cubit.state, isA<FirmwareUpdateStateError>());
      },
    );

    test(
      'completed recovery without MIDI ports reports unverified immediately without polling',
      () async {
        final cubit = create(
          version: 'Unknown',
          recovery: true,
          portsSelected: false,
        );
        final states = <FirmwareUpdateState>[];
        final subscription = cubit.stream.listen(states.add);
        addTearDown(subscription.cancel);
        await cubit.loadAvailableVersions();
        await cubit.startUpdate(ipadRelease);
        final operation = cubit.confirmAndFlash();
        await native.started.future;
        native.finish();
        await operation;
        expect(cubit.canVerifyVersion, isFalse);
        expect(cubit.state, isA<FirmwareUpdateStateMidiRecoveryRequired>());
        expect(
          (cubit.state as FirmwareUpdateStateMidiRecoveryRequired)
              .verificationMessage,
          contains('No MIDI ports were selected'),
        );
        expect(states.whereType<FirmwareUpdateStateVerifyingMidi>(), isEmpty);
        expect(states.whereType<FirmwareUpdateStateSuccess>(), isEmpty);
      },
    );

    test(
      'iPad local beta selection retains validated bytes and starts the same native provider',
      () async {
        final cubit = create(
          recovery: true,
          version: 'Unknown',
          localReader: (_) async => ipadPackageBytes(),
        );
        await cubit.loadAvailableVersions();
        await cubit.useLocalFile('/files/distingNT_1.20.0beta2.zip');
        expect(cubit.state, isA<FirmwareUpdateStateWaitingForBootloader>());
        expect(cubit.preparedPackage!.version, '1.20.0beta2');
        expect(acquisition.downloads, 0);
        final operation = cubit.confirmAndFlash();
        await native.started.future;
        expect(native.loader, ipadImage());
        expect(native.application, ipadImage(application: true));
        native.finish(IpadProgrammingOutcome.failed);
        await operation;
        verifyNever(() => desktop.flash(any()));
        verifyNever(() => midi.requestEnterBootloader());
      },
    );

    test(
      'unversioned local programming never waits for or claims a matching version',
      () async {
        final cubit = create(
          recovery: true,
          version: 'Unknown',
          localReader: (_) async => ipadPackageBytes(),
        );
        await cubit.loadAvailableVersions();
        await cubit.useLocalFile('/files/firmware.zip');
        final operation = cubit.confirmAndFlash();
        await native.started.future;
        native.finish();
        await operation;
        expect(cubit.state, isA<FirmwareUpdateStateMidiRecoveryRequired>());
        expect(
          (cubit.state as FirmwareUpdateStateMidiRecoveryRequired)
              .verificationMessage,
          contains('local file has no version'),
        );
      },
    );

    test(
      'local beta completes only after fresh v-prefixed version with build timestamp matches',
      () {
        final cubit = create(
          recovery: true,
          version: 'Unknown',
          localReader: (_) async => ipadPackageBytes(),
        );
        probe = () async => 'v1.20.0beta\nOct 30 2026 14:04:12';
        fakeAsync((time) {
          unawaited(cubit.loadAvailableVersions());
          time.flushMicrotasks();
          unawaited(cubit.useLocalFile('/files/distingNT_v1.20.0beta.zip'));
          time.flushMicrotasks();
          unawaited(cubit.confirmAndFlash());
          time.flushMicrotasks();
          expect(native.starts, 1);
          native.finish();
          time.flushMicrotasks();
          expect(cubit.state, isA<FirmwareUpdateStateVerifyingMidi>());
          time.elapse(const Duration(seconds: 1));
          time.flushMicrotasks();
          expect(cubit.state, isA<FirmwareUpdateStateSuccess>());
          expect(
            (cubit.state as FirmwareUpdateStateSuccess).newVersion,
            '1.20.0beta',
          );
        });
      },
    );

    for (final fixture in invalidIpadPackages().entries) {
      test(
        '${fixture.key} cannot enter bootloader release MIDI or start native writes',
        () async {
          acquisition.bytes = fixture.value;
          final cubit = create();
          await cubit.loadAvailableVersions();
          await cubit.startUpdate(ipadRelease);
          expect(cubit.state, isA<FirmwareUpdateStateError>());
          verifyNever(() => midi.requestEnterBootloader());
          verifyNever(() => midi.dispose());
          expect(native.prepares, 0);
          expect(native.starts, 0);
        },
      );
    }
    for (final guard in ['demo', 'offline', 'unsupported', 'unknown']) {
      test('$guard capability cannot acquire or start iPad update', () async {
        if (guard == 'unsupported') native.supported = false;
        final cubit = create(
          demo: guard == 'demo',
          offline: guard == 'offline',
          version: guard == 'unknown' ? 'unknown 1.18.0' : '1.18.0',
        );
        await cubit.loadAvailableVersions();
        await cubit.startUpdate(ipadRelease);
        expect(cubit.isUpdateAvailable, isFalse);
        expect(acquisition.downloads, 0);
        expect(native.prepares, 0);
        verifyNever(() => midi.requestEnterBootloader());
      });
    }
    test(
      'consent pairs retained target and bytes and only fresh matching version completes once',
      () {
        final cubit = create();
        late Completer<String?> versions;
        probe = () => versions.future;
        final states = <FirmwareUpdateState>[];
        final subscription = cubit.stream.listen(states.add);
        addTearDown(subscription.cancel);
        fakeAsync((time) {
          versions = Completer<String?>();
          unawaited(cubit.loadAvailableVersions());
          time.flushMicrotasks();
          unawaited(cubit.startUpdate(ipadRelease));
          time.flushMicrotasks();
          expect(native.prepares, 0);
          expect(native.starts, 0);
          final prepared = cubit.preparedPackage!;
          acquisition.bytes = [
            0,
          ]; // The acquired source is no longer the target.
          unawaited(cubit.confirmAndFlash());
          time.flushMicrotasks();
          unawaited(cubit.confirmAndFlash());
          unawaited(cubit.startUpdate(ipadRelease));
          time.flushMicrotasks();
          expect(native.starts, 1);
          expect(native.loader, prepared.loader);
          expect(native.application, prepared.application);
          verify(() => midi.requestEnterBootloader()).called(1);
          verify(() => midi.dispose()).called(1);
          native.phase(IpadProgrammingPhase.writingApplication);
          native.phase(IpadProgrammingPhase.failed, sessionId: 'stale');
          expect(cubit.state, isA<FirmwareUpdateStateFlashing>());
          native.finish();
          time.flushMicrotasks();
          expect(
            cubit.state,
            isA<FirmwareUpdateStateVerifyingMidi>(),
            reason:
                'closes ${native.closes}, complete ${native.result.isCompleted}, microtasks ${time.microtaskCount}',
          );
          expect(states.whereType<FirmwareUpdateStateSuccess>(), isEmpty);
          time.elapse(const Duration(seconds: 1));
          expect(cubit.state, isA<FirmwareUpdateStateVerifyingMidi>());
          versions.complete('v1.19.0\nOct 21 2026');
          time.flushMicrotasks();
          native.phase(IpadProgrammingPhase.programmed);
          unawaited(cubit.checkMidiAgain());
          time.flushMicrotasks();
          expect(states.whereType<FirmwareUpdateStateSuccess>(), hasLength(1));
          expect(
            states.whereType<FirmwareUpdateStateFlashing>().any(
              (s) => s.progress.stage == FlashStage.programmingComplete,
            ),
            isTrue,
          );
          expect(cubit.preparedPackage, same(prepared));
          expect(native.starts, 1);
          verifyNever(() => desktop.flash(any()));
        });
      },
    );
    for (final reply in <String?>[
      null,
      '',
      '1.18.0',
      'loader 1.19.0',
      '1.19.0beta',
    ]) {
      test(
        'ports with ${reply ?? 'no version'} remain unverified and recheck never reflashes',
        () {
          final cubit = create();
          probe = () async => reply;
          fakeAsync((time) {
            unawaited(cubit.loadAvailableVersions());
            time.flushMicrotasks();
            unawaited(cubit.startUpdate(ipadRelease));
            time.flushMicrotasks();
            unawaited(cubit.confirmAndFlash());
            time.flushMicrotasks();
            native.finish();
            time.flushMicrotasks();
            time.elapse(const Duration(seconds: 2));
            expect(cubit.state, isA<FirmwareUpdateStateMidiRecoveryRequired>());
            expect(
              (cubit.state as FirmwareUpdateStateMidiRecoveryRequired)
                  .verificationMessage,
              contains(
                reply == null || reply.isEmpty ? 'unavailable' : 'mismatch',
              ),
            );
            probe = () async => '1.19.0';
            unawaited(cubit.checkMidiAgain());
            time.flushMicrotasks();
            time.elapse(const Duration(seconds: 1));
            expect(cubit.state, isA<FirmwareUpdateStateSuccess>());
            expect(native.starts, 1);
            verify(() => midi.requestEnterBootloader()).called(1);
          });
        },
      );
    }
    for (final interruption in [
      'lifecycle',
      'cancel',
      'native failure',
      'native event error',
      'native event closed',
      'bootloader timeout',
      'programming timeout',
      'ambiguous prepare',
    ]) {
      test(
        '$interruption terminates without late success or destructive retry',
        () {
          final cubit = create();
          if (interruption == 'ambiguous prepare') {
            native.prepareError = StateError('Ambiguous devices');
          }
          fakeAsync((time) {
            unawaited(cubit.loadAvailableVersions());
            time.flushMicrotasks();
            unawaited(cubit.startUpdate(ipadRelease));
            time.flushMicrotasks();
            if (interruption == 'bootloader timeout') {
              when(
                () => midi.requestEnterBootloader(),
              ).thenAnswer((_) => Completer<void>().future);
            }
            unawaited(cubit.confirmAndFlash());
            time.flushMicrotasks();
            if (interruption == 'native event error') {
              native.controller.addError(StateError('Lost native events'));
            }
            if (interruption == 'native event closed') {
              unawaited(native.controller.close());
            }
            if (interruption == 'bootloader timeout') {
              time.elapse(const Duration(seconds: 5));
            }
            if (interruption == 'lifecycle') unawaited(cubit.interrupt());
            if (interruption == 'cancel') unawaited(cubit.cancel());
            if (interruption == 'native failure') {
              native.finish(IpadProgrammingOutcome.failed);
            }
            if (interruption == 'programming timeout') {
              time.elapse(const Duration(minutes: 3));
            }
            time.flushMicrotasks();
            if (!native.result.isCompleted) native.finish();
            if (!native.controller.isClosed) {
              native.phase(IpadProgrammingPhase.programmed);
            }
            time.flushMicrotasks();
            time.elapse(const Duration(seconds: 10));
            expect(cubit.state, isNot(isA<FirmwareUpdateStateSuccess>()));
            unawaited(cubit.retryFlash());
            unawaited(cubit.confirmAndFlash());
            time.flushMicrotasks();
            expect(
              native.starts,
              ['ambiguous prepare', 'bootloader timeout'].contains(interruption)
                  ? 0
                  : 1,
            );
            if (interruption == 'ambiguous prepare') {
              verifyNever(() => midi.requestEnterBootloader());
              verifyNever(() => midi.dispose());
            }
          });
        },
      );
    }
    test(
      'late preparation after interruption cannot send bootloader or native start',
      () {
        final cubit = create();
        native.preparation = Completer<String>();
        fakeAsync((time) {
          unawaited(cubit.loadAvailableVersions());
          time.flushMicrotasks();
          unawaited(cubit.startUpdate(ipadRelease));
          time.flushMicrotasks();
          unawaited(cubit.confirmAndFlash());
          time.flushMicrotasks();
          unawaited(cubit.interrupt());
          time.flushMicrotasks();
          native.preparation!.complete('late');
          time.flushMicrotasks();
          expect(native.starts, 0);
          verifyNever(() => midi.requestEnterBootloader());
          expect(native.closes, greaterThan(0));
        });
      },
    );
  });
  late MockFirmwareVersionService mockFirmwareVersionService;
  late MockFlashToolManager mockFlashToolManager;
  late MockFlashToolBridge mockFlashToolBridge;

  setUpAll(() {
    registerFallbackValue(<String>[]);
    registerFallbackValue(
      FirmwareRelease(
        version: '0.0.0',
        releaseDate: DateTime(2024),
        changelog: [],
        downloadUrl: '',
      ),
    );
  });

  setUp(() {
    mockFirmwareVersionService = MockFirmwareVersionService();
    mockFlashToolManager = MockFlashToolManager();
    mockFlashToolBridge = MockFlashToolBridge();
  });

  FirmwareUpdateCubit createCubit({
    String currentVersion = '1.11.0',
    bool isDemo = false,
    bool isOffline = false,
    FirmwareVersion? firmwareVersion,
    IDistingMidiManager? midiManager,
    Future<IDistingMidiManager> Function()? createMidiManager,
    void Function(IDistingMidiManager)? disposeMidiManager,
    Future<bool> Function()? checkMidiDevices,
    Duration midiPollInterval = const Duration(seconds: 5),
    int midiPollAttempts = 12,
    bool? isWindowsOverride,
    bool ownsServices = false,
    int bootloaderSysExId = 0,
  }) {
    return FirmwareUpdateCubit(
      firmwareVersionService: mockFirmwareVersionService,
      flashToolManager: mockFlashToolManager,
      flashToolBridge: mockFlashToolBridge,
      currentVersion: currentVersion,
      isDemo: isDemo,
      isOffline: isOffline,
      firmwareVersion: firmwareVersion,
      midiManager: midiManager,
      createMidiManager: createMidiManager,
      disposeMidiManager: disposeMidiManager,
      checkMidiDevices: checkMidiDevices,
      midiPollInterval: midiPollInterval,
      midiPollAttempts: midiPollAttempts,
      isWindowsOverride: isWindowsOverride,
      ownsServices: ownsServices,
      bootloaderSysExId: bootloaderSysExId,
    );
  }

  group('FirmwareUpdateCubit', () {
    test(
      'initial state is FirmwareUpdateState.initial with current version',
      () {
        final cubit = createCubit(currentVersion: '1.11.0');

        expect(cubit.state, isA<FirmwareUpdateStateInitial>());
        expect(
          (cubit.state as FirmwareUpdateStateInitial).currentVersion,
          '1.11.0',
        );
        expect(
          (cubit.state as FirmwareUpdateStateInitial).availableVersions,
          isNull,
        );
        expect(
          (cubit.state as FirmwareUpdateStateInitial).isLoadingVersions,
          false,
        );

        cubit.close();
      },
    );

    test('isUpdateAvailable returns false in demo mode', () {
      final cubit = createCubit(isDemo: true);
      expect(cubit.isUpdateAvailable, false);
      cubit.close();
    });

    test('isUpdateAvailable returns false in offline mode', () {
      final cubit = createCubit(isOffline: true);
      expect(cubit.isUpdateAvailable, false);
      cubit.close();
    });

    group('loadAvailableVersions', () {
      final testVersions = [
        FirmwareRelease(
          version: '1.12.0',
          releaseDate: DateTime(2024, 1, 15),
          changelog: ['New feature A', 'Bug fix B'],
          downloadUrl: 'https://example.com/firmware.zip',
        ),
        FirmwareRelease(
          version: '1.11.5',
          releaseDate: DateTime(2024, 1, 10),
          changelog: ['Bug fix'],
          downloadUrl: 'https://example.com/firmware-old.zip',
        ),
      ];

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits loading then loaded with versions on success',
        build: () {
          when(
            () => mockFirmwareVersionService.fetchAvailableVersions(),
          ).thenAnswer((_) async => testVersions);
          return createCubit();
        },
        act: (cubit) => cubit.loadAvailableVersions(),
        expect: () => [
          isA<FirmwareUpdateStateInitial>().having(
            (s) => s.isLoadingVersions,
            'isLoadingVersions',
            true,
          ),
          isA<FirmwareUpdateStateInitial>()
              .having((s) => s.isLoadingVersions, 'isLoadingVersions', false)
              .having(
                (s) => s.availableVersions?.length,
                'availableVersions.length',
                2,
              ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits loading then error on failure',
        build: () {
          when(
            () => mockFirmwareVersionService.fetchAvailableVersions(),
          ).thenThrow(Exception('Network error'));
          return createCubit();
        },
        act: (cubit) => cubit.loadAvailableVersions(),
        expect: () => [
          isA<FirmwareUpdateStateInitial>().having(
            (s) => s.isLoadingVersions,
            'isLoadingVersions',
            true,
          ),
          isA<FirmwareUpdateStateInitial>()
              .having((s) => s.isLoadingVersions, 'isLoadingVersions', false)
              .having((s) => s.fetchError, 'fetchError', isNotNull),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'does nothing in demo mode',
        build: () => createCubit(isDemo: true),
        act: (cubit) => cubit.loadAvailableVersions(),
        expect: () => [],
      );
    });

    group('startUpdate', () {
      final testVersion = FirmwareRelease(
        version: '1.12.0',
        releaseDate: DateTime(2024, 1, 15),
        changelog: ['New feature'],
        downloadUrl: 'https://example.com/firmware.zip',
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when in demo mode',
        build: () => createCubit(isDemo: true),
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            contains('demo mode'),
          ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when in offline mode',
        build: () => createCubit(isOffline: true),
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            contains('offline mode'),
          ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits downloading progress then waitingForBootloader on success',
        build: () {
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((invocation) async {
            // Simulate progress callback
            final onProgress =
                invocation.namedArguments[#onProgress] as Function(double)?;
            onProgress?.call(0.5);
            onProgress?.call(1.0);
            return '/tmp/firmware.zip';
          });
          return createCubit();
        },
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateDownloading>()
              .having((s) => s.version, 'version', testVersion)
              .having((s) => s.progress, 'progress', 0),
          isA<FirmwareUpdateStateDownloading>().having(
            (s) => s.progress,
            'progress',
            0.5,
          ),
          isA<FirmwareUpdateStateDownloading>().having(
            (s) => s.progress,
            'progress',
            1.0,
          ),
          isA<FirmwareUpdateStateWaitingForBootloader>()
              .having(
                (s) => s.firmwarePath,
                'firmwarePath',
                '/tmp/firmware.zip',
              )
              .having((s) => s.targetVersion, 'targetVersion', '1.12.0'),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error on download failure',
        build: () {
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenThrow(const FirmwareDownloadException('Network error'));
          return createCubit();
        },
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateDownloading>(),
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            'Network error',
          ),
        ],
      );
    });

    group('startFlashing', () {
      if (Platform.isLinux) {
        blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
          'missing USB rules block flashing when installation fails',
          build: () => createCubit(),
          seed: () => const FirmwareUpdateState.waitingForBootloader(
            firmwarePath: '/tmp/firmware.zip',
            targetVersion: '1.12.0',
          ),
          act: (cubit) => IOOverrides.runWithIOOverrides(
            () => cubit.startFlashing(),
            _UnavailableUsbAccess(),
          ),
          expect: () => [
            isA<FirmwareUpdateStateError>()
                .having(
                  (s) => s.errorType,
                  'errorType',
                  FirmwareErrorType.udevMissing,
                )
                .having(
                  (s) => s.firmwarePath,
                  'firmwarePath',
                  '/tmp/firmware.zip',
                )
                .having((s) => s.targetVersion, 'targetVersion', '1.12.0'),
          ],
          verify: (_) {
            verifyNever(() => mockFlashToolManager.getToolPath());
            verifyNever(() => mockFlashToolBridge.flash(any()));
          },
          tags: ['regression'],
        );
      }

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'does nothing if not in waitingForBootloader state',
        build: () => createCubit(),
        act: (cubit) => cubit.startFlashing(),
        expect: () => [],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits flashing states and success on completion',
        build: () {
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer(
            (_) => Stream.fromIterable([
              const FlashProgress(
                stage: FlashStage.sdpConnect,
                percent: 0,
                message: 'Connecting...',
              ),
              const FlashProgress(
                stage: FlashStage.sdpUpload,
                percent: 50,
                message: 'Uploading...',
              ),
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            ]),
          );
          return createCubit();
        },
        seed: () => const FirmwareUpdateState.waitingForBootloader(
          firmwarePath: '/tmp/firmware.zip',
          targetVersion: '1.12.0',
        ),
        act: (cubit) => cubit.startFlashing(),
        expect: () => [
          // Initial flashing state
          isA<FirmwareUpdateStateFlashing>().having(
            (s) => s.progress.stage,
            'stage',
            FlashStage.sdpConnect,
          ),
          // From stream updates
          isA<FirmwareUpdateStateFlashing>().having(
            (s) => s.progress.stage,
            'stage',
            FlashStage.sdpConnect,
          ),
          isA<FirmwareUpdateStateFlashing>().having(
            (s) => s.progress.stage,
            'stage',
            FlashStage.sdpUpload,
          ),
          isA<FirmwareUpdateStateSuccess>().having(
            (s) => s.newVersion,
            'newVersion',
            '1.12.0',
          ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when flash process reports error',
        build: () {
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer(
            (_) => Stream.fromIterable([
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 0,
                message: 'Device not found',
                isError: true,
              ),
            ]),
          );
          return createCubit();
        },
        seed: () => const FirmwareUpdateState.waitingForBootloader(
          firmwarePath: '/tmp/firmware.zip',
          targetVersion: '1.12.0',
        ),
        act: (cubit) => cubit.startFlashing(),
        expect: () => [
          isA<FirmwareUpdateStateFlashing>(),
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            'Device not found',
          ),
        ],
      );
    });

    group('cancel', () {
      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'resets to initial state when cancelled',
        build: () {
          when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});
          return createCubit(currentVersion: '1.11.0');
        },
        seed: () => FirmwareUpdateState.downloading(
          version: FirmwareRelease(
            version: '1.12.0',
            releaseDate: DateTime(2024, 1, 15),
            changelog: const [],
            downloadUrl: 'https://example.com/firmware.zip',
          ),
          progress: 0.5,
        ),
        act: (cubit) => cubit.cancel(),
        verify: (cubit) {
          // First emitted state should be initial, then version loading kicks in
          expect(cubit.state, isA<FirmwareUpdateStateInitial>());
        },
      );
    });

    group('useLocalFile', () {
      late Directory tempDir;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('firmware_test_');
      });

      tearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      Future<String> createValidFirmwareZip() async {
        final archive = Archive();
        // Expert Sleepers firmware uses disting_NT.bin in bootable_images/
        archive.addFile(
          ArchiveFile('bootable_images/disting_NT.bin', 4, [
            0x00,
            0x01,
            0x02,
            0x03,
          ]),
        );
        final zipData = ZipEncoder().encode(archive);
        final zipFile = File('${tempDir.path}/valid_firmware.zip');
        await zipFile.writeAsBytes(zipData);
        return zipFile.path;
      }

      Future<String> createInvalidZip() async {
        final zipFile = File('${tempDir.path}/invalid.zip');
        await zipFile.writeAsBytes([0x00, 0x01, 0x02, 0x03]);
        return zipFile.path;
      }

      Future<String> createZipWithoutFirmware() async {
        final archive = Archive();
        archive.addFile(
          ArchiveFile('readme.txt', 5, [0x48, 0x65, 0x6C, 0x6C, 0x6F]),
        );
        final zipData = ZipEncoder().encode(archive);
        final zipFile = File('${tempDir.path}/no_firmware.zip');
        await zipFile.writeAsBytes(zipData);
        return zipFile.path;
      }

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when in demo mode',
        build: () => createCubit(isDemo: true),
        act: (cubit) => cubit.useLocalFile('/some/path.zip'),
        expect: () => [
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            'Firmware updates not available',
          ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when in offline mode',
        build: () => createCubit(isOffline: true),
        act: (cubit) => cubit.useLocalFile('/some/path.zip'),
        expect: () => [
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            'Firmware updates not available',
          ),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'emits error when file does not exist',
        build: () => createCubit(),
        act: (cubit) => cubit.useLocalFile('/nonexistent/path.zip'),
        expect: () => [
          isA<FirmwareUpdateStateError>().having(
            (s) => s.message,
            'message',
            'Selected file does not exist',
          ),
        ],
      );

      test('emits error for corrupt/invalid ZIP data', () async {
        final invalidZipPath = await createInvalidZip();
        final cubit = createCubit();

        await cubit.useLocalFile(invalidZipPath);

        // Invalid ZIP data results in empty archive error from ZipDecoder
        expect(cubit.state, isA<FirmwareUpdateStateError>());
        expect(
          (cubit.state as FirmwareUpdateStateError).message,
          'Selected ZIP archive is empty',
        );

        await cubit.close();
      });

      test('emits error for ZIP without firmware binary', () async {
        final noFirmwareZipPath = await createZipWithoutFirmware();
        final cubit = createCubit();

        await cubit.useLocalFile(noFirmwareZipPath);

        expect(cubit.state, isA<FirmwareUpdateStateError>());
        expect(
          (cubit.state as FirmwareUpdateStateError).message,
          'ZIP does not contain expected firmware file (disting_NT.bin)',
        );

        await cubit.close();
      });

      test('transitions to waitingForBootloader with valid ZIP', () async {
        final validZipPath = await createValidFirmwareZip();
        final cubit = createCubit();

        await cubit.useLocalFile(validZipPath);

        expect(cubit.state, isA<FirmwareUpdateStateWaitingForBootloader>());
        final state = cubit.state as FirmwareUpdateStateWaitingForBootloader;
        expect(state.firmwarePath, validZipPath);
        expect(state.targetVersion, 'local');

        await cubit.close();
      });
    });

    group('cleanupAndReset', () {
      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'resets to initial state from error state',
        build: () {
          when(
            () => mockFirmwareVersionService.fetchAvailableVersions(),
          ).thenAnswer((_) async => []);
          return createCubit(currentVersion: '1.11.0');
        },
        seed: () => const FirmwareUpdateState.error(message: 'Some error'),
        act: (cubit) => cubit.cleanupAndReset(),
        expect: () => [
          isA<FirmwareUpdateStateInitial>(),
          isA<FirmwareUpdateStateInitial>().having(
            (s) => s.isLoadingVersions,
            'isLoadingVersions',
            true,
          ),
          isA<FirmwareUpdateStateInitial>()
              .having((s) => s.isLoadingVersions, 'isLoadingVersions', false)
              .having((s) => s.availableVersions, 'availableVersions', []),
        ],
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'preserves currentVersion when resetting from any state',
        build: () {
          when(
            () => mockFirmwareVersionService.fetchAvailableVersions(),
          ).thenAnswer((_) async => []);
          return createCubit(currentVersion: '1.11.0');
        },
        seed: () => const FirmwareUpdateState.flashing(
          targetVersion: '1.12.0',
          progress: FlashProgress(
            stage: FlashStage.sdpUpload,
            percent: 50,
            message: 'Uploading...',
          ),
        ),
        act: (cubit) => cubit.cleanupAndReset(),
        expect: () => [
          isA<FirmwareUpdateStateInitial>().having(
            (s) => s.currentVersion,
            'currentVersion',
            '1.11.0',
          ),
          isA<FirmwareUpdateStateInitial>()
              .having((s) => s.isLoadingVersions, 'isLoadingVersions', true)
              .having((s) => s.currentVersion, 'currentVersion', '1.11.0'),
          isA<FirmwareUpdateStateInitial>()
              .having((s) => s.isLoadingVersions, 'isLoadingVersions', false)
              .having((s) => s.currentVersion, 'currentVersion', '1.11.0'),
        ],
      );
    });

    group('auto-bootloader (firmware >= 1.15)', () {
      late MockDistingMidiManager mockMidiManager;

      setUp(() {
        mockMidiManager = MockDistingMidiManager();
        when(
          () => mockMidiManager.requestEnterBootloader(),
        ).thenAnswer((_) async {});
      });

      final testVersion = FirmwareRelease(
        version: '1.16.0',
        releaseDate: DateTime(2024, 6, 1),
        changelog: ['Bootloader SysEx support'],
        downloadUrl: 'https://example.com/firmware.zip',
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'firmware >= 1.15 shows waitingForBootloader with canAutoEnter, then confirmAndFlash enters bootloader',
        build: () {
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((invocation) async {
            return '/tmp/firmware.zip';
          });
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer(
            (_) => Stream.fromIterable([
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            ]),
          );
          return createCubit(
            currentVersion: '1.15.0',
            firmwareVersion: FirmwareVersion('1.15.0'),
            midiManager: mockMidiManager,
          );
        },
        act: (cubit) async {
          await cubit.startUpdate(testVersion);
          await cubit.confirmAndFlash();
        },
        expect: () => [
          isA<FirmwareUpdateStateDownloading>(),
          isA<FirmwareUpdateStateWaitingForBootloader>()
              .having(
                (s) => s.firmwarePath,
                'firmwarePath',
                '/tmp/firmware.zip',
              )
              .having((s) => s.targetVersion, 'targetVersion', '1.16.0')
              .having((s) => s.canAutoEnter, 'canAutoEnter', true),
          // First enteringBootloader with progress 0
          isA<FirmwareUpdateStateEnteringBootloader>()
              .having(
                (s) => s.firmwarePath,
                'firmwarePath',
                '/tmp/firmware.zip',
              )
              .having((s) => s.targetVersion, 'targetVersion', '1.16.0')
              .having((s) => s.progress, 'progress', 0.0),
          // 50 progress ticks (0.02 to 1.0) - match them all
          for (var i = 1; i <= 50; i++)
            isA<FirmwareUpdateStateEnteringBootloader>().having(
              (s) => s.progress,
              'progress',
              i / 50,
            ),
          isA<FirmwareUpdateStateFlashing>(),
          isA<FirmwareUpdateStateSuccess>(),
        ],
        verify: (_) {
          verify(() => mockMidiManager.requestEnterBootloader()).called(1);
        },
      );

      test(
        'releases the MIDI manager after bootloader entry and before flashing',
        () async {
          final events = <String>[];

          when(() => mockMidiManager.requestEnterBootloader()).thenAnswer((
            _,
          ) async {
            events.add('bootloader');
          });
          when(() => mockMidiManager.dispose()).thenAnswer((_) {
            events.add('release');
          });
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer((_) {
            events.add('flash');
            return Stream.fromIterable([
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            ]);
          });

          final cubit = createCubit(
            currentVersion: '1.15.0',
            firmwareVersion: FirmwareVersion('1.15.0'),
            midiManager: mockMidiManager,
          );
          addTearDown(cubit.close);

          await cubit.startUpdate(testVersion);
          await cubit.confirmAndFlash();

          expect(events, ['bootloader', 'release', 'flash']);
        },
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'firmware < 1.15 still shows waitingForBootloader',
        build: () {
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          return createCubit(
            currentVersion: '1.14.0',
            firmwareVersion: FirmwareVersion('1.14.0'),
            midiManager: mockMidiManager,
          );
        },
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateDownloading>(),
          isA<FirmwareUpdateStateWaitingForBootloader>()
              .having(
                (s) => s.firmwarePath,
                'firmwarePath',
                '/tmp/firmware.zip',
              )
              .having((s) => s.targetVersion, 'targetVersion', '1.16.0')
              .having((s) => s.canAutoEnter, 'canAutoEnter', false),
        ],
        verify: (_) {
          verifyNever(() => mockMidiManager.requestEnterBootloader());
        },
      );

      blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
        'no midiManager falls back to waitingForBootloader even on 1.15+',
        build: () {
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          return createCubit(
            currentVersion: '1.15.0',
            firmwareVersion: FirmwareVersion('1.15.0'),
          );
        },
        act: (cubit) => cubit.startUpdate(testVersion),
        expect: () => [
          isA<FirmwareUpdateStateDownloading>(),
          isA<FirmwareUpdateStateWaitingForBootloader>(),
        ],
        tags: ['regression'],
      );
    });

    group('post-flash MIDI reacquisition', () {
      Future<FirmwareUpdateCubit> launchSuccessfulFlash({
        required Future<bool> Function() checkMidiDevices,
        int attempts = 12,
        bool isWindows = false,
      }) async {
        when(
          () => mockFirmwareVersionService.downloadFirmware(
            any(),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((_) async => '/tmp/firmware.zip');
        when(
          () => mockFlashToolManager.getToolPath(),
        ).thenAnswer((_) async => '/path/to/tool');
        when(() => mockFlashToolBridge.flash(any())).thenAnswer(
          (_) => Stream.value(
            const FlashProgress(
              stage: FlashStage.complete,
              percent: 100,
              message: 'Done',
            ),
          ),
        );

        final cubit = createCubit(
          checkMidiDevices: checkMidiDevices,
          midiPollInterval: Duration.zero,
          midiPollAttempts: attempts,
          isWindowsOverride: isWindows,
        );
        final release = FirmwareRelease(
          version: '1.16.0',
          releaseDate: DateTime(2026),
          changelog: const [],
          downloadUrl: 'https://example.com/firmware.zip',
        );
        await cubit.startUpdate(release);
        await cubit.confirmAndFlash();
        return cubit;
      }

      Future<T> waitForState<T extends FirmwareUpdateState>(
        FirmwareUpdateCubit cubit,
      ) async {
        if (cubit.state is T) return cubit.state as T;
        return cubit.stream.where((state) => state is T).cast<T>().first;
      }

      for (final returningAttempt in [1, 6, 12]) {
        test(
          'succeeds when both endpoints return on check $returningAttempt',
          () async {
            var checks = 0;
            final cubit = await launchSuccessfulFlash(
              checkMidiDevices: () async => ++checks >= returningAttempt,
            );
            addTearDown(cubit.close);

            await waitForState<FirmwareUpdateStateSuccess>(cubit);

            expect(checks, returningAttempt);
          },
        );
      }

      test(
        'stays in verification until a later complete endpoint check succeeds',
        () async {
          final firstCheckObserved = Completer<void>();
          final allowCompleteEndpoints = Completer<void>();
          var checks = 0;
          final cubit = await launchSuccessfulFlash(
            checkMidiDevices: () async {
              checks++;
              if (checks == 1) {
                firstCheckObserved.complete();
                return false;
              }
              await allowCompleteEndpoints.future;
              return true;
            },
            attempts: 2,
          );
          addTearDown(cubit.close);

          await firstCheckObserved.future;
          await Future<void>.delayed(Duration.zero);

          expect(
            cubit.state,
            isA<FirmwareUpdateStateVerifyingMidi>().having(
              (state) => state.completedAttempts,
              'completedAttempts',
              1,
            ),
          );
          expect(cubit.state, isNot(isA<FirmwareUpdateStateSuccess>()));

          allowCompleteEndpoints.complete();
          await waitForState<FirmwareUpdateStateSuccess>(cubit);

          expect(checks, 2);
        },
      );

      for (final platform in const [
        ('Windows', true),
        ('macOS', false),
        ('Linux', false),
      ]) {
        test(
          'uses the same successful detection cycle on ${platform.$1}',
          () async {
            var checks = 0;
            final cubit = await launchSuccessfulFlash(
              checkMidiDevices: () async => ++checks == 3,
              isWindows: platform.$2,
            );
            addTearDown(cubit.close);

            await waitForState<FirmwareUpdateStateSuccess>(cubit);

            expect(checks, 3);
          },
        );
      }

      test(
        'continues after enumeration exceptions and times out',
        () async {
          var checks = 0;
          final cubit = await launchSuccessfulFlash(
            checkMidiDevices: () async {
              checks++;
              throw StateError('enumeration failed');
            },
            attempts: 4,
            isWindows: true,
          );
          addTearDown(cubit.close);

          final recovery =
              await waitForState<FirmwareUpdateStateMidiRecoveryRequired>(
                cubit,
              );

          expect(checks, 4);
          expect(recovery.isWindows, isTrue);
          expect(recovery.newVersion, '1.16.0');
        },
        tags: ['regression'],
      );

      test('Check Again repeats the full cycle and exits on success', () async {
        var checks = 0;
        var recovered = false;
        final cubit = await launchSuccessfulFlash(
          checkMidiDevices: () async {
            checks++;
            return recovered;
          },
          attempts: 2,
        );
        addTearDown(cubit.close);
        await waitForState<FirmwareUpdateStateMidiRecoveryRequired>(cubit);

        recovered = true;
        await cubit.checkMidiAgain();

        expect(cubit.state, isA<FirmwareUpdateStateSuccess>());
        expect(checks, 3);
      });
    });

    test('only route-owned firmware services close, exactly once', () async {
      final borrowed = createCubit();
      await borrowed.close();
      verifyNever(() => mockFirmwareVersionService.dispose());
      verifyNever(() => mockFlashToolManager.dispose());
      final owned = createCubit(ownsServices: true);
      await owned.close();
      await owned.close();
      verify(() => mockFirmwareVersionService.dispose()).called(1);
      verify(() => mockFlashToolManager.dispose()).called(1);
    });

    group('asynchronous route lifetime', () {
      final release = FirmwareRelease(
        version: '1.16.0',
        releaseDate: DateTime(2026),
        changelog: const [],
        downloadUrl: 'https://example.com/firmware.zip',
      );

      setUp(() {
        when(
          () => mockFirmwareVersionService.fetchAvailableVersions(),
        ).thenAnswer((_) async => []);
        when(
          () => mockFirmwareVersionService.downloadFirmware(
            any(),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((_) async => '/tmp/firmware.zip');
        when(
          () => mockFlashToolManager.getToolPath(),
        ).thenAnswer((_) async => '/path/to/tool');
        when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});
      });

      for (final fail in [false, true]) {
        test(
          'late version fetch after close is harmless (failure: $fail)',
          () async {
            final fetch = Completer<List<FirmwareRelease>>();
            final manager = MockDistingMidiManager();
            var releases = 0;
            when(
              () => mockFirmwareVersionService.fetchAvailableVersions(),
            ).thenAnswer((_) => fetch.future);
            final cubit = createCubit(
              midiManager: manager,
              disposeMidiManager: (_) => releases++,
            );
            final states = <FirmwareUpdateState>[];
            final subscription = cubit.stream.listen(states.add);
            final loading = cubit.loadAvailableVersions();
            await cubit.close();
            if (fail) {
              fetch.completeError(StateError('late network error'));
            } else {
              fetch.complete([release]);
            }
            await loading;
            expect(states, [
              isA<FirmwareUpdateStateInitial>().having(
                (s) => s.isLoadingVersions,
                'loading',
                true,
              ),
            ]);
            expect(releases, 0);
            await subscription.cancel();
          },
          tags: ['regression'],
        );
      }

      test(
        'failed lazy acquisition and bootloader request clean up and can retry',
        () async {
          final manager = MockDistingMidiManager();
          var acquisitions = 0;
          var releases = 0;
          when(
            () => manager.requestEnterBootloader(),
          ).thenThrow(StateError('bootloader unavailable'));
          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.15.0'),
            createMidiManager: () async {
              if (++acquisitions == 1) throw StateError('cannot connect');
              return manager;
            },
            disposeMidiManager: (_) => releases++,
          );
          await cubit.startUpdate(release);
          await cubit.confirmAndFlash();
          expect(cubit.state, isA<FirmwareUpdateStateError>());
          expect(releases, 0);
          await cubit.retryFlash();
          await cubit.confirmAndFlash();
          expect(cubit.state, isA<FirmwareUpdateStateError>());
          expect(releases, 1);
          await cubit.cancel();
          await cubit.close();
          expect(acquisitions, 2);
          expect(releases, 1);
          verifyNever(() => mockFlashToolBridge.flash(any()));
        },
        tags: ['regression'],
      );

      for (final cancel in [false, true]) {
        test(
          'late lazy acquisition is released after ${cancel ? 'cancel' : 'close'}',
          () async {
            final acquisition = Completer<IDistingMidiManager>();
            final manager = MockDistingMidiManager();
            var releases = 0;
            final cubit = createCubit(
              firmwareVersion: FirmwareVersion('1.15.0'),
              createMidiManager: () => acquisition.future,
              disposeMidiManager: (_) => releases++,
            );
            await cubit.startUpdate(release);
            final confirmation = cubit.confirmAndFlash();
            if (cancel) {
              await cubit.cancel();
            } else {
              await cubit.close();
            }
            final retainedState = cubit.state;
            acquisition.complete(manager);
            await confirmation;
            expect(cubit.state, same(retainedState));
            expect(releases, 1);
            verifyNever(() => manager.requestEnterBootloader());
            verifyNever(() => mockFlashToolBridge.flash(any()));
            if (cancel) await cubit.close();
            expect(releases, 1);
          },
        );
      }

      test(
        'late bootloader completion cannot release a newer retry manager',
        () async {
          final first = MockDistingMidiManager();
          final second = MockDistingMidiManager();
          final firstCommand = Completer<void>();
          final secondCommand = Completer<void>();
          when(
            () => first.requestEnterBootloader(),
          ).thenAnswer((_) => firstCommand.future);
          when(
            () => second.requestEnterBootloader(),
          ).thenAnswer((_) => secondCommand.future);
          final released = <IDistingMidiManager>[];
          var attempts = 0;
          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.15.0'),
            createMidiManager: () async => ++attempts == 1 ? first : second,
            disposeMidiManager: released.add,
          );
          await cubit.startUpdate(release);
          final oldOperation = cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          await cubit.cancel();
          expect(released, [first]);
          await cubit.startUpdate(release);
          final retry = cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          firstCommand.complete();
          await oldOperation;
          expect(released, [first]);
          expect(cubit.state, isA<FirmwareUpdateStateEnteringBootloader>());
          await cubit.close();
          secondCommand.completeError(StateError('late bootloader failure'));
          await retry;
          expect(released, [first, second]);
          verifyNever(() => mockFlashToolBridge.flash(any()));
        },
        tags: ['regression'],
      );

      test(
        'late acquisition cannot replace a current retry manager',
        () async {
          final late = MockDistingMidiManager();
          final current = MockDistingMidiManager();
          final acquisition = Completer<IDistingMidiManager>();
          final command = Completer<void>();
          when(
            () => current.requestEnterBootloader(),
          ).thenAnswer((_) => command.future);
          final released = <IDistingMidiManager>[];
          var attempts = 0;
          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.15.0'),
            createMidiManager: () =>
                ++attempts == 1 ? acquisition.future : Future.value(current),
            disposeMidiManager: released.add,
          );
          await cubit.startUpdate(release);
          final oldOperation = cubit.confirmAndFlash();
          await cubit.cancel();
          await cubit.startUpdate(release);
          final retry = cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          acquisition.complete(late);
          await oldOperation;
          expect(released, [late]);
          verifyNever(() => late.requestEnterBootloader());
          await cubit.close();
          command.complete();
          await retry;
          expect(released, [late, current]);
        },
        tags: ['regression'],
      );

      test(
        'close during tool preparation neither launches nor consumes borrowed transport',
        () async {
          final prepared = Completer<String>();
          final manager = MockDistingMidiManager();
          var releases = 0;
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) => prepared.future);
          final cubit = createCubit(
            midiManager: manager,
            disposeMidiManager: (_) => releases++,
          );
          await cubit.startUpdate(release);
          final flash = cubit.confirmAndFlash();
          await cubit.close();
          prepared.complete('/path/to/tool');
          await flash;
          expect(releases, 0);
          verifyNever(() => mockFlashToolBridge.flash(any()));
        },
        tags: ['regression'],
      );

      for (final cancel in [false, true]) {
        test(
          'late reacquisition is invalidated after ${cancel ? 'cancel' : 'close'}',
          () async {
            final detection = Completer<bool>();
            final detectionStarted = Completer<void>();
            var checks = 0;
            final progress = StreamController<FlashProgress>();
            when(
              () => mockFlashToolBridge.flash(any()),
            ).thenAnswer((_) => progress.stream);
            final cubit = createCubit(
              checkMidiDevices: () {
                checks++;
                detectionStarted.complete();
                return detection.future;
              },
              midiPollInterval: Duration.zero,
              midiPollAttempts: 1,
            );
            await cubit.startUpdate(release);
            await cubit.confirmAndFlash();
            progress.add(
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            );
            await detectionStarted.future;
            expect(checks, 1);
            expect(cubit.state, isA<FirmwareUpdateStateVerifyingMidi>());
            if (cancel) {
              await cubit.cancel();
            } else {
              await cubit.close();
            }
            final retainedState = cubit.state;
            detection.complete(true);
            await Future<void>.delayed(Duration.zero);
            expect(cubit.state, same(retainedState));
            expect(checks, 1);
            expect(progress.hasListener, isFalse);
            if (cancel) await cubit.close();
            await progress.close();
          },
          tags: ['regression'],
        );
      }

      for (final action in ['close', 'cancel', 'reset']) {
        test(
          '$action cleans the flash subscription and downloaded file',
          () async {
            final directory = await Directory.systemTemp.createTemp(
              'firmware-lifetime-',
            );
            final file = File('${directory.path}/distingNT_test.zip');
            await file.writeAsBytes([1, 2, 3]);
            addTearDown(() => directory.delete(recursive: true));
            var subscriptionCancellations = 0;
            final progress = StreamController<FlashProgress>(
              onCancel: () => subscriptionCancellations++,
            );
            when(
              () => mockFirmwareVersionService.downloadFirmware(
                any(),
                onProgress: any(named: 'onProgress'),
              ),
            ).thenAnswer((_) async => file.path);
            when(
              () => mockFlashToolBridge.flash(any()),
            ).thenAnswer((_) => progress.stream);
            final cubit = createCubit();
            await cubit.startUpdate(release);
            await cubit.confirmAndFlash();
            if (action == 'close') {
              await cubit.close();
            } else if (action == 'cancel') {
              await cubit.cancel();
              await cubit.close();
            } else {
              progress.addError(StateError('flash failure'));
              await Future<void>.delayed(Duration.zero);
              expect(cubit.state, isA<FirmwareUpdateStateError>());
              await cubit.cleanupAndReset();
              await cubit.close();
            }
            expect(await file.exists(), isFalse);
            expect(subscriptionCancellations, 1);
            await progress.close();
          },
        );
      }

      test(
        'download finishing after close removes its late temporary file',
        () async {
          final directory = await Directory.systemTemp.createTemp(
            'firmware-late-',
          );
          final file = File('${directory.path}/distingNT_late.zip');
          await file.writeAsBytes([1]);
          addTearDown(() => directory.delete(recursive: true));
          final download = Completer<String>();
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) => download.future);
          final cubit = createCubit();
          final operation = cubit.startUpdate(release);
          await cubit.close();
          download.complete(file.path);
          await operation;
          expect(await file.exists(), isFalse);
          expect(cubit.state, isA<FirmwareUpdateStateDownloading>());
        },
        tags: ['regression'],
      );
    });

    group('MIDI release lifecycle', () {
      test(
        'manual flow releases once before launch, cancel, and close',
        () async {
          final manager = MockDistingMidiManager();
          final events = <String>[];
          var releases = 0;
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer((_) {
            events.add('flash');
            return Stream.value(
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            );
          });
          when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});
          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.14.0'),
            midiManager: manager,
            disposeMidiManager: (_) {
              releases++;
              events.add('release');
            },
          );
          final release = FirmwareRelease(
            version: '1.16.0',
            releaseDate: DateTime(2026),
            changelog: const [],
            downloadUrl: 'https://example.com/firmware.zip',
          );

          await cubit.startUpdate(release);
          await cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          await cubit.cancel();
          await cubit.close();

          expect(events.take(2), ['release', 'flash']);
          expect(releases, 1);
        },
      );

      test(
        'lazy managers are reacquired and released once per flash attempt',
        () async {
          final firstManager = MockDistingMidiManager();
          final secondManager = MockDistingMidiManager();
          final managers = <IDistingMidiManager>[firstManager, secondManager];
          final events = <String>[];
          var managerIndex = 0;
          var flashCalls = 0;

          for (final manager in managers) {
            when(() => manager.requestEnterBootloader()).thenAnswer((_) async {
              events.add('bootloader-${managers.indexOf(manager) + 1}');
            });
          }
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer((_) {
            flashCalls++;
            events.add('flash-$flashCalls');
            return Stream.value(
              const FlashProgress(
                stage: FlashStage.write,
                percent: 50,
                message: 'Write failed',
                isError: true,
              ),
            );
          });
          when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});

          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.15.0'),
            createMidiManager: () async {
              final next = managers[managerIndex++];
              events.add('create-$managerIndex');
              return next;
            },
            disposeMidiManager: (manager) {
              events.add('release-${managers.indexOf(manager) + 1}');
            },
          );
          final release = FirmwareRelease(
            version: '1.16.0',
            releaseDate: DateTime(2026),
            changelog: const [],
            downloadUrl: 'https://example.com/firmware.zip',
          );

          await cubit.startUpdate(release);
          await cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          expect(cubit.state, isA<FirmwareUpdateStateError>());

          await cubit.retryFlash();
          await cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          await cubit.cancel();
          await cubit.close();

          expect(events, [
            'create-1',
            'bootloader-1',
            'release-1',
            'flash-1',
            'create-2',
            'bootloader-2',
            'release-2',
            'flash-2',
          ]);
          expect(managerIndex, 2);
          expect(flashCalls, 2);
        },
        tags: ['regression'],
      );

      test(
        'cancellation and disposal release an unflashed manager once',
        () async {
          final manager = MockDistingMidiManager();
          var releases = 0;
          when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});
          final cubit = createCubit(
            midiManager: manager,
            disposeMidiManager: (_) => releases++,
          );

          await cubit.cancel();
          await cubit.close();

          expect(releases, 1);
        },
      );

      test(
        'a flash retry does not release the manager a second time',
        () async {
          final manager = MockDistingMidiManager();
          var releases = 0;
          var flashCalls = 0;
          when(
            () => mockFirmwareVersionService.downloadFirmware(
              any(),
              onProgress: any(named: 'onProgress'),
            ),
          ).thenAnswer((_) async => '/tmp/firmware.zip');
          when(
            () => mockFlashToolManager.getToolPath(),
          ).thenAnswer((_) async => '/path/to/tool');
          when(() => mockFlashToolBridge.flash(any())).thenAnswer((_) {
            flashCalls++;
            if (flashCalls == 1) {
              return Stream.value(
                const FlashProgress(
                  stage: FlashStage.write,
                  percent: 50,
                  message: 'Write failed',
                  isError: true,
                ),
              );
            }
            return Stream.value(
              const FlashProgress(
                stage: FlashStage.complete,
                percent: 100,
                message: 'Done',
              ),
            );
          });
          final cubit = createCubit(
            firmwareVersion: FirmwareVersion('1.14.0'),
            midiManager: manager,
            disposeMidiManager: (_) => releases++,
          );
          final release = FirmwareRelease(
            version: '1.16.0',
            releaseDate: DateTime(2026),
            changelog: const [],
            downloadUrl: 'https://example.com/firmware.zip',
          );

          await cubit.startUpdate(release);
          await cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          expect(cubit.state, isA<FirmwareUpdateStateError>());

          await cubit.retryFlash();
          await cubit.confirmAndFlash();
          await Future<void>.delayed(Duration.zero);
          await cubit.close();

          expect(flashCalls, 2);
          expect(releases, 1);
        },
        tags: ['regression'],
      );
    });
  });

  group('nt-flash bootloader entry', () {
    late MockDistingMidiManager midi;
    late List<List<String>> flashArguments;
    late List<FlashProgress> flashOutput;

    const firmwarePath = '/tmp/firmware.zip';
    const targetVersion = '1.21.0';

    setUp(() {
      midi = MockDistingMidiManager();
      when(() => midi.requestEnterBootloader()).thenAnswer((_) async {});
      flashArguments = [];
      flashOutput = const [
        FlashProgress(stage: FlashStage.write, percent: 50, message: ''),
        FlashProgress(stage: FlashStage.complete, percent: 100, message: ''),
      ];
      when(() => mockFlashToolManager.getToolPath())
          .thenAnswer((_) async => '/path/to/tool');
      when(
        () => mockFlashToolBridge.flash(
          any(),
          bootloaderArguments: any(named: 'bootloaderArguments'),
        ),
      ).thenAnswer((invocation) {
        flashArguments.add(
          invocation.namedArguments[#bootloaderArguments] as List<String>,
        );
        return Stream.fromIterable(flashOutput);
      });
    });

    void toolSupportsMidiEntry(bool supported) =>
        when(() => mockFlashToolManager.supportsMidiBootloaderEntry())
            .thenAnswer((_) async => supported);

    FirmwareUpdateState waiting({required bool canAutoEnter}) =>
        FirmwareUpdateState.waitingForBootloader(
          firmwarePath: firmwarePath,
          targetVersion: targetVersion,
          canAutoEnter: canAutoEnter,
        );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'a current nt-flash sends the request with the NT\'s SysEx ID; '
      'NT Helper sends none and skips its fixed wait',
      setUp: () => toolSupportsMidiEntry(true),
      build: () => createCubit(
        currentVersion: '1.20.0',
        firmwareVersion: FirmwareVersion('1.20.0'),
        midiManager: midi,
        bootloaderSysExId: 3,
      ),
      seed: () => waiting(canAutoEnter: true),
      act: (cubit) => cubit.confirmAndFlash(),
      expect: () => [
        isA<FirmwareUpdateStateEnteringBootloader>(),
        isA<FirmwareUpdateStateFlashing>().having(
          (s) => s.progress.stage,
          'stage',
          FlashStage.bootloader,
        ),
        isA<FirmwareUpdateStateFlashing>().having(
          (s) => s.progress.stage,
          'stage',
          FlashStage.write,
        ),
        isA<FirmwareUpdateStateSuccess>(),
      ],
      verify: (_) {
        verifyNever(() => midi.requestEnterBootloader());
        // The flasher needs the port, so NT Helper lets go of it first.
        verify(() => midi.dispose()).called(1);
        expect(flashArguments, [
          ['--sysex-id', '3'],
        ]);
      },
    );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'a manual bootloader entry tells a current nt-flash never to send one',
      setUp: () => toolSupportsMidiEntry(true),
      build: () => createCubit(),
      seed: () => waiting(canAutoEnter: false),
      act: (cubit) => cubit.confirmAndFlash(),
      expect: () => [
        isA<FirmwareUpdateStateFlashing>().having(
          (s) => s.progress.stage,
          'stage',
          FlashStage.sdpConnect,
        ),
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateSuccess>(),
      ],
      verify: (_) => expect(flashArguments, [
        ['--no-auto-bootloader'],
      ]),
    );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'an older nt-flash gets no new options, and NT Helper sends the request',
      setUp: () => toolSupportsMidiEntry(false),
      build: () => createCubit(
        currentVersion: '1.20.0',
        firmwareVersion: FirmwareVersion('1.20.0'),
        midiManager: midi,
        bootloaderSysExId: 3,
      ),
      seed: () => waiting(canAutoEnter: true),
      act: (cubit) => cubit.confirmAndFlash(),
      wait: const Duration(seconds: 6),
      skip: 51, // enteringBootloader and its 50 ticks of the fixed wait
      expect: () => [
        isA<FirmwareUpdateStateFlashing>().having(
          (s) => s.progress.stage,
          'stage',
          FlashStage.sdpConnect,
        ),
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateSuccess>(),
      ],
      verify: (_) {
        verify(() => midi.requestEnterBootloader()).called(1);
        expect(flashArguments, [<String>[]]);
      },
    );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'a tool that cannot be asked is treated as an older nt-flash',
      setUp: () =>
          when(() => mockFlashToolManager.supportsMidiBootloaderEntry())
              .thenThrow(const ProcessException('nt-flash', ['--help'])),
      build: () => createCubit(),
      seed: () => waiting(canAutoEnter: false),
      act: (cubit) => cubit.confirmAndFlash(),
      expect: () => [
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateSuccess>(),
      ],
      verify: (_) => expect(flashArguments, [<String>[]]),
    );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'written firmware with an unconfirmed reset checks MIDI instead of '
      'offering a reflash',
      setUp: () {
        toolSupportsMidiEntry(true);
        flashOutput = const [
          FlashProgress(stage: FlashStage.reset, percent: 95, message: ''),
          FlashProgress(
            stage: FlashStage.complete,
            percent: 0,
            message:
                'Firmware written, but the reset command failed. If '
                'application MIDI is absent, power-cycle the module; do not '
                'reflash.',
            isError: true,
          ),
        ];
      },
      build: () => createCubit(),
      seed: () => waiting(canAutoEnter: false),
      act: (cubit) => cubit.confirmAndFlash(),
      expect: () => [
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateFlashing>().having(
          (s) => s.progress.stage,
          'stage',
          FlashStage.reset,
        ),
        // No MIDI check is wired up here, so reacquisition reports success.
        isA<FirmwareUpdateStateSuccess>(),
      ],
    );

    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'a failed bootloader request is reported as a bootloader failure',
      setUp: () {
        toolSupportsMidiEntry(true);
        flashOutput = const [
          FlashProgress(stage: FlashStage.bootloader, percent: 2, message: ''),
          FlashProgress(
            stage: FlashStage.complete,
            percent: 0,
            message: 'no ALSA MIDI port matching "disting NT"',
            isError: true,
          ),
        ];
      },
      build: () => createCubit(
        currentVersion: '1.20.0',
        firmwareVersion: FirmwareVersion('1.20.0'),
        midiManager: midi,
      ),
      seed: () => waiting(canAutoEnter: true),
      act: (cubit) => cubit.confirmAndFlash(),
      expect: () => [
        isA<FirmwareUpdateStateEnteringBootloader>(),
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateFlashing>(),
        isA<FirmwareUpdateStateError>()
            .having(
              (s) => s.errorType,
              'errorType',
              FirmwareErrorType.bootloaderConnection,
            )
            .having((s) => s.failedStage, 'failedStage', FlashStage.bootloader),
      ],
    );
  });

  group('firmware MIDI endpoint matching', () {
    MidiDevice device({
      required String name,
      required bool input,
      required bool output,
    }) {
      final device = MidiDevice(name, name, MidiDeviceType.serial, false);
      if (input) device.inputPorts.add(MidiPort(0, MidiPortType.IN));
      if (output) device.outputPorts.add(MidiPort(0, MidiPortType.OUT));
      return device;
    }

    test(
      'requires expected input and output with their respective directions',
      () {
        final input = device(name: 'Disting NT', input: true, output: false);
        final output = device(name: 'Disting NT', input: false, output: true);

        expect(
          firmwareMidiEndpointsAvailable(
            [input, output],
            'disting nt',
            'DISTING NT',
          ),
          isTrue,
        );
        expect(
          firmwareMidiEndpointsAvailable([input], 'Disting NT', 'Disting NT'),
          isFalse,
        );
        expect(
          firmwareMidiEndpointsAvailable([output], 'Disting NT', 'Disting NT'),
          isFalse,
        );
      },
    );

    test('uses Disting fallback only when an expected name is unavailable', () {
      final both = device(
        name: 'Expert Sleepers Disting NT',
        input: true,
        output: true,
      );

      expect(firmwareMidiEndpointsAvailable([both], null, null), isTrue);
      expect(
        firmwareMidiEndpointsAvailable([both], 'Old NT Name', 'Old NT Name'),
        isFalse,
      );
    });
  });

  group('FirmwareUpdateState', () {
    test('initial state equality', () {
      const a = FirmwareUpdateState.initial(currentVersion: '1.0.0');
      const b = FirmwareUpdateState.initial(currentVersion: '1.0.0');
      const c = FirmwareUpdateState.initial(currentVersion: '1.1.0');

      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('downloading state equality', () {
      final version = FirmwareRelease(
        version: '1.12.0',
        releaseDate: DateTime(2024, 1, 15),
        changelog: const [],
        downloadUrl: 'https://example.com/firmware.zip',
      );

      final a = FirmwareUpdateState.downloading(
        version: version,
        progress: 0.5,
      );
      final b = FirmwareUpdateState.downloading(
        version: version,
        progress: 0.5,
      );
      final c = FirmwareUpdateState.downloading(
        version: version,
        progress: 0.7,
      );

      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('error state equality', () {
      const a = FirmwareUpdateState.error(message: 'Error A');
      const b = FirmwareUpdateState.error(message: 'Error A');
      const c = FirmwareUpdateState.error(message: 'Error B');

      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });

    test('when method handles all states', () {
      const initialState = FirmwareUpdateState.initial(currentVersion: '1.0.0');
      final downloadingState = FirmwareUpdateState.downloading(
        version: FirmwareRelease(
          version: '1.12.0',
          releaseDate: DateTime(2024, 1, 15),
          changelog: const [],
          downloadUrl: 'https://example.com/firmware.zip',
        ),
        progress: 0.5,
      );
      const waitingState = FirmwareUpdateState.waitingForBootloader(
        firmwarePath: '/path',
        targetVersion: '1.12.0',
      );
      const flashingState = FirmwareUpdateState.flashing(
        targetVersion: '1.12.0',
        progress: FlashProgress(
          stage: FlashStage.sdpConnect,
          percent: 0,
          message: '',
        ),
      );
      const successState = FirmwareUpdateState.success(newVersion: '1.12.0');
      const errorState = FirmwareUpdateState.error(message: 'Error');

      expect(
        initialState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'initial',
      );

      expect(
        downloadingState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'downloading',
      );

      expect(
        waitingState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'waiting',
      );

      expect(
        flashingState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'flashing',
      );

      expect(
        successState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'success',
      );

      expect(
        errorState.when(
          initial: (_, _, _, _) => 'initial',
          downloading: (_, _) => 'downloading',
          waitingForBootloader: (_, _, _) => 'waiting',
          enteringBootloader: (_, _, _) => 'entering',
          flashing: (_, _) => 'flashing',
          verifyingMidi: (_, _, _, _) => 'verifying',
          midiRecoveryRequired: (_, _, _) => 'recovery',
          success: (_) => 'success',
          error: (_, _, _, _, _) => 'error',
        ),
        'error',
      );
    });
  });

  group('getActionButtonText', () {
    test('returns correct text for each FlashStage', () {
      expect(getActionButtonText(null), 'Try Again');
      expect(
        getActionButtonText(FlashStage.sdpConnect),
        'Re-enter Bootloader Mode',
      );
      expect(
        getActionButtonText(FlashStage.blCheck),
        'Re-enter Bootloader Mode',
      );
      expect(getActionButtonText(FlashStage.sdpUpload), 'Retry Update');
      expect(getActionButtonText(FlashStage.write), 'Retry Update');
      expect(getActionButtonText(FlashStage.configure), 'Try Again');
      expect(getActionButtonText(FlashStage.reset), 'Try Again');
      expect(getActionButtonText(FlashStage.complete), 'Try Again');
    });
  });

  group('FirmwareErrorType', () {});

  group('Recovery methods', () {
    blocTest<FirmwareUpdateCubit, FirmwareUpdateState>(
      'returnToBootloaderInstructions returns to waiting state from error',
      build: () {
        when(() => mockFlashToolBridge.cancel()).thenAnswer((_) async {});
        return createCubit();
      },
      seed: () => const FirmwareUpdateState.error(
        message: 'Device not found',
        errorType: FirmwareErrorType.bootloaderConnection,
        failedStage: FlashStage.sdpConnect,
        firmwarePath: '/tmp/firmware.zip',
        targetVersion: '1.12.0',
      ),
      act: (cubit) => cubit.returnToBootloaderInstructions(),
      expect: () => [
        isA<FirmwareUpdateStateWaitingForBootloader>()
            .having((s) => s.firmwarePath, 'firmwarePath', '/tmp/firmware.zip')
            .having((s) => s.targetVersion, 'targetVersion', '1.12.0'),
      ],
    );
  });
}
