import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/widgets/routing/bus_names_dialog.dart';

class _Cubit extends Mock implements DistingCubit {}

class _Manager extends Mock implements IDistingMidiManager {}

const _extended = DeviceIoProfile.distingExtended;

List<String> _names(DeviceIoProfile layout, Map<int, String> custom) => [
  for (final bus in layout.buses)
    custom[bus] ?? layout.defaultLabelForBus(bus)!,
];

class _Harness {
  _Harness({
    this.layout = _extended,
    Map<int, String> custom = const {},
    bool namesRead = true,
  }) {
    _state = _stateFor(custom, namesRead: namesRead);
    when(() => cubit.state).thenAnswer((_) => _state);
    when(() => cubit.stream).thenAnswer((_) => states.stream);
  }

  final DeviceIoProfile layout;
  final cubit = _Cubit();
  final manager = _Manager();
  final states = StreamController<DistingState>.broadcast();
  late DistingState _state;

  DistingState _stateFor(Map<int, String> custom, {bool namesRead = true}) =>
      DistingState.synchronized(
        disting: manager,
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        deviceIoProfile: namesRead
            ? layout.withBusNames(_names(layout, custom))
            : layout,
        presetName: 'Drums',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      );

  void goOffline() {
    _state = (_state as DistingStateSynchronized).copyWith(offline: true);
    states.add(_state);
  }

  void emit(DistingState state) {
    _state = state;
    states.add(state);
  }

  DistingState synced({Map<int, String> custom = const {}}) =>
      _stateFor(custom);

  DeviceIoProfile get profile =>
      (_state as DistingStateSynchronized).deviceIoProfile;

  /// What the cubit does after a read-back: emit, then return the result.
  BusNameEditApplied deviceStores(Map<int, String> custom, List<int> buses) {
    _state = _stateFor(custom);
    states.add(_state);
    return BusNameEditApplied(profile: profile, buses: buses, written: true);
  }
}

