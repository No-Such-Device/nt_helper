import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/disting_app.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';
import 'package:nt_helper/services/app_update_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockUpdates extends Mock implements AppUpdateService {}

class _MockDistingCubit extends MockCubit<DistingState>
    implements DistingCubit {}

void main() {
  late _MockUpdates updates;
  late _MockDistingCubit cubit;
  late StreamController<DistingState> stateController;

  setUpAll(() {
    registerFallbackValue(DistingConnectionMode.midi);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService().init();
    updates = _MockUpdates();
    cubit = _MockDistingCubit();
    stateController = StreamController<DistingState>.broadcast();

    when(() => updates.isSupported).thenReturn(false);
    when(() => cubit.stream).thenAnswer((_) => stateController.stream);
    when(() => cubit.setConnectionMode(any())).thenReturn(null);
    when(
      () => cubit.updateBridgeSelection(
        url: any(named: 'url'),
        token: any(named: 'token'),
        selectedNtName: any(named: 'selectedNtName'),
      ),
    ).thenReturn(null);
    when(
      () => cubit.discoverBridgeNts(
        url: any(named: 'url'),
        token: any(named: 'token'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => cubit.connectToBridge(
        url: any(named: 'url'),
        token: any(named: 'token'),
        ntName: any(named: 'ntName'),
      ),
    ).thenAnswer((_) async {});
  });

  tearDown(() async {
    await stateController.close();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    DistingState initialState, {
    Size size = const Size(1200, 900),
  }) async {
    when(() => cubit.state).thenReturn(initialState);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<DistingCubit>.value(
          value: cubit,
          child: DistingPage(appUpdateService: updates),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'switching to Network Bridge shows bridge controls, disables Firmware, and connects',
    (tester) async {
      const initial = DistingState.selectDevice(
        inputDevices: [],
        outputDevices: [],
        canWorkOffline: true,
        connectionMode: DistingConnectionMode.midi,
      );
      await pumpPage(tester, initial);

      expect(
        find.text('Select MIDI input and output ports, then connect.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Network Bridge'));
      verify(() => cubit.setConnectionMode(DistingConnectionMode.ntBridge))
          .called(1);

      const bridgeReady = DistingState.selectDevice(
        inputDevices: [],
        outputDevices: [],
        canWorkOffline: true,
        connectionMode: DistingConnectionMode.ntBridge,
        bridgeUrl: 'http://127.0.0.1:3848',
        bridgeToken: 'secret',
        bridgeNts: [
          BridgeNtInfo(
            name: 'nt-0077',
            identity: '11112-0077',
            firmware: '1.21.0',
            status: BridgeNtStatus.connected,
          ),
        ],
        selectedBridgeNtName: 'nt-0077',
      );
      when(() => cubit.state).thenReturn(bridgeReady);
      stateController.add(bridgeReady);
      await tester.pump();

      expect(
        find.text('Connect to a Disting NT via NT Bridge.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('bridge-url-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('bridge-token-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('bridge-nt-dropdown')), findsOneWidget);

      final connectBtn = find.widgetWithText(FilledButton, 'Connect');
      expect(tester.widget<FilledButton>(connectBtn).onPressed, isNotNull);

      final firmwareBtn = find.widgetWithText(OutlinedButton, 'Firmware');
      if (firmwareBtn.evaluate().isNotEmpty) {
        expect(tester.widget<OutlinedButton>(firmwareBtn).onPressed, isNull);
      }

      await tester.tap(connectBtn);
      verify(
        () => cubit.connectToBridge(
          url: 'http://127.0.0.1:3848',
          token: 'secret',
          ntName: 'nt-0077',
        ),
      ).called(1);
    },
  );

  testWidgets(
    'bridge form preserves layout geometry and live semantics across idle, loading, error, discovered, and connecting states',
    (tester) async {
      const idle = DistingStateSelectDevice(
        inputDevices: [],
        outputDevices: [],
        canWorkOffline: true,
        connectionMode: DistingConnectionMode.ntBridge,
        bridgeUrl: 'http://127.0.0.1:3848',
      );
      await pumpPage(tester, idle);
      final semantics = tester.ensureSemantics();

      final urlRect = tester.getRect(
        find.byKey(const ValueKey('bridge-url-field')),
      );
      final discoverRect = tester.getRect(
        find.byKey(const ValueKey('bridge-discover-button')),
      );
      final tokenRect = tester.getRect(
        find.byKey(const ValueKey('bridge-token-field')),
      );
      final dropdownRect = tester.getRect(
        find.byKey(const ValueKey('bridge-nt-dropdown')),
      );
      final connectRect = tester.getRect(
        find.widgetWithText(FilledButton, 'Connect'),
      );

      void expectStableGeometry() {
        expect(
          tester.getRect(find.byKey(const ValueKey('bridge-url-field'))),
          urlRect,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('bridge-discover-button'))),
          discoverRect,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('bridge-token-field'))),
          tokenRect,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('bridge-nt-dropdown'))),
          dropdownRect,
        );
        expect(
          tester.getRect(find.widgetWithText(FilledButton, 'Connect')),
          connectRect,
        );
      }

      // Transition to loading
      final loading = idle.copyWith(bridgeLoading: true);
      when(() => cubit.state).thenReturn(loading);
      stateController.add(loading);
      await tester.pump();
      expectStableGeometry();

      // Transition to a long error string
      final failed = idle.copyWith(
        bridgeLoading: false,
        bridgeError: 'Authentication failed (401). Enter a valid NT Bridge bearer token configured via --token-file or NT_BRIDGE_TOKEN.',
      );
      when(() => cubit.state).thenReturn(failed);
      stateController.add(failed);
      await tester.pump();
      expectStableGeometry();

      final statusSemantics = tester.getSemantics(
        find.byKey(const ValueKey('bridge-status-text')),
      );
      expect(statusSemantics.flagsCollection.isLiveRegion, isTrue);

      // Transition to discovered NT
      final discovered = idle.copyWith(
        bridgeNts: const [
          BridgeNtInfo(
            name: 'nt-0077',
            identity: '11112-0077',
            firmware: '1.21.0',
            status: BridgeNtStatus.connected,
          ),
        ],
        selectedBridgeNtName: 'nt-0077',
      );
      when(() => cubit.state).thenReturn(discovered);
      stateController.add(discovered);
      await tester.pump();
      expectStableGeometry();

      // Transition to connecting state
      final connecting = discovered.copyWith(bridgeConnecting: true);
      when(() => cubit.state).thenReturn(connecting);
      stateController.add(connecting);
      await tester.pump();
      expectStableGeometry();
      expect(find.text('Connecting to nt-0077...'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Connect'))
            .onPressed,
        isNull,
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'phone viewport (375x812) renders both MIDI and Network Bridge modes without overflow',
    (tester) async {
      final midiInput = MidiDevice(
        'in-1',
        'disting NT',
        MidiDeviceType.serial,
        false,
      );
      final midiOutput = MidiDevice(
        'out-1',
        'disting NT',
        MidiDeviceType.serial,
        false,
      );
      final midiState = DistingStateSelectDevice(
        inputDevices: [midiInput],
        outputDevices: [midiOutput],
        selectedInputDevice: midiInput,
        selectedOutputDevice: midiOutput,
        canWorkOffline: true,
        connectionMode: DistingConnectionMode.midi,
      );
      await pumpPage(tester, midiState, size: const Size(375, 812));
      expect(tester.takeException(), isNull);
      expect(
        tester
            .getRect(find.byKey(const ValueKey('input-midi-device-dropdown')))
            .right,
        lessThanOrEqualTo(375),
      );

      final bridgeState = midiState.copyWith(
        connectionMode: DistingConnectionMode.ntBridge,
        bridgeUrl: 'http://127.0.0.1:3848',
        bridgeNts: const [
          BridgeNtInfo(
            name: 'nt-0077',
            identity: '11112-0077',
            firmware: '1.21.0',
            status: BridgeNtStatus.connected,
          ),
        ],
        selectedBridgeNtName: 'nt-0077',
      );
      when(() => cubit.state).thenReturn(bridgeState);
      stateController.add(bridgeState);
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      final urlRect = tester.getRect(
        find.byKey(const ValueKey('bridge-url-field')),
      );
      final discoverRect = tester.getRect(
        find.byKey(const ValueKey('bridge-discover-button')),
      );
      expect(urlRect.left, greaterThanOrEqualTo(0));
      expect(discoverRect.right, lessThanOrEqualTo(375));
      expect(urlRect.right, lessThanOrEqualTo(discoverRect.left));
    },
    tags: ['regression'],
  );
}
