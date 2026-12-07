import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/widgets/usb_mass_storage_mode.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockDistingMidiManager extends Mock implements IDistingMidiManager {}

const _busy = 'The SD card is in use. Wait for the file transfer to finish.';

void main() {
  late _MockDistingCubit cubit;
  late _MockDistingMidiManager manager;
  late StreamController<DistingState> stateController;
  late DistingState currentState;
  late List<String> announcements;

  DistingState synchronized(IDistingMidiManager disting) =>
      DistingState.synchronized(
        disting: disting,
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        presetName: 'Test',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      );

  void emit(DistingState state) {
    currentState = state;
    stateController.add(state);
  }

  Iterable<String> announced(String text) =>
      announcements.where((a) => a.contains('announce') && a.contains(text));

  setUp(() {
    cubit = _MockDistingCubit();
    manager = _MockDistingMidiManager();
    stateController = StreamController<DistingState>.broadcast();
    addTearDown(stateController.close);
    currentState = synchronized(manager);
    when(() => cubit.state).thenAnswer((_) => currentState);
    when(() => cubit.stream).thenAnswer((_) => stateController.stream);
    when(() => cubit.enterUsbMassStorageMode())
        .thenAnswer((_) async => manager);

    announcements = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        announcements.add(message.toString());
        return null;
      },
    );
    addTearDown(
      () => messenger.setMockDecodedMessageHandler<Object?>(
        SystemChannels.accessibility,
        null,
      ),
    );
  });

  Future<void> pumpHost(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUsbMassStorageModeFlow(context, cubit),
            child: const Text('Start'),
          ),
        ),
      ),
    ),
  );

  Future<void> start(WidgetTester tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
  }

  /// Two screen-reader activations before a frame: semantics actions bypass
  /// the pointer absorption that protects a double tap.
  void activateTwice(WidgetTester tester, String label) {
    final node = tester.getSemantics(find.text(label));
    node.owner!.performAction(node.id, SemanticsAction.tap);
    node.owner!.performAction(node.id, SemanticsAction.tap);
  }

  Future<void> confirm(WidgetTester tester) async {
    await start(tester);
    await tester.tap(find.text('Enter USB Mode'));
    await tester.pumpAndSettle();
  }

  testWidgets('the confirmation explains the mode; Cancel sends nothing', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await start(tester);

    expect(find.text(usbMassStorageConfirmationText), findsOneWidget);
    expect(
      usbMassStorageConfirmationText,
      allOf(
        contains('disconnect from nt_helper'),
        contains('appear on this computer as a drive'),
        contains('eject the drive'),
        contains('press both encoders on the module at the same time'),
        contains('nt_helper cannot end this mode for you'),
        contains('Unsaved preset changes may be lost'),
      ),
    );
    expect(
      tester
          .getSemantics(find.text(usbMassStorageTitle))
          .flagsCollection
          .isHeader,
      isTrue,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsNothing);
    verifyNever(() => cubit.enterUsbMassStorageMode());
    expect(announcements.where((a) => a.contains('announce')), isEmpty);
    semantics.dispose();
  });

  testWidgets('a second flow started while one is open does nothing', (
    tester,
  ) async {
    await pumpHost(tester);
    final context = tester.element(find.text('Start'));
    unawaited(showUsbMassStorageModeFlow(context, cubit));
    unawaited(showUsbMassStorageModeFlow(context, cubit));
    await tester.pumpAndSettle();

    expect(find.byType(UsbMassStorageConfirmationDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsNothing);

    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsOneWidget);
  });

  testWidgets('a double activation of Enter USB Mode sends once and pops '
      'once', (tester) async {
    final semantics = tester.ensureSemantics();
    await start(tester);

    activateTwice(tester, 'Enter USB Mode');
    await tester.pumpAndSettle();

    verify(() => cubit.enterUsbMassStorageMode()).called(1);
    expect(find.byType(UsbMassStorageActiveDialog), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(announced(usbMassStorageSentAnnouncement), hasLength(1));
    semantics.dispose();
  });

  testWidgets('a double activation of Close pops only the explanation', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await confirm(tester);
    expect(find.text(usbMassStorageActiveText), findsOneWidget);

    activateTwice(tester, 'Close');
    await tester.pumpAndSettle();

    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(find.text('Start'), findsOneWidget);
    verify(() => cubit.enterUsbMassStorageMode()).called(1);
    semantics.dispose();
  });

  testWidgets('a reconnect that finished before the explanation opened '
      'closes it at once', (tester) async {
    when(() => cubit.enterUsbMassStorageMode()).thenAnswer((_) async {
      currentState = synchronized(_MockDistingMidiManager());
      return manager;
    });
    await confirm(tester);

    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(announced(usbMassStorageReturnedAnnouncement), hasLength(1));
  });

  testWidgets('leaving the editor before the explanation opened closes it '
      'without claiming a reconnect', (tester) async {
    when(() => cubit.enterUsbMassStorageMode()).thenAnswer((_) async {
      currentState = const DistingState.initial();
      return manager;
    });
    await confirm(tester);

    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(announced(usbMassStorageReturnedAnnouncement), isEmpty);
  });

  testWidgets('the explanation follows the connection the command went out '
      'on, not the one shown when it was confirmed', (tester) async {
    final sentThrough = _MockDistingMidiManager();
    when(() => cubit.enterUsbMassStorageMode()).thenAnswer((_) async {
      currentState = synchronized(sentThrough);
      return sentThrough;
    });
    await confirm(tester);
    expect(find.byType(UsbMassStorageActiveDialog), findsOneWidget);

    emit(
      (currentState as DistingStateSynchronized).copyWith(
        presetName: 'Unrelated update',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageActiveDialog), findsOneWidget);
    expect(announced(usbMassStorageReturnedAnnouncement), isEmpty);

    emit(synchronized(_MockDistingMidiManager()));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(announced(usbMassStorageReturnedAnnouncement), hasLength(1));
  });

  testWidgets('a refusal is reported as an error and nothing else opens', (
    tester,
  ) async {
    when(() => cubit.enterUsbMassStorageMode()).thenThrow(
      const UsbMassStorageRefused(
        UsbMassStorageRefusalReason.sdCardBusy,
        _busy,
      ),
    );
    await confirm(tester);

    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(
      find.descendant(of: find.byType(SnackBar), matching: find.text(_busy)),
      findsOneWidget,
    );
    expect(announced(_busy), hasLength(1));
    expect(announced(usbMassStorageSentAnnouncement), isEmpty);
  });
}
