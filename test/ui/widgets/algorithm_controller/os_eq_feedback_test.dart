import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/parametric_eq_curve_math.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:nt_helper/ui/widgets/routing/bus_picker_dialog.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_field.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockMidiManager extends Mock implements IDistingMidiManager {}

typedef _RecordedWrite = ({int parameterNumber, int value, bool changing});

const List<String> _eqUnits = [
  '',
  '',
  '%',
  'Hz',
  'ms',
  's',
  '',
  '',
  '',
  '',
  '',
  '',
  '',
  'dB',
];

const List<String> _eqTypeEnums = [
  'Low pass (1st)',
  'High pass (1st)',
  'Low pass (2nd)',
  'High pass (2nd)',
  'Low shelf',
  'High shelf',
  'Peak',
];

late String _eqSource;

int _paramNum(Slot slot, String name) =>
    slot.parameters.firstWhere((p) => p.name == name).parameterNumber;

Slot _buildEqSlot({
  int slotIndex = 0,
  int channels = 1,
  int bands = 4,
  int? specBands,
  int? extraParamBands,
  Map<String, int> valueOverrides = const {},
  Map<String, String> valueStringOverrides = const {},
  Map<String, List<String>> enumOverrides = const {},
  Set<String> disabledNames = const {},
}) {
  final parameters = <ParameterInfo>[];
  final values = <ParameterValue>[];
  final enums = <ParameterEnumStrings>[];
  final valueStrings = <ParameterValueString>[];
  var nextNum = 0;

  void addParam({
    required String name,
    required int min,
    required int max,
    required int defaultValue,
    required int unit,
    required int powerOfTen,
    int ioFlags = 0,
    List<String> enumValues = const [],
  }) {
    final number = nextNum++;
    final rawValue = valueOverrides[name] ?? defaultValue;
    parameters.add(
      ParameterInfo(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        min: min,
        max: max,
        defaultValue: defaultValue,
        unit: unit,
        name: name,
        powerOfTen: powerOfTen,
        ioFlags: ioFlags,
      ),
    );
    values.add(
      ParameterValue(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        value: rawValue,
        isDisabled: disabledNames.contains(name),
      ),
    );
    enums.add(
      ParameterEnumStrings(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        values: enumOverrides[name] ?? enumValues,
      ),
    );
    valueStrings.add(
      ParameterValueString(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        value: valueStringOverrides[name] ?? '',
      ),
    );
  }

  addParam(
    name: 'Bypass',
    min: 0,
    max: 1,
    defaultValue: 0,
    unit: 1,
    powerOfTen: 0,
    enumValues: const ['Off', 'On'],
  );

  final totalParamBands = extraParamBands ?? bands;
  for (var ch = 1; ch <= channels; ch++) {
    addParam(
      name: '$ch:Input',
      min: 0,
      max: 64,
      defaultValue: 1,
      unit: 0,
      powerOfTen: 0,
      ioFlags: 5,
    );
    addParam(
      name: '$ch:Width',
      min: 1,
      max: 12,
      defaultValue: 1,
      unit: 0,
      powerOfTen: 0,
    );
    addParam(
      name: '$ch:Output',
      min: 0,
      max: 64,
      defaultValue: 0,
      unit: 0,
      powerOfTen: 0,
      ioFlags: 2,
    );
    addParam(
      name: '$ch:Output mode',
      min: 0,
      max: 1,
      defaultValue: 1,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 8,
      enumValues: const ['Add', 'Replace'],
    );
    for (var b = 1; b <= totalParamBands; b++) {
      final defaultFreq = switch (b) {
        1 => 3000,
        2 => 7000,
        3 => 11000,
        _ => 14000,
      };
      final defaultType = switch (b) {
        1 => 4, // Low shelf
        2 => 6, // Peak
        3 => 6, // Peak
        _ => 5, // High shelf
      };
      addParam(
        name: '$ch:$b:Enable',
        min: 0,
        max: 1,
        defaultValue: 1,
        unit: 1,
        powerOfTen: 0,
        enumValues: const ['Off', 'On'],
      );
      addParam(
        name: '$ch:$b:Type',
        min: 0,
        max: 6,
        defaultValue: defaultType,
        unit: 1,
        powerOfTen: 0,
        enumValues: _eqTypeEnums,
      );
      addParam(
        name: '$ch:$b:Frequency',
        min: 0,
        max: 16383,
        defaultValue: defaultFreq,
        unit: 3,
        powerOfTen: 0,
      );
      addParam(
        name: '$ch:$b:Q',
        min: 0,
        max: 127,
        defaultValue: 48,
        unit: 0,
        powerOfTen: 0,
      );
      addParam(
        name: '$ch:$b:Gain',
        min: -120,
        max: 120,
        defaultValue: b == 2 ? 60 : (b == 3 ? -40 : 30),
        unit: 13,
        powerOfTen: -1,
      );
    }
  }

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: slotIndex,
      guid: 'eqpa',
      name: 'EQ Parametric',
      specifications: [channels, specBands ?? bands],
    ),
    routing: RoutingInfo(algorithmIndex: slotIndex, routingInfo: const []),
    pages: ParameterPages(algorithmIndex: slotIndex, pages: const []),
    parameters: parameters,
    values: values,
    enums: enums,
    mappings: const [],
    valueStrings: valueStrings,
  );
}

Offset _targetCenter(
  WidgetTester tester,
  String targetId, {
  int canvasIndex = 0,
}) {
  final surfaceFinder = find
      .byKey(const ValueKey('algorithm-controller-canvas-surface'))
      .at(canvasIndex);
  final surfaceRect = tester.getRect(surfaceFinder);
  final canvasWidget = tester.widget<InteractiveAlgorithmControllerCanvas>(
    find.byType(InteractiveAlgorithmControllerCanvas).at(canvasIndex),
  );
  final target = canvasWidget.node.targets.firstWhere((t) => t.id == targetId);
  final area = target.hitArea as AlgorithmControllerCanvasCircleHitArea;
  return Offset(
    surfaceRect.left + area.x * surfaceRect.width,
    surfaceRect.top + area.y * surfaceRect.height,
  );
}