List<Object?> _announcements = [];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _announcements = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (
          message,
        ) async {
          _announcements.add((message as Map)['data']?['message']);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(
          SystemChannels.accessibility,
          null,
        );
  });

  Future<void> showEditor(WidgetTester tester, _Harness harness) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<DistingCubit>.value(
            value: harness.cubit,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => BusNamesDialog.show(context, harness.cubit),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  final list = find
      .descendant(
        of: find.byKey(const ValueKey('bus-names-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  Finder field(String bus) => find.byKey(ValueKey('bus-name-field-$bus'));
  Finder reset(String bus) => find.byKey(ValueKey('bus-name-reset-$bus'));
  Finder row(int bus) => find.byKey(ValueKey('bus-name-row-$bus'));
  String textOf(WidgetTester tester, String bus) =>
      tester.widget<TextField>(field(bus)).controller!.text;
  bool enabled(WidgetTester tester, Finder button) =>
      tester.widget<IconButton>(button).onPressed != null;

  testWidgets('groups buses by the profile\'s own counts, lazily', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = _Harness(
      layout: DeviceIoProfile.tryCreate(
        inputBusCount: 2,
        outputBusCount: 3,
        auxBusCount: 4,
      )!,
    );
    await showEditor(tester, harness);

    for (final title in ['Inputs', 'Outputs', 'Aux']) {
      final node = tester.getSemantics(find.text(title));
      expect(node.flagsCollection.isHeader, isTrue, reason: title);
    }
    expect(find.bySemanticsLabel('Bus names'), findsOneWidget);
    for (final label in [
      'Input 1',
      'Input 2',
      'Output 1',
      'Output 3',
      'Aux 1',
      'Aux 4',
    ]) {
      expect(field(label), findsOneWidget, reason: label);
      expect(find.bySemanticsLabel('Name for $label'), findsOneWidget);
    }
    expect(field('Input 3'), findsNothing);
    expect(field('Aux 5'), findsNothing);
    semantics.dispose();
  });

  testWidgets('64 buses are built lazily and scroll into view', (tester) async {
    final harness = _Harness();
    await showEditor(tester, harness);

    expect(row(1), findsOneWidget);
    expect(row(64), findsNothing);
    await tester.scrollUntilVisible(row(64), 500, scrollable: list);
    expect(row(64), findsOneWidget);
    expect(row(1), findsNothing);
  });

  testWidgets('submitting sends once and shows what the module stored', (
    tester,
  ) async {
    final harness = _Harness();
    when(() => harness.cubit.renameBus(21, 'Kick   '))
        .thenAnswer((_) async => harness.deviceStores({21: 'Kick'}, [21]));
    await showEditor(tester, harness);
    await tester.scrollUntilVisible(field('Aux 1'), 300, scrollable: list);

    await tester.enterText(field('Aux 1'), 'Kick   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    verify(() => harness.cubit.renameBus(21, 'Kick   ')).called(1);
    expect(textOf(tester, 'Aux 1'), 'Kick');
    expect(_announcements, contains('Aux 1 renamed Kick'));
    expect(
      tester.widget<TextField>(field('Aux 1')).focusNode!.hasFocus,
      isTrue,
    );
    expect(enabled(tester, reset('Aux 1')), isTrue);

    // Losing focus afterwards does not send it again.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    verifyNever(() => harness.cubit.renameBus(any(), any()));
  });

  testWidgets('leaving an edited field sends it; an unchanged one does not', (
    tester,
  ) async {
    final harness = _Harness(custom: {1: 'Mic'});
    when(
      () => harness.cubit.renameBus(2, 'Line'),
    ).thenAnswer((_) async => harness.deviceStores({1: 'Mic', 2: 'Line'}, [2]));
    await showEditor(tester, harness);

    await tester.tap(field('Input 1'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    verifyNever(() => harness.cubit.renameBus(any(), any()));
    expect(
      tester.widget<TextField>(field('Input 2')).focusNode!.hasFocus,
      isTrue,
    );

    await tester.enterText(field('Input 2'), 'Line');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    verify(() => harness.cubit.renameBus(2, 'Line')).called(1);
    expect(textOf(tester, 'Input 2'), 'Line');
    expect(_announcements, contains('Input 2 renamed Line'));
  });

  testWidgets('reset is in place for every row, enabled when customised', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final harness = _Harness(custom: {1: 'Mic'});
    when(() => harness.cubit.resetBusName(1))
        .thenAnswer((_) async => harness.deviceStores({}, [1]));
    await showEditor(tester, harness);

    expect(enabled(tester, reset('Input 1')), isTrue);
    expect(enabled(tester, reset('Input 2')), isFalse);
    expect(find.byTooltip('Reset Input 1 name'), findsOneWidget);
    final before = tester.getRect(reset('Input 2'));

    await tester.tap(reset('Input 1'));
    await tester.pump();

    verify(() => harness.cubit.resetBusName(1)).called(1);
    expect(textOf(tester, 'Input 1'), '');
    expect(enabled(tester, reset('Input 1')), isFalse);
    expect(tester.getRect(reset('Input 2')), before);
    expect(_announcements, contains('Input 1 name reset'));
    expect(
      tester.widget<TextField>(field('Input 1')).focusNode!.hasFocus,
      isTrue,
      reason: 'focus moves to the field when its reset button disables',
    );
    semantics.dispose();
  });

  testWidgets('reset all asks first and is disabled when nothing is custom', (
    tester,
  ) async {
    final harness = _Harness(custom: {1: 'Mic', 21: 'Kick'});
    when(() => harness.cubit.resetAllBusNames())
        .thenAnswer((_) async => harness.deviceStores({}, [1, 21]));
    await showEditor(tester, harness);
    final resetAll = find.byKey(const ValueKey('bus-names-reset-all'));

    await tester.tap(resetAll);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reset all bus names?'), findsOneWidget);
    expect(
      find.text('2 buses will show their default names again.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    verifyNever(() => harness.cubit.resetAllBusNames());
    expect(textOf(tester, 'Input 1'), 'Mic');

    await tester.tap(resetAll);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, 'Reset all'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    verify(() => harness.cubit.resetAllBusNames()).called(1);
    expect(textOf(tester, 'Input 1'), '');
    expect(_announcements, contains('All bus names reset'));
    expect(tester.widget<TextButton>(resetAll).onPressed, isNull);
  });

  testWidgets('pending and error states keep every row and control still', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final harness = _Harness();
    final reply = Completer<BusNameEditResult>();
    when(() => harness.cubit.renameBus(1, 'Mic'))
        .thenAnswer((_) => reply.future);
    await showEditor(tester, harness);

    Map<String, Rect> geometry() => {
      for (final label in ['Input 1', 'Input 2'])
        for (final (part, finder) in [
          (
            'row',
            find
                .ancestor(of: field(label), matching: find.byType(SizedBox))
                .first,
          ),
          ('field', field(label)),
          ('reset', reset(label)),
        ])
          '$label $part': tester.getRect(finder),
      'list': tester.getRect(find.byKey(const ValueKey('bus-names-list'))),
    };
    final idle = geometry();

    await tester.enterText(field('Input 1'), 'Mic');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.bySemanticsLabel('Saving Input 1 name'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(geometry(), idle);

    reply.complete(
      const BusNameEditFailed(
        'The module did not report its bus names, so the change could not '
        'be confirmed.',
        written: true,
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(
      find.textContaining('Could not change Input 1 name'),
      findsOneWidget,
    );
    expect(
      _announcements.whereType<String>().any(
        (m) => m.startsWith('Could not change Input 1 name.'),
      ),
      isTrue,
    );
    expect(geometry(), idle);
    expect(textOf(tester, 'Input 1'), 'Mic', reason: 'the typed text stays');
    expect(harness.profile.customBusName(1), isNull);
    semantics.dispose();
  });

  testWidgets('losing the module disables editing in place', (tester) async {
    final harness = _Harness(custom: {1: 'Mic'});
    await showEditor(tester, harness);
    final rowRect = tester.getRect(row(1));
    final fieldRect = tester.getRect(field('Input 1'));

    harness.goOffline();
    await tester.pump();

    expect(tester.widget<TextField>(field('Input 1')).enabled, isFalse);
    expect(enabled(tester, reset('Input 1')), isFalse);
    expect(find.textContaining('not connected'), findsOneWidget);
    expect(tester.getRect(row(1)), rowRect);
    expect(tester.getRect(field('Input 1')), fieldRect);
    expect(
      _announcements,
      contains('Bus names cannot be changed: the module is not connected.'),
    );
  });

  testWidgets('opens safely while the module is not synchronized', (
    tester,
  ) async {
    final harness = _Harness();
    harness.emit(DistingState.connected(disting: harness.manager));
    await showEditor(tester, harness);

    expect(tester.takeException(), isNull);
    expect(find.byType(BusNamesDialog), findsOneWidget);
    expect(tester.widget<TextField>(field('Input 1')).enabled, isFalse);
    expect(find.textContaining('cannot be changed'), findsOneWidget);

    harness.emit(harness.synced(custom: {1: 'Mic'}));
    await tester.pump();
    expect(tester.widget<TextField>(field('Input 1')).enabled, isTrue);
    expect(textOf(tester, 'Input 1'), 'Mic');
    expect(find.textContaining('cannot be changed'), findsNothing);
    expect(_announcements, contains('Bus names can be changed again.'));
  });

  testWidgets('focus leaving a field during its reset sends nothing more', (
    tester,
  ) async {
    final harness = _Harness(custom: {1: 'Mic'});
    final reply = Completer<BusNameEditResult>();
    when(() => harness.cubit.resetBusName(1)).thenAnswer((_) => reply.future);
    when(() => harness.cubit.renameBus(any(), any()))
        .thenAnswer((_) async => const BusNameEditFailed('unexpected'));
    await showEditor(tester, harness);
    final node = tester.widget<TextField>(field('Input 1')).focusNode!;
    node.requestFocus();
    await tester.pump();

    await tester.tap(reset('Input 1'));
    await tester.pump();
    node.unfocus();
    await tester.pump();

    verify(() => harness.cubit.resetBusName(1)).called(1);
    verifyNever(() => harness.cubit.renameBus(any(), any()));
    reply.complete(harness.deviceStores({}, [1]));
    await tester.pump();
  });

  testWidgets('a failed reset shows the name the module still has', (
    tester,
  ) async {
    final harness = _Harness(custom: {1: 'Mic'});
    when(() => harness.cubit.resetBusName(1)).thenAnswer(
      (_) async => const BusNameEditFailed('The module did not answer.'),
    );
    when(() => harness.cubit.renameBus(any(), any()))
        .thenAnswer((_) async => const BusNameEditFailed('unexpected'));
    await showEditor(tester, harness);

    await tester.tap(reset('Input 1'));
    await tester.pump();

    expect(textOf(tester, 'Input 1'), 'Mic');
    expect(
      find.textContaining('Could not change Input 1 name'),
      findsOneWidget,
    );
    final node = tester.widget<TextField>(field('Input 1')).focusNode!;
    node.requestFocus();
    await tester.pump();
    node.unfocus();
    await tester.pump();
    verifyNever(() => harness.cubit.renameBus(any(), any()));
  });

  testWidgets('closing sends an edited name once, even if it fails at once', (
    tester,
  ) async {
    final harness = _Harness();
    when(() => harness.cubit.renameBus(2, 'Line')).thenAnswer(
      (_) async => const BusNameEditFailed('The module did not answer.'),
    );
    await showEditor(tester, harness);

    await tester.enterText(field('Input 2'), 'Line');
    await tester.tap(find.byKey(const ValueKey('bus-names-close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BusNamesDialog), findsNothing);
    verify(() => harness.cubit.renameBus(2, 'Line')).called(1);
  });

  testWidgets('an edit still in flight finishes without the closed dialog', (
    tester,
  ) async {
    final harness = _Harness();
    final reply = Completer<BusNameEditResult>();
    when(() => harness.cubit.renameBus(2, 'Line'))
        .thenAnswer((_) => reply.future);
    await showEditor(tester, harness);

    await tester.enterText(field('Input 2'), 'Line');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BusNamesDialog), findsNothing);
    _announcements.clear();

    reply.complete(const BusNameEditFailed('The module did not answer.'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(_announcements, isEmpty);
    verify(() => harness.cubit.renameBus(2, 'Line')).called(1);
  });

  testWidgets('a shared name gets a quiet hint without moving the row', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final harness = _Harness(custom: {21: 'Input 2'});
    await showEditor(tester, harness);
    await tester.scrollUntilVisible(field('Aux 1'), 300, scrollable: list);

    final hint = find.descendant(
      of: row(21),
      matching: find.byIcon(Icons.info_outline),
    );
    expect(hint, findsOneWidget);
    expect(
      tester
          .widget<Tooltip>(
            find.ancestor(of: hint, matching: find.byType(Tooltip)).first,
          )
          .message,
      contains('Same name as Input 2'),
    );
    final node = tester.getSemantics(find.bySemanticsLabel('Name for Aux 1'));
    expect(node.hint, contains('Same name as Input 2'));
    expect(
      tester.getRect(field('Aux 1')).width,
      tester.getRect(field('Aux 2')).width,
    );
    semantics.dispose();
  });

  testWidgets('keyboard only: type, Tab to send, Escape to close', (
    tester,
  ) async {
    final harness = _Harness();
    when(() => harness.cubit.renameBus(1, 'Mic'))
        .thenAnswer((_) async => harness.deviceStores({1: 'Mic'}, [1]));
    await showEditor(tester, harness);

    // Reset all is disabled, so Tab reaches Close, then the first field.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final first = tester.widget<TextField>(field('Input 1')).focusNode!;
    expect(first.hasFocus, isTrue);

    tester.testTextInput.enterText('Mic');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    verify(() => harness.cubit.renameBus(1, 'Mic')).called(1);
    expect(enabled(tester, reset('Input 1')), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BusNamesDialog), findsNothing);
  });

  testWidgets('Escape sends a field still being edited before closing', (
    tester,
  ) async {
    final harness = _Harness();
    when(() => harness.cubit.renameBus(2, 'Line'))
        .thenAnswer((_) async => harness.deviceStores({2: 'Line'}, [2]));
    await showEditor(tester, harness);

    await tester.enterText(field('Input 2'), 'Line');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(BusNamesDialog), findsNothing);
    verify(() => harness.cubit.renameBus(2, 'Line')).called(1);
    expect(_announcements, contains('Input 2 renamed Line'));
  });

  testWidgets('fits a phone-width screen without overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = _Harness(custom: {20: 'Mains Right'});
    await showEditor(tester, harness);
    await tester.scrollUntilVisible(field('Output 8'), 300, scrollable: list);

    expect(tester.takeException(), isNull);
    final dialog = tester.getRect(find.byType(Dialog));
    expect(dialog.width, lessThanOrEqualTo(320));
    expect(
      tester.getRect(reset('Output 8')).right,
      lessThanOrEqualTo(dialog.right),
    );
    expect(tester.getRect(field('Output 8')).width, greaterThan(80));
  });

  group('the toolbar entry', () {
    Future<void> pumpButton(WidgetTester tester, _Harness harness) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: BlocProvider<DistingCubit>.value(
                  value: harness.cubit,
                  child: const BusNamesButton(),
                ),
              ),
            ),
          ),
        );

    testWidgets('is disabled in place without bus names', (tester) async {
      final semantics = tester.ensureSemantics();
      final unsupported = _Harness(namesRead: false);
      await pumpButton(tester, unsupported);
      final button = find.byType(IconButton);
      final disabledRect = tester.getRect(button);

      expect(tester.widget<IconButton>(button).onPressed, isNull);
      expect(find.byTooltip(BusNamesButton.disabledTooltip), findsOneWidget);
      expect(
        tester.getSemantics(button).tooltip,
        'Bus names need firmware 1.21 or later',
      );

      await pumpButton(tester, _Harness());
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      expect(find.byTooltip(BusNamesButton.enabledTooltip), findsOneWidget);
      expect(tester.getRect(button), disabledRect);
      semantics.dispose();
    });

    testWidgets('opens the editor', (tester) async {
      await pumpButton(tester, _Harness());

      await tester.tap(find.byType(IconButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(BusNamesDialog), findsOneWidget);
    });
  });
}