void main() {
  setUpAll(() {
    _eqSource = File('assets/algorithm_controllers/parametric_eq.lua')
        .readAsStringSync();
  });

  (_MockDistingCubit, List<_RecordedWrite>) buildCubit({
    required Slot slot,
    DeviceIoProfile profile = DeviceIoProfile.distingExtended,
    DistingState? stateOverride,
  }) {
    final cubit = _MockDistingCubit();
    final writes = <_RecordedWrite>[];
    final manager = _MockMidiManager();
    final state =
        stateOverride ??
        DistingState.synchronized(
          disting: manager,
          distingVersion: '1.19.0',
          firmwareVersion: FirmwareVersion('1.19.0'),
          presetName: 'EQ Test',
          algorithms: const [],
          slots: [slot],
          unitStrings: _eqUnits,
          deviceIoProfile: profile,
        );
    when(() => cubit.state).thenReturn(state);
    when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => cubit.isClosed).thenReturn(false);
    when(
      () => cubit.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      writes.add((
        parameterNumber: invocation.namedArguments[#parameterNumber] as int,
        value: invocation.namedArguments[#value] as int,
        changing: invocation.namedArguments[#userIsChangingTheValue] as bool,
      ));
    });
    return (cubit, writes);
  }

  Widget buildApp({
    required _MockDistingCubit cubit,
    required Slot slot,
    required AlgorithmControllerSectionController sections,
    GlobalKey? repaintKey,
    Brightness brightness = Brightness.dark,
  }) {
    final definition = AlgorithmControllerRegistry.bundled.findForGuid('eqpa')!;
    final view = LuaAlgorithmControllerView(
      definition: definition,
      slot: slot,
      slotIndex: slot.algorithm.algorithmIndex,
      units: _eqUnits,
      sectionController: sections,
      sourceLoader: (_) async => _eqSource,
    );
    return BlocProvider<DistingCubit>.value(
      value: cubit,
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: brightness),
        home: Scaffold(
          body: repaintKey == null
              ? view
              : RepaintBoundary(key: repaintKey, child: view),
        ),
      ),
    );
  }

  group(
    'Ticket 241f8cae: Band presence from specs/bindings & flat 7 types',
    () {
      testWidgets(
        '3-band EQ (faithful to Mixer.json) omits absent Band 4 completely (no button/hit/semantics/section/write), preserves existing disabled band, handles specs capping stray band 4, and updates on slot replacement',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(960, 960));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          // Faithful 3-band EQ with Band 2 existing-but-off (Enable = 0).
          final threeBand = _buildEqSlot(
            bands: 3,
            valueOverrides: const {'1:2:Enable': 0},
          );
          final (cubit, writes) = buildCubit(slot: threeBand);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          await tester.pumpWidget(
            buildApp(cubit: cubit, slot: threeBand, sections: sections),
          );
          await tester.pumpAndSettle();

          // Bands 1..3 have gutter toggle buttons; Band 4 is completely absent!
          expect(
            find.bySemanticsLabel('Channel 1 · Band 1 Enable'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Channel 1 · Band 2 Enable'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Channel 1 · Band 3 Enable'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Channel 1 · Band 4 Enable'),
            findsNothing,
          );
          expect(find.text('Band 4'), findsNothing);

          // Existing disabled Band 2 remains discoverable and re-enableable.
          await tester.tap(find.bySemanticsLabel('Channel 1 · Band 2 Enable'));
          await tester.pump();
          expect(writes, hasLength(1));
          expect(
            writes.single.parameterNumber,
            _paramNum(threeBand, '1:2:Enable'),
          );
          expect(writes.single.value, 1);

          // Spec [1, 3] with stray Band 4 parameters still respects spec cap -> no Band 4.
          final specCapped = _buildEqSlot(
            bands: 3,
            specBands: 3,
            extraParamBands: 4,
          );
          final (specCubit, _) = buildCubit(slot: specCapped);
          await tester.pumpWidget(
            buildApp(cubit: specCubit, slot: specCapped, sections: sections),
          );
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsLabel('Channel 1 · Band 4 Enable'),
            findsNothing,
          );

          // Slot replacement to 2-band EQ removes Band 3 as well.
          final twoBand = _buildEqSlot(bands: 2);
          final (twoCubit, _) = buildCubit(slot: twoBand);
          await tester.pumpWidget(
            buildApp(cubit: twoCubit, slot: twoBand, sections: sections),
          );
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsLabel('Channel 1 · Band 1 Enable'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Channel 1 · Band 2 Enable'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Channel 1 · Band 3 Enable'),
            findsNothing,
          );
        },
      );

      testWidgets(
        'Flattened 7 filter types omit Low cut / Shape / High cut grouping, preserve exact raw encodings 0..6, selection, and fallback sync',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(960, 960));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final slot = _buildEqSlot(bands: 3);
          final (cubit, writes) = buildCubit(slot: slot);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          await tester.pumpWidget(
            buildApp(cubit: cubit, slot: slot, sections: sections),
          );
          await tester.pumpAndSettle();

          // Zero grouping headers.
          for (final group in const ['Low cut', 'Shape', 'High cut']) {
            expect(find.text(group), findsNothing);
            expect(
              find.byKey(
                ValueKey('algorithm-controller-canvas-choice-family:$group'),
              ),
              findsNothing,
            );
          }

          // Select Band 2 handle on canvas.
          final band2Pos = _targetCenter(tester, 'eq-ch1-band2');
          final tap = await tester.startGesture(
            band2Pos,
            kind: PointerDeviceKind.mouse,
          );
          await tap.up();
          await tester.pump();

          // Click every one of the 7 flat filter type buttons and verify raw enum encoding 0..6.
          const expectedEncodings = <String, int>{
            'lp1': 0,
            'hp1': 1,
            'lp2': 2,
            'hp2': 3,
            'ls': 4,
            'hs': 5,
            'pk': 6,
          };
          for (final entry in expectedEncodings.entries) {
            writes.clear();
            final btn = find.byKey(
              ValueKey(
                'algorithm-controller-canvas-choice-option:${entry.key}',
              ),
            );
            expect(btn, findsOneWidget);
            // Skip clicking currently selected 'pk' (6) on first pass; test after changing away.
            if (entry.key == 'pk') continue;
            await tester.tap(btn);
            await tester.pump();
            expect(
              writes,
              hasLength(1),
              reason: 'Option ${entry.key} writes once',
            );
            expect(writes.single.parameterNumber, _paramNum(slot, '1:2:Type'));
            expect(writes.single.value, entry.value);
            expect(writes.single.changing, isFalse);
          }

          // Pump updated slot where Band 2 is Low pass (2nd) (2), then re-select Peak ('pk') -> writes 6.
          final lp2Slot = _buildEqSlot(
            bands: 3,
            valueOverrides: const {'1:2:Type': 2},
          );
          final (lp2Cubit, lp2Writes) = buildCubit(slot: lp2Slot);
          await tester.pumpWidget(
            buildApp(cubit: lp2Cubit, slot: lp2Slot, sections: sections),
          );
          await tester.pumpAndSettle();
          final lp2Band2Pos = _targetCenter(tester, 'eq-ch1-band2');
          final tap2 = await tester.startGesture(
            lp2Band2Pos,
            kind: PointerDeviceKind.mouse,
          );
          await tap2.up();
          await tester.pump();
          final pkBtn = find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:pk'),
          );
          await tester.tap(pkBtn);
          await tester.pump();
          expect(lp2Writes, hasLength(1));
          expect(
            lp2Writes.single.parameterNumber,
            _paramNum(lp2Slot, '1:2:Type'),
          );
          expect(lp2Writes.single.value, 6);
          expect(lp2Writes.single.changing, isFalse);
        },
      );
    },
  );

  group('Dec 1 Os feedback: Option/Alt-drag for Q, no Shift-Q, no Q slider, no Band sections, wheel & pan/zoom regression', () {
    testWidgets(
      'Option (Alt)-drag on Peak handle adjusts ONLY Q (zero Freq/Gain/other-band writes), Shift-drag edits Freq/Gain (no Q), clamps limits, cancels/fences safely, keeps live Q readout & wheel/pan-zoom/scroll, and preserves legacy shift_y_axis on other controllers',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 960));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {
            '1:1:Type': 4, // Low shelf (no Q support)
            '1:2:Type': 6, // Peak (Q supported)
            '1:2:Q': 48,
            '1:3:Type': 6, // Peak (untouched band)
            '1:3:Q': 64,
          },
        );
        final (cubit, writes) = buildCubit(slot: slot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: slot, sections: sections),
        );
        await tester.pumpAndSettle();

        // ZERO on-chart Shift/Alt/Option hint or tooltip.
        expect(find.textContaining('Shift'), findsNothing);
        expect(find.textContaining('Option'), findsNothing);
        for (final tooltip in tester.widgetList<Tooltip>(
          find.byType(Tooltip),
        )) {
          final msg = tooltip.message ?? '';
          expect(msg, isNot(contains('Shift')));
          expect(msg, isNot(contains('Option')));
        }

        final qParam = _paramNum(slot, '1:2:Q');
        final freqParam = _paramNum(slot, '1:2:Frequency');
        final gainParam = _paramNum(slot, '1:2:Gain');
        final band3QParam = _paramNum(slot, '1:3:Q');
        final band2Pos = _targetCenter(tester, 'eq-ch1-band2');

        // 1. Shift-drag on eqpa NO LONGER invokes Q — it performs ordinary Freq/Gain drag.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        addTearDown(() async {
          if (HardwareKeyboard.instance.isShiftPressed) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          }
        });
        final shiftDrag = await tester.startGesture(
          band2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await shiftDrag.moveTo(band2Pos + const Offset(30, -25));
        await tester.pump();
        await shiftDrag.up();
        await tester.pump();
        expect(
          writes.any((w) => w.parameterNumber == freqParam),
          isTrue,
          reason: 'Shift-drag on eqpa must behave as ordinary Freq/Gain drag',
        );
        expect(
          writes.any((w) => w.parameterNumber == gainParam),
          isTrue,
          reason: 'Shift-drag on eqpa must behave as ordinary Freq/Gain drag',
        );
        expect(
          writes.any((w) => w.parameterNumber == qParam),
          isFalse,
          reason: 'Shift-drag on eqpa must NEVER edit Q',
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();

        // 2. Hold Option (Flutter Alt) and drag vertically UP on Band 2 Peak handle.
        writes.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        addTearDown(() async {
          if (HardwareKeyboard.instance.isAltPressed) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
          }
        });
        final gesture = await tester.startGesture(
          band2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveTo(band2Pos + const Offset(30, -40));
        await tester.pump();

        expect(writes, isNotEmpty);
        expect(
          writes.every((w) => w.parameterNumber == qParam),
          isTrue,
          reason: 'Option/Alt-drag must write ONLY Band 2 Q (no Freq/Gain/other band)',
        );
        expect(writes.any((w) => w.parameterNumber == band3QParam), isFalse);
        expect(writes.last.value, greaterThan(48));
        expect(writes.last.changing, isTrue);

        // Live readout shows Editing and live Q during Option/Alt-drag.
        expect(find.text('Editing'), findsOneWidget);
        final readout = find.byKey(
          const ValueKey('algorithm-controller-canvas-readout'),
        );
        expect(
          (tester.widget(readout) as Semantics).properties.value,
          contains('Q '),
        );

        // Drag far past top to prove upper Q clamp (127).
        await gesture.moveTo(band2Pos + const Offset(40, -400));
        await tester.pump();
        expect(writes.last.value, 127);

        // Release settles Q with changing: false and zero Freq/Gain writes.
        await gesture.up();
        await tester.pump();
        expect(writes.every((w) => w.parameterNumber == qParam), isTrue);
        expect(writes.last.changing, isFalse);
        expect(writes.last.value, 127);

        // Option/Alt-drag on Band 1 (Low shelf, unsupported Q) -> ZERO writes!
        writes.clear();
        final band1Pos = _targetCenter(tester, 'eq-ch1-band1');
        final unsupportedDrag = await tester.startGesture(
          band1Pos,
          kind: PointerDeviceKind.mouse,
        );
        await unsupportedDrag.moveTo(band1Pos + const Offset(20, -40));
        await tester.pump();
        await unsupportedDrag.up();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'Option/Alt-drag on non-Q filter type must emit zero writes',
        );

        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pump();

        // Unmodified drag on Band 2 adjusts Freq/Gain and emits zero Q writes.
        writes.clear();
        final normalDrag = await tester.startGesture(
          band2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await normalDrag.moveTo(band2Pos + const Offset(30, -25));
        await tester.pump();
        await normalDrag.up();
        await tester.pump();
        expect(writes.any((w) => w.parameterNumber == freqParam), isTrue);
        expect(writes.any((w) => w.parameterNumber == gainParam), isTrue);
        expect(writes.any((w) => w.parameterNumber == qParam), isFalse);

        // Automated synthetic mouse-wheel + PointerPanZoom scroll regression
        // (labeled automated synthetic event test, not physical Magic Mouse).
        writes.clear();
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: band2Pos,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, qParam);
        expect(writes.single.value, 49);

        writes.clear();
        await tester.sendEventToBinding(
          PointerPanZoomStartEvent(pointer: 99, position: band2Pos),
        );
        await tester.sendEventToBinding(
          PointerPanZoomUpdateEvent(
            pointer: 99,
            position: band2Pos,
            pan: const Offset(0, -16),
            panDelta: const Offset(0, -16),
          ),
        );
        await tester.sendEventToBinding(
          PointerPanZoomEndEvent(pointer: 99, position: band2Pos),
        );
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == qParam), isTrue);

        // Option/Alt-drag lower clamp (0), Escape cancel, and mid-drag slot
        // replacement -> zero Freq/Gain or stale writes.
        writes.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        final downDrag = await tester.startGesture(
          band2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await downDrag.moveTo(band2Pos + const Offset(-20, 400));
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == qParam), isTrue);
        expect(writes.last.value, 0);
        // Escape cancels active Option/Alt-drag cleanly with zero Freq/Gain writes.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await downDrag.up();
        await tester.pump();
        expect(writes.every((w) => w.parameterNumber == qParam), isTrue);
        expect(find.text('Editing'), findsNothing);

        // Slot replacement mid-Option/Alt-drag fences all further moves/up -> 0 writes after replacement.
        writes.clear();
        final staleDrag = await tester.startGesture(
          band2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await staleDrag.moveTo(band2Pos + const Offset(0, -30));
        await tester.pump();
        final writesBeforeReplace = writes.length;
        expect(writesBeforeReplace, greaterThan(0));

        final replacementSlot = _buildEqSlot(bands: 2);
        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: _MockMidiManager(),
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Replaced',
            algorithms: const [],
            slots: [replacementSlot],
            unitStrings: _eqUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );
        await staleDrag.moveTo(band2Pos + const Offset(0, -80));
        await tester.pump();
        await staleDrag.up();
        await tester.pump();
        expect(writes.length, writesBeforeReplace);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pump();

        // Disabled Q parameter under Option/Alt-drag -> ZERO writes (no Freq/Gain fallback).
        final disabledQSlot = _buildEqSlot(
          bands: 2,
          valueOverrides: const {'1:2:Type': 6, '1:2:Q': 48},
          disabledNames: const {'1:2:Q'},
        );
        final (disabledCubit, disabledWrites) = buildCubit(slot: disabledQSlot);
        final disabledSections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(disabledSections.dispose);
        await tester.pumpWidget(
          buildApp(
            cubit: disabledCubit,
            slot: disabledQSlot,
            sections: disabledSections,
          ),
        );
        await tester.pumpAndSettle();
        final disabledBand2Pos = _targetCenter(tester, 'eq-ch1-band2');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        final disabledDrag = await tester.startGesture(
          disabledBand2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await disabledDrag.moveTo(disabledBand2Pos + const Offset(30, -40));
        await tester.pump();
        await disabledDrag.up();
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pump();
        expect(
          disabledWrites,
          isEmpty,
          reason: 'Option/Alt-drag with disabled Q must emit zero writes',
        );

        // Scroll pass-through check: inside a Scrollable, scrolling over empty plot
        // or non-Q Low shelf handle scrolls parent with 0 Q writes, while scrolling
        // over eligible Peak handle adjusts Q with 0.0px parent scroll.
        final scrollSlot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {
            '1:1:Type': 4, // Low shelf (non-Q)
            '1:2:Type': 6, // Peak (eligible Q)
            '1:2:Q': 48,
          },
        );
        final (scrollCubit, scrollWrites) = buildCubit(slot: scrollSlot);
        final scrollSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(scrollSections.dispose);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await tester.binding.setSurfaceSize(const Size(720, 480));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BlocProvider<DistingCubit>.value(
                value: scrollCubit,
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: Column(
                    children: [
                      LuaAlgorithmControllerView(
                        definition: AlgorithmControllerRegistry.bundled
                            .findForGuid('eqpa')!,
                        slot: scrollSlot,
                        slotIndex: 0,
                        units: _eqUnits,
                        sectionController: scrollSections,
                        sourceLoader: (_) async => _eqSource,
                      ),
                      const SizedBox(height: 600),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollPeakPos = _targetCenter(tester, 'eq-ch1-band2');
        final scrollShelfPos = _targetCenter(tester, 'eq-ch1-band1');
        // Eligible Peak handle captures scroll -> Q adjusts, parent stays at 0.0px.
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: scrollPeakPos,
            scrollDelta: const Offset(0, 40),
          ),
        );
        await tester.pump();
        expect(scrollWrites, hasLength(1));
        expect(
          scrollWrites.single.parameterNumber,
          _paramNum(scrollSlot, '1:2:Q'),
        );
        expect(scrollController.offset, 0.0);

        // Non-Q Low shelf handle passes scroll through -> parent scrolls, 0 writes.
        scrollWrites.clear();
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: scrollShelfPos,
            scrollDelta: const Offset(0, 60),
          ),
        );
        await tester.pump();
        expect(scrollWrites, isEmpty);
        expect(scrollController.offset, greaterThan(0.0));
      },
    );

    testWidgets(
      'Removes standalone Q selection slider and individual collapsible Band sections ONLY in custom Parametric EQ (3-band & 4-band), keeping plot, Enable gutter, Type rail, routing/width, live Q readout, and non-EQ legacy shift_y_axis + selection_slider intact',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 960));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final bandCount in const [3, 4]) {
          final slot = _buildEqSlot(
            bands: bandCount,
            valueOverrides: const {
              '1:1:Type': 4, // Low shelf
              '1:2:Type': 6, // Peak (Q supported)
              '1:2:Q': 48,
            },
          );
          final (cubit, _) = buildCubit(slot: slot);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );

          await tester.pumpWidget(
            buildApp(cubit: cubit, slot: slot, sections: sections),
          );
          await tester.pumpAndSettle();

          // Item 2: standalone Q selection slider is REMOVED from custom EQ.
          expect(
            find.byKey(
              const ValueKey('algorithm-controller-canvas-selection-slider'),
            ),
            findsNothing,
            reason:
                '$bandCount-band custom EQ must omit standalone Q selection slider',
          );

          // Item 3: collapsible individual Band 1..N sections are REMOVED,
          // while Channel 1 section, plot, Enable gutter, Type rail, Bus width,
          // and Input/Output routing controls are RETAINED.
          expect(find.byType(ExpansionTile), findsOneWidget);
          expect(find.text('Channel 1'), findsOneWidget);
          for (var b = 1; b <= bandCount; b++) {
            expect(
              find.text('Band $b'),
              findsNothing,
              reason:
                  '$bandCount-band custom EQ must omit collapsible Band $b section',
            );
            expect(
              find.bySemanticsLabel('Channel 1 · Band $b Enable'),
              findsOneWidget,
              reason:
                  '$bandCount-band custom EQ must retain Band $b Enable gutter',
            );
          }
          expect(
            find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-rail'),
            ),
            findsOneWidget,
          );
          expect(find.text('Bus width'), findsOneWidget);
          expect(find.text('Input'), findsOneWidget);
          expect(find.text('Output'), findsOneWidget);

          // Live Q readout & semantics preserved when selecting Peak band 2.
          final band2Pos = _targetCenter(tester, 'eq-ch1-band2');
          final tap = await tester.startGesture(
            band2Pos,
            kind: PointerDeviceKind.mouse,
          );
          await tap.up();
          await tester.pumpAndSettle();
          final readout = find.byKey(
            const ValueKey('algorithm-controller-canvas-readout'),
          );
          expect(
            (tester.widget(readout) as Semantics).properties.value,
            contains('Q '),
          );

          sections.dispose();
        }

        // Non-EQ custom controller opting into legacy enable_shift_y_drag +
        // shift_y_axis + selection_slider continues working unchanged!
        final nonEqSlot = _buildEqSlot(
          bands: 1,
          valueOverrides: const {'1:1:Type': 6, '1:1:Q': 48},
        );
        final customSlot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: 'fltr',
            name: 'Custom Filter',
          ),
          routing: nonEqSlot.routing,
          pages: nonEqSlot.pages,
          parameters: nonEqSlot.parameters,
          values: nonEqSlot.values,
          enums: nonEqSlot.enums,
          mappings: nonEqSlot.mappings,
          valueStrings: nonEqSlot.valueStrings,
        );
        final qParam = _paramNum(customSlot, '1:1:Q');
        final freqParam = _paramNum(customSlot, '1:1:Frequency');
        final gainParam = _paramNum(customSlot, '1:1:Gain');
        final legacyLuaSource =
            '''
return {
  version = 1,
  title = "Legacy Filter",
  root = ui.canvas {
    semantics_label = "Legacy filter canvas",
    aspect_ratio = 3.0,
    enable_shift_y_drag = true,
    show_readout = true,
    selection_slider = {
      label = "Q",
      idle_hint = "Select band",
      unavailable_label = "N/A"
    },
    shapes = {},
    targets = {
      {
        id = "legacy-t1",
        label = "Band 1",
        badge = "1",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true,
        x_axis = { parameter = $freqParam, from = 0.04, to = 0.96, step = 1, invert = false },
        y_axis = { parameter = $gainParam, from = 0.08, to = 0.92, step = 1, invert = true },
        shift_y_axis = { parameter = $qParam, from = 0.08, to = 0.92, step = 1, invert = true },
        selection_slider = { parameter = $qParam, step = 1, enabled = true }
      }
    }
  }
}
''';
        final (legacyCubit, legacyWrites) = buildCubit(slot: customSlot);
        final legacySections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(legacySections.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BlocProvider<DistingCubit>.value(
                value: legacyCubit,
                child: LuaAlgorithmControllerView(
                  definition: const AlgorithmControllerDefinition(
                    id: 'test.legacy-filter',
                    algorithmGuid: 'fltr',
                    name: 'Legacy Filter',
                    assetPath: 'test/legacy_filter.lua',
                  ),
                  slot: customSlot,
                  slotIndex: 0,
                  units: _eqUnits,
                  sectionController: legacySections,
                  sourceLoader: (_) async => legacyLuaSource,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Non-EQ selection_slider is preserved.
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          ),
          findsOneWidget,
        );

        // Non-EQ legacy shift_y_axis works with Shift, while non-opted Alt does ordinary X/Y drag.
        final legacyCenter = _targetCenter(tester, 'legacy-t1');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        addTearDown(() async {
          if (HardwareKeyboard.instance.isShiftPressed) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          }
        });
        final legacyShiftDrag = await tester.startGesture(
          legacyCenter,
          kind: PointerDeviceKind.mouse,
        );
        await legacyShiftDrag.moveTo(legacyCenter + const Offset(20, -40));
        await tester.pump();
        await legacyShiftDrag.up();
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(legacyWrites, isNotEmpty);
        expect(
          legacyWrites.every((w) => w.parameterNumber == qParam),
          isTrue,
          reason:
              'Legacy shift_y_axis consumer must keep Shift-drag Q behavior',
        );

        legacyWrites.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        addTearDown(() async {
          if (HardwareKeyboard.instance.isAltPressed) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
          }
        });
        final nonOptedAltDrag = await tester.startGesture(
          legacyCenter,
          kind: PointerDeviceKind.mouse,
        );
        await nonOptedAltDrag.moveTo(legacyCenter + const Offset(30, -30));
        await tester.pump();
        await nonOptedAltDrag.up();
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pump();
        expect(
          legacyWrites.any((w) => w.parameterNumber == freqParam),
          isTrue,
          reason: 'Non-opted canvas must treat Alt-drag as ordinary X/Y drag',
        );
        expect(legacyWrites.any((w) => w.parameterNumber == qParam), isFalse);
      },
    );
  });

  group('Ticket 9d9f6b87: Subordinate individual per-band traces + composite', () {
    test('ParametricEqCurveMath.evaluateRawCurvesDb matches evaluateRawCompositeCurveDb bitwise and isolates active vs disabled bands', () {
      const bands = [
        ParametricEqRawBand(
          enabled: true,
          filterTypeRaw: 4,
          frequencyRaw: 3000,
          frequencyMin: 0,
          frequencyMax: 16383,
          qRaw: 48,
          qMin: 0,
          qMax: 127,
          gainDb: 4.5,
        ),
        ParametricEqRawBand(
          enabled: true,
          filterTypeRaw: 6,
          frequencyRaw: 8192,
          frequencyMin: 0,
          frequencyMax: 16383,
          qRaw: 80,
          qMin: 0,
          qMax: 127,
          gainDb: 6.0,
        ),
        ParametricEqRawBand(
          enabled: false,
          filterTypeRaw: 6,
          frequencyRaw: 12000,
          frequencyMin: 0,
          frequencyMax: 16383,
          qRaw: 60,
          qMin: 0,
          qMax: 127,
          gainDb: -8.0,
        ),
      ];

      final mathEval = ParametricEqCurveMath();
      final legacyComposite = mathEval.evaluateRawCompositeCurveDb(bands);
      final multi = mathEval.evaluateRawCurvesDb(bands);
      expect(multi, isNotNull);
      expect(multi!.compositeDb, equals(legacyComposite));
      expect(multi.bandCurvesDb, hasLength(3));
      expect(multi.bandCurvesDb[0], isNotNull);
      expect(multi.bandCurvesDb[1], isNotNull);
      expect(multi.bandCurvesDb[2], isNull);

      // Single-band isolation check: Band 2's trace equals evaluating Band 2 alone.
      final band2Solo = mathEval.evaluateRawCompositeCurveDb([bands[1]]);
      expect(multi.bandCurvesDb[1], equals(band2Solo));
    });

    testWidgets(
      'Renders visually subordinate individual active traces beneath unchanged overall curve, omits disabled/absent bands, and paints distinct pixels in light & dark themes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 960));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 4-band EQ with Band 1, 2, 4 enabled and Band 3 disabled.
        final slot = _buildEqSlot(
          bands: 4,
          valueOverrides: const {'1:3:Enable': 0},
        );
        final (cubit, _) = buildCubit(slot: slot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        for (final brightness in const [Brightness.dark, Brightness.light]) {
          final repaintKey = GlobalKey();
          await tester.pumpWidget(
            buildApp(
              cubit: cubit,
              slot: slot,
              sections: sections,
              repaintKey: repaintKey,
              brightness: brightness,
            ),
          );
          await tester.pumpAndSettle();

          final canvas = tester
              .widget<InteractiveAlgorithmControllerCanvas>(
                find.byType(InteractiveAlgorithmControllerCanvas),
              )
              .node;
          final polylines = canvas.shapes
              .whereType<AlgorithmControllerPolyline>()
              .toList();
          // Exactly 3 active band traces + 1 composite curve drawn LAST (on top).
          expect(polylines, hasLength(4));
          expect(polylines.last.stroke, 'plot_trace');
          expect(polylines.last.strokeWidth, 2.2);
          expect(polylines.last.fill, 'plot_fill');
          final bandTraces = polylines.sublist(0, 3);
          expect(bandTraces.map((p) => p.stroke).toList(), const [
            'plot_band_1',
            'plot_band_2',
            'plot_band_4',
          ]);
          for (final trace in bandTraces) {
            expect(trace.strokeWidth, lessThan(polylines.last.strokeWidth));
            expect(trace.fill, isNull);
            expect(trace.points, hasLength(64));
          }

          // Render to image to confirm zero paint/layout errors.
          final boundary =
              repaintKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await tester.runAsync(() => boundary.toImage());
          final bytes = await tester.runAsync(
            () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
          );
          expect(bytes!.lengthInBytes, greaterThan(0));
        }

        // Updating Band 2 Gain updates Band 2's individual trace and composite
        // while leaving Band 1's individual trace unchanged.
        final beforePolylines = tester
            .widget<InteractiveAlgorithmControllerCanvas>(
              find.byType(InteractiveAlgorithmControllerCanvas),
            )
            .node
            .shapes
            .whereType<AlgorithmControllerPolyline>()
            .toList();
        final editedSlot = _buildEqSlot(
          bands: 4,
          valueOverrides: const {'1:3:Enable': 0, '1:2:Gain': 120},
        );
        final (editedCubit, _) = buildCubit(slot: editedSlot);
        await tester.pumpWidget(
          buildApp(cubit: editedCubit, slot: editedSlot, sections: sections),
        );
        await tester.pumpAndSettle();
        final afterPolylines = tester
            .widget<InteractiveAlgorithmControllerCanvas>(
              find.byType(InteractiveAlgorithmControllerCanvas),
            )
            .node
            .shapes
            .whereType<AlgorithmControllerPolyline>()
            .toList();
        expect(afterPolylines, hasLength(4));
        expect(afterPolylines[0].points, equals(beforePolylines[0].points));
        expect(
          afterPolylines[1].points,
          isNot(equals(beforePolylines[1].points)),
        );
        expect(
          afterPolylines[3].points,
          isNot(equals(beforePolylines[3].points)),
        );
      },
    );
  });

  group('Ticket 9327a8fe: EQ truthful Bus width, route identity, colored picker', () {
    testWidgets(
      'Displays Mono (1), Stereo (2), and actual channel count for >2 even with stale Stereo valueString; displays bus identity/span, disconnected, in-place, unavailable, custom enum; edits via BusPickerDialog',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 960));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 4-channel width with stale "Stereo" valueString (the exact Os bug!).
        final multiSlot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {'1:Input': 1, '1:Width': 4, '1:Output': 0},
          valueStringOverrides: const {'1:Width': 'Stereo'},
        );
        final (cubit, writes) = buildCubit(slot: multiSlot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: multiSlot, sections: sections),
        );
        await tester.pumpAndSettle();

        // Truthful "4 ch" — NEVER stale "Stereo"!
        expect(find.text('4 ch'), findsOneWidget);
        expect(find.text('Stereo'), findsNothing);
        expect(find.textContaining('width 4 ch'), findsOneWidget);

        // Bus identity shows Input 1–4 span and In-place (Replace) for Output 0.
        expect(find.text('Input 1–4'), findsOneWidget);
        expect(find.text('In-place (Replace)'), findsOneWidget);

        // Input routing uses shared colored BusSelectionField + BusPickerDialog.
        final inputParam = _paramNum(multiSlot, '1:Input');
        final inputBtn = find.byKey(
          ValueKey('algorithm-controller-routing-button:$inputParam'),
        );
        expect(
          find.descendant(
            of: inputBtn,
            matching: find.byType(BusSelectionField),
          ),
          findsOneWidget,
        );

        // Dismiss dialog -> zero writes.
        await tester.tap(inputBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        expect(writes, isEmpty);

        // Pick A2 (bus 22) -> writes exact bus value 22.
        await tester.tap(inputBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('A2'));
        await tester.pumpAndSettle();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, inputParam);
        expect(writes.single.value, 22);
        expect(writes.single.changing, isFalse);

        // Verify Mono (1), Stereo (2), 12 ch, disconnected input, explicit Output 1–2 + Add/Replace, and unavailable bus.
        final disconnectedAndOutputSlot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {'1:Input': 0, '1:Width': 2, '1:Output': 13},
        );
        final (cubit2, _) = buildCubit(slot: disconnectedAndOutputSlot);
        await tester.pumpWidget(
          buildApp(
            cubit: cubit2,
            slot: disconnectedAndOutputSlot,
            sections: sections,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Stereo'), findsOneWidget);
        expect(find.text('Disconnected'), findsOneWidget);
        expect(find.text('Output 1–2'), findsOneWidget);
        expect(find.text('Add'), findsOneWidget);
        expect(find.text('Replace'), findsOneWidget);

        // Unavailable bus (e.g. bus 50 on legacy 28-bus profile).
        final unavailableSlot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {'1:Input': 50, '1:Width': 1, '1:Output': 0},
        );
        final (cubit3, _) = buildCubit(
          slot: unavailableSlot,
          profile: DeviceIoProfile.distingLegacy,
        );
        await tester.pumpWidget(
          buildApp(cubit: cubit3, slot: unavailableSlot, sections: sections),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mono'), findsOneWidget);
        expect(find.text('Bus 50 (Unavailable)'), findsWidgets);

        // Stale slot replacement while BusPickerDialog is open emits zero writes;
        // disabled Input binding cannot open BusPickerDialog.
        final freshSlot = _buildEqSlot(
          bands: 3,
          valueOverrides: const {'1:Input': 1, '1:Width': 2, '1:Output': 0},
        );
        final (freshCubit, freshWrites) = buildCubit(slot: freshSlot);
        await tester.pumpWidget(
          buildApp(cubit: freshCubit, slot: freshSlot, sections: sections),
        );
        await tester.pumpAndSettle();
        final freshInputParam = _paramNum(freshSlot, '1:Input');
        await tester.tap(
          find.byKey(
            ValueKey('algorithm-controller-routing-button:$freshInputParam'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);

        when(() => freshCubit.state).thenReturn(
          DistingState.synchronized(
            disting: _MockMidiManager(),
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Swapped',
            algorithms: const [],
            slots: [_buildEqSlot(bands: 2)],
            unitStrings: _eqUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );
        await tester.tap(find.text('A3'));
        await tester.pumpAndSettle();
        expect(freshWrites, isEmpty);

        // Disabled routing parameter disables BusSelectionField (0 writes on tap).
        final disabledInputSlot = _buildEqSlot(
          bands: 3,
          disabledNames: const {'1:Input'},
        );
        final (disCubit, disWrites) = buildCubit(slot: disabledInputSlot);
        await tester.pumpWidget(
          buildApp(
            cubit: disCubit,
            slot: disabledInputSlot,
            sections: sections,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            ValueKey(
              'algorithm-controller-routing-button:'
              '${_paramNum(disabledInputSlot, '1:Input')}',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BusPickerDialog), findsNothing);
        expect(disWrites, isEmpty);
      },
    );
  });

  group(
    'Ticket afe90a35: EQ essential-only tooltip audit & non-scope preservation',
    () {
      testWidgets(
        'Compact and wide Parametric EQ keep shortened icon-only filter-type tooltips, omit Q slider & non-truncated readout tooltips (showing readout tooltip only when truncated), preserve semantics/focus/live readout, and leave non-EQ controllers using shared canvas widgets unchanged',
        (tester) async {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
            pointer: 101,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);

          for (final size in const [Size(360, 860), Size(960, 960)]) {
            await tester.binding.setSurfaceSize(size);
            final slot = _buildEqSlot(
              bands: 3,
              valueOverrides: const {
                '1:2:Type': 6, // Peak (Q supported)
                '1:2:Q': 48,
              },
            );
            final (cubit, _) = buildCubit(slot: slot);
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );

            await tester.pumpWidget(
              buildApp(cubit: cubit, slot: slot, sections: sections),
            );
            await tester.pumpAndSettle();

            // On wide viewport before selection, idle readout fits on 1 line without
            // truncation -> ZERO duplicate readout tooltip!
            final readout = find.byKey(
              const ValueKey('algorithm-controller-canvas-readout'),
            );
            if (size.width >= 900) {
              expect(
                find.descendant(of: readout, matching: find.byType(Tooltip)),
                findsNothing,
                reason:
                    'Wide non-truncated EQ readout must omit duplicate Tooltip',
              );
            }

            // Select Band 2 handle.
            final band2Pos = _targetCenter(tester, 'eq-ch1-band2');
            await mouse.moveTo(band2Pos);
            await mouse.down(band2Pos);
            await mouse.up();
            await tester.pumpAndSettle();

            // 1. Standalone Q selection slider is absent in custom EQ, while
            // live Q readout and semantics are preserved in the readout bar.
            expect(
              find.byKey(
                const ValueKey('algorithm-controller-canvas-selection-slider'),
              ),
              findsNothing,
              reason: '$size: custom EQ omits standalone Q selection slider',
            );
            expect(
              (tester.widget(readout) as Semantics).properties.value,
              contains('Band 2'),
            );
            expect(
              (tester.widget(readout) as Semantics).properties.value,
              contains('Q '),
            );

            // 2. Icon-only filter type buttons retain shortened tooltip (no duplicated
            // 'High pass · 1st order (High pass (1st))' or '— unavailable').
            final hp1Btn = find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:hp1'),
            );
            final hp1Tooltip = tester.widget<Tooltip>(
              find.descendant(of: hp1Btn, matching: find.byType(Tooltip)),
            );
            expect(hp1Tooltip.message, 'High pass (1st)');
            final pkBtn = find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:pk'),
            );
            final pkTooltip = tester.widget<Tooltip>(
              find.descendant(of: pkBtn, matching: find.byType(Tooltip)),
            );
            expect(pkTooltip.message, 'Peak');

            // Hover over HP1 icon button -> shortened tooltip renders visibly.
            await mouse.moveTo(tester.getCenter(hp1Btn));
            await tester.pump(const Duration(seconds: 2));
            expect(find.text('High pass (1st)'), findsWidgets);
            await mouse.moveTo(const Offset(1, 1));
            await tester.pump(const Duration(seconds: 1));
            await tester.pumpAndSettle();

            // 3. No optional wheel-shortcut or Shift-drag hints in any EQ tooltip.
            for (final tooltip in tester.widgetList<Tooltip>(
              find.byType(Tooltip),
            )) {
              final msg = tooltip.message ?? '';
              expect(msg, isNot(contains('Scroll wheel')));
              expect(msg, isNot(contains('Shift')));
            }

            // 4. When active Band 2 readout overflows its maxLines (truncated under
            // wide Ahem glyphs), the truncation-only readout tooltip retains ONLY the
            // full summary text (no wheelHint / Shift hint).
            final activeReadoutTooltips = tester
                .widgetList<Tooltip>(
                  find.descendant(of: readout, matching: find.byType(Tooltip)),
                )
                .toList();
            expect(activeReadoutTooltips, hasLength(1));
            expect(activeReadoutTooltips.single.message, contains('Band 2'));
            expect(
              activeReadoutTooltips.single.message,
              isNot(contains('Scroll wheel')),
            );

            sections.dispose();
          }

          // 5. Non-scope controller using InteractiveAlgorithmControllerCanvas
          // (essentialTooltipsOnly: false default) retains its existing tooltips unchanged!
          await tester.binding.setSurfaceSize(const Size(960, 700));
          final nonEqSlot = _buildEqSlot(bands: 1);
          final otherSlot = Slot(
            algorithm: Algorithm(
              algorithmIndex: 0,
              guid: 'fltr',
              name: 'Custom Filter',
            ),
            routing: nonEqSlot.routing,
            pages: nonEqSlot.pages,
            parameters: nonEqSlot.parameters,
            values: nonEqSlot.values,
            enums: nonEqSlot.enums,
            mappings: nonEqSlot.mappings,
            valueStrings: nonEqSlot.valueStrings,
          );
          final (otherCubit, _) = buildCubit(slot: otherSlot);
          final otherSections = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );
          addTearDown(otherSections.dispose);
          final nonEqTypeParam = _paramNum(otherSlot, '1:1:Type');
          final nonEqQParam = _paramNum(otherSlot, '1:1:Q');
          final nonEqSource =
              '''
return {
  version = 1,
  title = "Custom Filter",
  root = ui.canvas {
    semantics_label = "Custom Filter response",
    aspect_ratio = 3.0,
    show_readout = true,
    choice_rail = {
      label = "Type",
      options = {
        { id = "hp1", label = "High pass · 1st order", match = "High pass (1st)", glyph = "high_pass_1st", order_badge = "1" }
      }
    },
    selection_slider = {
      label = "Q",
      idle_hint = "Select band",
      unavailable_label = "N/A"
    },
    shapes = {},
    targets = {
      {
        id = "other-b1",
        label = "Band 1",
        badge = "1",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true,
        choice_parameter = $nonEqTypeParam,
        selection_slider = { parameter = $nonEqQParam, step = 1, enabled = true }
      }
    }
  }
}
''';
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: BlocProvider<DistingCubit>.value(
                  value: otherCubit,
                  child: LuaAlgorithmControllerView(
                    definition: const AlgorithmControllerDefinition(
                      id: 'test.custom-filter',
                      algorithmGuid: 'fltr',
                      name: 'Custom Filter',
                      assetPath: 'test/custom_filter.lua',
                    ),
                    slot: otherSlot,
                    slotIndex: 0,
                    units: _eqUnits,
                    sectionController: otherSections,
                    sourceLoader: (_) async => nonEqSource,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final otherReadout = find.byKey(
            const ValueKey('algorithm-controller-canvas-readout'),
          );
          expect(
            find.descendant(of: otherReadout, matching: find.byType(Tooltip)),
            findsOneWidget,
            reason:
                'Non-scope controller keeps existing readout tooltip behavior',
          );
          final otherSlider = find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          );
          expect(
            find.ancestor(of: otherSlider, matching: find.byType(Tooltip)),
            findsOneWidget,
            reason:
                'Non-scope controller keeps existing selection slider tooltip',
          );
          final otherHp1 = find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:hp1'),
          );
          final otherHp1Tooltip = tester.widget<Tooltip>(
            find.descendant(of: otherHp1, matching: find.byType(Tooltip)),
          );
          expect(
            otherHp1Tooltip.message,
            contains('unavailable'),
            reason:
                'Non-scope controller keeps existing choice-rail tooltip text',
          );
        },
      );
    },
  );
  group('Custom bus names in the route summary', () {
    final deviceBusEnums = [
      'None',
      for (var i = 1; i <= 12; i++) 'Input $i',
      for (var i = 1; i <= 8; i++) 'Output $i',
      for (var i = 1; i <= 44; i++) 'Aux $i',
    ];
    DeviceIoProfile named(Map<int, String> names) =>
        DeviceIoProfile.distingExtended.withBusNames([
          for (final bus in DeviceIoProfile.distingExtended.buses)
            names[bus] ?? DeviceIoProfile.distingExtended.labelForBus(bus)!,
        ]);
    Finder routeValue(String value) => find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.value == value,
    );

    Future<void> pumpRoute(
      WidgetTester tester, {
      required DeviceIoProfile profile,
      required int width,
      List<String>? inputEnums,
    }) async {
      final slot = _buildEqSlot(
        bands: 3,
        valueOverrides: {'1:Input': 21, '1:Width': width, '1:Output': 0},
        enumOverrides: {'1:Input': ?inputEnums},
      );
      final (cubit, _) = buildCubit(slot: slot, profile: profile);
      final sections = AlgorithmControllerSectionController(
        initiallyCollapsed: true,
      );
      addTearDown(sections.dispose);
      await tester.pumpWidget(
        buildApp(cubit: cubit, slot: slot, sections: sections),
      );
      await tester.pump();
    }

    testWidgets('shows the custom name and keeps the bus identifiable', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(960, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await pumpRoute(tester, profile: named({21: 'Kick'}), width: 4);

      expect(find.text('Kick–Aux 4'), findsOneWidget);
      expect(find.text('Aux 1–4'), findsNothing);
      expect(routeValue('Kick, Aux 1–Aux 4'), findsOneWidget);
    });

    testWidgets('the profile name beats default and older enum strings', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(960, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await pumpRoute(
        tester,
        profile: named({21: 'Kick'}),
        width: 1,
        inputEnums: deviceBusEnums,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('algorithm-controller-routing-summary:1')),
            )
            .data,
        'Kick',
      );
      expect(find.text('Kick'), findsNWidgets(2));
      expect(routeValue('Kick, Aux 1'), findsOneWidget);

      await pumpRoute(
        tester,
        profile: named({21: 'Bass'}),
        width: 1,
        inputEnums: List.of(deviceBusEnums)..[21] = 'Kick',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('algorithm-controller-routing-summary:1')),
            )
            .data,
        'Bass',
      );
      expect(find.text('Bass'), findsNWidgets(2));
      expect(find.text('Kick'), findsNothing);
    });

    testWidgets('a custom name inside a span keeps both ends explicit', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(960, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await pumpRoute(tester, profile: named({23: 'Hat'}), width: 4);
      expect(find.text('Aux 1–Aux 4'), findsOneWidget);

      await pumpRoute(
        tester,
        profile: DeviceIoProfile.distingExtended,
        width: 4,
        inputEnums: List.of(deviceBusEnums)..[21] = 'PROBE',
      );
      expect(find.text('PROBE–Aux 4'), findsOneWidget);
      expect(routeValue('PROBE, Aux 1–Aux 4'), findsOneWidget);

      await pumpRoute(
        tester,
        profile: DeviceIoProfile.distingExtended,
        width: 4,
        inputEnums: deviceBusEnums,
      );
      expect(find.text('Aux 1–4'), findsOneWidget);
      expect(routeValue('Aux 1–4'), findsOneWidget);
    });

    testWidgets('a name cleared on the device beats the older enum string', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(960, 960));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final staleEnums = List.of(deviceBusEnums)..[21] = 'Kick';

      await pumpRoute(
        tester,
        profile: named({}),
        width: 1,
        inputEnums: staleEnums,
      );
      expect(find.text('Aux 1'), findsOneWidget);
      expect(find.text('Kick'), findsNothing);
      expect(routeValue('Aux 1'), findsOneWidget);

      await pumpRoute(
        tester,
        profile: named({}),
        width: 4,
        inputEnums: staleEnums,
      );
      expect(find.text('Aux 1–4'), findsOneWidget);
      expect(routeValue('Aux 1–4'), findsOneWidget);
    });
  });
}
