import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_midi_command_platform_interface/midi_port.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/lua_algorithm_controller_engine.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/sysex/module_settings_codec.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/offline_algorithm_shape_resolver.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_plot_frame.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/parametric_eq_q_readout.dart';
import 'package:nt_helper/ui/widgets/slot_detail_view.dart';
import 'package:nt_helper/ui/widgets/slot_editor_action_bar.dart';
import 'package:nt_helper/ui/widgets/slot_editor_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../test_helpers/module_settings_fixtures.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockMidiManager extends Mock implements IDistingMidiManager {}

class _MockAppDatabase extends Mock implements AppDatabase {}

class _MockMetadataDao extends Mock implements MetadataDao {}

typedef _RecordedWrite = ({
  int algorithmIndex,
  int parameterNumber,
  int value,
  bool changing,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const engine = LuaAlgorithmControllerEngine();
  late AppDatabase metadataDatabase;
  late OfflineAlgorithmShapeResolver resolver;
  late String eqSource;
  late List<String> metadataUnits;

  late _MockDistingCubit cubit;
  late List<_RecordedWrite> writes;
  late StreamController<DistingState> stateStream;

  setUpAll(() async {
    final metadataSource = await File('assets/metadata/full_metadata.json')
        .readAsString();
    final bundle = jsonDecode(metadataSource) as Map<String, dynamic>;
    metadataDatabase = AppDatabase.forTesting(NativeDatabase.memory());
    expect(
      await MetadataImportService(metadataDatabase)
          .importFromJson(metadataSource),
      isTrue,
    );
    resolver = OfflineAlgorithmShapeResolver(metadataDatabase.metadataDao);
    eqSource = await File('assets/algorithm_controllers/parametric_eq.lua')
        .readAsString();
    final tables = Map<String, dynamic>.from(bundle['tables'] as Map);
    final rawUnits = [
      for (final row in (tables['units'] as List? ?? const []))
        (Map<String, dynamic>.from(row as Map)['unitString'] as String?) ?? '',
    ];
    // Use the exact ordered unitStrings produced by MetadataDao (fallback: ['', ...rawUnits]
    // so rawUnitIndex 2 -> units[1] == 'dB').
    metadataUnits =
        await metadataDatabase.metadataDao.getOrderedUnitStrings() ??
        ['', ...rawUnits];
  });

  tearDownAll(() async {
    await metadataDatabase.close();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    cubit = _MockDistingCubit();
    writes = <_RecordedWrite>[];
    stateStream = StreamController<DistingState>.broadcast();
    when(() => cubit.isClosed).thenReturn(false);
    when(() => cubit.state).thenReturn(const DistingState.initial());
    when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
    when(
      () => cubit.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      writes.add((
        algorithmIndex: invocation.namedArguments[#algorithmIndex] as int,
        parameterNumber: invocation.namedArguments[#parameterNumber] as int,
        value: invocation.namedArguments[#value] as int,
        changing: invocation.namedArguments[#userIsChangingTheValue] as bool,
      ));
    });
  });

  tearDown(() async {
    await stateStream.close();
  });

  testWidgets('EQ Frequency follows the Peak thumb before and after release', (
    tester,
  ) async {
    final slot = await _eqpaSlot(
      resolver,
      channels: 1,
      bands: 1,
      overrides: {'1:1:Type': 6, '1:1:Frequency': 2800, '1:1:Gain': 0},
      displayStrings: {'1:1:Frequency': '140 Hz'},
    );
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Future<void> mount(Slot slot) async {
      await tester.pumpWidget(
        _EqHarness(
          cubit: cubit,
          slot: slot,
          source: eqSource,
          units: metadataUnits,
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
    }

    await mount(slot);
    final surface = find.byKey(
      const ValueKey('algorithm-controller-canvas-surface'),
    );
    final readout = find.byKey(
      const ValueKey('algorithm-controller-canvas-readout'),
    );
    final rect = tester.getRect(surface);
    final readoutRect = tester.getRect(readout);
    final frequency = _paramNum(slot, '1:1:Frequency');
    final badge = find.byKey(
      const ValueKey('algorithm-controller-canvas-target:eq-ch1-band1'),
    );
    final readouts = <String>[];
    void sample({int? plottedRaw}) {
      if (plottedRaw != null) {
        final expected = _bandPoint(rect, plottedRaw / 16383, 0);
        expect((tester.getCenter(badge) - expected).distance, lessThan(0.5));
      }
      final summary = find.descendant(
        of: readout,
        matching: find.textContaining('Channel 1 · Band 1 · Peak'),
      );
      readouts.add(tester.widget<Text>(summary).data!);
      expect(tester.getRect(surface), rect);
      expect(tester.getRect(readout), readoutRect);
    }

    final gesture = await tester.startGesture(
      _bandPoint(rect, 2800 / 16383, 0),
      kind: PointerDeviceKind.mouse,
    );
    for (final raw in [8192, 12336]) {
      await gesture.moveTo(_bandPoint(rect, raw / 16383, 0));
      await tester.pump();
      expect(find.text('Editing'), findsOneWidget);
      sample();
    }
    await gesture.up();
    await tester.pump();
    expect(find.text('Editing'), findsNothing);
    sample();

    // An independent string response is allowed to arrive before the raw refresh.
    await mount(_withDisplayStrings(slot, {frequency: '740 Hz'}));
    sample();
    final settled = _withParamValues(slot, {frequency: 12336});
    await mount(_withDisplayStrings(settled, {frequency: '3.29 kHz'}));
    sample(plottedRaw: 12336);
    await mount(_withDisplayStrings(settled, {frequency: '8192 (raw)'}));
    sample(plottedRaw: 12336);

    final nextGesture = await tester.startGesture(
      _bandPoint(rect, 12336 / 16383, 0),
      kind: PointerDeviceKind.mouse,
    );
    await nextGesture.moveTo(_bandPoint(rect, 8192 / 16383, 0));
    await mount(
      _withDisplayStrings(_withParamValues(slot, {frequency: 12336}), {
        frequency: '3.29 kHz',
      }),
    );
    expect(find.text('Editing'), findsOneWidget);
    sample();
    await nextGesture.up();
    await tester.pump();
    sample();

    await mount(_withParamValues(slot, {frequency: 17000}));
    sample();
    await mount(
      slot.copyWith(
        values: [
          for (final value in slot.values)
            if (value.parameterNumber != frequency) value,
        ],
      ),
    );
    sample();

    expect(writes, [
      (
        algorithmIndex: 4,
        parameterNumber: frequency,
        value: 8192,
        changing: true,
      ),
      (
        algorithmIndex: 4,
        parameterNumber: frequency,
        value: 12336,
        changing: true,
      ),
      (
        algorithmIndex: 4,
        parameterNumber: frequency,
        value: 12336,
        changing: false,
      ),
      (
        algorithmIndex: 4,
        parameterNumber: frequency,
        value: 8192,
        changing: true,
      ),
      (
        algorithmIndex: 4,
        parameterNumber: frequency,
        value: 8192,
        changing: false,
      ),
    ]);
    expect(
      readouts.map(
        (summary) =>
            summary.split(' · ').firstWhere((s) => s.startsWith('Frequency ')),
      ),
      [
        'Frequency 469 Hz',
        ...List.filled(5, 'Frequency 3.29 kHz'),
        'Frequency 469 Hz',
        'Frequency 469 Hz',
        'Frequency —',
        'Frequency —',
      ],
    );
  });

  testWidgets('EQ Q readouts follow raw edits and ignore stale text', (
    tester,
  ) async {
    final slot = await _eqpaSlot(
      resolver,
      channels: 1,
      bands: 2,
      overrides: {
        '1:1:Type': 6,
        '1:1:Frequency': 2800,
        '1:1:Gain': 0,
        '1:1:Q': 113,
        '1:2:Type': 4,
        '1:2:Frequency': 12000,
        '1:2:Gain': 0,
      },
      displayStrings: {'1:1:Q': '0.71'},
    );
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Future<void> mount(Slot slot) async {
      await tester.pumpWidget(
        _EqHarness(
          cubit: cubit,
          slot: slot,
          source: eqSource,
          units: metadataUnits,
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
    }

    await mount(slot);
    final surface = find.byKey(
      const ValueKey('algorithm-controller-canvas-surface'),
    );
    final readout = find.byKey(
      const ValueKey('algorithm-controller-canvas-readout'),
    );
    expect(
      find.byKey(
        const ValueKey('algorithm-controller-canvas-selection-slider'),
      ),
      findsNothing,
    );
    final rect = tester.getRect(surface);
    final q = _paramNum(slot, '1:1:Q');
    final peak = _bandPoint(rect, 2800 / 16383, 0);
    final readouts = <String>[];
    void sample() {
      final summary = find.descendant(
        of: readout,
        matching: find.textContaining('Channel 1 · Band 1 · Peak'),
      );
      readouts.add(tester.widget<Text>(summary).data!);
      expect(tester.getRect(surface), rect);
    }

    await _mouseClick(tester, peak);
    sample();
    tester.binding.handlePointerEvent(
      PointerScrollEvent(
        position: peak,
        kind: PointerDeviceKind.mouse,
        scrollDelta: const Offset(0, -40),
      ),
    );
    await tester.pump();
    sample();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    final drag = await tester.startGesture(peak, kind: PointerDeviceKind.mouse);
    await drag.moveTo(Offset(peak.dx, rect.top));
    await tester.pump();
    sample();
    await drag.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    sample();

    await mount(
      _withDisplayStrings(_withParamValues(slot, {q: 127}), {q: '10.6'}),
    );
    sample();
    await mount(
      _withDisplayStrings(_withParamValues(slot, {q: 114}), {q: '1.25'}),
    );
    sample();
    await mount(_withParamValues(slot, {q: 128}));
    sample();

    await _mouseClick(tester, _bandPoint(rect, 12000 / 16383, 0));
    final band2Summary = tester.widget<Text>(
      find.descendant(
        of: readout,
        matching: find.textContaining('Channel 1 · Band 2 · Low shelf'),
      ),
    );
    expect(band2Summary.data, isNot(contains('Q ')));

    expect(writes, [
      (algorithmIndex: 4, parameterNumber: q, value: 114, changing: false),
      (algorithmIndex: 4, parameterNumber: q, value: 127, changing: true),
      (algorithmIndex: 4, parameterNumber: q, value: 127, changing: false),
    ]);
    const values = ['10.2', '10.6', '18.0', '18.0', '18.0', '10.6', '—'];
    expect(
      readouts.map((summary) => summary.split(' · ').last),
      values.map((value) => 'Q $value'),
    );
  });

  group('Parametric EQ engine model and curve-swap independence', () {
    test('covers all seven filter types, writability gating, disabled bands, and off-curve individual handle placement on canonical eqpa', () async {
      // Two channels, 4 bands each -> covers all 7 filter types across bands 1..4 of ch1 and ch2.
      final slot = await _eqpaSlot(
        resolver,
        channels: 2,
        bands: 4,
        overrides: {
          // Channel 1: types 0, 1, 2, 3 (all four pass filters)
          '1:1:Type': 0, // Low pass (1st)
          '1:1:Frequency': 2000,
          '1:1:Gain': 80, // Ignored for pass filter: handle sits on 0 dB line
          '1:2:Type': 1, // High pass (1st)
          '1:2:Frequency': 6000,
          '1:2:Gain': -60,
          '1:3:Type': 2, // Low pass (2nd)
          '1:3:Frequency': 10000,
          '1:3:Q': 64,
          '1:4:Type': 3, // High pass (2nd)
          '1:4:Frequency': 14000,
          '1:4:Q': 80,
          // Channel 2: types 4, 5, 6 + disabled band 4
          '2:1:Type': 4, // Low shelf
          '2:1:Frequency': 4096,
          '2:1:Gain': 60, // +6.0 dB
          '2:2:Type': 5, // High shelf
          '2:2:Frequency': 12288,
          '2:2:Gain': -60, // -6.0 dB
          '2:3:Type': 6, // Peak
          '2:3:Frequency': 4096, // Same freq as Low shelf -> composite curve != individual +6 dB
          '2:3:Gain': 60, // +6.0 dB
          '2:3:Q': 48,
          '2:4:Enable': 0, // Disabled band must not appear as target
          '2:4:Type': 6,
        },
      );

      final doc = engine.evaluate(
        source: eqSource,
        slot: slot,
        slotIndex: slot.algorithm.algorithmIndex,
        units: metadataUnits,
      );
      expect(doc.headerTopSpacing, 0);
      final nodes = _flatten(doc.root);
      final canvases = nodes.whereType<AlgorithmControllerCanvas>().toList();
      expect(canvases, hasLength(2));

      // Verify accessible response copy and opt-in canvas flags.
      for (final canvas in canvases) {
        expect(canvas.cycleOverlappingSelection, isTrue);
        expect(canvas.dimOtherTargetsOnDrag, isTrue);
        expect(canvas.preserveGrabOffset, isTrue);
        expect(canvas.showReadout, isTrue);
        expect(canvas.readoutTopSpacing, 16);
        expect(canvas.idleReadout, contains('Select or drag a numbered band'));
        expect(canvas.choiceRail, isNotNull);
        expect(canvas.choiceRail!.isFlat, isTrue);
        expect(canvas.choiceRail!.families, isEmpty);
        expect(canvas.choiceRail!.options.map((o) => o.id).toList(), [
          'hp1',
          'hp2',
          'ls',
          'pk',
          'hs',
          'lp1',
          'lp2',
        ]);
        expect(
          canvas.semanticsLabel,
          contains('Calculated EQ response preview'),
        );
        expect(
          canvas.shapes.whereType<AlgorithmControllerCircle>(),
          isEmpty,
          reason: 'handles are typed badge targets, not static curve dots',
        );
      }
      expect(
        nodes.whereType<AlgorithmControllerText>().map((t) => t.text),
        isNot(
          contains(
            'Illustrative response from current band settings — not measured audio.',
          ),
        ),
      );
      expect(
        nodes.whereType<AlgorithmControllerText>(),
        isEmpty,
        reason: 'no below-chart disclaimer text block should be emitted',
      );

      // Channel 1: 4 pass filter bands (types 0, 1, 2, 3)
      final ch1Targets = canvases[0].targets;
      expect(ch1Targets, hasLength(4));
      for (var i = 0; i < 4; i++) {
        final t = ch1Targets[i];
        expect(t.id, 'eq-ch1-band${i + 1}');
        expect(t.label, 'Channel 1 · Band ${i + 1}');
        expect(t.badge, '${i + 1}');
        expect(t.order, i + 1);
        expect(t.selectable, isTrue);
        expect(t.xAxis, isNotNull);
        expect(t.yAxis, isNull, reason: 'pass filter type $i has no Gain');
        expect(
          t.wheel,
          i >= 2 ? isNotNull : isNull,
          reason: 'only 2nd-order pass filters support Q wheel',
        );
        expect(t.detailParameterNumber, _paramNum(slot, '1:${i + 1}:Type'));
        expect(t.choiceParameterNumber, _paramNum(slot, '1:${i + 1}:Type'));
        expect(t.guardParameterNumbers, [
          _paramNum(slot, '1:${i + 1}:Enable'),
          _paramNum(slot, '1:${i + 1}:Type'),
        ]);
        final circle = t.hitArea as AlgorithmControllerCanvasCircleHitArea;
        expect(circle.y, closeTo(0.5, 1e-9));
      }

      // Channel 2: Low shelf (4), High shelf (5), Peak (6), Band 4 disabled (omitted).
      final ch2Targets = canvases[1].targets;
      expect(ch2Targets, hasLength(3));
      expect(ch2Targets.map((t) => t.id), [
        'eq-ch2-band1',
        'eq-ch2-band2',
        'eq-ch2-band3',
      ]);

      // Low shelf: X + Y, no wheel.
      expect(ch2Targets[0].xAxis, isNotNull);
      expect(ch2Targets[0].yAxis, isNotNull);
      expect(ch2Targets[0].wheel, isNull);
      // High shelf: X + Y, no wheel.
      expect(ch2Targets[1].xAxis, isNotNull);
      expect(ch2Targets[1].yAxis, isNotNull);
      expect(ch2Targets[1].wheel, isNull);
      // Peak: X + Y + wheel.
      expect(ch2Targets[2].xAxis, isNotNull);
      expect(ch2Targets[2].yAxis, isNotNull);
      expect(ch2Targets[2].wheel, isNotNull);

      // Individual handle Y comes strictly from band's own gain (+6 dB -> 0.5 - 6/36 = 1/3),
      // even though Low shelf + Peak overlap at the same frequency and sum higher on the curve.
      final ch2Band1Circle =
          ch2Targets[0].hitArea as AlgorithmControllerCanvasCircleHitArea;
      final ch2Band3Circle =
          ch2Targets[2].hitArea as AlgorithmControllerCanvasCircleHitArea;
      expect(ch2Band1Circle.y, closeTo(0.5 - 6.0 / 36.0, 1e-6));
      expect(ch2Band3Circle.y, closeTo(0.5 - 6.0 / 36.0, 1e-6));

      // Disabled Gain and Q descriptors must suppress those bindings even on Peak.
      final restrictedSlot = _withDisabledParams(slot, {
        _paramNum(slot, '2:3:Gain'),
        _paramNum(slot, '2:3:Q'),
      });
      final restrictedDoc = engine.evaluate(
        source: eqSource,
        slot: restrictedSlot,
        slotIndex: restrictedSlot.algorithm.algorithmIndex,
        units: metadataUnits,
      );
      final restrictedCanvases = _flatten(restrictedDoc.root)
          .whereType<AlgorithmControllerCanvas>()
          .toList();
      final restrictedPeak = restrictedCanvases[1].targets.singleWhere(
        (t) => t.id == 'eq-ch2-band3',
      );
      expect(restrictedPeak.xAxis, isNotNull);
      expect(restrictedPeak.yAxis, isNull);
      expect(restrictedPeak.wheel, isNull);

      // No I/O parameter bindings and Bus width is NOT a canvas target.
      final widthParam = _paramNum(slot, '1:Width');
      for (final canvas in canvases) {
        for (final target in canvas.targets) {
          expect(target.xAxis?.parameterNumber, isNot(widthParam));
          expect(target.yAxis?.parameterNumber, isNot(widthParam));
          expect(target.wheel?.parameterNumber, isNot(widthParam));
        }
      }
    });

    testWidgets(
      'unavailable evaluator omits the curve while keeping handles and writes',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 3,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 3500,
            '1:1:Gain': 60,
            '1:1:Q': 48,
            '1:2:Type': 5,
            '1:2:Frequency': 12000,
            '1:2:Gain': 50,
            '1:3:Type': 6,
            '1:3:Frequency': 8000,
            '1:3:Gain': -40,
            '1:3:Q': 60,
          },
        );

        final unavailableSource = 'local _nt_eqpa_curve_db = nil\n$eqSource';

        final origDoc = engine.evaluate(
          source: eqSource,
          slot: slot,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
        );
        final swapDoc = engine.evaluate(
          source: unavailableSource,
          slot: slot,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
        );

        final origCanvas = _flatten(origDoc.root)
            .whereType<AlgorithmControllerCanvas>()
            .first;
        final swapCanvas = _flatten(swapDoc.root)
            .whereType<AlgorithmControllerCanvas>()
            .first;

        expect(
          origCanvas.shapes
              .whereType<AlgorithmControllerPolyline>()
              .where((shape) => shape.stroke == 'plot_trace')
              .single
              .points,
          hasLength(64),
        );
        expect(swapCanvas.shapes, isEmpty);
        expect(swapCanvas.idleReadout, contains('EQ response unavailable'));
        expect(swapCanvas.semanticsLabel, contains('EQ response unavailable'));

        // Targets, hit areas, axes, wheel, badges, and guards MUST stay identical.
        expect(swapCanvas.targets.length, origCanvas.targets.length);
        for (var i = 0; i < origCanvas.targets.length; i++) {
          final a = origCanvas.targets[i];
          final b = swapCanvas.targets[i];
          expect(b.id, a.id);
          expect(b.label, a.label);
          expect(b.badge, a.badge);
          expect(b.order, a.order);
          expect(b.hitArea, a.hitArea);
          expect(b.xAxis, a.xAxis);
          expect(b.yAxis, a.yAxis);
          expect(b.wheel, a.wheel);
          expect(b.detailParameterNumber, a.detailParameterNumber);
          expect(b.guardParameterNumbers, a.guardParameterNumbers);
        }

        // Replay identical drag + wheel gesture on both widgets -> identical writes!
        await tester.binding.setSurfaceSize(const Size(900, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        Future<List<_RecordedWrite>> runGesture(
          String source,
          String tag,
        ) async {
          writes.clear();
          await tester.pumpWidget(
            _EqHarness(
              key: ValueKey('curve-swap:$tag'),
              cubit: cubit,
              slot: slot,
              source: source,
              units: metadataUnits,
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));

          final surface = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final rect = tester.getRect(surface);
          final b1Circle =
              origCanvas.targets[0].hitArea
                  as AlgorithmControllerCanvasCircleHitArea;
          final b1Pos = Offset(
            rect.left + rect.width * b1Circle.x,
            rect.top + rect.height * b1Circle.y,
          );
          final drag = await tester.startGesture(
            b1Pos,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveTo(
            Offset(rect.left + rect.width * 0.6, rect.top + rect.height * 0.35),
          );
          await drag.up();
          await tester.pump();

          final mouse = TestPointer(77, PointerDeviceKind.mouse);
          tester.binding.handlePointerEvent(mouse.hover(b1Pos));
          tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -40)));
          await tester.pump();
          return List<_RecordedWrite>.from(writes);
        }

        final origWrites = await runGesture(eqSource, 'orig');
        final swapWrites = await runGesture(unavailableSource, 'unavailable');
        expect(origWrites, isNotEmpty);
        expect(swapWrites, origWrites);
      },
    );
  });

  testWidgets('EQ right gutter uses the same Enable binding as the switch', (
    tester,
  ) async {
    final slot = await _eqpaSlot(
      resolver,
      channels: 2,
      bands: 4,
      overrides: {
        '1:Width': 2,
        '1:1:Enable': 0,
        '1:1:Type': 6,
        '1:1:Frequency': 3000,
        '1:1:Gain': 60,
        '1:1:Q': 62,
        '2:1:Enable': 1,
      },
    );
    final manager = _MockMidiManager();
    var state = _synchronizedState(manager, slot);
    final slotIndex = slot.algorithm.algorithmIndex;
    var acceptWrite = true;
    void updateReadback(Map<int, int> values) {
      final slots = [...state.slots];
      slots[slotIndex] = _withParamValues(slots[slotIndex], values);
      state = state.copyWith(slots: slots);
      stateStream.add(state);
    }

    when(() => cubit.state).thenAnswer((_) => state);
    when(
      () => cubit.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      final argument = invocation.namedArguments;
      final write = (
        algorithmIndex: argument[#algorithmIndex] as int,
        parameterNumber: argument[#parameterNumber] as int,
        value: argument[#value] as int,
        changing: argument[#userIsChangingTheValue] as bool,
      );
      writes.add(write);
      if (acceptWrite && !write.changing) {
        expect(write.algorithmIndex, slotIndex);
        updateReadback({write.parameterNumber: write.value});
      }
    });
    final sections = AlgorithmControllerSectionController(
      initiallyCollapsed: true,
    );
    addTearDown(sections.dispose);
    await tester.binding.setSurfaceSize(const Size(720, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _LiveEqHarness(
        cubit: cubit,
        slotIndex: slot.algorithm.algorithmIndex,
        source: eqSource,
        units: metadataUnits,
        sectionController: sections,
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    sections.controllerFor('root/0').expand();
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    sections.controllerFor('root/1').expand();
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    Finder digitFor(int channel, int band) =>
        find.bySemanticsLabel('Channel $channel · Band $band Enable');
    final digit = digitFor(1, 1);
    final neighbor = digitFor(2, 1);
    final enableNumber = _paramNum(slot, '1:1:Enable');
    final events = find.byType(InteractiveAlgorithmControllerCanvas);
    AlgorithmControllerCanvas graph(int channel) => tester
        .widget<InteractiveAlgorithmControllerCanvas>(events.at(channel - 1))
        .node;
    List<AlgorithmControllerCanvasPoint> curve(int channel) =>
        graph(channel).shapes
            .whereType<AlgorithmControllerPolyline>()
            .where((shape) => shape.stroke == 'plot_trace')
            .single
            .points;
    List<AlgorithmControllerCanvasTarget> targets(int channel) =>
        graph(channel).targets;
    final offCurve = curve(1);
    final otherCurve = curve(2);
    final originalValues = state.slots[slotIndex].values;
    final thumb = _bandPoint(
      tester.getRect(
        find.byKey(const ValueKey('algorithm-controller-canvas-surface')).first,
      ),
      3000 / 16383,
      6,
    );
    SemanticsData digitSemantics(Finder finder) =>
        tester.getSemantics(finder).getSemanticsData();
    bool on(Finder finder) =>
        digitSemantics(finder).flagsCollection.isToggled == ui.Tristate.isTrue;
    void expectEnableWrite(int value) {
      expect(writes, [
        (
          algorithmIndex: slotIndex,
          parameterNumber: enableNumber,
          value: value,
          changing: false,
        ),
      ]);
      writes.clear();
    }

    expect(find.text('Band 1'), findsNothing);
    expect(find.widgetWithText(SwitchListTile, 'Enabled'), findsNothing);
    expect(digit, findsOneWidget);
    expect(neighbor, findsOneWidget);
    expect(writes, isEmpty);
    expect(
      digitSemantics(digit).flagsCollection.isToggled,
      ui.Tristate.isFalse,
    );
    expect(digitSemantics(digit).hasAction(ui.SemanticsAction.tap), isTrue);
    expect(on(digit), isFalse);
    expect(on(neighbor), isTrue);
    expect(targets(1), hasLength(3));
    expect(targets(2), hasLength(4));

    await tester.tap(digit);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(1);
    expect(on(digit), isTrue);
    final enabledCurve = curve(1);
    expect(enabledCurve, isNot(equals(offCurve)));
    expect(targets(1), hasLength(4));

    await _mouseClick(tester, thumb);
    expect(find.textContaining('Channel 1 · Band 1 · Peak'), findsOneWidget);
    final focus = Focus.of(
      tester.element(find.descendant(of: digit, matching: find.text('1'))),
    );
    focus.requestFocus();
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(focus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(0);
    expect(on(digit), isFalse);
    expect(
      targets(1).map((target) => target.id),
      isNot(contains('eq-ch1-band1')),
    );
    expect(curve(1), equals(offCurve));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(1);
    expect(on(digit), isTrue);
    expect(curve(1), equals(enabledCurve));
    expect(find.textContaining('Channel 1 · Band 1 · Peak'), findsOneWidget);

    final drag = await tester.startGesture(
      thumb,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(12, 0));
    await tester.pump();
    expect(writes, isNotEmpty);
    expect(
      writes.every(
        (write) =>
            write.parameterNumber == _paramNum(slot, '1:1:Frequency') &&
            write.changing,
      ),
      isTrue,
    );
    writes.clear();
    await tester.tap(digit);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(0);
    await drag.moveBy(const Offset(20, 0));
    await drag.up();

    final ghostDrag = await tester.startGesture(
      thumb,
      kind: PointerDeviceKind.mouse,
    );
    await ghostDrag.moveBy(const Offset(24, 0));
    await ghostDrag.up();
    tester.binding.handlePointerEvent(
      PointerScrollEvent(
        position: thumb,
        kind: PointerDeviceKind.mouse,
        scrollDelta: const Offset(0, -40),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(writes, isEmpty);
    expect(curve(1), equals(offCurve));
    expect(state.slots[slotIndex].values, originalValues);

    acceptWrite = false;
    await tester.tap(digit);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(1);
    expect(on(digit), isFalse);
    expect(curve(1), equals(offCurve));
    updateReadback({enableNumber: 1});
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(on(digit), isTrue);
    expect(find.textContaining('Channel 1 · Band 1 · Peak'), findsOneWidget);
    expect(curve(1), equals(enabledCurve));

    acceptWrite = true;
    await tester.tap(digit);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(0);
    expect(on(digit), isFalse);
    expect(on(neighbor), isTrue);
    expect(curve(2), equals(otherCurve));
    expect(state.slots[slotIndex].values, originalValues);
    expect(sections.controllerFor('root/0').isExpanded, isTrue);
    expect(sections.controllerFor('root/1').isExpanded, isTrue);

    updateReadback({
      for (var band = 1; band <= 4; band++)
        _paramNum(slot, '1:$band:Enable'): 0,
    });
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(targets(1), isEmpty);
    expect(curve(1).every((point) => point.y == 0.5), isTrue);
    for (var band = 1; band <= 4; band++) {
      expect(on(digitFor(1, band)), isFalse);
      expect(on(digitFor(2, band)), isTrue);
    }
    expect(writes, isEmpty);
    tester.semantics.tap(find.semantics.byLabel('Channel 1 · Band 1 Enable'));
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expectEnableWrite(1);
    expect(on(digit), isTrue);

    await tester.ensureVisible(neighbor);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    await tester.tap(neighbor, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(writes, [
      (
        algorithmIndex: slotIndex,
        parameterNumber: _paramNum(slot, '2:1:Enable'),
        value: 0,
        changing: false,
      ),
    ]);
    expect(on(digit), isTrue);
    expect(on(neighbor), isFalse);
    updateReadback({_paramNum(slot, '2:1:Enable'): 1});
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(on(neighbor), isTrue);
    expect(curve(2), equals(otherCurve));
    expect(writes, hasLength(1));
  });

  testWidgets('EQ gutter fits measured plot bounds and exposes inert bands', (
    tester,
  ) async {
    final initial = await _eqpaSlot(
      resolver,
      channels: 1,
      bands: 3,
      overrides: {'1:2:Enable': 0, '1:3:Enable': 0},
    );
    final slot =
        _withDisabledParams(initial, {
          _paramNum(initial, '1:2:Enable'),
        }).copyWith(
          parameters: [
            for (final parameter in initial.parameters)
              if (parameter.name != '1:4:Enable') parameter,
          ],
        );
    when(() => cubit.state)
        .thenReturn(_synchronizedState(_MockMidiManager(), slot));
    final sections = AlgorithmControllerSectionController(
      initiallyCollapsed: true,
    );
    addTearDown(sections.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repaintKey = GlobalKey();

    await tester.binding.setSurfaceSize(const Size(840, 800));
    await tester.pumpWidget(
      RepaintBoundary(
        key: repaintKey,
        child: _LiveEqHarness(
          cubit: cubit,
          slotIndex: slot.algorithm.algorithmIndex,
          source: eqSource,
          units: metadataUnits,
          sectionController: sections,
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    sections.controllerFor('root/0').expand();
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    Finder digit(int band) =>
        find.bySemanticsLabel('Channel 1 · Band $band Enable');
    Finder caption(int band) =>
        find.descendant(of: digit(band), matching: find.text('$band'));
    final surface = find.byKey(
      const ValueKey('algorithm-controller-canvas-surface'),
    );
    final frame = find.byKey(
      const ValueKey('algorithm-controller-canvas-plot-frame'),
    );
    final button1 = find.descendant(
      of: digit(1),
      matching: find.byType(TextButton),
    );
    final button3 = find.descendant(
      of: digit(3),
      matching: find.byType(TextButton),
    );

    for (final variant in [
      (width: 840.0, scale: 1.0, badge: 24.0, target: 32.0),
      (width: 320.0, scale: 1.0, badge: 24.0, target: 32.0),
      (width: 320.0, scale: 2.0, badge: 32.0, target: 36.0),
    ]) {
      tester.platformDispatcher.textScaleFactorTestValue = variant.scale;
      await tester.binding.setSurfaceSize(Size(variant.width, 800));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      final plot = tester.getRect(surface);
      final axisAndPlot = tester.getRect(frame);
      expect(axisAndPlot.right, closeTo(plot.right, 0.01));
      double lastBottom = plot.top;
      for (var band = 1; band <= 3; band++) {
        final control = tester.getRect(digit(band));
        final text = tester.getRect(caption(band));
        expect(control.left - plot.right, closeTo(6, 0.01));
        expect(control.top, closeTo(lastBottom, 0.01));
        expect(control.right, lessThan(variant.width));
        expect(control.size, Size(44, variant.target));
        expect(text.center, control.center.translate(0, -0.75));
        expect(text.width, lessThan(variant.badge));
        expect(text.height, lessThan(variant.badge));
        expect(control.intersect(axisAndPlot).isEmpty, isTrue);
        lastBottom = control.bottom;
      }
      expect(
        digit(4),
        findsNothing,
        reason: 'Absent Band 4 must have no gutter button or semantics',
      );
      expect(tester.takeException(), isNull);
    }

    final noClip = await _captureImage(tester, repaintKey);
    final onRect = tester.getRect(button1);
    final offRect = tester.getRect(button3);
    final origin = tester.getTopLeft(find.byKey(repaintKey));
    Offset inside(Rect rect) => rect.center - origin + const Offset(14, 0);
    final scheme = Theme.of(tester.element(button1)).colorScheme;
    expect(
      _maxChannelDiff(_pixelAt(noClip, inside(onRect)), scheme.primary),
      lessThanOrEqualTo(2),
    );
    expect(
      _maxChannelDiff(_pixelAt(noClip, inside(offRect)), scheme.primary),
      greaterThan(20),
    );

    final band2Data = tester.getSemantics(digit(2)).getSemanticsData();
    expect(
      band2Data.flagsCollection.isToggled,
      ui.Tristate.isFalse,
      reason: 'Band 2',
    );
    expect(band2Data.flagsCollection.isEnabled, ui.Tristate.isFalse);
    expect(band2Data.hasAction(ui.SemanticsAction.tap), isFalse);
    await tester.tap(digit(2));
    expect(find.widgetWithText(SwitchListTile, 'Enabled'), findsNothing);
    Focus.of(tester.element(caption(1))).requestFocus();
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(Focus.of(tester.element(caption(3))).hasPrimaryFocus, isTrue);
    final focused = await _captureImage(tester, repaintKey);
    expect(
      _pixelAt(focused, offRect.center - origin + const Offset(19, 0)),
      isNot(_pixelAt(noClip, offRect.center - origin + const Offset(19, 0))),
      reason: 'keyboard focus has a visible overlay outside the badge',
    );
    expect(writes, isEmpty);

    await tester.binding.setSurfaceSize(const Size(840, 440));
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    final scroll = Scrollable.of(tester.element(digit(1))).position;
    final plot = tester.getRect(surface);
    final before = scroll.pixels;
    await tester.dragFrom(
      Offset(plot.right + 3, plot.center.dy),
      const Offset(0, -78),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(scroll.pixels, greaterThan(before));
    expect(writes, isEmpty);
  });

  for (final (width, brightness, dpr) in [
    (840.0, Brightness.light, 1.0),
    (320.0, Brightness.dark, 2.0),
  ]) {
    testWidgets(
      'EQ thumb occludes its response at $width, $brightness, ${dpr}x',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Enable': 1,
            '1:1:Type': 6,
            '1:1:Frequency': 5729,
            '1:1:Gain': 37,
            '1:2:Enable': 0,
            '1:3:Enable': 0,
            '1:4:Enable': 0,
          },
        );
        when(() => cubit.state)
            .thenReturn(_synchronizedState(_MockMidiManager(), slot));
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final repaintKey = GlobalKey();
        await tester.binding.setSurfaceSize(Size(width, 840));
        await tester.pumpWidget(
          RepaintBoundary(
            key: repaintKey,
            child: _LiveEqHarness(
              cubit: cubit,
              slotIndex: slot.algorithm.algorithmIndex,
              source: eqSource,
              units: metadataUnits,
              sectionController: sections,
              brightness: brightness,
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        sections.controllerFor('root/0').expand();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final surface = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        final thumb = find.byKey(
          const ValueKey('algorithm-controller-canvas-target:eq-ch1-band1'),
        );
        final hit = tester.getRect(thumb);
        final plot = tester.getRect(surface);
        final center = hit.center;
        final radius = hit.width / 2;
        expect(
          (center - _bandPoint(plot, 5729 / 16383, 3.7)).distance,
          lessThan(0.001),
        );
        expect(center.dx, isNot(center.dx.roundToDouble()));
        final origin = tester.getTopLeft(find.byKey(repaintKey));
        final failures = <String>[];

        Future<void> checkOcclusion(String state, double outerRadius) async {
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          final painter = tester.renderObject<RenderCustomPaint>(
            find
                .descendant(of: surface, matching: find.byType(CustomPaint))
                .first,
          );
          final response = painter.painter!;
          final on = await _captureImage(tester, repaintKey, pixelRatio: dpr);
          // Suppress only the live response painter, keeping the scene and thumb.
          painter.painter = null;
          await tester.pump();
          final off = await _captureImage(tester, repaintKey, pixelRatio: dpr);
          painter.painter = response;
          await tester.pump();

          final pixelCenter = (tester.getCenter(thumb) - origin) * dpr;
          final outer = outerRadius * dpr;
          final region = Rect.fromCircle(
            center: pixelCenter,
            radius: outer + 10 * dpr,
          );
          var leaked = 0;
          var visibleTrace = 0;
          for (var y = region.top.floor(); y < region.bottom.ceil(); y++) {
            for (var x = region.left.floor(); x < region.right.ceil(); x++) {
              final pixel = Offset(x.toDouble(), y.toDouble());
              if (_pixelAt(on, pixel) == _pixelAt(off, pixel)) continue;
              final distance =
                  (pixel + const Offset(0.5, 0.5) - pixelCenter).distance;
              if (distance <= outer - 1) leaked++;
              if (distance >= outer + 1) visibleTrace++;
            }
          }
          expect(visibleTrace, greaterThan(0), reason: state);
          if (leaked > 0) {
            failures.add('$state: $leaked pixels inside the thumb');
          }
        }

        await checkOcclusion('idle', radius);
        final focus = Focus.of(tester.element(thumb));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        await checkOcclusion('focused', radius + (radius < 9 ? 2.75 : 3.5));

        await _mouseClick(tester, center + Offset(radius - 1, 0));
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        focus.unfocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isFalse);
        expect(tester.getRect(thumb), hit);
        await checkOcclusion('selected', radius + 2.25);
        expect(writes, isEmpty);

        final drag = await tester.startGesture(
          center,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(12, 0));
        await tester.pump();
        expect(find.text('Editing'), findsOneWidget);
        await checkOcclusion('dragging', radius + (radius < 9 ? 2.75 : 3.75));
        await drag.up();
        await tester.pump();
        expect(writes.map((write) => write.parameterNumber).toSet(), {
          _paramNum(slot, '1:1:Frequency'),
        });
        expect(writes.map((write) => write.changing), [true, false]);
        expect(writes.first.value, greaterThan(5729));
        expect(writes.last.value, writes.first.value);
        expect(failures, isEmpty);
      },
    );
  }

  group('Parametric EQ native interaction walkthrough', () {
    testWidgets(
      'grab badge, cross neighbor with stable ID, per-plot drag dimming with before/during/after pixel + PNG capture, and multi-channel isolation',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 3,
          overrides: {
            // Channel 1: Band 1 left of Band 2 at same Gain (+5 dB), Band 3 at -4 dB
            '1:1:Type': 6, // Peak
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 5, // High shelf
            '1:2:Frequency': 12600,
            '1:2:Gain': 50,
            '1:3:Type': 6, // Peak
            '1:3:Frequency': 7200,
            '1:3:Gain': -40,
            '1:3:Q': 42,
            // Channel 2: distinct settings
            '2:1:Type': 6,
            '2:1:Frequency': 5000,
            '2:1:Gain': 30,
            '2:1:Q': 64,
            '2:2:Type': 4,
            '2:2:Frequency': 9800,
            '2:2:Gain': -50,
            '2:3:Type': 2, // 2nd-order LP
            '2:3:Frequency': 13500,
            '2:3:Q': 36,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:2:Frequency': '6.20 kHz',
            '1:2:Gain': '+5.0 dB',
            '1:3:Frequency': '900 Hz',
            '1:3:Gain': '-4.0 dB',
            '2:1:Frequency': '420 Hz',
            '2:1:Gain': '+3.0 dB',
          },
        );

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(840, 1580));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repaintKey = GlobalKey();
        final sectionController = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sectionController.dispose);

        await tester.pumpWidget(
          RepaintBoundary(
            key: repaintKey,
            child: _LiveEqHarness(
              cubit: cubit,
              slotIndex: slot.algorithm.algorithmIndex,
              source: eqSource,
              units: metadataUnits,
              sectionController: sectionController,
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Expand Channel 1 and Channel 2 sections while leaving Band detail sections collapsed so both plots fit in one viewport.
        sectionController.controllerFor('root/0').expand();
        sectionController.controllerFor('root/1').expand();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final surfaces = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        expect(surfaces, findsNWidgets(2));
        final ch1Rect = tester.getRect(surfaces.at(0));
        final ch2Rect = tester.getRect(surfaces.at(1));
        expect(
          ch2Rect.bottom,
          lessThan(1580),
          reason: 'both channel plots must be fully visible for pixel checks',
        );

        final ch1B1Center = _bandPoint(ch1Rect, 2800 / 16383, 5.0);
        final ch1B2Center = _bandPoint(ch1Rect, 12600 / 16383, 5.0);
        final ch2B1Center = _bandPoint(ch2Rect, 5000 / 16383, 3.0);

        // 1) Click directly on Channel 1 Band 1 without moving -> selection only, ZERO writes, ZERO dimming, neutral status.
        final beforeClick = await _captureImage(tester, repaintKey);
        await _mouseClick(tester, ch1B1Center);
        expect(writes, isEmpty);
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Editing'), findsNothing);
        expect(find.text('Unconfirmed'), findsNothing);

        final afterClick = await _captureImage(tester, repaintKey);
        // Channel 1 Band 2 badge must NOT dim on click selection.
        expect(
          _regionSignature(afterClick, ch1B2Center, 16),
          _regionSignature(beforeClick, ch1B2Center, 16),
          reason: 'click selection must not dim sibling badge',
        );

        // 2) Grab Channel 1 Band 1 and drag horizontally past Band 2 (keeping same Y).
        final freqParam1 = _paramNum(slot, '1:1:Frequency');
        final gainParam1 = _paramNum(slot, '1:1:Gain');
        final drag = await tester.startGesture(
          ch1B1Center,
          kind: PointerDeviceKind.mouse,
        );
        // Drag right across Band 2 (to x=0.90, past Band 2 at x~0.75) at exact same Y.
        final crossTarget = Offset(
          ch1Rect.left + ch1Rect.width * 0.90,
          ch1B1Center.dy,
        );
        await drag.moveTo(crossTarget);
        await tester.pump();

        expect(writes, isNotEmpty);
        expect(
          writes.every((w) => w.parameterNumber == freqParam1),
          isTrue,
          reason: 'horizontal-only drag at same Y must write only Channel 1 Band 1 Frequency (not Gain/Q/Type/other bands/Channel 2)',
        );
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        expect(find.text('Editing'), findsOneWidget);

        // During drag: Channel 1 Band 2 dims, Channel 2 Band 1 does NOT dim!
        final duringDrag = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(duringDrag, ch1B2Center, 16),
          isNot(_regionSignature(beforeClick, ch1B2Center, 16)),
          reason: 'Channel 1 sibling Band 2 must dim during Channel 1 drag',
        );
        expect(
          _regionSignature(duringDrag, ch2B1Center, 16),
          _regionSignature(beforeClick, ch2B1Center, 16),
          reason: 'Channel 2 badges must never dim during Channel 1 drag',
        );

        // 3) Release without waiting for readback -> dimming clears immediately,
        // while readout transitions from Editing to neutral (never Unconfirmed or Synced!).
        await drag.up();
        await tester.pump();
        expect(writes.last.changing, isFalse);
        expect(writes.last.parameterNumber, freqParam1);
        final writtenFreq = writes.last.value;
        expect(writtenFreq, greaterThan(12600));

        final afterReleaseNoReadback = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(afterReleaseNoReadback, ch1B2Center, 16),
          isNot(_regionSignature(duringDrag, ch1B2Center, 16)),
          reason: 'dimming must clear immediately on release without readback',
        );
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
          reason:
              'readout returns to neutral with no status badge after release',
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Editing'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        final releaseReadout =
            (tester.widget(
              find
                  .byKey(const ValueKey('algorithm-controller-canvas-readout'))
                  .first,
            ) as Semantics).properties.value ??
            '';
        expect(
          releaseReadout,
          contains('Frequency ${_modelFrequencyLabel(writtenFreq)}'),
        );
        expect(releaseReadout, isNot(contains('140 Hz')));
        expect(releaseReadout, isNot(contains('Unconfirmed')));

        // 4) Subsequent Cubit slot emit (e.g. from refresh) keeps normal band appearance,
        // Band 2 retains its number, and the modeled readout stays neutral.
        final liveSlot = currentState.slots[slot.algorithm.algorithmIndex];
        final slotsWithString = List<Slot>.from(currentState.slots);
        slotsWithString[slot.algorithm.algorithmIndex] = _withDisplayStrings(
          liveSlot,
          {freqParam1: '6.4 kHz'},
        );
        currentState = currentState.copyWith(slots: slotsWithString);
        stateStream.add(currentState);
        await tester.pump();
        await tester.pump();
        final afterRefreshEmit = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(afterReleaseNoReadback, ch1B2Center, 16),
          _regionSignature(afterRefreshEmit, ch1B2Center, 16),
          reason: 'Band 2 appearance after release must already match post-emit normal state',
        );
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(
          find.textContaining('Frequency ${_modelFrequencyLabel(writtenFreq)}'),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-target:eq-ch1-band2'),
          ),
          findsOneWidget,
        );

        // 5) Start a second drag and cancel with pointer-cancel -> dimming clears immediately without readback.
        writes.clear();
        final beforeSecondDrag = await _captureImage(tester, repaintKey);
        final newCh1B1Center = _bandPoint(ch1Rect, writtenFreq / 16383, 5.0);
        final dragCancel = await tester.startGesture(
          newCh1B1Center,
          kind: PointerDeviceKind.mouse,
        );
        await dragCancel.moveTo(
          Offset(
            ch1Rect.left + ch1Rect.width * 0.45,
            ch1Rect.top + ch1Rect.height * 0.65,
          ),
        );
        await tester.pump();
        final duringSecondDrag = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(duringSecondDrag, ch1B2Center, 16),
          isNot(_regionSignature(beforeSecondDrag, ch1B2Center, 16)),
        );
        await dragCancel.cancel();
        await tester.pump();
        final afterCancel = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(afterCancel, ch1B2Center, 16),
          isNot(_regionSignature(duringSecondDrag, ch1B2Center, 16)),
          reason:
              'pointer-cancel must clear dimming immediately without readback',
        );
        // Same-session pointer-cancel settled edited Frequency + Gain once with changing: false.
        expect(
          writes
              .where((w) => !w.changing)
              .map((w) => w.parameterNumber)
              .toSet(),
          {freqParam1, gainParam1},
        );

        // 6) Drag on Channel 2 Band 1 -> writes ONLY Channel 2 Band 1, Channel 1 untouched!
        writes.clear();
        final ch2FreqParam1 = _paramNum(slot, '2:1:Frequency');
        final ch2Drag = await tester.startGesture(
          ch2B1Center,
          kind: PointerDeviceKind.mouse,
        );
        await ch2Drag.moveTo(
          Offset(ch2Rect.left + ch2Rect.width * 0.65, ch2B1Center.dy),
        );
        await ch2Drag.up();
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == ch2FreqParam1), isTrue);
      },
    );

    testWidgets(
      'overlap stack cycling with same-spot proximity, adjacent click reset, keyboard focus drag ownership, and pass-filter horizontal-only drag',
      (tester) async {
        final events = <AlgorithmControllerCanvasInteractionEvent>[];
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 3,
          overrides: {
            // Channel 1 Bands 1 & 2 coincident at exact same Frequency and Gain!
            '1:1:Type': 6, // Peak
            '1:1:Frequency': 8192,
            '1:1:Gain': 40,
            '1:2:Type': 6, // Peak
            '1:2:Frequency': 8192,
            '1:2:Gain': 40,
            // Band 3: 1st-order Low pass (horizontal-only)
            '1:3:Type': 0,
            '1:3:Frequency': 3000,
            '1:3:Gain': 0,
          },
        );

        await tester.binding.setSurfaceSize(const Size(900, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: slot,
            source: eqSource,
            units: metadataUnits,
            onCanvasInteraction: events.add,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final ch1Surface = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .first;
        final rect = tester.getRect(ch1Surface);
        final stackPoint = _bandPoint(rect, 8192 / 16383, 4.0);

        // First click confirms frontmost Band 1 -> zero writes.
        await _mouseClick(tester, stackPoint);
        expect(writes, isEmpty);
        expect(events.last.targetId, 'eq-ch1-band1');
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band1',
        );

        // Repeat click within 5px cycles Band 1 -> Band 2 with keyboard focus -> zero writes.
        await _mouseClick(tester, stackPoint + const Offset(2, -2));
        expect(writes, isEmpty);
        expect(events.last.targetId, 'eq-ch1-band2');
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band2',
        );

        // Third click at same spot wraps Band 2 -> Band 1 -> zero writes.
        await _mouseClick(tester, stackPoint);
        expect(writes, isEmpty);
        expect(events.last.targetId, 'eq-ch1-band1');

        // Adjacent click >5px away (still inside badge radius ~17px) resets repeat -> confirms front hit Band 1!
        final adjacentSpot = stackPoint + const Offset(10, 0);
        await _mouseClick(tester, adjacentSpot);
        expect(writes, isEmpty);
        expect(events.last.targetId, 'eq-ch1-band1');

        // Repeat at adjacent spot cycles Band 1 -> Band 2!
        await _mouseClick(tester, adjacentSpot);
        expect(writes, isEmpty);
        expect(events.last.targetId, 'eq-ch1-band2');

        // Drag from overlap captures focused Band 2 ONLY and does not cycle on release.
        events.clear();
        final b2Freq = _paramNum(slot, '1:2:Frequency');
        final drag = await tester.startGesture(
          stackPoint,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(Offset(rect.left + rect.width * 0.78, stackPoint.dy));
        await drag.up();
        await tester.pump();

        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == b2Freq), isTrue);
        expect(events.map((e) => (e.type, e.targetId)), [
          (
            AlgorithmControllerCanvasInteractionEventType.dragStart,
            'eq-ch1-band2',
          ),
          (
            AlgorithmControllerCanvasInteractionEventType.dragUpdate,
            'eq-ch1-band2',
          ),
          (
            AlgorithmControllerCanvasInteractionEventType.dragEnd,
            'eq-ch1-band2',
          ),
        ]);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band2',
        );

        // Pass filter Band 3 (1st-order LP): diagonal drag writes ONLY Frequency, NEVER Gain or Q!
        writes.clear();
        final b3Freq = _paramNum(slot, '1:3:Frequency');
        final b3Pos = _bandPoint(rect, 3000 / 16383, 0.0);
        final passDrag = await tester.startGesture(
          b3Pos,
          kind: PointerDeviceKind.mouse,
        );
        await passDrag.moveTo(
          Offset(rect.left + rect.width * 0.35, rect.top + rect.height * 0.2),
        );
        await passDrag.up();
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == b3Freq), isTrue);
      },
    );

    testWidgets(
      'live mid-drag Type change in unchanged axis class (Low shelf -> High shelf and 1st LP -> 1st HP) cancels with bindingChanged and zero stale settle',
      (tester) async {
        final manager = _MockMidiManager();
        final events = <AlgorithmControllerCanvasInteractionEvent>[];
        final baseSlot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 4, // Low shelf (X+Y, no wheel)
            '1:1:Frequency': 5000,
            '1:1:Gain': 30,
            '1:2:Type': 0, // 1st-order LP (X only, no Y, no wheel)
            '1:2:Frequency': 12000,
          },
        );
        final initialState = _synchronizedState(manager, baseSlot);
        when(() => cubit.state).thenReturn(initialState);

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: baseSlot,
            source: eqSource,
            units: metadataUnits,
            onCanvasInteraction: events.add,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final surface = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        final rect = tester.getRect(surface);

        // Case 1: Low shelf (4) -> High shelf (5) mid-drag (identical xAxis, yAxis, wheel=null).
        final b1Pos = _bandPoint(rect, 5000 / 16383, 3.0);
        final drag1 = await tester.startGesture(
          b1Pos,
          kind: PointerDeviceKind.mouse,
        );
        await drag1.moveTo(
          Offset(rect.left + rect.width * 0.45, rect.top + rect.height * 0.35),
        );
        await tester.pump();
        expect(writes, isNotEmpty);
        writes.clear();
        events.clear();

        final type1Param = _paramNum(baseSlot, '1:1:Type');
        final shelfSwappedSlot = _withParamValues(baseSlot, {type1Param: 5});
        final shelfSwappedState = _synchronizedState(manager, shelfSwappedSlot);
        when(() => cubit.state).thenReturn(shelfSwappedState);
        stateStream.add(shelfSwappedState);
        await tester.pump();

        expect(writes, isEmpty);
        expect(events, hasLength(1));
        expect(
          events.single.type,
          AlgorithmControllerCanvasInteractionEventType.dragCancel,
        );
        expect(
          events.single.cancelReason,
          AlgorithmControllerCanvasCancelReason.bindingChanged,
        );

        // Late move + release produce zero writes.
        await drag1.moveTo(
          Offset(rect.left + rect.width * 0.6, rect.top + rect.height * 0.25),
        );
        await drag1.up();
        await tester.pump();
        expect(writes, isEmpty);

        // Rebuild widget with updated slot: stable band ID stays valid and focusable.
        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: shelfSwappedSlot,
            source: eqSource,
            units: metadataUnits,
            onCanvasInteraction: events.add,
          ),
        );
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band1',
        );
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey('algorithm-controller-canvas-readout'),
            ),
            matching: find.textContaining('High shelf'),
          ),
          findsOneWidget,
        );

        // Case 2: 1st-order Low pass (0) -> 1st-order High pass (1) mid-drag (identical xAxis, yAxis=null, wheel=null).
        writes.clear();
        events.clear();
        final b2Pos = _bandPoint(rect, 12000 / 16383, 0.0);
        final drag2 = await tester.startGesture(
          b2Pos,
          kind: PointerDeviceKind.mouse,
        );
        await drag2.moveTo(Offset(rect.left + rect.width * 0.55, b2Pos.dy));
        await tester.pump();
        expect(writes, isNotEmpty);
        writes.clear();
        events.clear();

        final type2Param = _paramNum(shelfSwappedSlot, '1:2:Type');
        final passSwappedSlot = _withParamValues(shelfSwappedSlot, {
          type2Param: 1,
        });
        final passSwappedState = _synchronizedState(manager, passSwappedSlot);
        when(() => cubit.state).thenReturn(passSwappedState);
        stateStream.add(passSwappedState);
        await tester.pump();

        expect(writes, isEmpty);
        expect(events, hasLength(1));
        expect(
          events.single.cancelReason,
          AlgorithmControllerCanvasCancelReason.bindingChanged,
        );
        await drag2.up();
        await tester.pump();
        expect(writes, isEmpty);

        // Case 3: Reconnect invalidation cancels active drag with zero writes.
        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: passSwappedSlot,
            source: eqSource,
            units: metadataUnits,
            onCanvasInteraction: events.add,
          ),
        );
        await tester.pump();
        writes.clear();
        events.clear();
        final drag3 = await tester.startGesture(
          b1Pos,
          kind: PointerDeviceKind.mouse,
        );
        await drag3.moveBy(const Offset(24, 0));
        await tester.pump();
        writes.clear();
        events.clear();

        final loadingState = _synchronizedState(
          manager,
          passSwappedSlot,
          loading: true,
        );
        when(() => cubit.state).thenReturn(loadingState);
        stateStream.add(loadingState);
        await tester.pump();
        expect(writes, isEmpty);
        expect(
          events.single.cancelReason,
          AlgorithmControllerCanvasCancelReason.reconnect,
        );
        await drag3.up();
        await tester.pump();
        expect(writes, isEmpty);
      },
    );

    testWidgets(
      'wheel Q consumes only single unambiguous Peak or 2nd-order pass handle with immediate readout and no focus theft; passes scroll through on background, shelf, 1st-order pass, and overlap',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 4,
          overrides: {
            // Band 1: Peak (eligible Q wheel) at x~0.18
            '1:1:Type': 6,
            '1:1:Frequency': 2500,
            '1:1:Gain': 20,
            '1:1:Q': 48,
            // Band 2: 2nd-order LP (eligible Q wheel) at x~0.42
            '1:2:Type': 2,
            '1:2:Frequency': 6800,
            '1:2:Q': 127, // At upper limit -> clamp no-op write, still consumes scroll!
            // Band 3: Low shelf (NOT Q-eligible) at x~0.68
            '1:3:Type': 4,
            '1:3:Frequency': 11400,
            '1:3:Gain': 40,
            // Band 4: 1st-order HP (NOT Q-eligible) at x~0.88
            '1:4:Type': 1,
            '1:4:Frequency': 15000,
          },
        );

        await tester.binding.setSurfaceSize(const Size(900, 480));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: slot,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final surface = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        final rect = tester.getRect(surface);
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );

        final b1Pos = _bandPoint(rect, 2500 / 16383, 2.0);
        final b2Pos = _bandPoint(rect, 6800 / 16383, 0.0);
        final b3Pos = _bandPoint(rect, 11400 / 16383, 4.0);
        final b4Pos = _bandPoint(rect, 15000 / 16383, 0.0);
        final bgPos = Offset(rect.left + rect.width * 0.5, rect.bottom - 10);

        // Select Band 3 first so keyboard focus is on Band 3.
        await _mouseClick(tester, b3Pos);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band3',
        );

        // 1) Wheel up over Band 1 (Peak): writes ONLY Band 1 Q (48 -> 49), no scroll, readout updates immediately, NO focus theft!
        final scrollBefore = scrollable.position.pixels;
        final mouse = TestPointer(91, PointerDeviceKind.mouse);
        tester.binding.handlePointerEvent(mouse.hover(b1Pos));
        tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -40)));
        await tester.pump();

        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, _paramNum(slot, '1:1:Q'));
        expect(writes.single.value, 49);
        expect(scrollable.position.pixels, scrollBefore);
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        expect(find.textContaining('Q 0.742'), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
          reason: 'wheel edit shows neutral readout without status badge',
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band3',
          reason: 'wheel must not steal focus from Band 3',
        );

        // 2) Wheel up over Band 2 (2nd-order LP at Q=127 max): consumes scroll (no page jump), zero no-op writes, readout shows Band 2!
        writes.clear();
        tester.binding.handlePointerEvent(mouse.hover(b2Pos));
        tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -40)));
        await tester.pump();
        expect(writes, isEmpty);
        expect(scrollable.position.pixels, scrollBefore);
        expect(
          find.textContaining('Channel 1 · Band 2 · Low pass (2nd)'),
          findsOneWidget,
        );
        expect(find.textContaining('Q 18.0'), findsOneWidget);

        // Wheel down over Band 2 steps 127 -> 126.
        tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, 40)));
        await tester.pump();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, _paramNum(slot, '1:2:Q'));
        expect(writes.single.value, 126);

        // 3) Wheel over Low shelf (Band 3), 1st-order HP (Band 4), and empty plot background -> ZERO writes & normal page scroll!
        for (final pos in [b3Pos, b4Pos, bgPos]) {
          writes.clear();
          scrollable.position.jumpTo(0);
          await tester.pump();
          tester.binding.handlePointerEvent(mouse.hover(pos));
          tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, 80)));
          await tester.pump();
          expect(writes, isEmpty);
          expect(scrollable.position.pixels, greaterThan(0));
        }

        // 4) Ambiguous overlapping Peak handles -> wheel passes through to scroll with ZERO writes!
        final overlapSlot = _withParamValues(slot, {
          _paramNum(slot, '1:2:Type'): 6,
          _paramNum(slot, '1:2:Frequency'): 2500,
          _paramNum(slot, '1:2:Gain'): 20,
          _paramNum(slot, '1:2:Q'): 60,
        });
        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: overlapSlot,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pump();
        writes.clear();
        scrollable.position.jumpTo(0);
        await tester.pump();
        final newRect = tester.getRect(surface);
        final overlapPos = _bandPoint(newRect, 2500 / 16383, 2.0);
        tester.binding.handlePointerEvent(mouse.hover(overlapPos));
        tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, 80)));
        await tester.pump();
        expect(writes, isEmpty);
        expect(scrollable.position.pixels, greaterThan(0));
      },
    );

    testWidgets(
      'responsive layout stability across narrow/wide/2x text scale, all-bands-disabled state, and existing Type/precision fallback controls',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 6000,
            '1:1:Gain': 45,
            '1:1:Q': 50,
            '1:2:Type': 4,
            '1:2:Frequency': 12000,
            '1:2:Gain': -35,
          },
        );

        for (final cfg in const [
          (size: Size(360, 740), scale: 1.0, tag: 'narrow-1x'),
          (size: Size(1000, 740), scale: 1.0, tag: 'wide-1x'),
          (size: Size(360, 820), scale: 2.0, tag: 'narrow-2x'),
        ]) {
          await tester.binding.setSurfaceSize(cfg.size);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: cfg.size,
                textScaler: TextScaler.linear(cfg.scale),
              ),
              child: _EqHarness(
                key: ValueKey('resp:${cfg.tag}'),
                cubit: cubit,
                slot: slot,
                source: eqSource,
                units: metadataUnits,
              ),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));

          final readout = find.byKey(
            const ValueKey('algorithm-controller-canvas-readout'),
          );
          final surface = find.byKey(
            const ValueKey('algorithm-controller-canvas-surface'),
          );
          final h0 = tester.getSize(readout).height;
          final y0 = tester.getTopLeft(surface).dy;

          final rect = tester.getRect(surface);
          await _mouseClick(tester, _bandPoint(rect, 6000 / 16383, 4.5));
          expect(tester.getSize(readout).height, h0, reason: cfg.tag);
          expect(tester.getTopLeft(surface).dy, y0, reason: cfg.tag);

          // Toggle all bands disabled -> readout stays mounted at exact same height, zero jump!
          final allDisabled = _withParamValues(slot, {
            for (final param in slot.parameters)
              if (param.name.endsWith(':Enable')) param.parameterNumber: 0,
          });
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: cfg.size,
                textScaler: TextScaler.linear(cfg.scale),
              ),
              child: _EqHarness(
                key: ValueKey('resp:${cfg.tag}'),
                cubit: cubit,
                slot: allDisabled,
                source: eqSource,
                units: metadataUnits,
              ),
            ),
          );
          await tester.pump();
          expect(
            find.textContaining('All bands disabled'),
            findsOneWidget,
            reason: cfg.tag,
          );
          expect(tester.getSize(readout).height, h0, reason: cfg.tag);
          expect(tester.getTopLeft(surface).dy, y0, reason: cfg.tag);
          expect(tester.takeException(), isNull, reason: cfg.tag);
        }

        // Verify existing in-band Type choice UI and precision fallback controls remain wired.
        await tester.binding.setSurfaceSize(const Size(900, 900));
        await tester.pumpWidget(
          _EqHarness(
            key: const ValueKey('fallback-controls'),
            cubit: cubit,
            slot: slot,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        expect(find.text('Band 1'), findsNothing);
        expect(find.text('Band 2'), findsNothing);
        expect(find.text('Bus width'), findsOneWidget);

        // Select Band 1 on plot and tap Type rail ("Low shelf") -> writes ONLY 1:1:Type = 4!
        final fallbackSurface = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        await _mouseClick(
          tester,
          _bandPoint(tester.getRect(fallbackSurface), 6000 / 16383, 4.5),
        );
        writes.clear();
        final lowShelfRailBtn = find.byKey(
          const ValueKey('algorithm-controller-canvas-choice-option:ls'),
        );
        await tester.ensureVisible(lowShelfRailBtn);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await tester.tap(lowShelfRailBtn);
        await tester.pump();

        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, _paramNum(slot, '1:1:Type'));
        expect(writes.single.value, 4);
        expect(writes.single.changing, isFalse);

        await tester.binding.setSurfaceSize(null);
      },
    );
  });

  group('F1: real DistingCubit conservative feedback and display string handling', () {
    Future<({DistingCubit realCubit, _FakeEqMidiCommand midi, Slot slot})>
    createRealEqCubit(
      WidgetTester tester, {
      int channels = 1,
      int bands = 2,
      Map<String, int> overrides = const {},
      Map<String, String> displayStrings = const {},
      String? Function(int algoIdx, int paramNum)? stringReply,
    }) async {
      SharedPreferences.setMockInitialValues({
        'inter_message_delay_ms': 0,
        'request_timeout_ms': 40,
      });
      await SettingsService().init();
      final db = _MockAppDatabase();
      final dao = _MockMetadataDao();
      when(() => db.metadataDao).thenReturn(dao);
      when(() => dao.hasCachedAlgorithms()).thenAnswer((_) async => false);
      when(() => dao.getAllUnits()).thenAnswer((_) async => []);
      when(() => dao.getOrderedUnitStrings()).thenAnswer((_) async => []);
      when(() => dao.getAllAlgorithms()).thenAnswer((_) async => []);
      when(
        () => dao.getAlgorithmInfoCache(
          any(),
          cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
        ),
      ).thenAnswer((_) async => null);
      when(() => dao.saveAlgorithmInfoCache(any(), any()))
          .thenAnswer((_) async {});

      final slot = await _eqpaSlot(
        resolver,
        channels: channels,
        bands: bands,
        overrides: overrides,
        displayStrings: displayStrings,
      );
      final midi = _FakeEqMidiCommand(stringReply: stringReply);
      final input = _makeEqEndpoint('eq-in', 'disting NT', MidiPortType.IN);
      final output = _makeEqEndpoint('eq-out', 'disting NT', MidiPortType.OUT);
      midi.availableDevices.addAll([input, output]);
      final deviceMap = midi.deviceValues.putIfAbsent(4, () => {});
      for (final pv in slot.values) {
        deviceMap[pv.parameterNumber] = pv.value;
      }

      final realCubit = DistingCubit(
        db,
        midiCommand: midi,
        isWindowsOverride: false,
        isLinuxOverride: false,
      );
      await realCubit.initialize();
      await _awaitEqWhilePumping(
        tester,
        realCubit.connectToDevices(input, output, 0),
      );
      final connectedSync = realCubit.state as DistingStateSynchronized;
      final slots = List<Slot>.generate(5, (_) => slot);
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      realCubit.emit(
        connectedSync.copyWith(slots: slots, unitStrings: metadataUnits),
      );
      midi.traffic.clear();
      return (realCubit: realCubit, midi: midi, slot: slot);
    }

    String readoutSemanticValue(WidgetTester tester) =>
        (tester.widget(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-readout'))
              .first,
        ) as Semantics).properties.value ??
        '';

    String targetSemanticValue(WidgetTester tester, String targetId) =>
        (tester.widget(
          find
              .byKey(ValueKey('algorithm-controller-canvas-target:$targetId'))
              .first,
        ) as Semantics).properties.value ??
        '';

    String statusBadgeText(WidgetTester tester) {
      final f = find.byKey(
        const ValueKey('algorithm-controller-canvas-readout-status'),
      );
      if (f.evaluate().isEmpty) return '<none>';
      return find
          .descendant(of: f.first, matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join();
    }

    testWidgets(
      'P1+P5 regression on real DistingCubit + ParameterUpdateQueue: wheel and drag keep modeled Frequency and Q, and neutral post-edit status through delayed refresh',
      (tester) async {
        final env = await createRealEqCubit(
          tester,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 5,
            '1:2:Frequency': 12000,
            '1:2:Gain': 20,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Q': '0.71',
            '1:1:Gain': '+5.0 dB',
            '1:2:Frequency': '6.20 kHz',
            '1:2:Gain': '+2.0 dB',
          },
          stringReply: (algoIdx, paramNum) => '800 Hz',
        );
        addTearDown(() async {
          await env.realCubit.close();
          await env.midi.closeControllers();
        });

        final freqParam = _paramNum(env.slot, '1:1:Frequency');
        final b2FreqParam = _paramNum(env.slot, '1:2:Frequency');

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: env.realCubit,
            slotIndex: 4,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final c = _bandPoint(rect, 2800 / 16383, 5.0);
        final b2Pos = _bandPoint(rect, 12000 / 16383, 2.0);

        // 1) Selection uses modeled Frequency and neutral status.
        await _mouseClick(tester, c);
        expect(statusBadgeText(tester), '<none>');
        final afterClick = readoutSemanticValue(tester);
        expect(
          afterClick,
          contains('Frequency 37 Hz · Gain +5.0 dB · Q 0.910'),
        );
        expect(afterClick, isNot(contains('(Synced)')));

        // 2) The wheel updates the raw and displayed Q together.
        final pointer = TestPointer(11, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(pointer.hover(c));
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
        await tester.pump();

        expect(statusBadgeText(tester), '<none>');
        final afterWheel = readoutSemanticValue(tester);
        expect(afterWheel, contains('Frequency 37 Hz'));
        expect(afterWheel, contains('Q 0.948'));
        expect(afterWheel, isNot(contains('Q 0.71')));
        expect(afterWheel, isNot(contains('Unconfirmed')));
        expect(afterWheel, isNot(contains('(Synced)')));
        expect(afterWheel, isNot(contains('Sent')));
        expect(
          targetSemanticValue(tester, 'eq-ch1-band1'),
          contains('1:1:Q 0.948'),
        );

        // 3) Drag Frequency horizontally: Editing during gesture uses the requested value.
        final drag = await tester.startGesture(
          c,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(c + const Offset(200, 0));
        await tester.pump();

        final duringDrag = readoutSemanticValue(tester);
        expect(statusBadgeText(tester), 'Editing');
        expect(duringDrag, isNot(contains('Frequency 140 Hz')));
        expect(duringDrag, contains('(Editing)'));
        expect(duringDrag, isNot(contains('(Synced)')));
        expect(duringDrag, isNot(contains('Unconfirmed')));
        final draggedFreq = (env.realCubit.state as DistingStateSynchronized)
            .slots[4]
            .values[freqParam]
            .value;
        expect(draggedFreq, greaterThan(2800));
        expect(
          duringDrag,
          contains('Frequency ${_modelFrequencyLabel(draggedFreq)}'),
        );

        // 4) Release -> neutral readout (never Unconfirmed, Synced or Sent), modeled value preserved.
        await drag.up();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        final afterRelease = readoutSemanticValue(tester);
        expect(
          afterRelease,
          contains('Frequency ${_modelFrequencyLabel(draggedFreq)}'),
        );
        expect(afterRelease, contains('Q 0.948'));
        expect(afterRelease, isNot(contains('Unconfirmed')));
        expect(afterRelease, isNot(contains('(Editing)')));
        expect(afterRelease, isNot(contains('(Synced)')));

        // 5) Let real scheduleParameterRefresh (300ms), ParameterUpdateQueue (0x46 + 0x50),
        // elapsed timeout (3s), and an unrelated Band 2 stream emit all complete:
        // status stays neutral with the same readout values.
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(seconds: 3));
        expect(
          env.midi.traffic.where((t) => t.startsWith('readAll:4')),
          isNotEmpty,
          reason: 'baseline scheduleParameterRefresh must still run',
        );

        final syncNow = env.realCubit.state as DistingStateSynchronized;
        final unrelatedSlots = List<Slot>.from(syncNow.slots);
        unrelatedSlots[4] = _withParamValues(unrelatedSlots[4], {
          b2FreqParam: 11800,
        });
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        env.realCubit.emit(syncNow.copyWith(slots: unrelatedSlots));
        await tester.pump();

        expect(statusBadgeText(tester), '<none>');
        final afterRefresh = readoutSemanticValue(tester);
        expect(
          afterRefresh,
          contains('Frequency ${_modelFrequencyLabel(draggedFreq)}'),
        );
        expect(afterRefresh, contains('Q 0.948'));
        expect(afterRefresh, isNot(contains('140 Hz')));
        expect(afterRefresh, isNot(contains('0.71')));
        expect(afterRefresh, isNot(contains('Unconfirmed')));
        expect(afterRefresh, isNot(contains('(Synced)')));
        expect(afterRefresh, isNot(contains('(Adjusted')));

        // 6) Selection uses the independent Frequency value for each band.
        await _mouseClick(tester, b2Pos);
        expect(statusBadgeText(tester), '<none>');
        expect(readoutSemanticValue(tester), contains('Frequency 2.56 kHz'));
        expect(readoutSemanticValue(tester), isNot(contains('(Synced)')));

        final movedB1 = _bandPoint(rect, draggedFreq / 16383, 5.0);
        await _mouseClick(tester, movedB1);
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Frequency ${_modelFrequencyLabel(draggedFreq)}'),
        );
        expect(readoutSemanticValue(tester), isNot(contains('Unconfirmed')));
      },
    );

    testWidgets(
      'follows subsequent Cubit value changes without holding a hard local override or implying device origin, formats edited Gain in dB without stale string, and handles semantic actions truthfully',
      (tester) async {
        final env = await createRealEqCubit(
          tester,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 0,
            '1:2:Frequency': 12000,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
          },
        );
        addTearDown(() async {
          await env.realCubit.close();
          await env.midi.closeControllers();
        });

        final freqParam = _paramNum(env.slot, '1:1:Frequency');
        final gainParam = _paramNum(env.slot, '1:1:Gain');
        final qParam = _paramNum(env.slot, '1:1:Q');

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: env.realCubit,
            slotIndex: 4,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final c = _bandPoint(rect, 2800 / 16383, 5.0);

        // 1) Drag Frequency + Gain diagonally: Gain MUST format from dB metadata (never stale "+5.0 dB"),
        // Frequency uses the display model.
        final drag = await tester.startGesture(
          c,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(c + const Offset(140, -30));
        await tester.pump();
        final draggedGain = (env.realCubit.state as DistingStateSynchronized)
            .slots[4]
            .values[gainParam]
            .value;
        expect(draggedGain, greaterThan(50));
        expect(statusBadgeText(tester), 'Editing');
        final duringDiag = readoutSemanticValue(tester);
        expect(duringDiag, isNot(contains('+5.0 dB')));
        expect(duringDiag, contains('dB'));
        expect(duringDiag, isNot(contains('140 Hz')));

        await drag.up();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');

        // 2) Device refresh or external control updates Frequency to 4200 on the real Cubit:
        // let the queued setParameterValue flush first, then simulate hardware clamping to 4200
        // before the 300ms debounced refresh fires. Canvas follows the modeled value for raw 4200 immediately
        // rather than holding its previous requested value, WITHOUT claiming Synced, Adjusted, or Unconfirmed!
        await tester.pump(const Duration(milliseconds: 100));
        env.midi.deviceValues[4]![freqParam] = 4200;
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        expect(
          (env.realCubit.state as DistingStateSynchronized)
              .slots[4]
              .values[freqParam]
              .value,
          4200,
        );
        expect(statusBadgeText(tester), '<none>');
        final afterFollow = readoutSemanticValue(tester);
        expect(afterFollow, contains('Frequency 72 Hz'));
        expect(afterFollow, isNot(contains('140 Hz')));
        expect(afterFollow, isNot(contains('Unconfirmed')));
        expect(afterFollow, isNot(contains('(Synced)')));
        expect(afterFollow, isNot(contains('Adjusted')));

        // 3) Wheel Q 54 -> 55, then external Cubit emit changes Q -> 60:
        // wheel session must NOT hold a hard local override of 55!
        final updatedPos = _bandPoint(rect, 4200 / 16383, draggedGain / 10.0);
        final pointer = TestPointer(21, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(pointer.hover(updatedPos));
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
        await tester.pump();
        expect(
          (env.realCubit.state as DistingStateSynchronized)
              .slots[4]
              .values[qParam]
              .value,
          55,
        );
        expect(readoutSemanticValue(tester), contains('Q 0.948'));
        expect(statusBadgeText(tester), '<none>');

        final syncState = env.realCubit.state as DistingStateSynchronized;
        final externalQSlots = List<Slot>.from(syncState.slots);
        externalQSlots[4] = _withParamValues(externalQSlots[4], {qParam: 60});
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        env.realCubit.emit(syncState.copyWith(slots: externalQSlots));
        await tester.pump();
        await tester.pump();
        expect(
          (env.realCubit.state as DistingStateSynchronized)
              .slots[4]
              .values[qParam]
              .value,
          60,
        );
        expect(readoutSemanticValue(tester), contains('Q 1.16'));
        expect(statusBadgeText(tester), '<none>');

        // 4) Semantic/keyboard adjustment on Band 2 Frequency updates readout & semantics
        // with modeled Frequency and neutral status.
        final semantics = tester.ensureSemantics();
        try {
          await tester.pump();
          final b2Node = tester.getSemantics(
            find.byKey(
              const ValueKey('algorithm-controller-canvas-target:eq-ch1-band2'),
            ),
          );
          b2Node.owner!.performAction(b2Node.id, SemanticsAction.increase);
          await tester.pump();
          expect(statusBadgeText(tester), '<none>');
          expect(readoutSemanticValue(tester), contains('Band 2'));
          expect(readoutSemanticValue(tester), contains('Frequency 2.81 kHz'));
          expect(readoutSemanticValue(tester), isNot(contains('Unconfirmed')));
          expect(
            targetSemanticValue(tester, 'eq-ch1-band2'),
            contains('1:2:Frequency 2.81 kHz'),
          );
        } finally {
          semantics.dispose();
        }
        await tester.pump(const Duration(milliseconds: 400));
      },
    );

    testWidgets(
      'same-session Type/Enable changes never claim Synced or reuse stale strings; slot rebuild preserves the neutral readout while slot replacement, preset change, and reconnect clear ownership',
      (tester) async {
        final env = await createRealEqCubit(
          tester,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 0,
            '1:2:Frequency': 12000,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
          },
        );
        addTearDown(() async {
          await env.realCubit.close();
          await env.midi.closeControllers();
        });

        final freqParam = _paramNum(env.slot, '1:1:Frequency');
        final typeParam = _paramNum(env.slot, '1:1:Type');
        final enableParam = _paramNum(env.slot, '1:1:Enable');

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: env.realCubit,
            slotIndex: 4,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final c = _bandPoint(rect, 2800 / 16383, 5.0);

        // Edit Q and Frequency on Peak.
        final pointer = TestPointer(41, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(pointer.hover(c));
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -100)));
        await tester.pump();
        final drag = await tester.startGesture(
          c,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(c + const Offset(120, 0));
        await drag.up();
        await tester.pump();

        final editedFreq = (env.realCubit.state as DistingStateSynchronized)
            .slots[4]
            .values[freqParam]
            .value;
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Frequency ${_modelFrequencyLabel(editedFreq)}'),
        );
        expect(readoutSemanticValue(tester), isNot(contains('Unconfirmed')));

        // 1) Same-session Type change Peak -> 1st-order Low pass (0):
        // Frequency stays modeled with neutral status.
        void emitSlotTransform(Slot Function(Slot) transform) {
          final st = env.realCubit.state as DistingStateSynchronized;
          final nextSlots = List<Slot>.from(st.slots);
          nextSlots[4] = transform(nextSlots[4]);
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          env.realCubit.emit(st.copyWith(slots: nextSlots));
        }

        emitSlotTransform((s) => _withParamValues(s, {typeParam: 0}));
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        final afterLp1 = readoutSemanticValue(tester);
        expect(afterLp1, contains('Low pass (1st)'));
        expect(
          afterLp1,
          contains('Frequency ${_modelFrequencyLabel(editedFreq)}'),
        );
        expect(afterLp1, isNot(contains('140 Hz')));
        expect(afterLp1, isNot(contains('Unconfirmed')));
        expect(afterLp1, isNot(contains('(Synced)')));
        expect(afterLp1, isNot(contains('Q ')));

        // Change Type back to Peak (6) in same session -> Frequency and Q stay modeled.
        emitSlotTransform((s) => _withParamValues(s, {typeParam: 6}));
        await tester.pump();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        final backToPeak = readoutSemanticValue(tester);
        expect(
          backToPeak,
          contains('Frequency ${_modelFrequencyLabel(editedFreq)}'),
        );
        expect(backToPeak, contains('Q 0.948'));
        expect(backToPeak, isNot(contains('140 Hz')));
        expect(backToPeak, isNot(contains('0.71')));
        expect(backToPeak, isNot(contains('Unconfirmed')));

        // 2) Same-session Disable -> Enable toggle: disabled clears active readout to idle;
        // re-enabling and selecting Band 1 restores the modeled readout.
        emitSlotTransform((s) => _withParamValues(s, {enableParam: 0}));
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');

        emitSlotTransform((s) => _withParamValues(s, {enableParam: 1}));
        await tester.pump();
        final movedC = _bandPoint(rect, editedFreq / 16383, 5.0);
        await _mouseClick(tester, movedC);
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Frequency ${_modelFrequencyLabel(editedFreq)}'),
        );
        expect(readoutSemanticValue(tester), isNot(contains('140 Hz')));
        expect(readoutSemanticValue(tester), isNot(contains('Unconfirmed')));

        // 3) Same-instance Slot rebuild/recycle carrying stale "140 Hz" string:
        // the late string leaves the modeled readout and neutral status intact.
        emitSlotTransform(
          (s) => Slot(
            algorithm: s.algorithm,
            routing: s.routing,
            pages: s.pages,
            parameters: s.parameters,
            values: List<ParameterValue>.from(s.values),
            enums: s.enums,
            mappings: s.mappings,
            valueStrings: _withDisplayStrings(s, {
              freqParam: '140 Hz',
            }).valueStrings,
          ),
        );
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Frequency ${_modelFrequencyLabel(editedFreq)}'),
        );
        expect(readoutSemanticValue(tester), isNot(contains('140 Hz')));
        expect(readoutSemanticValue(tester), isNot(contains('Unconfirmed')));

        // 4) New-instance Slot replacement (recycled slot with fresh Algorithm instance):
        // clears interaction ownership cleanly back to idle!
        final freshSlot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
          },
          displayStrings: {'1:1:Frequency': '140 Hz'},
        );
        emitSlotTransform((_) => freshSlot);
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Channel 1 · Select or drag a numbered band'),
        );

        // 5) Edit on fresh slot, then Preset rename -> clears interaction ownership back to idle!
        await _mouseClick(tester, c);
        final drag2 = await tester.startGesture(
          c,
          kind: PointerDeviceKind.mouse,
        );
        await drag2.moveTo(c + const Offset(50, 0));
        await drag2.up();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');

        final stBeforePreset = env.realCubit.state as DistingStateSynchronized;
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        env.realCubit.emit(stBeforePreset.copyWith(presetName: 'New Preset'));
        await tester.pump();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Channel 1 · Select or drag a numbered band'),
        );

        // 6) Edit again, then reconnect (new disting manager identity) -> clears ownership back to idle!
        final movedC2 = _bandPoint(
          rect,
          (env.realCubit.state as DistingStateSynchronized)
                  .slots[4]
                  .values[freqParam]
                  .value /
              16383,
          5.0,
        );
        final drag3 = await tester.startGesture(
          movedC2,
          kind: PointerDeviceKind.mouse,
        );
        await drag3.moveTo(movedC2 + const Offset(40, 0));
        await drag3.up();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');

        final stBeforeReconnect =
            env.realCubit.state as DistingStateSynchronized;
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        env.realCubit.emit(
          stBeforeReconnect.copyWith(disting: _MockMidiManager()),
        );
        await tester.pump();
        await tester.pump();
        expect(statusBadgeText(tester), '<none>');
        expect(
          readoutSemanticValue(tester),
          contains('Channel 1 · Select or drag a numbered band'),
        );
        await tester.pump(const Duration(milliseconds: 400));
      },
    );
  });

  group('F2: off-centre badge grab point preservation on canonical eqpa', () {
    testWidgets(
      'P2 regression: off-centre grabs on Peak and shelves write zero Gain on pure horizontal drag, zero Frequency on pure vertical drag, smooth diagonal, and never re-anchor across optimistic rebuilds or crossings',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 3,
          overrides: {
            '1:1:Type': 6, // Peak
            '1:1:Frequency': 4000,
            '1:1:Gain': 0,
            '1:1:Q': 54,
            '1:2:Type': 4, // Low shelf
            '1:2:Frequency': 9000,
            '1:2:Gain': 20, // +2.0 dB
            '1:3:Type': 5, // High shelf
            '1:3:Frequency': 13500,
            '1:3:Gain': -30, // -3.0 dB
          },
        );
        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: cubit,
            slotIndex: 4,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final radiusPx = 0.072 * math.min(rect.width, rect.height);
        final b1Freq = _paramNum(slot, '1:1:Frequency');
        final b1Gain = _paramNum(slot, '1:1:Gain');
        final b2Freq = _paramNum(slot, '1:2:Frequency');
        final b2Gain = _paramNum(slot, '1:2:Gain');
        final b3Freq = _paramNum(slot, '1:3:Frequency');
        final b3Gain = _paramNum(slot, '1:3:Gain');

        // 1) Exact P2 repro on Peak: grab 0.6*radiusPx ABOVE centre, move +10px then +60px horizontally,
        // then continue past Band 2 (crossing under optimistic rebuilds!), then release.
        final b1Center = _bandPoint(rect, 4000 / 16383, 0.0);
        final p2Start = b1Center + Offset(0, -radiusPx * 0.6);
        final p2Drag = await tester.startGesture(
          p2Start,
          kind: PointerDeviceKind.mouse,
        );
        await p2Drag.moveTo(p2Start + const Offset(10, 0));
        await tester.pump();
        final firstFreq = writes.last.value;
        // +10 px from 4000 must move smoothly by ~247, no initial jump!
        expect(firstFreq, inInclusiveRange(4150, 4350));
        await p2Drag.moveTo(p2Start + const Offset(60, 0));
        await tester.pump();
        // Cross past Band 2 at x=9000 without re-anchoring!
        await p2Drag.moveTo(p2Start + const Offset(300, 0));
        await tester.pump();
        await p2Drag.up();
        await tester.pump();

        expect(
          writes.where((w) => w.parameterNumber == b1Gain),
          isEmpty,
          reason: 'pure horizontal off-centre drag on Peak must produce ZERO Gain writes including commit',
        );
        expect(
          writes.every((w) => w.parameterNumber == b1Freq),
          isTrue,
          reason: 'only Peak Frequency may be written',
        );
        final crossedFreq = writes.last.value;
        expect(crossedFreq, greaterThan(9000));

        // 2) Pure vertical off-centre grab on Low shelf (grabbed 0.6*radiusPx RIGHT of centre):
        // ZERO Frequency writes including commit, smooth upward Gain delta without initial jump!
        writes.clear();
        final b2Center = _bandPoint(rect, 9000 / 16383, 2.0);
        final vertStart = b2Center + Offset(radiusPx * 0.6, 0);
        final vertDrag = await tester.startGesture(
          vertStart,
          kind: PointerDeviceKind.mouse,
        );
        await vertDrag.moveTo(vertStart + const Offset(0, -12));
        await tester.pump();
        expect(
          writes.where((w) => w.parameterNumber == b2Freq),
          isEmpty,
          reason: 'pure vertical off-centre drag on Low shelf must produce ZERO Frequency writes',
        );
        expect(writes.last.parameterNumber, b2Gain);
        expect(writes.last.value, greaterThan(20));
        await vertDrag.moveTo(vertStart + const Offset(0, -32));
        await tester.pump();
        await vertDrag.up();
        await tester.pump();
        expect(
          writes.every((w) => w.parameterNumber == b2Gain),
          isTrue,
          reason: 'pure vertical drag including commit must write ONLY Gain',
        );

        // 3) Off-centre click below threshold on High shelf -> selection only, ZERO writes!
        writes.clear();
        final b3Center = _bandPoint(rect, 13500 / 16383, -3.0);
        final b3OffCenter = b3Center + Offset(-radiusPx * 0.5, radiusPx * 0.5);
        await _mouseClick(tester, b3OffCenter);
        expect(writes, isEmpty);

        // 4) Deliberate diagonal off-centre drag on High shelf -> BOTH Frequency and Gain change smoothly,
        // zero Q/Type writes!
        final diagDrag = await tester.startGesture(
          b3OffCenter,
          kind: PointerDeviceKind.mouse,
        );
        await diagDrag.moveTo(b3OffCenter + const Offset(-40, -24));
        await tester.pump();
        await diagDrag.up();
        await tester.pump();
        final writtenParams = writes.map((w) => w.parameterNumber).toSet();
        expect(writtenParams, {b3Freq, b3Gain});
        expect(
          writes.lastWhere((w) => w.parameterNumber == b3Freq).value,
          lessThan(13500),
        );
        expect(
          writes.lastWhere((w) => w.parameterNumber == b3Gain).value,
          greaterThan(-30),
        );
      },
    );

    testWidgets(
      'off-centre grabs on 1st-order and 2nd-order pass filters produce smooth Frequency with no initial jump and zero Gain/Q/Type writes',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 0, // 1st-order LP
            '1:1:Frequency': 5000,
            '1:2:Type': 3, // 2nd-order HP
            '1:2:Frequency': 11000,
            '1:2:Q': 64,
          },
        );
        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: cubit,
            slotIndex: 4,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final radiusPx = 0.072 * math.min(rect.width, rect.height);

        for (final testCase in [
          (paramName: '1:1:Frequency', initialFreq: 5000),
          (paramName: '1:2:Frequency', initialFreq: 11000),
        ]) {
          writes.clear();
          final freqParam = _paramNum(slot, testCase.paramName);
          final center = _bandPoint(rect, testCase.initialFreq / 16383, 0.0);
          // Grab 0.65*radiusPx LEFT of centre, then move RIGHT by +10px (still left of centre!).
          // Absolute mapping would jump LEFT (< initialFreq); preserved grab MUST move RIGHT (> initialFreq)!
          final start = center + Offset(-radiusPx * 0.65, -radiusPx * 0.4);
          final drag = await tester.startGesture(
            start,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveTo(start + const Offset(10, -25));
          await tester.pump();
          expect(writes, isNotEmpty, reason: testCase.paramName);
          expect(
            writes.first.value,
            greaterThan(testCase.initialFreq),
            reason:
                '${testCase.paramName}: moving +10px right from left-of-centre grab must increase Frequency with no initial leftward jump',
          );
          await drag.up();
          await tester.pump();
          expect(
            writes.every((w) => w.parameterNumber == freqParam),
            isTrue,
            reason:
                '${testCase.paramName}: pass filter must write ONLY Frequency',
          );
        }
      },
    );

    testWidgets(
      'overlap focus ownership + off-centre drag moves focused band only with zero Gain write and immediate dim restore on release and cancel',
      (tester) async {
        final events = <AlgorithmControllerCanvasInteractionEvent>[];
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 3,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 6000,
            '1:1:Gain': 20,
            '1:2:Type': 6,
            '1:2:Frequency': 6000,
            '1:2:Gain': 20,
            '1:3:Type': 6,
            '1:3:Frequency': 13000,
            '1:3:Gain': 0,
          },
        );
        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(900, 750));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final repaintKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: repaintKey,
            child: _LiveEqHarness(
              cubit: cubit,
              slotIndex: 4,
              source: eqSource,
              units: metadataUnits,
              onCanvasInteraction: events.add,
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        final radiusPx = 0.072 * math.min(rect.width, rect.height);
        final stackCenter = _bandPoint(rect, 6000 / 16383, 2.0);
        final b3Center = _bandPoint(rect, 13000 / 16383, 0.0);

        // Cycle overlap stack from Band 1 -> Band 2 with zero writes.
        await _mouseClick(tester, stackCenter);
        await _mouseClick(tester, stackCenter);
        expect(writes, isEmpty);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band2',
        );

        // Off-centre horizontal drag on overlap moves focused Band 2 Frequency ONLY (no Gain write, no jump!).
        final b2Freq = _paramNum(slot, '1:2:Frequency');
        final b2Gain = _paramNum(slot, '1:2:Gain');
        final offStart = stackCenter + Offset(0, -radiusPx * 0.6);
        final beforeDrag = await _captureImage(tester, repaintKey);
        final drag = await tester.startGesture(
          offStart,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(offStart + const Offset(50, 0));
        await tester.pump();
        final duringDrag = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(duringDrag, b3Center, 14),
          isNot(_regionSignature(beforeDrag, b3Center, 14)),
          reason: 'Band 3 must dim during Band 2 drag',
        );
        await drag.up();
        await tester.pump();
        final afterRelease = await _captureImage(tester, repaintKey);
        expect(
          _regionSignature(afterRelease, b3Center, 14),
          isNot(_regionSignature(duringDrag, b3Center, 14)),
          reason: 'Band 3 dimming must restore immediately on release',
        );
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == b2Freq), isTrue);
        expect(writes.where((w) => w.parameterNumber == b2Gain), isEmpty);
      },
    );
  });

  group('EQ framing, disclaimer removal, and neutral post-edit readout', () {
    testWidgets(
      'restores baseline 12px EQ Parametric title offset, adds exact +16px above each channel selected-band readout without padding channel summaries or slot header, keeps disclaimer absent, and places stationary choice rail below each chart',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 3,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '2:1:Type': 6,
            '2:1:Frequency': 5000,
            '2:1:Gain': 30,
            '2:1:Q': 64,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
          },
        );
        final baselineEqSource = eqSource.replaceFirst(
          '        readout_top_spacing = 16,\n',
          '',
        );
        expect(baselineEqSource, isNot(eqSource));

        for (final cfg in const [
          (size: Size(840, 1650), scale: 1.0, label: 'wide-1x'),
          (size: Size(360, 1650), scale: 1.0, label: 'compact-1x'),
          (size: Size(840, 1950), scale: 2.0, label: 'wide-2x'),
          (size: Size(360, 2100), scale: 2.0, label: 'compact-2x'),
        ]) {
          await tester.binding.setSurfaceSize(cfg.size);

          Future<
            ({
              double headerFromOrigin,
              double headerToChannel1,
              double ch1SummaryToReadout,
              double ch2SummaryToReadout,
              double ch1ReadoutToChart,
              double ch1ChartToRail,
              double ch2ChartToRail,
              double? ch1RailToQSlider,
              double? ch2RailToQSlider,
              double ch1QSliderToBusWidth,
              double ch2QSliderToBusWidth,
            })
          >
          measureSource(String source, String keyTag) async {
            final sectionController = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sectionController.dispose);
            await tester.pumpWidget(
              MediaQuery(
                data: MediaQueryData(
                  size: cfg.size,
                  textScaler: TextScaler.linear(cfg.scale),
                ),
                child: MaterialApp(
                  key: ValueKey('measure:$keyTag:${cfg.label}'),
                  theme: ThemeData.dark(useMaterial3: true),
                  home: BlocProvider<DistingCubit>.value(
                    value: cubit,
                    child: Scaffold(
                      body: LuaAlgorithmControllerView(
                        definition: const AlgorithmControllerDefinition(
                          id: 'builtin.parametric-eq',
                          algorithmGuid: 'eqpa',
                          name: 'Parametric EQ controller',
                          assetPath:
                              'assets/algorithm_controllers/parametric_eq.lua',
                        ),
                        slot: slot,
                        slotIndex: slot.algorithm.algorithmIndex,
                        units: metadataUnits,
                        sectionController: sectionController,
                        sourceLoader: (_) async => source,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle(const Duration(milliseconds: 500));
            sectionController.controllerFor('root/0').expand();
            sectionController.controllerFor('root/1').expand();
            await tester.pumpAndSettle(const Duration(milliseconds: 500));

            final originY = tester
                .getTopLeft(find.byType(LuaAlgorithmControllerView))
                .dy;
            final headerTop = tester.getTopLeft(find.text('EQ Parametric')).dy;
            final ch1Top = tester.getTopLeft(find.text('Channel 1')).dy;
            final ch1SummaryBottom = tester
                .getBottomLeft(
                  find
                      .ancestor(
                        of: find.text('Channel 1'),
                        matching: find.byType(ListTile),
                      )
                      .first,
                )
                .dy;
            final ch2SummaryBottom = tester
                .getBottomLeft(
                  find
                      .ancestor(
                        of: find.text('Channel 2'),
                        matching: find.byType(ListTile),
                      )
                      .first,
                )
                .dy;
            final readouts = find.byKey(
              const ValueKey('algorithm-controller-canvas-readout'),
            );
            final ch1ReadoutRect = tester.getRect(readouts.at(0));
            final ch2ReadoutRect = tester.getRect(readouts.at(1));
            final plotFrames = find.byType(
              AlgorithmControllerCanvasPlotFrameView,
            );
            final surfaces = find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            );
            final ch1ChartRect = tester.getRect(
              plotFrames.evaluate().isNotEmpty
                  ? plotFrames.at(0)
                  : surfaces.at(0),
            );
            final ch2ChartRect = tester.getRect(
              plotFrames.evaluate().isNotEmpty
                  ? plotFrames.at(1)
                  : surfaces.at(1),
            );
            final rails = find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-rail'),
            );
            final ch1RailRect = tester.getRect(rails.at(0));
            final ch2RailRect = tester.getRect(rails.at(1));
            final qSliders = find.byKey(
              const ValueKey('algorithm-controller-canvas-selection-slider'),
            );
            final hasQSliders = qSliders.evaluate().length == 2;
            final ch1QSliderRect = hasQSliders
                ? tester.getRect(qSliders.at(0))
                : null;
            final ch2QSliderRect = hasQSliders
                ? tester.getRect(qSliders.at(1))
                : null;
            final busWidthLabels = find.text('Bus width');
            final ch1BusWidthTop = tester
                .getTopLeft(
                  find
                      .ancestor(
                        of: busWidthLabels.at(0),
                        matching: find.byType(Row),
                      )
                      .first,
                )
                .dy;
            final ch2BusWidthTop = tester
                .getTopLeft(
                  find
                      .ancestor(
                        of: busWidthLabels.at(1),
                        matching: find.byType(Row),
                      )
                      .first,
                )
                .dy;

            return (
              headerFromOrigin: headerTop - originY,
              headerToChannel1: ch1Top - headerTop,
              ch1SummaryToReadout: ch1ReadoutRect.top - ch1SummaryBottom,
              ch2SummaryToReadout: ch2ReadoutRect.top - ch2SummaryBottom,
              ch1ReadoutToChart: ch1ChartRect.top - ch1ReadoutRect.bottom,
              ch1ChartToRail: ch1RailRect.top - ch1ChartRect.bottom,
              ch2ChartToRail: ch2RailRect.top - ch2ChartRect.bottom,
              ch1RailToQSlider: ch1QSliderRect == null
                  ? null
                  : ch1QSliderRect.top - ch1RailRect.bottom,
              ch2RailToQSlider: ch2QSliderRect == null
                  ? null
                  : ch2QSliderRect.top - ch2RailRect.bottom,
              ch1QSliderToBusWidth: ch1QSliderRect == null
                  ? ch1BusWidthTop - ch1RailRect.bottom
                  : ch1BusWidthTop - ch1QSliderRect.bottom,
              ch2QSliderToBusWidth: ch2QSliderRect == null
                  ? ch2BusWidthTop - ch2RailRect.bottom
                  : ch2BusWidthTop - ch2QSliderRect.bottom,
            );
          }

          final baseline = await measureSource(baselineEqSource, 'baseline');
          final updated = await measureSource(eqSource, 'updated');

          expect(
            updated.headerFromOrigin,
            12.0,
            reason:
                '${cfg.label}: EQ Parametric title offset restored to baseline 12px',
          );
          expect(
            updated.headerFromOrigin - baseline.headerFromOrigin,
            closeTo(0.0, 0.01),
            reason: '${cfg.label}: title gains zero extra padding',
          );
          expect(
            updated.headerToChannel1,
            closeTo(baseline.headerToChannel1, 0.01),
            reason: '${cfg.label}: Channel 1 summary gains zero new padding',
          );
          expect(
            updated.ch1SummaryToReadout - baseline.ch1SummaryToReadout,
            closeTo(16.0, 0.01),
            reason:
                '${cfg.label}: exact +16px above Channel 1 selected-band readout',
          );
          expect(
            updated.ch2SummaryToReadout - baseline.ch2SummaryToReadout,
            closeTo(16.0, 0.01),
            reason:
                '${cfg.label}: exact +16px above Channel 2 selected-band readout',
          );
          expect(
            updated.ch1ReadoutToChart,
            closeTo(8.0, 0.01),
            reason: '${cfg.label}: readout-to-chart gap unchanged at 8px',
          );
          expect(
            updated.ch1ChartToRail,
            closeTo(8.0, 0.01),
            reason: '${cfg.label}: Channel 1 choice rail sits 8px below chart',
          );
          expect(
            updated.ch2ChartToRail,
            closeTo(8.0, 0.01),
            reason: '${cfg.label}: Channel 2 choice rail sits 8px below chart',
          );
          expect(
            updated.ch1RailToQSlider,
            isNull,
            reason:
                '${cfg.label}: Channel 1 omits standalone Q selection slider',
          );
          expect(
            updated.ch2RailToQSlider,
            isNull,
            reason:
                '${cfg.label}: Channel 2 omits standalone Q selection slider',
          );
          expect(
            updated.ch1QSliderToBusWidth,
            closeTo(10.0, 1.0),
            reason:
                '${cfg.label}: Channel 1 has only standard 10px gap between choice rail and Bus width (no Q slider or disclaimer space)',
          );
          expect(
            updated.ch2QSliderToBusWidth,
            closeTo(10.0, 1.0),
            reason:
                '${cfg.label}: Channel 2 has only standard 10px gap between choice rail and Bus width (no Q slider or disclaimer space)',
          );
          expect(
            find.textContaining('not measured audio'),
            findsNothing,
            reason: '${cfg.label}: disclaimer removed for every channel',
          );
          expect(
            find.textContaining('Illustrative response from current band'),
            findsNothing,
          );
          expect(find.text('Bus width'), findsNWidgets(2));
          expect(find.text('Band 1'), findsNothing);
          expect(tester.takeException(), isNull);
        }

        // Verify global SlotEditorActionBar is untouched and EQ Parametric title is back at baseline 12px.
        await tester.binding.setSurfaceSize(const Size(840, 900));
        final manager = _MockMidiManager();
        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: manager,
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Test',
            algorithms: const [],
            slots: List.generate(5, (_) => slot),
            unitStrings: metadataUnits,
          ),
        );
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: SlotDetailView(
                  slot: slot,
                  slotIndex: slot.algorithm.algorithmIndex,
                  units: metadataUnits,
                  firmwareVersion: FirmwareVersion('1.19.0'),
                  algorithmControllerSections: sections,
                  editorMode: SlotEditorMode.controller,
                  onEditorModeChanged: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final actionBarRect = tester.getRect(find.byType(SlotEditorActionBar));
        final viewTop = tester
            .getTopLeft(find.byType(LuaAlgorithmControllerView))
            .dy;
        final eqHeaderTop = tester.getTopLeft(find.text('EQ Parametric')).dy;
        expect(actionBarRect.bottom, closeTo(viewTop, 0.01));
        expect(eqHeaderTop - viewTop, closeTo(12.0, 0.01));
        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'post-edit EQ readout has zero Unconfirmed or false confirmation in text, tooltip, and semantics across drag release, cancel, wheel, and keyboard while preserving modeled Frequency and off-center drag',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 5,
            '1:2:Frequency': 12600,
            '1:2:Gain': 50,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
          },
        );
        final freqParam = _paramNum(slot, '1:1:Frequency');
        final gainParam = _paramNum(slot, '1:1:Gain');

        for (final cfg in const [
          (size: Size(840, 800), scale: 1.0, label: 'wide-1x'),
          (size: Size(360, 800), scale: 1.0, label: 'compact-1x'),
          (size: Size(360, 900), scale: 2.0, label: 'compact-2x'),
        ]) {
          writes.clear();
          await tester.binding.setSurfaceSize(cfg.size);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: cfg.size,
                textScaler: TextScaler.linear(cfg.scale),
              ),
              child: _EqHarness(
                key: ValueKey('neutral:${cfg.label}'),
                cubit: cubit,
                slot: slot,
                source: eqSource,
                units: metadataUnits,
              ),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));

          final readoutFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-readout'))
              .first;
          final surfaceFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final initialHeight = tester.getSize(readoutFinder).height;
          final initialSurfaceTop = tester.getTopLeft(surfaceFinder).dy;

          void expectCleanPostEditState(String phase) {
            expect(
              find.byKey(
                const ValueKey('algorithm-controller-canvas-readout-status'),
              ),
              findsNothing,
              reason: '${cfg.label} $phase: no status pill post-edit',
            );
            final semValue =
                (tester.widget(readoutFinder) as Semantics).properties.value ??
                '';
            final readoutTooltips = tester
                .widgetList<Tooltip>(
                  find.descendant(
                    of: readoutFinder,
                    matching: find.byType(Tooltip),
                  ),
                )
                .map((tooltip) => tooltip.message ?? '')
                .toList();
            for (final forbidden in const [
              'Unconfirmed',
              'Synced',
              'Adjusted',
              'Sent',
              'Pending',
              'Editing',
            ]) {
              expect(
                semValue,
                isNot(contains(forbidden)),
                reason:
                    '${cfg.label} $phase semantics must not contain $forbidden',
              );
              for (final tooltipMsg in readoutTooltips) {
                expect(
                  tooltipMsg,
                  isNot(contains(forbidden)),
                  reason:
                      '${cfg.label} $phase tooltip must not contain $forbidden',
                );
              }
              expect(find.textContaining(forbidden), findsNothing);
            }
            expect(tester.getSize(readoutFinder).height, initialHeight);
            expect(tester.getTopLeft(surfaceFinder).dy, initialSurfaceTop);
          }

          final rect = tester.getRect(surfaceFinder);
          final b1Center = _bandPoint(rect, 2800 / 16383, 5.0);
          final radius = 0.072 * math.min(rect.width, rect.height);
          final offCenterStart = b1Center + Offset(0, -radius * 0.75);

          // 1) Off-center horizontal drag -> Editing during drag, zero Gain writes, neutral status on release.
          final drag = await tester.startGesture(
            offCenterStart,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveTo(offCenterStart + const Offset(60, 0));
          await tester.pump();
          expect(find.text('Editing'), findsOneWidget);
          expect(tester.getSize(readoutFinder).height, initialHeight);
          expect(tester.getTopLeft(surfaceFinder).dy, initialSurfaceTop);
          expect(
            writes.where((w) => w.parameterNumber == freqParam),
            isNotEmpty,
          );
          expect(
            writes.where((w) => w.parameterNumber == gainParam),
            isEmpty,
            reason: '${cfg.label}: off-center horizontal drag writes zero Gain',
          );

          await drag.up();
          await tester.pump();
          expectCleanPostEditState('release');
          final releaseSem =
              (tester.widget(readoutFinder) as Semantics).properties.value ??
              '';
          expect(releaseSem, matches(r'Frequency [0-9.]+ k?Hz'));
          expect(releaseSem, isNot(contains('(raw)')));
          expect(releaseSem, isNot(contains('140 Hz')));

          // 2) Second drag + pointer-cancel restores neutral status.
          final dragCancel = await tester.startGesture(
            b1Center,
            kind: PointerDeviceKind.mouse,
          );
          await dragCancel.moveTo(b1Center + const Offset(40, 0));
          await tester.pump();
          expect(find.text('Editing'), findsOneWidget);
          await dragCancel.cancel();
          await tester.pump();
          expectCleanPostEditState('cancel');

          // 3) Wheel Q keeps the modeled value and neutral status.
          final mouse = TestPointer(77, PointerDeviceKind.mouse);
          tester.binding.handlePointerEvent(mouse.hover(b1Center));
          tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -40)));
          await tester.pump();
          expectCleanPostEditState('wheel');
          expect(
            (tester.widget(readoutFinder) as Semantics).properties.value,
            contains('Q 0.948'),
          );
          expect(tester.takeException(), isNull);
        }
        await tester.binding.setSurfaceSize(null);
      },
    );
  });

  group('EQ Families Type picker on fixed Rail', () {
    const orderedOptionIds = ['hp1', 'hp2', 'ls', 'pk', 'hs', 'lp1', 'lp2'];
    const expectedCanonicalEnumById = {
      'hp1': 1, // High pass (1st)
      'hp2': 3, // High pass (2nd)
      'ls': 4, // Low shelf
      'pk': 6, // Peak
      'hs': 5, // High shelf
      'lp1': 0, // Low pass (1st)
      'lp2': 2, // Low pass (2nd)
    };

    testWidgets(
      'keeps readout, plot, rail, all 7 buttons, and fallback controls stationary (<=0.5px drift, zero clipping, no scroller) across compact/wide and 1x/2x while switching bands, all 7 types, drag/release, external updates, and idle/sparse states',
      (tester) async {
        final baseSlot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 4,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 4,
            '1:2:Frequency': 6000,
            '1:2:Gain': -40,
            '1:3:Type': 1,
            '1:3:Frequency': 9000,
            '1:4:Type': 2,
            '1:4:Frequency': 13000,
            '1:4:Q': 70,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
            '1:2:Frequency': '520 Hz',
            '1:2:Gain': '-4.0 dB',
            '1:3:Frequency': '1.2 kHz',
            '1:4:Frequency': '4.8 kHz',
            '1:4:Q': '1.40',
          },
        );
        final b1TypeParam = _paramNum(baseSlot, '1:1:Type');

        for (final cfg in const [
          (size: Size(840, 1100), scale: 1.0, label: 'wide-1x'),
          (size: Size(360, 1350), scale: 2.0, label: 'compact-2x'),
        ]) {
          final manager = _MockMidiManager();
          var currentState = _synchronizedState(manager, baseSlot);
          when(() => cubit.state).thenAnswer((_) => currentState);
          when(
            () => cubit.updateParameterValue(
              algorithmIndex: any(named: 'algorithmIndex'),
              parameterNumber: any(named: 'parameterNumber'),
              value: any(named: 'value'),
              userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
            ),
          ).thenAnswer((invocation) async {
            final idx = invocation.namedArguments[#algorithmIndex] as int;
            final p = invocation.namedArguments[#parameterNumber] as int;
            final v = invocation.namedArguments[#value] as int;
            final ch =
                invocation.namedArguments[#userIsChangingTheValue] as bool;
            writes.add((
              algorithmIndex: idx,
              parameterNumber: p,
              value: v,
              changing: ch,
            ));
            final slots = List<Slot>.from(currentState.slots);
            slots[idx] = _withParamValues(slots[idx], {p: v});
            currentState = currentState.copyWith(slots: slots);
            stateStream.add(currentState);
          });

          await tester.binding.setSurfaceSize(cfg.size);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: cfg.size,
                textScaler: TextScaler.linear(cfg.scale),
              ),
              child: _LiveEqHarness(
                key: ValueKey('stability:${cfg.label}'),
                cubit: cubit,
                slotIndex: baseSlot.algorithm.algorithmIndex,
                source: eqSource,
                units: metadataUnits,
              ),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));

          final readoutFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-readout'))
              .first;
          final surfaceFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final railFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-choice-rail'))
              .first;

          // No horizontal Scrollable inside the rail.
          expect(
            find.descendant(of: railFinder, matching: find.byType(Scrollable)),
            findsNothing,
            reason: '${cfg.label}: rail must never add a scroller',
          );

          // Flat type rail: zero Low cut / Shape / High cut family captions.
          for (final family in const ['Low cut', 'Shape', 'High cut']) {
            expect(
              find.byKey(
                ValueKey('algorithm-controller-canvas-choice-family:$family'),
              ),
              findsNothing,
              reason: '${cfg.label}: flat rail must omit family $family',
            );
            expect(
              find.text(family),
              findsNothing,
              reason: '${cfg.label}: flat rail must omit family header $family',
            );
          }

          ({
            Rect readout,
            Rect chart,
            Rect rail,
            double busWidthTop,
            Map<String, Rect> buttons,
          })
          measureAll() {
            expect(
              find.byKey(
                const ValueKey('algorithm-controller-canvas-selection-slider'),
              ),
              findsNothing,
            );
            expect(find.text('Band 1'), findsNothing);
            final busWidthRow = find
                .ancestor(
                  of: find.text('Bus width').first,
                  matching: find.byType(Row),
                )
                .first;
            return (
              readout: tester.getRect(readoutFinder),
              chart: tester.getRect(surfaceFinder),
              rail: tester.getRect(railFinder),
              busWidthTop: tester.getTopLeft(busWidthRow).dy,
              buttons: {
                for (final id in orderedOptionIds)
                  id: tester.getRect(
                    find.byKey(
                      ValueKey('algorithm-controller-canvas-choice-option:$id'),
                    ),
                  ),
              },
            );
          }

          void expectSameGeometry(
            ({
              Rect readout,
              Rect chart,
              Rect rail,
              double busWidthTop,
              Map<String, Rect> buttons,
            })
            baseline,
            String phase,
          ) {
            final now = measureAll();
            void assertRect(Rect a, Rect b, String name) {
              expect(
                (a.left - b.left).abs(),
                lessThanOrEqualTo(0.5),
                reason: '${cfg.label} $phase $name left drift',
              );
              expect(
                (a.top - b.top).abs(),
                lessThanOrEqualTo(0.5),
                reason: '${cfg.label} $phase $name top drift',
              );
              expect(
                (a.width - b.width).abs(),
                lessThanOrEqualTo(0.5),
                reason: '${cfg.label} $phase $name width drift',
              );
              expect(
                (a.height - b.height).abs(),
                lessThanOrEqualTo(0.5),
                reason: '${cfg.label} $phase $name height drift',
              );
            }

            assertRect(now.readout, baseline.readout, 'readout');
            assertRect(now.chart, baseline.chart, 'chart');
            assertRect(now.rail, baseline.rail, 'rail');
            expect(
              (now.busWidthTop - baseline.busWidthTop).abs(),
              lessThanOrEqualTo(0.5),
              reason: '${cfg.label} $phase busWidth top drift',
            );
            for (final id in orderedOptionIds) {
              assertRect(now.buttons[id]!, baseline.buttons[id]!, 'btn:$id');
              // Ensure every button stays strictly inside the rail (no clipping).
              final r = now.buttons[id]!;
              expect(r.left, greaterThanOrEqualTo(now.rail.left - 0.5));
              expect(r.right, lessThanOrEqualTo(now.rail.right + 0.5));
              expect(r.top, greaterThanOrEqualTo(now.rail.top - 0.5));
              expect(r.bottom, lessThanOrEqualTo(now.rail.bottom + 0.5));
            }
          }

          final idleBaseline = measureAll();
          // Verify hit target sizes and 12px glyphs.
          for (final id in orderedOptionIds) {
            final rect = idleBaseline.buttons[id]!;
            expect(
              rect.width,
              greaterThanOrEqualTo(32.0),
              reason: '${cfg.label} $id width >= 32px',
            );
            expect(
              rect.height,
              greaterThanOrEqualTo(36.0),
              reason: '${cfg.label} $id height >= 36px',
            );
            final glyphSize = tester.getSize(
              find.byKey(
                ValueKey('algorithm-controller-canvas-choice-glyph:$id'),
              ),
            );
            expect(glyphSize.height, closeTo(12.0, 0.01));
            expect(glyphSize.width, inInclusiveRange(12.0, 16.0));
          }

          // Select Band 1 -> Band 2 -> Band 3 -> Band 4 -> Band 1.
          final chartRect = idleBaseline.chart;
          await _mouseClick(tester, _bandPoint(chartRect, 2800 / 16383, 5.0));
          expectSameGeometry(idleBaseline, 'select-band1');
          await _mouseClick(tester, _bandPoint(chartRect, 6000 / 16383, -4.0));
          expectSameGeometry(idleBaseline, 'select-band2');
          await _mouseClick(tester, _bandPoint(chartRect, 9000 / 16383, 0.0));
          expectSameGeometry(idleBaseline, 'select-band3');
          await _mouseClick(tester, _bandPoint(chartRect, 13000 / 16383, 0.0));
          expectSameGeometry(idleBaseline, 'select-band4');
          await _mouseClick(tester, _bandPoint(chartRect, 2800 / 16383, 5.0));
          expectSameGeometry(idleBaseline, 'reselect-band1');

          // Cycle Band 1 through all 7 filter types.
          for (final id in orderedOptionIds) {
            final btn = find.byKey(
              ValueKey('algorithm-controller-canvas-choice-option:$id'),
            );
            await tester.tap(btn);
            await tester.pumpAndSettle(const Duration(milliseconds: 500));
            expectSameGeometry(idleBaseline, 'type-$id');
          }

          // Switch back to Peak (6) and drag Band 1 -> Editing active, then release -> (raw).
          await tester.tap(
            find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:pk'),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expectSameGeometry(idleBaseline, 'back-to-peak');

          final b1Pos = _bandPoint(chartRect, 2800 / 16383, 5.0);
          final drag = await tester.startGesture(
            b1Pos,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveTo(b1Pos + const Offset(30, 0));
          await tester.pump();
          expect(find.text('Editing'), findsOneWidget);
          expectSameGeometry(idleBaseline, 'during-drag');
          await drag.up();
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(find.text('Editing'), findsNothing);
          expectSameGeometry(idleBaseline, 'after-drag-release');

          // External sparse enum update -> disabled buttons stay in exact positions.
          final slotsWithSparse = List<Slot>.from(currentState.slots);
          final idx = baseSlot.algorithm.algorithmIndex;
          slotsWithSparse[idx] = slotsWithSparse[idx].copyWith(
            enums: [
              for (final e in slotsWithSparse[idx].enums)
                if (e.parameterNumber == b1TypeParam)
                  ParameterEnumStrings(
                    algorithmIndex: e.algorithmIndex,
                    parameterNumber: e.parameterNumber,
                    values: const [
                      'Low pass (1st)',
                      '',
                      '',
                      'High pass (2nd)',
                      'Low shelf',
                      '',
                      'Peak',
                    ],
                  )
                else
                  e,
            ],
          );
          currentState = currentState.copyWith(slots: slotsWithSparse);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expectSameGeometry(idleBaseline, 'sparse-descriptor');
          expect(tester.takeException(), isNull);
        }
        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'writes exact live enum values once (changing: false) via click and keyboard across all 7 types, with zero writes on render, select, hover, focus, same-value, or active drag, and never mutates Gain/Q/Frequency/Enable',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {
            '1:1:Type': 6, // Peak
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 4, // Low shelf
            '1:2:Frequency': 10000,
            '1:2:Gain': -30,
          },
        );
        final b1Type = _paramNum(slot, '1:1:Type');
        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(840, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: cubit,
            slotIndex: slot.algorithm.algorithmIndex,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Render produces zero writes; clicking idle buttons produces zero writes.
        expect(writes, isEmpty);
        await tester.tap(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:ls'),
          ),
        );
        await tester.pump();
        expect(writes, isEmpty, reason: 'idle rail click must write nothing');

        // Select Band 1 -> zero writes.
        final rect = tester.getRect(
          find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first,
        );
        await _mouseClick(tester, _bandPoint(rect, 2800 / 16383, 5.0));
        expect(writes, isEmpty, reason: 'band selection must write nothing');

        // Hover over all 7 buttons -> zero writes.
        final hoverMouse = TestPointer(51, PointerDeviceKind.mouse);
        for (final id in orderedOptionIds) {
          final center = tester.getCenter(
            find.byKey(
              ValueKey('algorithm-controller-canvas-choice-option:$id'),
            ),
          );
          tester.binding.handlePointerEvent(hoverMouse.hover(center));
          await tester.pump();
        }
        expect(writes, isEmpty, reason: 'hovering rail must write nothing');

        // Same-value click on Peak (currently 6) -> zero writes.
        await tester.tap(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:pk'),
          ),
        );
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'clicking already-selected Type must write nothing',
        );

        // Click through all 6 other types then back to Peak: each writes EXACTLY once
        // to b1Type with the true live enum value and changing: false.
        for (final id in const ['hp1', 'hp2', 'ls', 'hs', 'lp1', 'lp2', 'pk']) {
          writes.clear();
          await tester.tap(
            find.byKey(
              ValueKey('algorithm-controller-canvas-choice-option:$id'),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(
            writes,
            hasLength(1),
            reason: 'clicking $id must write exactly once',
          );
          expect(writes.single.algorithmIndex, slot.algorithm.algorithmIndex);
          expect(writes.single.parameterNumber, b1Type);
          expect(
            writes.single.value,
            expectedCanonicalEnumById[id],
            reason: '$id must write actual enum value, not button index',
          );
          expect(writes.single.changing, isFalse);

          // Same-value re-click writes zero times.
          writes.clear();
          await tester.tap(
            find.byKey(
              ValueKey('algorithm-controller-canvas-choice-option:$id'),
            ),
          );
          await tester.pump();
          expect(writes, isEmpty, reason: 're-clicking $id must write nothing');
        }

        // Keyboard focus traversal & Enter/Space activation:
        // Tab through remaining band badges into the choice rail's first button (hp1).
        writes.clear();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:eq-ch1-band1',
        );
        for (var guard = 0; guard < 8; guard++) {
          if (FocusManager.instance.primaryFocus?.debugLabel ==
              'algorithm-controller-canvas-choice-option:hp1') {
            break;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-choice-option:hp1',
        );
        expect(
          writes,
          isEmpty,
          reason: 'focusing hp1 via Tab must write nothing',
        );

        // Activate hp1 with Enter -> writes enum 1 once.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, b1Type);
        expect(writes.single.value, 1);
        expect(writes.single.changing, isFalse);

        // Same-value Enter on hp1 -> zero writes.
        writes.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(writes, isEmpty);

        // Tab to hp2 and activate with Space -> writes enum 3 once.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab); // hp2
        await tester.pump();
        expect(writes, isEmpty);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, b1Type);
        expect(writes.single.value, 3);
        expect(writes.single.changing, isFalse);

        // Switch back to Peak, verify Gain/Q/Frequency/Enable were never touched.
        final liveSlot = currentState.slots[slot.algorithm.algorithmIndex];
        expect(
          liveSlot.values
              .singleWhere(
                (v) => v.parameterNumber == _paramNum(slot, '1:1:Frequency'),
              )
              .value,
          2800,
        );
        expect(
          liveSlot.values
              .singleWhere(
                (v) => v.parameterNumber == _paramNum(slot, '1:1:Gain'),
              )
              .value,
          50,
        );
        expect(
          liveSlot.values
              .singleWhere((v) => v.parameterNumber == _paramNum(slot, '1:1:Q'))
              .value,
          54,
        );
        expect(
          liveSlot.values
              .singleWhere(
                (v) => v.parameterNumber == _paramNum(slot, '1:1:Enable'),
              )
              .value,
          1,
        );
        expect(
          liveSlot.values
              .singleWhere(
                (v) => v.parameterNumber == _paramNum(slot, '1:2:Type'),
              )
              .value,
          4,
        );

        // During active drag on Band 1, rail activation is disabled and writes zero Type edits.
        await tester.tap(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:pk'),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        writes.clear();
        final b1Pos = _bandPoint(rect, 2800 / 16383, 5.0);
        final drag = await tester.startGesture(
          b1Pos,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(b1Pos + const Offset(20, 0));
        await tester.pump();
        final dragWritesBeforeRail = writes.length;
        expect(dragWritesBeforeRail, greaterThan(0));
        final lsBtn = find.byKey(
          const ValueKey('algorithm-controller-canvas-choice-option:ls'),
        );
        expect(
          tester
              .widget<Semantics>(
                find.descendant(
                  of: lsBtn,
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.button == true,
                  ),
                ),
              )
              .properties
              .enabled,
          isFalse,
          reason: 'rail buttons must be disabled during active drag',
        );
        await tester.tap(lsBtn, warnIfMissed: false);
        await tester.pump();
        expect(
          writes.where((w) => w.parameterNumber == b1Type),
          isEmpty,
          reason: 'tapping rail during active drag must not write Type',
        );
        await drag.up();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
      },
    );

    testWidgets(
      'supports multi-channel/band independence, sparse/reordered/ambiguous descriptors, stale callback fencing, named fallback syncing, and preserved Type-change drag guard',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 2,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 3000,
            '1:1:Gain': 40,
            '1:2:Type': 4,
            '1:2:Frequency': 12000,
            '1:2:Gain': -40,
            '2:1:Type': 6,
            '2:1:Frequency': 4000,
            '2:1:Gain': 20,
            '2:2:Type': 5,
            '2:2:Frequency': 11000,
            '2:2:Gain': 30,
          },
        );
        final ch1B1Type = _paramNum(slot, '1:1:Type');
        final ch1B1Enable = _paramNum(slot, '1:1:Enable');
        final ch2B2Type = _paramNum(slot, '2:2:Type');

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        final events = <AlgorithmControllerCanvasInteractionEvent>[];
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.binding.setSurfaceSize(const Size(840, 2400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _LiveEqHarness(
            cubit: cubit,
            slotIndex: slot.algorithm.algorithmIndex,
            source: eqSource,
            units: metadataUnits,
            sectionController: sections,
            onCanvasInteraction: events.add,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        // Expand Channel 1 and Channel 2 (no collapsible Band sections exist).
        sections.controllerFor('root/0').expand();
        sections.controllerFor('root/1').expand();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(find.text('Band 1'), findsNothing);

        final ch1Canvas = find.byKey(
          const ValueKey('algorithm-controller-canvas:root/0/0'),
        );
        final ch2Canvas = find.byKey(
          const ValueKey('algorithm-controller-canvas:root/1/0'),
        );
        final ch1SurfaceRect = tester.getRect(
          find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
          ),
        );
        final ch2SurfaceRect = tester.getRect(
          find.descendant(
            of: ch2Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
          ),
        );

        // Select Channel 1 Band 1 and Channel 2 Band 2 independently.
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 3000 / 16383, 4.0),
        );
        await _mouseClick(
          tester,
          _bandPoint(ch2SurfaceRect, 11000 / 16383, 3.0),
        );
        expect(writes, isEmpty);

        // Click Low shelf on Channel 2's rail -> writes ONLY 2:2:Type = 4.
        await tester.tap(
          find.descendant(
            of: ch2Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:ls'),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch2B2Type);
        expect(writes.single.value, 4);
        expect(writes.single.changing, isFalse);

        // External/generic-view Type update sync: updating 1:1:Type -> Low shelf (4)
        // causes Channel 1 rail to immediately reflect Low shelf selected.
        writes.clear();
        {
          final idx = slot.algorithm.algorithmIndex;
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Type: 4});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        final ch1LsBtn = find.descendant(
          of: ch1Canvas,
          matching: find.byKey(
            const ValueKey('algorithm-controller-canvas-choice-option:ls'),
          ),
        );
        expect(
          tester
              .widget<Semantics>(
                find.descendant(
                  of: ch1LsBtn,
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.button == true,
                  ),
                ),
              )
              .properties
              .selected,
          isTrue,
          reason: 'rail must stay synced with external Type updates',
        );

        // Stale callback / fencing checks on Channel 1 Band 1 (currently Low shelf = 4).
        VoidCallback captureCh1PeakTap() {
          final pkBtn = find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:pk'),
            ),
          );
          final gd = tester.widget<GestureDetector>(
            find.descendant(of: pkBtn, matching: find.byType(GestureDetector)),
          );
          expect(gd.onTap, isNotNull);
          return gd.onTap!;
        }

        // Fence 1: Band switch (Band 1 -> Band 2) invalidates stale Band 1 callback.
        final ch1SurfaceAfterScroll = tester.getRect(
          find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
          ),
        );
        final staleAfterBandSwitch = captureCh1PeakTap();
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceAfterScroll, 12000 / 16383, -4.0),
        );
        writes.clear();
        staleAfterBandSwitch();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale Band 1 callback must not retarget Band 2',
        );

        // Re-select Band 1.
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceAfterScroll, 3000 / 16383, 4.0),
        );

        // Fence 2: External Type change invalidates stale callback captured for old Type.
        final staleAfterExternalType = captureCh1PeakTap();
        final idx = slot.algorithm.algorithmIndex;
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {
            ch1B1Type: 5,
          }); // High shelf
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        writes.clear();
        staleAfterExternalType();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale callback captured before external Type change must not write',
        );

        // Fence 3: Active drag invalidates stale callback AND external Type change still cancels drag.
        final staleDuringDrag = captureCh1PeakTap();
        final b1Pos = _bandPoint(ch1SurfaceAfterScroll, 3000 / 16383, 4.0);
        final drag = await tester.startGesture(
          b1Pos,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(b1Pos + const Offset(25, 0));
        await tester.pump();
        writes.clear();
        staleDuringDrag();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale rail callback must not write during drag',
        );
        // External Type change during drag cancels drag via preserved Type guard.
        events.clear();
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Type: 6}); // Peak
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        expect(
          events.any(
            (e) =>
                e.type ==
                    AlgorithmControllerCanvasInteractionEventType.dragCancel &&
                e.cancelReason ==
                    AlgorithmControllerCanvasCancelReason.bindingChanged,
          ),
          isTrue,
          reason: 'preserved Type-change drag guard must cancel active drag',
        );
        await drag.up();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Fence 4: External Enable -> 0 invalidates stale callback.
        final staleAfterDisable = captureCh1PeakTap();
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Enable: 0});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        writes.clear();
        staleAfterDisable();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale callback after band disable must not write',
        );

        // Re-enable Band 1 (at known frequency 3000) and select it.
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {
            ch1B1Enable: 1,
            ch1B1Type: 4,
            _paramNum(slot, '1:1:Frequency'): 3000,
          });
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceAfterScroll, 3000 / 16383, 4.0),
        );

        // Fence 5: Reordered + sparse + ambiguous descriptor swap invalidates stale callback,
        // and fresh clicks write the REORDERED enum ID (never button index).
        final staleAfterDescriptorSwap = captureCh1PeakTap();
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = slots[idx].copyWith(
            values: [
              for (final v in slots[idx].values)
                if (v.parameterNumber == ch1B1Type)
                  ParameterValue(
                    algorithmIndex: v.algorithmIndex,
                    parameterNumber: v.parameterNumber,
                    value: 0, // Reordered 'Peak' at index 0
                  )
                else
                  v,
            ],
            enums: [
              for (final e in slots[idx].enums)
                if (e.parameterNumber == ch1B1Type)
                  ParameterEnumStrings(
                    algorithmIndex: e.algorithmIndex,
                    parameterNumber: e.parameterNumber,
                    values: const [
                      'Peak', // 0
                      'Low shelf', // 1
                      'High pass (1st)', // 2
                      'High shelf', // 3 (duplicated below -> ambiguous!)
                      'High shelf', // 4 (ambiguous!)
                      '', // 5 (sparse!)
                      '', // 6 (sparse!)
                    ],
                  )
                else
                  e,
            ],
          );
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        writes.clear();
        staleAfterDescriptorSwap();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale callback across descriptor swap must not write',
        );

        // Fresh click on reordered 'Low shelf' writes 1 (NOT 4, NOT button index 2).
        await tester.tap(ch1LsBtn);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B1Type);
        expect(writes.single.value, 1);

        // Fresh click on reordered 'High pass (1st)' writes 2 (NOT 1, NOT button index 0).
        writes.clear();
        await tester.tap(
          find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-option:hp1'),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B1Type);
        expect(writes.single.value, 2);

        // Ambiguous 'High shelf' and sparse 'Low pass (1st)' are disabled and write zero times.
        writes.clear();
        for (final unsupported in const ['hs', 'lp1', 'lp2', 'hp2']) {
          final btn = find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              ValueKey(
                'algorithm-controller-canvas-choice-option:$unsupported',
              ),
            ),
          );
          expect(
            tester
                .widget<Semantics>(
                  find.descendant(
                    of: btn,
                    matching: find.byWidgetPredicate(
                      (w) => w is Semantics && w.properties.button == true,
                    ),
                  ),
                )
                .properties
                .enabled,
            isFalse,
          );
          await tester.tap(btn, warnIfMissed: false);
          await tester.pump();
        }
        expect(writes, isEmpty);

        // Fence 6: Session loading / reconnect invalidates stale callback.
        final staleBeforeLoading = captureCh1PeakTap();
        currentState = currentState.copyWith(loading: true);
        stateStream.add(currentState);
        await tester.pump();
        writes.clear();
        staleBeforeLoading();
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale callback during loading/session invalidation must not write',
        );
      },
    );

    test('non-EQ bundled controllers remain unaffected (readoutTopSpacing == 0, choiceRail == null)', () async {
      for (final entry in const [
        (
          guid: 'eucp',
          specs: [2],
          asset: 'assets/algorithm_controllers/euclidean_patterns.lua',
        ),
        (
          guid: 'clck',
          specs: [2],
          asset: 'assets/algorithm_controllers/clock.lua',
        ),
        (
          guid: 'mix1',
          specs: [2, 1],
          asset: 'assets/algorithm_controllers/mixer_mono.lua',
        ),
        (
          guid: 'mix2',
          specs: [2, 1],
          asset: 'assets/algorithm_controllers/mixer_stereo.lua',
        ),
      ]) {
        final resolved = await resolver.resolve(entry.guid, entry.specs);
        final snapshot = resolved.snapshot;
        final slot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: entry.guid,
            name: entry.guid,
            specifications: entry.specs,
          ),
          routing: RoutingInfo.filler(),
          pages: ParameterPages(algorithmIndex: 0, pages: const []),
          parameters: [
            for (var i = 0; i < snapshot.parameters.length; i++)
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: i,
                min: snapshot.parameters[i].min,
                max: snapshot.parameters[i].max,
                defaultValue: snapshot.parameters[i].defaultValue,
                unit: snapshot.parameters[i].rawUnitIndex,
                name: snapshot.parameters[i].name,
                powerOfTen: snapshot.parameters[i].powerOfTen,
                ioFlags: snapshot.parameters[i].ioFlags,
              ),
          ],
          values: [
            for (var i = 0; i < snapshot.parameters.length; i++)
              ParameterValue(
                algorithmIndex: 0,
                parameterNumber: i,
                value: snapshot.parameters[i].defaultValue,
              ),
          ],
          enums: [
            for (var i = 0; i < snapshot.parameters.length; i++)
              ParameterEnumStrings(
                algorithmIndex: 0,
                parameterNumber: i,
                values: snapshot.parameters[i].enumStrings,
              ),
          ],
          mappings: [for (final _ in snapshot.parameters) Mapping.filler()],
          valueStrings: [
            for (var i = 0; i < snapshot.parameters.length; i++)
              ParameterValueString(
                algorithmIndex: 0,
                parameterNumber: i,
                value: '',
              ),
          ],
        );
        final source = await File(entry.asset).readAsString();
        final doc = engine.evaluate(
          source: source,
          slot: slot,
          slotIndex: 0,
          units: metadataUnits,
        );
        expect(doc.headerTopSpacing, 0, reason: entry.guid);
        for (final canvas in _flatten(
          doc.root,
        ).whereType<AlgorithmControllerCanvas>()) {
          expect(canvas.readoutTopSpacing, 0, reason: entry.guid);
          expect(canvas.choiceRail, isNull, reason: entry.guid);
          expect(canvas.plotFrame, isNull, reason: entry.guid);
        }
      }
    });
  });

  group('EQ scientific plot frame, trustworthy axes, edge handles, and non-EQ isolation', () {
    testWidgets(
      'emits ±12 dB and centered-grouped 100 Hz / 1 kHz / 10 kHz ticks aligned within <=1 logical px across wide/compact, 1x/2x, dark/light with zero overlap or clipping',
      (tester) async {
        double expectedFrequencyPlotX(double hz) {
          final normalized = math.log(hz / 10.0) / math.log(22000.0 / 10.0);
          return 0.04 + normalized * (0.96 - 0.04);
        }

        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 4,
          overrides: {
            '1:1:Type': 6,
            '1:1:Frequency': 2800,
            '1:1:Gain': 50,
            '1:1:Q': 54,
            '1:2:Type': 5,
            '1:2:Frequency': 12600,
            '1:2:Gain': 50,
            '1:3:Type': 2,
            '1:3:Frequency': 7200,
            '1:3:Q': 48,
            '1:4:Type': 6,
            '1:4:Frequency': 8192,
            '1:4:Gain': 0,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Gain': '+5.0 dB',
            '1:1:Q': '0.71',
            '1:2:Frequency': '6.20 kHz',
            '1:2:Gain': '+5.0 dB',
            '1:3:Frequency': '900 Hz',
          },
        );

        final doc = engine.evaluate(
          source: eqSource,
          slot: slot,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
        );
        final canvases = _flatten(doc.root)
            .whereType<AlgorithmControllerCanvas>()
            .toList();
        expect(canvases, hasLength(2));

        for (final canvas in canvases) {
          final frame = canvas.plotFrame;
          expect(frame, isNotNull);
          expect(frame!.style, AlgorithmControllerCanvasPlotStyle.scientific);
          expect(
            frame.xTickMode,
            AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
          );
          expect(frame.xTicks.map((t) => t.label), [
            '100 Hz',
            '1 kHz',
            '10 kHz',
          ]);
          expect(frame.xTicks.map((t) => t.priority), [1, 0, 1]);
          expect(frame.xTicks.map((t) => t.position), [
            closeTo(expectedFrequencyPlotX(100), 1e-9),
            closeTo(expectedFrequencyPlotX(1000), 1e-9),
            closeTo(expectedFrequencyPlotX(10000), 1e-9),
          ]);
          expect(frame.yTicks.map((t) => t.label), [
            '+12 dB',
            '0 dB',
            '-12 dB',
          ]);
          expect(frame.yTicks.map((t) => t.position), [
            closeTo(0.5 - 12.0 / 36.0, 1e-9),
            closeTo(0.5, 1e-9),
            closeTo(0.5 + 12.0 / 36.0, 1e-9),
          ]);
          expect(frame.yTicks[1].emphasized, isTrue);

          // Active individual band polylines sit beneath the single overall
          // composite polyline with fill to 0 dB (y = 0.5).
          final polylines = canvas.shapes
              .whereType<AlgorithmControllerPolyline>()
              .toList();
          final compositePolylines = polylines
              .where((shape) => shape.stroke == 'plot_trace')
              .toList();
          expect(compositePolylines, hasLength(1));
          expect(polylines.last.stroke, 'plot_trace');
          expect(compositePolylines.single.fill, 'plot_fill');
          expect(compositePolylines.single.fillBaselineY, closeTo(0.5, 1e-9));

          // The accessible description includes the plot scales.
          expect(
            canvas.semanticsLabel,
            contains('Calculated EQ response preview'),
          );
          expect(canvas.semanticsLabel, contains('100 Hz, 1 kHz, and 10 kHz'));
          expect(canvas.semanticsLabel, contains('-12 dB to +12 dB'));
        }

        final ch1FrameModel = canvases.first.plotFrame!;

        for (final cfg in const [
          (
            size: Size(900, 960),
            scale: 1.0,
            brightness: Brightness.dark,
            label: 'wide-1x-dark',
          ),
          (
            size: Size(900, 960),
            scale: 1.0,
            brightness: Brightness.light,
            label: 'wide-1x-light',
          ),
          (
            size: Size(900, 960),
            scale: 2.0,
            brightness: Brightness.dark,
            label: 'wide-2x-dark',
          ),
          (
            size: Size(360, 900),
            scale: 1.0,
            brightness: Brightness.dark,
            label: 'compact-1x-dark',
          ),
          (
            size: Size(360, 900),
            scale: 1.0,
            brightness: Brightness.light,
            label: 'compact-1x-light',
          ),
          (
            size: Size(410, 900),
            scale: 2.0,
            brightness: Brightness.dark,
            label: 'compact-2x-dark',
          ),
        ]) {
          await tester.binding.setSurfaceSize(cfg.size);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: cfg.size,
                textScaler: TextScaler.linear(cfg.scale),
              ),
              child: MaterialApp(
                theme: cfg.brightness == Brightness.dark
                    ? ThemeData.dark(useMaterial3: true)
                    : ThemeData.light(useMaterial3: true),
                home: BlocProvider<DistingCubit>.value(
                  value: cubit,
                  child: Scaffold(
                    body: LuaAlgorithmControllerView(
                      key: ValueKey('sci-plot:${cfg.label}'),
                      definition: const AlgorithmControllerDefinition(
                        id: 'builtin.parametric-eq',
                        algorithmGuid: 'eqpa',
                        name: 'Parametric EQ controller',
                        assetPath:
                            'assets/algorithm_controllers/parametric_eq.lua',
                      ),
                      slot: slot,
                      slotIndex: slot.algorithm.algorithmIndex,
                      units: metadataUnits,
                      sectionController: AlgorithmControllerSectionController(
                        initiallyCollapsed: false,
                      ),
                      sourceLoader: (_) async => eqSource,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(tester.takeException(), isNull, reason: cfg.label);

          final plotFrameFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-plot-frame'))
              .first;
          final surfaceFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final frameRect = tester.getRect(plotFrameFinder);
          final surfaceRect = tester.getRect(surfaceFinder);
          final theme = Theme.of(tester.element(plotFrameFinder));

          final layout = resolvePlotFrameLayout(
            plotFrame: ch1FrameModel,
            maxWidth: frameRect.width,
            aspectRatio: 3.0,
            textTheme: theme.textTheme,
            textScaler: TextScaler.linear(cfg.scale),
            textDirection: TextDirection.ltr,
            fitWidth: true,
          );

          // Authoritative single plot rect matches rendered surface within <= 0.5 px.
          expect(
            surfaceRect.left - frameRect.left,
            closeTo(layout.plotRect.left, 0.5),
            reason: '${cfg.label}: left gutter matches rendered surface',
          );
          expect(
            surfaceRect.width,
            closeTo(layout.plotRect.width, 0.5),
            reason: '${cfg.label}: plotRect width matches rendered surface',
          );
          expect(
            surfaceRect.height,
            closeTo(layout.plotRect.height, 0.5),
            reason: '${cfg.label}: plotRect height matches rendered surface',
          );
          expect(
            frameRect.right,
            lessThanOrEqualTo(cfg.size.width),
            reason: '${cfg.label}: no horizontal overflow',
          );

          // Verify tick alignment within <= 1 logical px for nontrivial marks + zero.
          for (final yTick in layout.yTicks) {
            expect(yTick.labelVisible, isTrue, reason: cfg.label);
            final expectedY =
                surfaceRect.top + yTick.tick.position * surfaceRect.height;
            final paintedY = frameRect.top + yTick.gridCoordinate;
            expect(
              (paintedY - expectedY).abs(),
              lessThanOrEqualTo(1.0),
              reason: '${cfg.label}: ${yTick.tick.label} grid Y exact',
            );
            expect(
              ((frameRect.top + yTick.labelRect.center.dy) - expectedY).abs(),
              lessThanOrEqualTo(1.0),
              reason: '${cfg.label}: ${yTick.tick.label} label center aligned',
            );
            expect(yTick.labelRect.left, greaterThanOrEqualTo(0.0));
            expect(
              yTick.labelRect.right,
              lessThanOrEqualTo(layout.plotRect.left),
            );
          }
          for (final xTick in layout.xTicks) {
            final expectedX =
                surfaceRect.left + xTick.tick.position * surfaceRect.width;
            final paintedX = frameRect.left + xTick.gridCoordinate;
            expect(
              (paintedX - expectedX).abs(),
              lessThanOrEqualTo(1.0),
              reason: '${cfg.label}: ${xTick.tick.label} grid X exact',
            );
            expect(
              xTick.tickVisible,
              xTick.labelVisible,
              reason:
                  '${cfg.label}: ${xTick.tick.label} gridline/notch visibility matches label',
            );
            expect(
              xTick.labelRect.center.dx,
              closeTo(xTick.gridCoordinate, 1e-9),
              reason:
                  '${cfg.label}: ${xTick.tick.label} stays strictly centered',
            );
            if (xTick.labelVisible) {
              expect(
                xTick.labelRect.left,
                greaterThanOrEqualTo(layout.plotRect.left - 0.5),
              );
              expect(
                xTick.labelRect.right,
                lessThanOrEqualTo(layout.plotRect.right + 0.5),
              );
              expect(
                xTick.labelRect.bottom,
                lessThanOrEqualTo(layout.totalSize.height + 0.5),
              );
            }
          }
          // 1 kHz stays visible and centered; outer pair (100 Hz / 10 kHz)
          // toggles visibility together; wide 1x shows all 3.
          expect(layout.xTicks[1].labelVisible, isTrue, reason: cfg.label);
          expect(layout.xTicks[1].tickVisible, isTrue, reason: cfg.label);
          expect(
            layout.xTicks[0].labelVisible,
            layout.xTicks[2].labelVisible,
            reason: '${cfg.label}: outer frequency labels show/hide as a pair',
          );
          if (cfg.size.width >= 900 && cfg.scale == 1.0) {
            expect(
              layout.xTicks.every((t) => t.labelVisible && t.tickVisible),
              isTrue,
              reason: '${cfg.label}: all 3 frequency labels visible at wide 1x',
            );
          }

          // No horizontal scrollable exists.
          final horizontalScrollables = tester
              .widgetList<Scrollable>(find.byType(Scrollable))
              .where(
                (s) =>
                    s.axisDirection == AxisDirection.right ||
                    s.axisDirection == AxisDirection.left,
              );
          expect(horizontalScrollables, isEmpty, reason: cfg.label);
        }

        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'edge handles at 0%/100% and ±12 dB remain unclipped and interactive after adding gutters; gutters are non-interactive with zero extra focus stops; non-EQ paint-only & Mixer stay unchanged',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 4,
          overrides: {
            '1:1:Type': 6, // Peak at extreme left 0% and +12 dB
            '1:1:Frequency': 0,
            '1:1:Gain': 120,
            '1:1:Q': 48,
            '1:2:Type': 6, // Peak at extreme right 100% and -12 dB
            '1:2:Frequency': 16383,
            '1:2:Gain': -120,
            '1:2:Q': 64,
            '1:3:Type': 6,
            '1:3:Frequency': 8192,
            '1:3:Gain': 0,
            '1:3:Q': 54,
            '1:4:Enable': 0,
          },
        );
        final b1Freq = _paramNum(slot, '1:1:Frequency');
        final b1Gain = _paramNum(slot, '1:1:Gain');
        final b2Freq = _paramNum(slot, '1:2:Frequency');
        final b2Gain = _paramNum(slot, '1:2:Gain');
        final b2Q = _paramNum(slot, '1:2:Q');
        final b1Type = _paramNum(slot, '1:1:Type');

        // Use a compact height so the 1-channel EQ overflows vertically and
        // gutter wheel scroll exercises real parent scrollable movement.
        await tester.binding.setSurfaceSize(const Size(760, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _EqHarness(
            cubit: cubit,
            slot: slot,
            source: eqSource,
            units: metadataUnits,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final frameRect = tester.getRect(
          find.byKey(const ValueKey('algorithm-controller-canvas-plot-frame')),
        );
        final surfaceRect = tester.getRect(
          find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
        );
        final readoutRect0 = tester.getRect(
          find.byKey(const ValueKey('algorithm-controller-canvas-readout')),
        );
        final railRect0 = tester.getRect(
          find.byKey(const ValueKey('algorithm-controller-canvas-choice-rail')),
        );

        // Left and bottom gutters exist around surfaceRect.
        expect(surfaceRect.left, greaterThan(frameRect.left + 20));
        expect(frameRect.bottom, greaterThan(surfaceRect.bottom + 10));

        // Verify Band 1 (0%, +12 dB) and Band 2 (100%, -12 dB) target bounds lie inside surfaceRect.
        final radiusPx =
            0.072 * math.min(surfaceRect.width, surfaceRect.height);
        final b1Center = _bandPoint(surfaceRect, 0.0, 12.0);
        final b2Center = _bandPoint(surfaceRect, 1.0, -12.0);
        expect(b1Center.dx - radiusPx, greaterThan(surfaceRect.left));
        expect(b1Center.dy - radiusPx, greaterThan(surfaceRect.top));
        expect(b2Center.dx + radiusPx, lessThan(surfaceRect.right));
        expect(b2Center.dy + radiusPx, lessThan(surfaceRect.bottom));

        // 1) Clicking, dragging, and wheel-scrolling inside left dB gutter and bottom X gutter
        // emit ZERO writes and let the parent scrollable scroll.
        final leftGutterPoint = Offset(
          (frameRect.left + surfaceRect.left) / 2,
          surfaceRect.center.dy,
        );
        final bottomGutterPoint = Offset(
          surfaceRect.center.dx,
          (surfaceRect.bottom + frameRect.bottom) / 2,
        );
        for (final gutterPt in [leftGutterPoint, bottomGutterPoint]) {
          await _mouseClick(tester, gutterPt);
          final gDrag = await tester.startGesture(
            gutterPt,
            kind: PointerDeviceKind.mouse,
          );
          await gDrag.moveBy(const Offset(20, -10));
          await gDrag.up();
          await tester.pump();
        }
        expect(writes, isEmpty);

        final scrollController = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        final scrollBefore = scrollController.pixels;
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: leftGutterPoint,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, 80),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, isEmpty);
        expect(scrollController.pixels, greaterThan(scrollBefore));
        scrollController.jumpTo(0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // 2) Off-center horizontal drag on Band 1 near left edge (0%, +12 dB):
        // writes ONLY Frequency, zero Gain writes, geometry stays stationary.
        final offCenterB1 = b1Center + const Offset(3, -4);
        final dragB1 = await tester.startGesture(
          offCenterB1,
          kind: PointerDeviceKind.mouse,
        );
        await dragB1.moveTo(offCenterB1 + const Offset(48, 0));
        await tester.pump();
        expect(
          tester.getRect(
            find.byKey(const ValueKey('algorithm-controller-canvas-readout')),
          ),
          readoutRect0,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
          ),
          surfaceRect,
        );
        expect(
          tester.getRect(
            find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-rail'),
            ),
          ),
          railRect0,
        );
        await dragB1.up();
        await tester.pump();

        expect(writes.where((w) => w.parameterNumber == b1Freq), isNotEmpty);
        expect(
          writes.where((w) => w.parameterNumber == b1Gain),
          isEmpty,
          reason: 'off-center horizontal drag near left edge writes zero Gain',
        );

        // 3) Wheel Q on Band 2 near right edge (100%, -12 dB): writes ONLY Q.
        writes.clear();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: b2Center,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -kCanvasWheelDiscreteEventFloor),
          ),
        );
        await tester.pump();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, b2Q);
        expect(writes.single.value, 65);
        expect(writes.where((w) => w.parameterNumber == b2Freq), isEmpty);
        expect(writes.where((w) => w.parameterNumber == b2Gain), isEmpty);

        // 4) Type rail stays bound for selected Band 1 -> writes exact Low shelf enum.
        writes.clear();
        await _mouseClick(tester, b1Center);
        final lsBtn = find.byKey(
          const ValueKey('algorithm-controller-canvas-choice-option:ls'),
        );
        await tester.ensureVisible(lsBtn);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await tester.tap(lsBtn);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, b1Type);
        expect(writes.single.value, 4);
        expect(writes.single.changing, isFalse);

        // 5) Focus stops inside canvas plot belong strictly to enabled band targets (3 enabled bands, 0 axis stops).
        final surfaceSemanticsTargets = find.descendant(
          of: find.byKey(
            const ValueKey('algorithm-controller-canvas-plot-frame'),
          ),
          matching: find.byWidgetPredicate(
            (w) => w is Focus && w.canRequestFocus && !w.skipTraversal,
          ),
        );
        expect(surfaceSemanticsTargets, findsNWidgets(3));

        // 6) Default paint-only canvas (Filter Bank) mounts with zero plot-frame chrome.
        final fbnkResolved = (await tester.runAsync(
          () => resolver.resolve('fbnk', const [4]),
        ))!;
        final fbnkSource = (await tester.runAsync(
          () =>
              File('assets/algorithm_controllers/filter_bank.lua')
                  .readAsString(),
        ))!;
        final fbnkSnap = fbnkResolved.snapshot;
        final fbnkSlot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: 'fbnk',
            name: 'Filter Bank',
            specifications: const [4],
          ),
          routing: RoutingInfo.filler(),
          pages: ParameterPages(algorithmIndex: 0, pages: const []),
          parameters: [
            for (var i = 0; i < fbnkSnap.parameters.length; i++)
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: i,
                min: fbnkSnap.parameters[i].min,
                max: fbnkSnap.parameters[i].max,
                defaultValue: fbnkSnap.parameters[i].defaultValue,
                unit: fbnkSnap.parameters[i].rawUnitIndex,
                name: fbnkSnap.parameters[i].name,
                powerOfTen: fbnkSnap.parameters[i].powerOfTen,
                ioFlags: fbnkSnap.parameters[i].ioFlags,
              ),
          ],
          values: [
            for (var i = 0; i < fbnkSnap.parameters.length; i++)
              ParameterValue(
                algorithmIndex: 0,
                parameterNumber: i,
                value: fbnkSnap.parameters[i].defaultValue,
              ),
          ],
          enums: [
            for (var i = 0; i < fbnkSnap.parameters.length; i++)
              ParameterEnumStrings(
                algorithmIndex: 0,
                parameterNumber: i,
                values: fbnkSnap.parameters[i].enumStrings,
              ),
          ],
          mappings: [for (final _ in fbnkSnap.parameters) Mapping.filler()],
          valueStrings: [
            for (var i = 0; i < fbnkSnap.parameters.length; i++)
              ParameterValueString(
                algorithmIndex: 0,
                parameterNumber: i,
                value: '',
              ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: LuaAlgorithmControllerView(
                  definition: const AlgorithmControllerDefinition(
                    id: 'builtin.filter-bank',
                    algorithmGuid: 'fbnk',
                    name: 'Filter bank controller',
                    assetPath: 'assets/algorithm_controllers/filter_bank.lua',
                  ),
                  slot: fbnkSlot,
                  slotIndex: 0,
                  units: metadataUnits,
                  sectionController: AlgorithmControllerSectionController(
                    initiallyCollapsed: false,
                  ),
                  sourceLoader: (_) async => fbnkSource,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          find.byKey(const ValueKey('algorithm-controller-canvas-plot-frame')),
          findsNothing,
        );
        expect(find.byType(InteractiveAlgorithmControllerCanvas), findsNothing);
      },
    );
  });

  group('Opt-in canvas selection_slider consumer above Bus width', () {
    testWidgets(
      'custom EQ omits standalone Q slider while opt-in selection_slider consumers keep per-channel isolation, Q-only writes/keyboard/bounds/sync/same-value suppression, and stale mid-drag fencing',
      (tester) async {
        final baseSlot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 4,
          overrides: {
            '1:Width': 2,
            '2:Width': 2,
            // Channel 1: Band 1 Peak, Band 2 Low shelf (no Q), Band 3 HP 2nd (Q), Band 4 LP 1st (no Q)
            '1:1:Type': 6,
            '1:1:Frequency': 2600,
            '1:1:Gain': 40,
            '1:1:Q': 48,
            '1:2:Type': 4,
            '1:2:Frequency': 6200,
            '1:2:Gain': -40,
            '1:3:Type': 3,
            '1:3:Frequency': 10200,
            '1:3:Q': 64,
            '1:4:Type': 0,
            '1:4:Frequency': 14200,
            // Channel 2: Band 1 Peak, Band 2 High shelf (no Q)
            '2:1:Type': 6,
            '2:1:Frequency': 4000,
            '2:1:Gain': 30,
            '2:1:Q': 32,
            '2:2:Type': 5,
            '2:2:Frequency': 12000,
            '2:2:Gain': -30,
          },
          displayStrings: {
            '1:1:Frequency': '140 Hz',
            '1:1:Q': '0.71',
            '1:3:Q': '1.20',
            '2:1:Q': '0.50',
          },
        );

        final ch1B1Q = _paramNum(baseSlot, '1:1:Q');
        final ch1B1Type = _paramNum(baseSlot, '1:1:Type');
        final ch1B1Enable = _paramNum(baseSlot, '1:1:Enable');
        final ch1B3Q = _paramNum(baseSlot, '1:3:Q');
        final ch1Width = _paramNum(baseSlot, '1:Width');
        final ch2B1Q = _paramNum(baseSlot, '2:1:Q');
        final ch2Width = _paramNum(baseSlot, '2:Width');

        // Give Channel 2 Band 1 Q custom live descriptor bounds (10..90) to
        // verify the slider binds actual live descriptor bounds, not hardcoded 0..127.
        final slot = baseSlot.copyWith(
          parameters: [
            for (final p in baseSlot.parameters)
              if (p.parameterNumber == ch2B1Q)
                ParameterInfo(
                  algorithmIndex: p.algorithmIndex,
                  parameterNumber: p.parameterNumber,
                  min: 10,
                  max: 90,
                  defaultValue: 32,
                  unit: p.unit,
                  name: p.name,
                  powerOfTen: p.powerOfTen,
                  ioFlags: p.ioFlags,
                )
              else
                p,
          ],
        );

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.binding.setSurfaceSize(const Size(960, 2200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        // Build an opt-in selection_slider consumer script (non-EQ) to prove
        // shared selection_slider host behavior remains intact even though
        // bundled parametric_eq.lua omits it.
        final consumerSource = eqSource
            .replaceFirst(
              'table.insert(targets, target)',
              '''if supports_q(filter_type) and band.q.io_flags == 0 then
        target.selection_slider = {
          parameter = band.q.number,
          step = 1,
          enabled = is_writable(band.q)
        }
      end
      table.insert(targets, target)''',
            )
            .replaceFirst(
              'choice_rail = FILTER_TYPE_RAIL,',
              '''choice_rail = FILTER_TYPE_RAIL,
        selection_slider = {
          label = "Q",
          idle_hint = "Select band",
          unavailable_label = "N/A"
        },''',
            );

        // First verify the actual bundled parametric_eq.lua omits the Q slider.
        await tester.pumpWidget(
          _LiveEqHarness(
            key: const ValueKey('bundled-eq-no-q-slider'),
            cubit: cubit,
            slotIndex: slot.algorithm.algorithmIndex,
            source: eqSource,
            units: metadataUnits,
            sectionController: sections,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          ),
          findsNothing,
        );

        await tester.pumpWidget(
          _LiveEqHarness(
            key: const ValueKey('opt-in-selection-slider-consumer'),
            cubit: cubit,
            slotIndex: slot.algorithm.algorithmIndex,
            source: consumerSource,
            units: metadataUnits,
            sectionController: sections,
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        sections.controllerFor('root/0').expand();
        sections.controllerFor('root/1').expand();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final ch1Canvas = find.byKey(
          const ValueKey('algorithm-controller-canvas:root/0/0'),
        );
        final ch2Canvas = find.byKey(
          const ValueKey('algorithm-controller-canvas:root/1/0'),
        );
        final ch1QRow = find.descendant(
          of: ch1Canvas,
          matching: find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          ),
        );
        final ch2QRow = find.descendant(
          of: ch2Canvas,
          matching: find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          ),
        );
        final ch1QInput = find.descendant(
          of: ch1QRow,
          matching: find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-selection-slider-input',
            ),
          ),
        );
        final ch2QInput = find.descendant(
          of: ch2QRow,
          matching: find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-selection-slider-input',
            ),
          ),
        );

        expect(ch1QRow, findsOneWidget);
        expect(ch2QRow, findsOneWidget);

        // Placement: each Q slider is strictly below its Type rail and
        // immediately above its channel's Bus width with matching native width.
        final ch1RailRect = tester.getRect(
          find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-rail'),
            ),
          ),
        );
        final ch2RailRect = tester.getRect(
          find.descendant(
            of: ch2Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-choice-rail'),
            ),
          ),
        );
        final ch1QRect = tester.getRect(ch1QRow);
        final ch2QRect = tester.getRect(ch2QRow);
        final busWidthLabels = find.text('Bus width');
        final ch1BusWidthRect = tester.getRect(
          find
              .ancestor(of: busWidthLabels.at(0), matching: find.byType(Row))
              .first,
        );
        final ch2BusWidthRect = tester.getRect(
          find
              .ancestor(of: busWidthLabels.at(1), matching: find.byType(Row))
              .first,
        );

        expect(ch1QRect.top, greaterThan(ch1RailRect.bottom));
        expect(ch1QRect.bottom, lessThan(ch1BusWidthRect.top));
        expect(
          ch1BusWidthRect.top - ch1QRect.bottom,
          closeTo(10.0, 1.0),
          reason: 'Channel 1 Q slider sits directly above Channel 1 Bus width',
        );
        expect(
          ch1QRect.width,
          closeTo(ch1BusWidthRect.width, 0.5),
          reason: 'Channel 1 Q slider matches Bus width full native width',
        );
        expect(ch2QRect.top, greaterThan(ch2RailRect.bottom));
        expect(ch2QRect.bottom, lessThan(ch2BusWidthRect.top));
        expect(
          ch2BusWidthRect.top - ch2QRect.bottom,
          closeTo(10.0, 1.0),
          reason: 'Channel 2 Q slider sits directly above Channel 2 Bus width',
        );
        expect(ch2QRect.width, closeTo(ch2BusWidthRect.width, 0.5));

        // No duplicate Q slider in readout or on plot surface.
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey('algorithm-controller-canvas-readout'),
            ),
            matching: find.byType(Slider),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
            matching: find.byType(Slider),
          ),
          findsNothing,
        );

        // Idle state: both channels reserved and inactive; never defaults to Band 1; zero writes on render or tap.
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(tester.widget<Slider>(ch2QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Select band')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1QRow, matching: find.text('—')),
          findsOneWidget,
        );
        await tester.tap(ch1QInput);
        await tester.pump();
        expect(writes, isEmpty);

        // Select Channel 1 Band 1 (Peak): ONLY Channel 1 Q slider activates; Channel 2 stays idle.
        final ch1SurfaceRect = tester.getRect(
          find.descendant(
            of: ch1Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
          ),
        );
        final ch2SurfaceRect = tester.getRect(
          find.descendant(
            of: ch2Canvas,
            matching: find.byKey(
              const ValueKey('algorithm-controller-canvas-surface'),
            ),
          ),
        );

        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 2600 / 16383, 4.0),
        );
        expect(writes, isEmpty, reason: 'selecting band emits zero writes');
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNotNull);
        expect(tester.widget<Slider>(ch1QInput).min, 0.0);
        expect(tester.widget<Slider>(ch1QInput).max, 127.0);
        expect(tester.widget<Slider>(ch1QInput).value, 48.0);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Band 1')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1QRow, matching: find.text('0.712')),
          findsOneWidget,
        );
        expect(
          tester.widget<Slider>(ch2QInput).onChanged,
          isNull,
          reason:
              'Channel 2 Q slider must remain idle when only Channel 1 selects',
        );
        // Geometry unchanged between idle and selected.
        expect(tester.getRect(ch1QRow), ch1QRect);
        expect(tester.getRect(ch2QRow), ch2QRect);

        // Semantics identity includes Channel 1 · Band 1 Q.
        final semanticsHandle = tester.ensureSemantics();
        final ch1QSemantics = tester.getSemantics(ch1QRow);
        expect(ch1QSemantics.label, contains('Channel 1 · Band 1 Q'));
        semanticsHandle.dispose();

        // Keyboard focus + arrow keys step Q by 1 (committed changing: false), zero other-param writes.
        final sliderFocus = tester.widget<Slider>(ch1QInput).focusNode!;
        sliderFocus.requestFocus();
        await tester.pump();
        expect(writes, isEmpty, reason: 'focusing Q slider emits zero writes');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == ch1B1Q), isTrue);
        expect(writes.last.value, 49);
        expect(writes.last.changing, isFalse);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('0.742')),
          findsOneWidget,
        );
        expect(find.textContaining('Q 0.742'), findsOneWidget);
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Unconfirmed'), findsNothing);

        // Drag Q slider: writes ONLY 1:1:Q (changing: true then false), never Bus width or other params.
        writes.clear();
        final ch1SliderWidget = tester.widget<Slider>(ch1QInput);
        ch1SliderWidget.onChangeStart!(49.0);
        ch1SliderWidget.onChanged!(49.0); // same-value suppressed!
        expect(
          writes,
          isEmpty,
          reason: 'same-value drag update must not write',
        );
        ch1SliderWidget.onChanged!(80.0);
        await tester.pump();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B1Q);
        expect(writes.single.value, 80);
        expect(writes.single.changing, isTrue);
        ch1SliderWidget.onChangeEnd!(80.0);
        await tester.pump();
        expect(writes, hasLength(2));
        expect(writes.last.parameterNumber, ch1B1Q);
        expect(writes.last.value, 80);
        expect(writes.last.changing, isFalse);
        expect(writes.where((w) => w.parameterNumber == ch1Width), isEmpty);
        expect(tester.widget<Slider>(ch1QInput).value, 80.0);

        // Same-value tap/end with zero movement emits zero writes.
        writes.clear();
        final sameSlider = tester.widget<Slider>(ch1QInput);
        sameSlider.onChangeStart!(80.0);
        sameSlider.onChangeEnd!(80.0);
        await tester.pump();
        expect(writes, isEmpty);

        // Sync from wheel over Band 1 badge -> Q slider updates to 81.
        writes.clear();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: _bandPoint(ch1SurfaceRect, 2600 / 16383, 4.0),
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -kCanvasWheelDiscreteEventFloor),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B1Q);
        expect(writes.single.value, 81);
        expect(tester.widget<Slider>(ch1QInput).value, 81.0);

        // Sync from external Cubit update -> top Q slider updates to 95.
        writes.clear();
        {
          final idx = slot.algorithm.algorithmIndex;
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Q: 95});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        expect(tester.widget<Slider>(ch1QInput).value, 95.0);

        // Channel 2 Band 1 custom descriptor bounds (10..90) respected independently of Channel 1.
        writes.clear();
        await _mouseClick(
          tester,
          _bandPoint(ch2SurfaceRect, 4000 / 16383, 3.0),
        );
        expect(tester.widget<Slider>(ch2QInput).min, 10.0);
        expect(tester.widget<Slider>(ch2QInput).max, 90.0);
        expect(tester.widget<Slider>(ch2QInput).value, 32.0);
        // Channel 1 still bound to Band 1 at 95!
        expect(tester.widget<Slider>(ch1QInput).value, 95.0);
        expect(tester.widget<Slider>(ch1QInput).label, '4.86');
        expect(tester.widget<Slider>(ch2QInput).label, '0.417');
        expect(
          find.descendant(
            of: ch1Canvas,
            matching: find.textContaining('Frequency 34 Hz · Gain'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: ch2Canvas,
            matching: find.textContaining('Frequency 65 Hz · Gain'),
          ),
          findsOneWidget,
        );
        final ch2Slider = tester.widget<Slider>(ch2QInput);
        ch2Slider.onChangeStart!(32.0);
        ch2Slider.onChanged!(127.0); // clamped to descriptor max 90!
        ch2Slider.onChangeEnd!(127.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes.every((w) => w.parameterNumber == ch2B1Q), isTrue);
        expect(writes.last.value, 90);
        expect(tester.widget<Slider>(ch2QInput).label, '18.0');
        expect(writes.where((w) => w.parameterNumber == ch2Width), isEmpty);

        // Ineligible bands: Band 2 (Low shelf) and Band 4 (LP 1st) show N/A and disable slider; Band 3 (HP 2nd) enables slider.
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 6200 / 16383, -4.0),
        );
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Band 2')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1QRow, matching: find.text('N/A')),
          findsOneWidget,
        );
        expect(tester.getRect(ch1QRow), ch1QRect);

        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 14200 / 16383, 0.0),
        );
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Band 4')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1QRow, matching: find.text('N/A')),
          findsOneWidget,
        );

        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 10200 / 16383, 0.0),
        );
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNotNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Band 3')),
          findsOneWidget,
        );
        expect(tester.widget<Slider>(ch1QInput).value, 64.0);

        // Stale mid-drag fencing 1: Start dragging Band 3 Q, then switch selection to Band 1 -> late onChanged & onChangeEnd write ZERO!
        writes.clear();
        final staleBand3Slider = tester.widget<Slider>(ch1QInput);
        staleBand3Slider.onChangeStart!(64.0);
        await _mouseClick(
          tester,
          _bandPoint(ch1SurfaceRect, 2600 / 16383, 4.0),
        );
        staleBand3Slider.onChanged!(100.0);
        staleBand3Slider.onChangeEnd!(100.0);
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'late release after band switch must not write to Band 3 or retarget Band 1',
        );

        // Stale mid-drag fencing 2: Start dragging Band 1 Q, then external Type changes Peak -> Low shelf -> late onChanged & onChangeEnd write ZERO!
        final staleTypeSlider = tester.widget<Slider>(ch1QInput);
        staleTypeSlider.onChangeStart!(95.0);
        {
          final idx = slot.algorithm.algorithmIndex;
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Type: 4});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        writes.clear();
        staleTypeSlider.onChanged!(20.0);
        staleTypeSlider.onChangeEnd!(20.0);
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'late release after Type change to Low shelf must emit zero writes',
        );
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('N/A')),
          findsOneWidget,
        );

        // Restore Band 1 to Peak, then disable 1:1:Q descriptor -> inactive with '—', zero writes.
        {
          final idx = slot.algorithm.algorithmIndex;
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withDisabledParams(
            _withParamValues(slots[idx], {ch1B1Type: 6}),
            {ch1B1Q},
          );
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Band 1')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1QRow, matching: find.text('—')),
          findsOneWidget,
        );

        // Disable Band 1 Enable -> returns to idle ('Select band' / '—'), never defaults to Band 3!
        {
          final idx = slot.algorithm.algorithmIndex;
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {ch1B1Enable: 0});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        expect(tester.widget<Slider>(ch1QInput).onChanged, isNull);
        expect(
          find.descendant(of: ch1QRow, matching: find.text('Select band')),
          findsOneWidget,
        );
        expect(writes.where((w) => w.parameterNumber == ch1B3Q), isEmpty);
      },
    );
  });

  group('EQ wheel-over-number in production SlotDetailView scroll hierarchy', () {
    testWidgets(
      'claims coarse, small macOS wheel, and opted-in PanZoom over isolated Peak and 2nd-order pass with zero parent scroll movement at mid-scroll, labels quietly on hover/focus without shift, and restores scroll outside/gutters/ineligible/overlap',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 4,
          overrides: {
            // Isolated Peak
            '1:1:Type': 6,
            '1:1:Frequency': 3200,
            '1:1:Gain': 0,
            '1:1:Q': 48,
            // Isolated Low shelf (ineligible)
            '1:2:Type': 4,
            '1:2:Frequency': 7600,
            '1:2:Gain': 60,
            // Isolated 2nd-order HP (eligible)
            '1:3:Type': 3,
            '1:3:Frequency': 10600,
            '1:3:Q': 52,
            // Overlapping pair on Channel 2
            '2:1:Type': 6,
            '2:1:Frequency': 8192,
            '2:1:Gain': 0,
            '2:2:Type': 6,
            '2:2:Frequency': 8192,
            '2:2:Gain': 0,
            // Keep Band 4 on Channel 1 isolated 1st-order LP (ineligible)
            '1:4:Type': 0,
            '1:4:Frequency': 14400,
          },
        );
        final ch1B1Q = _paramNum(slot, '1:1:Q');
        final ch1B3Q = _paramNum(slot, '1:3:Q');

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        // Use a compact height so the 1-channel EQ overflows vertically and
        // gutter wheel scroll exercises real parent scrollable movement.
        await tester.binding.setSurfaceSize(const Size(760, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        rootBundle.clear();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: BlocBuilder<DistingCubit, DistingState>(
                  builder: (context, state) {
                    final s = (state as DistingStateSynchronized)
                        .slots[slot.algorithm.algorithmIndex];
                    return SlotDetailView(
                      slot: s,
                      slotIndex: slot.algorithm.algorithmIndex,
                      units: metadataUnits,
                      firmwareVersion: FirmwareVersion('1.19.0'),
                      algorithmControllerSections: sections,
                      editorMode: SlotEditorMode.controller,
                      onEditorModeChanged: (_) {},
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(scrollable.position.pixels, closeTo(120.0, 0.5));

        final surface = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .first;
        final frame = find
            .byKey(const ValueKey('algorithm-controller-canvas-plot-frame'))
            .first;
        final readout = find
            .byKey(const ValueKey('algorithm-controller-canvas-readout'))
            .first;
        final rect = tester.getRect(surface);
        final frameRect = tester.getRect(frame);
        final readoutRectBefore = tester.getRect(readout);

        final b1PeakPos = _bandPoint(rect, 3200 / 16383, 0.0);
        final b2ShelfPos = _bandPoint(rect, 7600 / 16383, 6.0);
        final b3Hp2Pos = _bandPoint(rect, 10600 / 16383, 0.0);
        final b4Lp1Pos = _bandPoint(rect, 14400 / 16383, 0.0);

        // Hover over Peak badge -> zero layout shift, zero writes, and no optional wheel-shortcut tooltip.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: b1PeakPos);
        await tester.pump();
        expect(writes, isEmpty);
        expect(tester.getRect(readout), readoutRectBefore);
        for (final tooltip in tester.widgetList<Tooltip>(
          find.descendant(of: readout, matching: find.byType(Tooltip)),
        )) {
          expect(tooltip.message ?? '', isNot(contains('Scroll wheel')));
        }

        // Coarse mouse wheel over Peak at mid-scroll -> Q changes, 0.0px parent scroll.
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: b1PeakPos,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -kCanvasWheelDiscreteEventFloor),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B1Q);
        expect(writes.single.value, 49);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // Small macOS logical deltas (-10 x 4) over Peak -> claimed on every event (0.0px scroll) & steps at the fine 12px floor (49 -> 50 -> 51 -> 52).
        writes.clear();
        for (var i = 0; i < 4; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: b1PeakPos,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, -10.0),
            ),
          );
          await tester.pump();
          expect(scrollable.position.pixels, closeTo(120.0, 0.001));
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes.map((w) => (w.parameterNumber, w.value)), [
          (ch1B1Q, 50),
          (ch1B1Q, 51),
          (ch1B1Q, 52),
        ]);

        // Coarse wheel over isolated 2nd-order HP -> Q changes, 0.0px scroll.
        writes.clear();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: b3Hp2Pos,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, kCanvasWheelDiscreteEventFloor),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, ch1B3Q);
        expect(writes.single.value, 51);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // Moving outside immediately restores parent scroll with zero writes:
        // empty plot background, left dB gutter, bottom % gutter, ineligible Low shelf, ineligible 1st-order LP.
        final scrollRestoreSpots = <String, Offset>{
          'background': Offset(
            rect.left + rect.width * 0.12,
            rect.top + rect.height * 0.80,
          ),
          'left-gutter': Offset(frameRect.left + 12, rect.center.dy),
          'bottom-gutter': Offset(rect.center.dx, frameRect.bottom - 6),
          'low-shelf': b2ShelfPos,
          'lp-1st': b4Lp1Pos,
        };
        for (final entry in scrollRestoreSpots.entries) {
          scrollable.position.jumpTo(120.0);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          writes.clear();
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: entry.value,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, 40.0),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(
            writes,
            isEmpty,
            reason: '${entry.key} must emit zero Q writes',
          );
          expect(
            scrollable.position.pixels,
            greaterThan(120.0),
            reason: '${entry.key} must restore parent scrolling',
          );
        }

        // Opted-in EQ PanZoom (Magic Mouse / trackpad phased scroll) over Peak ->
        // claims gesture ahead of parent Scrollable, adjusts Q (52 -> 47) with 0.0px parent scroll.
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        writes.clear();
        final tp = TestPointer(88, PointerDeviceKind.trackpad);
        tester.binding.handlePointerEvent(tp.panZoomStart(b1PeakPos));
        await tester.pump();
        tester.binding.handlePointerEvent(
          tp.panZoomUpdate(b1PeakPos, pan: const Offset(0, -60)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(tp.panZoomEnd());
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes.map((w) => (w.parameterNumber, w.value)), [(ch1B1Q, 47)]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // Plain badge drag never changes Q.
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        writes.clear();
        final drag = await tester.startGesture(
          b1PeakPos,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(b1PeakPos + const Offset(30, -25));
        await drag.up();
        await tester.pump();
        expect(writes.where((w) => w.parameterNumber == ch1B1Q), isEmpty);

        await mouse.removePointer();
      },
    );

    testWidgets(
      'handles small conventional wheel (~4px) and phased continuous PanZoom over eligible EQ badges at mid-scroll with zero parent motion, strict intent/invalidation fences, and immediate outside scroll',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 4,
          overrides: {
            // Isolated Peak (eligible)
            '1:1:Type': 6,
            '1:1:Frequency': 3200,
            '1:1:Gain': 0,
            '1:1:Q': 48,
            // Isolated Low shelf (ineligible)
            '1:2:Type': 4,
            '1:2:Frequency': 7600,
            '1:2:Gain': 60,
            // Isolated 2nd-order HP (eligible)
            '1:3:Type': 3,
            '1:3:Frequency': 10600,
            '1:3:Q': 52,
            // Isolated 1st-order LP (ineligible)
            '1:4:Type': 0,
            '1:4:Frequency': 14400,
            // Overlapping pair on Channel 2 (ambiguous)
            '2:1:Type': 6,
            '2:1:Frequency': 8192,
            '2:1:Gain': 0,
            '2:1:Q': 40,
            '2:2:Type': 6,
            '2:2:Frequency': 8192,
            '2:2:Gain': 0,
            '2:2:Q': 50,
          },
        );
        final ch1B1Q = _paramNum(slot, '1:1:Q');
        final ch1B1Type = _paramNum(slot, '1:1:Type');
        final ch1B3Q = _paramNum(slot, '1:3:Q');

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(manager, slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(
          () => cubit.updateParameterValue(
            algorithmIndex: any(named: 'algorithmIndex'),
            parameterNumber: any(named: 'parameterNumber'),
            value: any(named: 'value'),
            userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
          ),
        ).thenAnswer((invocation) async {
          final idx = invocation.namedArguments[#algorithmIndex] as int;
          final p = invocation.namedArguments[#parameterNumber] as int;
          final v = invocation.namedArguments[#value] as int;
          final ch = invocation.namedArguments[#userIsChangingTheValue] as bool;
          writes.add((
            algorithmIndex: idx,
            parameterNumber: p,
            value: v,
            changing: ch,
          ));
          final slots = List<Slot>.from(currentState.slots);
          slots[idx] = _withParamValues(slots[idx], {p: v});
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        // Use a compact height so the 1-channel EQ overflows vertically and
        // gutter wheel scroll exercises real parent scrollable movement.
        await tester.binding.setSurfaceSize(const Size(760, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        rootBundle.clear();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: BlocBuilder<DistingCubit, DistingState>(
                  builder: (context, state) {
                    final s = (state as DistingStateSynchronized)
                        .slots[slot.algorithm.algorithmIndex];
                    return SlotDetailView(
                      slot: s,
                      slotIndex: slot.algorithm.algorithmIndex,
                      units: metadataUnits,
                      firmwareVersion: FirmwareVersion('1.19.0'),
                      algorithmControllerSections: sections,
                      editorMode: SlotEditorMode.controller,
                      onEditorModeChanged: (_) {},
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(scrollable.position.pixels, closeTo(120.0, 0.5));

        final surface = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .first;
        final frame = find
            .byKey(const ValueKey('algorithm-controller-canvas-plot-frame'))
            .first;
        final rect = tester.getRect(surface);
        final frameRect = tester.getRect(frame);

        final b1PeakPos = _bandPoint(rect, 3200 / 16383, 0.0);
        final b2ShelfPos = _bandPoint(rect, 7600 / 16383, 6.0);
        final b3Hp2Pos = _bandPoint(rect, 10600 / 16383, 0.0);
        final b4Lp1Pos = _bandPoint(rect, 14400 / 16383, 0.0);
        final backgroundPos = Offset(
          rect.left + rect.width * 0.12,
          rect.top + rect.height * 0.80,
        );
        final leftGutterPos = Offset(frameRect.left + 12, rect.center.dy);
        final bottomGutterPos = Offset(rect.center.dx, frameRect.bottom - 6);

        // Helper to dispatch a legal PointerPanZoomStart/Update.../End sequence.
        var nextPointer = 200;
        Future<void> dispatchPanZoom(
          Offset startPos,
          List<Offset> deltas, {
          double scale = 1.0,
          double rotation = 0.0,
          bool end = true,
          void Function(int stepIndex)? afterUpdate,
        }) async {
          final pointer = nextPointer++;
          final tp = TestPointer(pointer, PointerDeviceKind.trackpad);
          tester.binding.handlePointerEvent(tp.panZoomStart(startPos));
          await tester.pump();
          var pan = Offset.zero;
          for (var i = 0; i < deltas.length; i++) {
            pan += deltas[i];
            tester.binding.handlePointerEvent(
              tp.panZoomUpdate(
                startPos,
                pan: pan,
                scale: scale,
                rotation: rotation,
              ),
            );
            await tester.pump();
            afterUpdate?.call(i);
          }
          if (end) {
            tester.binding.handlePointerEvent(tp.panZoomEnd());
            await tester.pumpAndSettle(const Duration(milliseconds: 500));
          }
        }

        // 1) Small conventional wheel (~4 logical px per tick, e.g. macOS slow wheel):
        // Single -4px tick does not step; 3 x -4px = -12px steps Q +1 (48 -> 49) with 0.0px scroll.
        writes.clear();
        for (var i = 0; i < 2; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              timeStamp: Duration(milliseconds: 50 * i),
              position: b1PeakPos,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, -4.0),
            ),
          );
          await tester.pump();
          expect(
            writes,
            isEmpty,
            reason: 'tiny 4px tick #$i must not step immediately',
          );
          expect(scrollable.position.pixels, closeTo(120.0, 0.001));
        }
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            timeStamp: const Duration(milliseconds: 100),
            position: b1PeakPos,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -4.0),
          ),
        );
        await tester.pump();
        expect(
          writes.map((w) => (w.parameterNumber, w.value, w.changing)),
          [(ch1B1Q, 49, false)],
          reason: '3 x -4px small wheel ticks must step Q +1 at a usable rate',
        );
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // Idle timeout (> 500ms) drops partial -8px residual so next -4px does not step.
        writes.clear();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            timeStamp: const Duration(milliseconds: 150),
            position: b1PeakPos,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -8.0),
          ),
        );
        await tester.pump();
        expect(writes, isEmpty);
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            timeStamp: const Duration(milliseconds: 800),
            position: b1PeakPos,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, -4.0),
          ),
        );
        await tester.pump();
        expect(
          writes,
          isEmpty,
          reason: 'stale sub-floor residual must expire after idle timeout',
        );

        // 2) Continuous phased PanZoom UP (panDelta.dy > 0, same NSEvent.scrollingDeltaY > 0
        // sign as PointerScrollEvent dy < 0): increases Q (49 -> 51) with 0.0px parent scroll.
        writes.clear();
        await dispatchPanZoom(
          b1PeakPos,
          const [
            Offset(0, 2),
            Offset(0, 3),
            Offset(0, 4),
            Offset(0, 5),
            Offset(0, 6),
            Offset(0, 4),
          ],
          afterUpdate: (_) {
            expect(scrollable.position.pixels, closeTo(120.0, 0.001));
          },
        );
        expect(writes.map((w) => (w.parameterNumber, w.value, w.changing)), [
          (ch1B1Q, 50, false),
          (ch1B1Q, 51, false),
        ], reason: 'PanZoom UP (+24px) must step Q +2 with zero double writes');
        expect(
          scrollable.position.pixels,
          closeTo(120.0, 0.001),
          reason: 'no parent motion or post-end ballistic fling after PanZoom',
        );

        // 3) Continuous phased PanZoom DOWN (panDelta.dy < 0) decreases Q (51 -> 49) with 0.0px scroll.
        writes.clear();
        await dispatchPanZoom(b1PeakPos, const [
          Offset(0, -4),
          Offset(0, -4),
          Offset(0, -4),
          Offset(0, -4),
          Offset(0, -4),
          Offset(0, -4),
        ]);
        expect(writes.map((w) => (w.parameterNumber, w.value, w.changing)), [
          (ch1B1Q, 50, false),
          (ch1B1Q, 49, false),
        ]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 4) Mid-gesture direction reversal clears residual cleanly with zero dead zone.
        writes.clear();
        await dispatchPanZoom(b1PeakPos, const [
          Offset(0, 6),
          Offset(0, 6), // +12 -> Q 50
          Offset(0, 6), // +6 partial up
          Offset(0, -6), // reversal resets +6 -> -6
          Offset(0, -6), // -12 -> Q 49
        ]);
        expect(writes.map((w) => (w.parameterNumber, w.value)), [
          (ch1B1Q, 50),
          (ch1B1Q, 49),
        ]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 5) Residual never leaks across separate PanZoom sequences (two +8px gestures -> 0 writes).
        writes.clear();
        await dispatchPanZoom(b1PeakPos, const [Offset(0, 4), Offset(0, 4)]);
        await dispatchPanZoom(b1PeakPos, const [Offset(0, 4), Offset(0, 4)]);
        expect(writes, isEmpty);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 6) Scroll inertia cancel signal never writes Q.
        writes.clear();
        tester.binding.handlePointerEvent(
          PointerScrollInertiaCancelEvent(position: b1PeakPos),
        );
        await tester.pump();
        expect(writes, isEmpty);

        // 7) Isolated 2nd-order HP (Band 3) adjusts ONLY Band 3 Q with 0.0px scroll.
        writes.clear();
        await dispatchPanZoom(b3Hp2Pos, const [Offset(0, -6), Offset(0, -6)]);
        expect(writes.map((w) => (w.parameterNumber, w.value)), [(ch1B3Q, 51)]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 8) Horizontal, diagonal-horizontal, pinch, and rotate over Peak are rejected with 0 Q writes.
        for (final badCase in const [
          (
            label: 'horizontal',
            deltas: [Offset(10, -1), Offset(20, -1)],
            scale: 1.0,
            rot: 0.0,
          ),
          (
            label: 'diagonal',
            deltas: [Offset(12, -12), Offset(12, -12)],
            scale: 1.0,
            rot: 0.0,
          ),
          (
            label: 'pinch',
            deltas: [Offset(0, 12), Offset(0, 12)],
            scale: 1.25,
            rot: 0.0,
          ),
          (
            label: 'rotate',
            deltas: [Offset(0, 12), Offset(0, 12)],
            scale: 1.0,
            rot: 0.2,
          ),
        ]) {
          writes.clear();
          await dispatchPanZoom(
            b1PeakPos,
            badCase.deltas,
            scale: badCase.scale,
            rotation: badCase.rot,
          );
          expect(
            writes,
            isEmpty,
            reason:
                '${badCase.label} PanZoom over Peak must emit zero Q writes',
          );
        }

        // 9) Immediately after badge Q gesture, newly started outside/gutter/ineligible PanZoom scrolls parent immediately with 0 Q writes.
        for (final entry in <String, Offset>{
          'background': backgroundPos,
          'left-gutter': leftGutterPos,
          'bottom-gutter': bottomGutterPos,
          'low-shelf': b2ShelfPos,
          'lp-1st': b4Lp1Pos,
        }.entries) {
          scrollable.position.jumpTo(120.0);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          writes.clear();
          await dispatchPanZoom(entry.value, const [
            Offset(0, -25),
            Offset(0, -40),
          ]);
          expect(
            writes,
            isEmpty,
            reason: '${entry.key} PanZoom must emit zero Q writes',
          );
          expect(
            scrollable.position.pixels,
            greaterThan(120.0),
            reason: '${entry.key} PanZoom must scroll parent immediately',
          );
        }

        // 10) Already-active parent scroll started outside (background) is never stolen when passing over Peak.
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        writes.clear();
        final outsideTp = TestPointer(
          nextPointer++,
          PointerDeviceKind.trackpad,
        );
        tester.binding.handlePointerEvent(
          outsideTp.panZoomStart(backgroundPos),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(
          outsideTp.panZoomUpdate(backgroundPos, pan: const Offset(0, -30)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(
          outsideTp.panZoomUpdate(b1PeakPos, pan: const Offset(0, -70)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(outsideTp.panZoomEnd());
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(writes, isEmpty);
        expect(scrollable.position.pixels, greaterThan(120.0));

        // 11) Endpoint no-op suppression at Q max (127): consumes PanZoom (0.0px scroll), 0 writes, clears residual so reverse steps cleanly.
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[slot.algorithm.algorithmIndex] = _withParamValues(
            slots[slot.algorithm.algorithmIndex],
            {ch1B1Q: 127},
          );
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        writes.clear();
        await dispatchPanZoom(b1PeakPos, const [
          Offset(0, 12),
          Offset(0, 12), // at max -> 0 writes, residual cleared
          Offset(0, -6),
          Offset(0, -6), // immediate reverse -12 -> 126
        ]);
        expect(writes.map((w) => (w.parameterNumber, w.value)), [
          (ch1B1Q, 126),
        ]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 12) Mid-gesture Type change (Peak -> Low Shelf) immediately drops captured PanZoom stream with 0 further writes.
        writes.clear();
        final midTp = TestPointer(nextPointer++, PointerDeviceKind.trackpad);
        tester.binding.handlePointerEvent(midTp.panZoomStart(b1PeakPos));
        await tester.pump();
        tester.binding.handlePointerEvent(
          midTp.panZoomUpdate(b1PeakPos, pan: const Offset(0, -12)),
        );
        await tester.pump();
        expect(writes.map((w) => (w.parameterNumber, w.value)), [
          (ch1B1Q, 125),
        ]);
        writes.clear();
        // External Type change to Low Shelf (4) invalidates Q guard mid-gesture.
        {
          final slots = List<Slot>.from(currentState.slots);
          slots[slot.algorithm.algorithmIndex] = _withParamValues(
            slots[slot.algorithm.algorithmIndex],
            {ch1B1Type: 4},
          );
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
        }
        tester.binding.handlePointerEvent(
          midTp.panZoomUpdate(b1PeakPos, pan: const Offset(0, -36)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(midTp.panZoomEnd());
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          writes,
          isEmpty,
          reason: 'mid-gesture Type change must drop PanZoom stream with zero further writes',
        );

        // 13) Ambiguous overlapping badges on Channel 2 (2:1 and 2:2 at same Frequency/Gain):
        // Channel 2 starts collapsed by default; expand it before testing PanZoom pass-through.
        expect(sections.controllerFor('root/1').isExpanded, isFalse);
        sections.controllerFor('root/1').expand();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        // PanZoom passes through to parent scroll with zero Q writes.
        final ch2Surface = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .at(1);
        await tester.ensureVisible(ch2Surface);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        final ch2Rect = tester.getRect(ch2Surface);
        final ch2OverlapPos = _bandPoint(ch2Rect, 8192 / 16383, 0.0);
        final scrollBeforeOverlap = scrollable.position.pixels;
        writes.clear();
        await dispatchPanZoom(ch2OverlapPos, const [
          Offset(0, -25),
          Offset(0, -40),
        ]);
        expect(
          writes,
          isEmpty,
          reason:
              'ambiguous overlapping badges must emit zero Q writes on PanZoom',
        );
        expect(
          scrollable.position.pixels,
          isNot(closeTo(scrollBeforeOverlap, 1.0)),
          reason: 'ambiguous overlapping badges must scroll parent normally on PanZoom',
        );

        // 14) Mid-gesture reconnect drops captured PanZoom stream with zero further writes.
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        // Select Band 3 (2nd-order HP, Q=51) and verify live Q readout stays synced with PanZoom
        // while standalone Q selection slider remains absent!
        await _mouseClick(tester, b3Hp2Pos);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-selection-slider-input',
            ),
          ),
          findsNothing,
        );
        final ch1Readout = find
            .byKey(const ValueKey('algorithm-controller-canvas-readout'))
            .first;
        expect(
          tester.widget<Semantics>(ch1Readout).properties.value,
          contains(
            'Q ${formatParametricEqQReadout(51, minimum: 0, maximum: 127)}',
          ),
        );

        writes.clear();
        await dispatchPanZoom(
          b3Hp2Pos,
          const [Offset(0, 6), Offset(0, 6)], // +12 -> Q 52
        );
        expect(writes.map((w) => (w.parameterNumber, w.value)), [(ch1B3Q, 52)]);
        expect(
          tester.widget<Semantics>(ch1Readout).properties.value,
          contains(
            'Q ${formatParametricEqQReadout(52, minimum: 0, maximum: 127)}',
          ),
        );
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        writes.clear();
        final reconnectTp = TestPointer(
          nextPointer++,
          PointerDeviceKind.trackpad,
        );
        tester.binding.handlePointerEvent(reconnectTp.panZoomStart(b3Hp2Pos));
        await tester.pump();
        tester.binding.handlePointerEvent(
          reconnectTp.panZoomUpdate(b3Hp2Pos, pan: const Offset(0, 6)),
        );
        await tester.pump();
        // New MIDI manager triggers reconnect invalidation mid-gesture.
        final managerB = _MockMidiManager();
        currentState = _synchronizedState(
          managerB,
          currentState.slots[slot.algorithm.algorithmIndex],
        );
        stateStream.add(currentState);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        tester.binding.handlePointerEvent(
          reconnectTp.panZoomUpdate(b3Hp2Pos, pan: const Offset(0, 30)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(reconnectTp.panZoomEnd());
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          writes,
          isEmpty,
          reason: 'mid-gesture reconnect must drop PanZoom stream and residual',
        );
      },
    );

    testWidgets(
      'real DistingCubit + mock MIDI wire in SlotDetailView: edge badges, small/coarse wheel, and PanZoom emit exact Q-only SysEx with 0.0px scroll and no other-band delta',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'inter_message_delay_ms': 0,
          'request_timeout_ms': 40,
        });
        await SettingsService().init();
        final db = _MockAppDatabase();
        final dao = _MockMetadataDao();
        when(() => db.metadataDao).thenReturn(dao);
        when(() => dao.hasCachedAlgorithms()).thenAnswer((_) async => false);
        when(() => dao.getAllUnits()).thenAnswer((_) async => []);
        when(() => dao.getOrderedUnitStrings()).thenAnswer((_) async => []);
        when(() => dao.getAllAlgorithms()).thenAnswer((_) async => []);
        when(
          () => dao.getAlgorithmInfoCache(
            any(),
            cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
          ),
        ).thenAnswer((_) async => null);
        when(() => dao.saveAlgorithmInfoCache(any(), any()))
            .thenAnswer((_) async {});

        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 2,
          overrides: {
            // Band 1 at top-left edge (0%, +12 dB)
            '1:1:Type': 6,
            '1:1:Frequency': 0,
            '1:1:Gain': 120,
            '1:1:Q': 48,
            // Band 2 at bottom-right edge (100%, -12 dB)
            '1:2:Type': 6,
            '1:2:Frequency': 16383,
            '1:2:Gain': -120,
            '1:2:Q': 64,
          },
        );
        final b1Q = _paramNum(slot, '1:1:Q');
        final b2Q = _paramNum(slot, '1:2:Q');

        final midi = _FakeEqMidiCommand();
        final input = _makeEqEndpoint('eq-in', 'disting NT', MidiPortType.IN);
        final output = _makeEqEndpoint(
          'eq-out',
          'disting NT',
          MidiPortType.OUT,
        );
        midi.availableDevices.addAll([input, output]);
        final deviceMap = midi.deviceValues.putIfAbsent(4, () => {});
        for (final pv in slot.values) {
          deviceMap[pv.parameterNumber] = pv.value;
        }

        final realCubit = DistingCubit(
          db,
          midiCommand: midi,
          isWindowsOverride: false,
          isLinuxOverride: false,
        );
        await realCubit.initialize();
        await _awaitEqWhilePumping(
          tester,
          realCubit.connectToDevices(input, output, 0),
        );
        final connectedSync = realCubit.state as DistingStateSynchronized;
        final slots = List<Slot>.generate(5, (_) => slot);
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        realCubit.emit(
          connectedSync.copyWith(slots: slots, unitStrings: metadataUnits),
        );
        midi.traffic.clear();
        addTearDown(() async {
          await realCubit.close();
          await midi.closeControllers();
        });

        // Use a compact height so the 1-channel EQ overflows vertically and
        // gutter wheel scroll exercises real parent scrollable movement.
        await tester.binding.setSurfaceSize(const Size(760, 420));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        rootBundle.clear();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: realCubit,
              child: Scaffold(
                body: BlocBuilder<DistingCubit, DistingState>(
                  builder: (context, state) {
                    final s = (state as DistingStateSynchronized).slots[4];
                    return SlotDetailView(
                      slot: s,
                      slotIndex: 4,
                      units: metadataUnits,
                      firmwareVersion: FirmwareVersion('1.19.0'),
                      algorithmControllerSections: sections,
                      editorMode: SlotEditorMode.controller,
                      onEditorModeChanged: (_) {},
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final surface = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .first;
        final rect = tester.getRect(surface);
        final b1EdgePos = _bandPoint(rect, 0.0, 12.0);
        final b2EdgePos = _bandPoint(rect, 1.0, -12.0);

        // 1) Small conventional wheel (-4px x 3) on Band 1 at top-left edge (0%, +12 dB):
        // sends exactly one Q wire write (48 -> 49), 0.0px scroll.
        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              timeStamp: Duration(milliseconds: 40 * i),
              position: b1EdgePos,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, -4.0),
            ),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 50));
        expect(midi.traffic.where((t) => t.startsWith('set:')), [
          'set:4/$b1Q=49',
        ]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));

        // 2) Phased PanZoom on Band 2 at bottom-right edge (100%, -12 dB):
        // sends exact Q wire write (64 -> 65), zero Band 1 / Freq / Gain writes, 0.0px scroll.
        midi.traffic.clear();
        final tp = TestPointer(301, PointerDeviceKind.trackpad);
        tester.binding.handlePointerEvent(tp.panZoomStart(b2EdgePos));
        await tester.pump();
        tester.binding.handlePointerEvent(
          tp.panZoomUpdate(b2EdgePos, pan: const Offset(0, 6)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(
          tp.panZoomUpdate(b2EdgePos, pan: const Offset(0, 12)),
        );
        await tester.pump();
        tester.binding.handlePointerEvent(tp.panZoomEnd());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        expect(midi.traffic.where((t) => t.startsWith('set:')), [
          'set:4/$b2Q=65',
        ]);
        expect(scrollable.position.pixels, closeTo(120.0, 0.001));
        final finalSlot =
            (realCubit.state as DistingStateSynchronized).slots[4];
        expect(
          finalSlot.values.singleWhere((v) => v.parameterNumber == b1Q).value,
          49,
        );
        expect(
          finalSlot.values.singleWhere((v) => v.parameterNumber == b2Q).value,
          65,
        );
      },
    );
  });

  group('EQ Gain reachability at plot edges (wide and compact)', () {
    testWidgets(
      'reaches both +12 dB and -12 dB descriptor endpoints symmetrically by pure vertical drag with centered badge clearance, off-centre edge grabs, zero dead zone, and deterministic re-grab/wheel',
      (tester) async {
        final configs = [
          (label: 'wide', size: const Size(760, 760)),
          (label: 'compact', size: const Size(360, 760)),
        ];

        for (final cfg in configs) {
          final slot = await _eqpaSlot(
            resolver,
            channels: 1,
            bands: 2,
            overrides: {
              '1:1:Type': 6,
              '1:1:Frequency': 5400,
              '1:1:Gain': 0,
              '1:1:Q': 48,
              '1:2:Type': 6,
              '1:2:Frequency': 12000,
              '1:2:Gain': 0,
              '1:2:Q': 60,
            },
          );
          final b1Freq = _paramNum(slot, '1:1:Frequency');
          final b1Gain = _paramNum(slot, '1:1:Gain');
          final b1Q = _paramNum(slot, '1:1:Q');
          final b2Gain = _paramNum(slot, '1:2:Gain');

          // Confirm canonical symmetric Gain descriptor bounds (-120..+120, pot=-1 -> ±12.0 dB).
          final gainInfo = slot.parameters.singleWhere(
            (p) => p.parameterNumber == b1Gain,
          );
          expect(gainInfo.min, -120);
          expect(gainInfo.max, 120);
          expect(gainInfo.powerOfTen, -1);

          final manager = _MockMidiManager();
          var currentState = _synchronizedState(manager, slot);
          when(() => cubit.state).thenAnswer((_) => currentState);
          when(
            () => cubit.updateParameterValue(
              algorithmIndex: any(named: 'algorithmIndex'),
              parameterNumber: any(named: 'parameterNumber'),
              value: any(named: 'value'),
              userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
            ),
          ).thenAnswer((invocation) async {
            final idx = invocation.namedArguments[#algorithmIndex] as int;
            final p = invocation.namedArguments[#parameterNumber] as int;
            final v = invocation.namedArguments[#value] as int;
            final ch =
                invocation.namedArguments[#userIsChangingTheValue] as bool;
            writes.add((
              algorithmIndex: idx,
              parameterNumber: p,
              value: v,
              changing: ch,
            ));
            final slots = List<Slot>.from(currentState.slots);
            slots[idx] = _withParamValues(slots[idx], {p: v});
            currentState = currentState.copyWith(slots: slots);
            stateStream.add(currentState);
          });

          await tester.binding.setSurfaceSize(cfg.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          rootBundle.clear();
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('gain-reach:${cfg.label}'),
              theme: ThemeData.dark(useMaterial3: true),
              home: BlocProvider<DistingCubit>.value(
                value: cubit,
                child: Scaffold(
                  body: BlocBuilder<DistingCubit, DistingState>(
                    builder: (context, state) {
                      final s = (state as DistingStateSynchronized)
                          .slots[slot.algorithm.algorithmIndex];
                      return SlotDetailView(
                        slot: s,
                        slotIndex: slot.algorithm.algorithmIndex,
                        units: metadataUnits,
                        firmwareVersion: FirmwareVersion('1.19.0'),
                        algorithmControllerSections: sections,
                        editorMode: SlotEditorMode.controller,
                        onEditorModeChanged: (_) {},
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          sections.controllerFor('root/0').expand();
          await tester.pumpAndSettle(const Duration(milliseconds: 500));

          final surface = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final rect = tester.getRect(surface);
          final radiusPx = 0.072 * math.min(rect.width, rect.height);
          final outerRingExtent = radiusPx < 9.0 ? 2.75 : 3.75;

          // Symmetric clearance at +12 dB (y=1/6) and -12 dB (y=5/6) exceeds badge radius + focus ring.
          final topCenter = _bandPoint(rect, 5400 / 16383, 12.0);
          final midCenter = _bandPoint(rect, 5400 / 16383, 0.0);
          final botCenter = _bandPoint(rect, 5400 / 16383, -12.0);
          expect(
            topCenter.dy - rect.top,
            closeTo(rect.bottom - botCenter.dy, 0.01),
            reason:
                '${cfg.label}: top and bottom +12/-12 centers are symmetric',
          );
          expect(
            (topCenter.dy - rect.top) - (radiusPx + outerRingExtent),
            greaterThan(0.0),
            reason:
                '${cfg.label}: +12 dB badge + outer ring fits inside plotRect',
          );
          expect(
            (rect.bottom - botCenter.dy) - (radiusPx + outerRingExtent),
            greaterThan(0.0),
            reason:
                '${cfg.label}: -12 dB badge + outer ring fits inside plotRect',
          );

          final halfTravel = rect.height / 3.0; // exact 0 dB -> ±12 dB travel

          // 1) Pure vertical drag UP from 0 dB by H/6 (+6 dB) and H/3 (+12 dB).
          writes.clear();
          final upDrag = await tester.startGesture(
            midCenter,
            kind: PointerDeviceKind.mouse,
          );
          await upDrag.moveTo(midCenter + Offset(0, -halfTravel / 2));
          await tester.pump();
          final upHalf = writes.last.value;
          await upDrag.moveTo(midCenter + Offset(0, -halfTravel));
          await tester.pump();
          final upFull = writes.last.value;
          await upDrag.up();
          await tester.pump();
          expect(upHalf, 60, reason: '${cfg.label}: +6.0 dB at -H/6');
          expect(upFull, 120, reason: '${cfg.label}: +12.0 dB at -H/3');
          expect(
            writes.every((w) => w.parameterNumber == b1Gain),
            isTrue,
            reason: '${cfg.label}: pure vertical UP drag writes Gain only',
          );
          expect(writes.where((w) => w.parameterNumber == b1Freq), isEmpty);
          expect(writes.where((w) => w.parameterNumber == b1Q), isEmpty);
          expect(writes.where((w) => w.parameterNumber == b2Gain), isEmpty);

          // 2) Off-centre grab near TOP edge of +12 dB badge: prompt reverse DOWN (zero dead zone) all the way to -12 dB!
          writes.clear();
          final offTopGrab = topCenter + Offset(0, -radiusPx * 0.55);
          final downFromTop = await tester.startGesture(
            offTopGrab,
            kind: PointerDeviceKind.mouse,
          );
          await downFromTop.moveTo(offTopGrab + const Offset(0, 5.0));
          await tester.pump();
          expect(
            writes,
            isNotEmpty,
            reason:
                '${cfg.label}: prompt reverse from +12 dB has zero dead zone',
          );
          expect(writes.last.value, lessThan(120));
          // Continue smoothly to 0 dB (halfTravel) and -12 dB (2*halfTravel)
          await downFromTop.moveTo(offTopGrab + Offset(0, halfTravel * 1.5));
          await tester.pump();
          final downHalf = writes.last.value;
          await downFromTop.moveTo(offTopGrab + Offset(0, halfTravel * 2.0));
          await tester.pump();
          final downFull = writes.last.value;
          await downFromTop.up();
          await tester.pump();
          expect(downHalf, -60, reason: '${cfg.label}: symmetric -6.0 dB');
          expect(downFull, -120, reason: '${cfg.label}: symmetric -12.0 dB');
          expect(writes.every((w) => w.parameterNumber == b1Gain), isTrue);

          // 3) Off-centre grab near BOTTOM edge of -12 dB badge: prompt reverse UP (zero dead zone) + wheel Q hit at -12 dB!
          writes.clear();
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: botCenter,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, -kCanvasWheelDiscreteEventFloor),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(writes, hasLength(1));
          expect(writes.single.parameterNumber, b1Q);
          expect(writes.single.value, 49);

          writes.clear();
          final offBotGrab = botCenter + Offset(0, radiusPx * 0.55);
          final upFromBot = await tester.startGesture(
            offBotGrab,
            kind: PointerDeviceKind.mouse,
          );
          await upFromBot.moveTo(offBotGrab + const Offset(0, -5.0));
          await tester.pump();
          expect(
            writes,
            isNotEmpty,
            reason:
                '${cfg.label}: prompt reverse from -12 dB has zero dead zone',
          );
          expect(writes.last.value, greaterThan(-120));
          await upFromBot.moveTo(offBotGrab + Offset(0, -halfTravel * 2.0));
          await tester.pump();
          expect(writes.last.value, 120);
          await upFromBot.up();
          await tester.pump();
          expect(writes.every((w) => w.parameterNumber == b1Gain), isTrue);

          // Re-grab & wheel Q at +12 dB endpoint works deterministically.
          writes.clear();
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: topCenter,
              kind: PointerDeviceKind.mouse,
              scrollDelta: const Offset(0, -kCanvasWheelDiscreteEventFloor),
            ),
          );
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(writes, hasLength(1));
          expect(writes.single.parameterNumber, b1Q);
          expect(writes.single.value, 50);
        }

        // Verify non-EQ controllers (Mixer Mono, Mixer Stereo, Filter Bank) keep selectionSlider == null.
        for (final entry in const [
          ('mix1', [4], 'assets/algorithm_controllers/mixer_mono.lua'),
          ('mix2', [4], 'assets/algorithm_controllers/mixer_stereo.lua'),
          ('fbnk', [4], 'assets/algorithm_controllers/filter_bank.lua'),
        ]) {
          final resolved = (await tester.runAsync(
            () => resolver.resolve(entry.$1, entry.$2),
          ))!;
          final src = (await tester.runAsync(
            () => File(entry.$3).readAsString(),
          ))!;
          final snap = resolved.snapshot;
          final nonEqSlot = Slot(
            algorithm: Algorithm(
              algorithmIndex: 0,
              guid: entry.$1,
              name: entry.$1,
              specifications: entry.$2,
            ),
            routing: RoutingInfo.filler(),
            pages: ParameterPages(algorithmIndex: 0, pages: const []),
            parameters: [
              for (var i = 0; i < snap.parameters.length; i++)
                ParameterInfo(
                  algorithmIndex: 0,
                  parameterNumber: i,
                  min: snap.parameters[i].min,
                  max: snap.parameters[i].max,
                  defaultValue: snap.parameters[i].defaultValue,
                  unit: snap.parameters[i].rawUnitIndex,
                  name: snap.parameters[i].name,
                  powerOfTen: snap.parameters[i].powerOfTen,
                  ioFlags: snap.parameters[i].ioFlags,
                ),
            ],
            values: [
              for (var i = 0; i < snap.parameters.length; i++)
                ParameterValue(
                  algorithmIndex: 0,
                  parameterNumber: i,
                  value: snap.parameters[i].defaultValue,
                ),
            ],
            enums: [
              for (var i = 0; i < snap.parameters.length; i++)
                ParameterEnumStrings(
                  algorithmIndex: 0,
                  parameterNumber: i,
                  values: snap.parameters[i].enumStrings,
                ),
            ],
            mappings: [for (final _ in snap.parameters) Mapping.filler()],
            valueStrings: [
              for (var i = 0; i < snap.parameters.length; i++)
                ParameterValueString(
                  algorithmIndex: 0,
                  parameterNumber: i,
                  value: '',
                ),
            ],
          );
          final doc = engine.evaluate(
            source: src,
            slot: nonEqSlot,
            slotIndex: 0,
            units: metadataUnits,
          );
          for (final canvas in _flatten(
            doc.root,
          ).whereType<AlgorithmControllerCanvas>()) {
            expect(
              canvas.selectionSlider,
              isNull,
              reason: '${entry.$1} must not opt into selectionSlider',
            );
          }
          for (final section in _flatten(
            doc.root,
          ).whereType<AlgorithmControllerSection>()) {
            expect(
              section.initiallyExpanded,
              isNull,
              reason:
                  '${entry.$1} (${section.title}) must not opt into initiallyExpanded',
            );
          }
        }
      },
    );
  });

  group('EQ first-channel default expansion on Controller-mode entry', () {
    Future<void> pumpSlotDetail(
      WidgetTester tester, {
      required DistingCubit cubit,
      required int slotIndex,
      required List<String> units,
      required AlgorithmControllerSectionController sections,
      required SlotEditorMode editorMode,
      ValueChanged<SlotEditorMode>? onEditorModeChanged,
      Key? appKey,
    }) async {
      rootBundle.clear();
      await tester.pumpWidget(
        MaterialApp(
          key: appKey,
          theme: ThemeData.dark(useMaterial3: true),
          home: BlocProvider<DistingCubit>.value(
            value: cubit,
            child: Scaffold(
              body: BlocBuilder<DistingCubit, DistingState>(
                builder: (context, state) {
                  final s =
                      (state as DistingStateSynchronized).slots[slotIndex];
                  return SlotDetailView(
                    slot: s,
                    slotIndex: slotIndex,
                    units: units,
                    firmwareVersion: FirmwareVersion('1.19.0'),
                    algorithmControllerSections: sections,
                    editorMode: editorMode,
                    onEditorModeChanged: onEditorModeChanged ?? (_) {},
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
    }

    testWidgets(
      'first Controller-mode mount with 1 and 2 channels expands only the first rendered channel without clicking, leaves remaining channels collapsed, keeps nested band defaults, and writes zero device commands',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final initiallyCollapsed in [true, false]) {
          for (final channelCount in [1, 2]) {
            final slot = await _eqpaSlot(
              resolver,
              channels: channelCount,
              bands: 4,
              overrides: {
                '1:1:Enable': 1,
                '1:1:Type': 4,
                '1:1:Frequency': 10100,
                '1:1:Gain': -75,
                for (var band = 2; band <= 4; band++) '1:$band:Enable': 0,
                if (channelCount > 1) ...{
                  '2:1:Enable': 1,
                  '2:1:Type': 6,
                  '2:1:Frequency': 9000,
                  '2:1:Gain': -30,
                  '2:1:Q': 55,
                },
              },
            );

            final cubit = _MockDistingCubit();
            final stateStream = StreamController<DistingState>.broadcast();
            addTearDown(stateStream.close);
            final currentState = _synchronizedState(_MockMidiManager(), slot);
            when(() => cubit.state).thenReturn(currentState);
            when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
            when(() => cubit.isClosed).thenReturn(false);
            final writes = <({int parameterNumber, int value})>[];
            when(
              () => cubit.updateParameterValue(
                algorithmIndex: any(named: 'algorithmIndex'),
                parameterNumber: any(named: 'parameterNumber'),
                value: any(named: 'value'),
                userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
              ),
            ).thenAnswer((invocation) async {
              writes.add((
                parameterNumber:
                    invocation.namedArguments[#parameterNumber] as int,
                value: invocation.namedArguments[#value] as int,
              ));
            });

            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: initiallyCollapsed,
            );
            addTearDown(sections.dispose);

            await pumpSlotDetail(
              tester,
              cubit: cubit,
              slotIndex: slot.algorithm.algorithmIndex,
              units: metadataUnits,
              sections: sections,
              editorMode: SlotEditorMode.controller,
              appKey: ValueKey(
                'eq-first-open:collapsed=$initiallyCollapsed:ch=$channelCount',
              ),
            );

            final label =
                'initiallyCollapsed=$initiallyCollapsed, channels=$channelCount';
            expect(
              sections.controllerFor('root/0').isExpanded,
              isTrue,
              reason: '$label: first channel must open expanded by default',
            );
            expect(
              find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
              findsOneWidget,
              reason:
                  '$label: exactly one channel graph visible immediately without clicking',
            );
            final graph = tester
                .widget<InteractiveAlgorithmControllerCanvas>(
                  find.byType(InteractiveAlgorithmControllerCanvas),
                )
                .node;
            final trace = graph.shapes
                .whereType<AlgorithmControllerPolyline>()
                .where((shape) => shape.stroke == 'plot_trace')
                .single
                .points;
            // The reciprocal second-order shelf is about -0.30 dB at
            // 3.21 kHz (three quarters along the log sweep). Leave 0.08 dB
            // for interpolation between rendered points and float rounding.
            const probeX = 0.73;
            final rightIndex = trace.indexWhere((point) => point.x >= probeX);
            final left = trace[rightIndex - 1];
            final right = trace[rightIndex];
            final fraction = (probeX - left.x) / (right.x - left.x);
            final plottedY = left.y + fraction * (right.y - left.y);
            expect(
              (0.5 - plottedY) * 36,
              closeTo(-0.30, 0.08),
              reason: 'plotted low-shelf cut at 3.21 kHz',
            );
            expect(trace, hasLength(64));
            expect(trace.first.x, closeTo(0.04, 1e-9));
            expect(trace.last.x, closeTo(0.96, 1e-9));
            expect(trace.first.y, closeTo(0.5 + 7.5 / 36, 0.001));
            expect(trace.last.y, closeTo(0.5, 0.001));
            expect(
              find.byKey(
                const ValueKey('algorithm-controller-canvas-selection-slider'),
              ),
              findsNothing,
              reason: '$label: custom EQ omits standalone Q slider',
            );
            expect(
              find.byKey(
                const ValueKey('algorithm-controller-canvas-choice-rail'),
              ),
              findsOneWidget,
              reason: '$label: first channel Type rail visible immediately',
            );
            expect(
              find.byKey(const ValueKey('algorithm-controller-canvas-readout')),
              findsOneWidget,
              reason: '$label: first channel readout visible immediately',
            );
            expect(
              find.textContaining('Channel 1 · Select or drag a numbered band'),
              findsOneWidget,
              reason: '$label: Channel 1 idle readout visible immediately',
            );
            expect(
              find.text('Band 1'),
              findsNothing,
              reason: '$label: custom EQ omits collapsible Band sections',
            );
            expect(
              find.text('Enabled'),
              findsNothing,
              reason: '$label: no nested Band Enabled switch tile exists',
            );
            if (channelCount > 1) {
              expect(
                sections.controllerFor('root/1').isExpanded,
                isFalse,
                reason:
                    '$label: remaining Channel 2 must start collapsed by default',
              );
              expect(
                find.textContaining(
                  'Channel 2 · Select or drag a numbered band',
                ),
                findsNothing,
                reason: '$label: Channel 2 readout stays hidden until expanded',
              );
            }
            expect(
              writes,
              isEmpty,
              reason: '$label: initial default expansion must write nothing',
            );
          }
        }
      },
    );

    testWidgets(
      'expands the first rendered channel in established EQ order even when channel 1 is absent',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fullSlot = await _eqpaSlot(
          resolver,
          channels: 3,
          bands: 2,
          overrides: {
            '2:1:Enable': 1,
            '2:1:Type': 6,
            '3:1:Enable': 1,
            '3:1:Type': 6,
          },
        );
        // Drop Channel 1's Width so Channel 2 is the first rendered channel and Channel 3 is second.
        final keptParams = fullSlot.parameters
            .where((p) => p.name != '1:Width')
            .toList();
        final keptNumbers = keptParams.map((p) => p.parameterNumber).toSet();
        final slot = fullSlot.copyWith(
          parameters: keptParams,
          values: fullSlot.values
              .where((v) => keptNumbers.contains(v.parameterNumber))
              .toList(),
          enums: fullSlot.enums
              .where((e) => keptNumbers.contains(e.parameterNumber))
              .toList(),
          valueStrings: fullSlot.valueStrings
              .where((s) => keptNumbers.contains(s.parameterNumber))
              .toList(),
        );

        final cubit = _MockDistingCubit();
        final stateStream = StreamController<DistingState>.broadcast();
        addTearDown(stateStream.close);
        when(() => cubit.state)
            .thenReturn(_synchronizedState(_MockMidiManager(), slot));
        when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
        when(() => cubit.isClosed).thenReturn(false);

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await pumpSlotDetail(
          tester,
          cubit: cubit,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
          sections: sections,
          editorMode: SlotEditorMode.controller,
        );

        expect(find.text('Channel 1'), findsNothing);
        expect(find.text('Channel 2'), findsOneWidget);
        expect(find.text('Channel 3'), findsOneWidget);
        expect(sections.controllerFor('root/0').isExpanded, isTrue);
        expect(find.text('Band 1'), findsNothing);
        expect(sections.controllerFor('root/1').isExpanded, isFalse);
        expect(
          find.textContaining('Channel 2 · Select or drag a numbered band'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Channel 3 · Select or drag a numbered band'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'manual collapse and manual expand of another channel survive same-slot parameter refreshes and ordinary rebuilds with zero device writes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 2,
          overrides: {
            '1:1:Enable': 1,
            '1:1:Type': 6,
            '1:1:Gain': 20,
            '2:1:Enable': 1,
            '2:1:Type': 6,
            '2:1:Gain': -20,
          },
        );
        final ch1Gain = _paramNum(slot, '1:1:Gain');
        final ch2Gain = _paramNum(slot, '2:1:Gain');

        final cubit = _MockDistingCubit();
        final stateStream = StreamController<DistingState>.broadcast();
        addTearDown(stateStream.close);
        var currentState = _synchronizedState(_MockMidiManager(), slot);
        when(() => cubit.state).thenAnswer((_) => currentState);
        when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
        when(() => cubit.isClosed).thenReturn(false);
        final writes = <({int parameterNumber, int value})>[];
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
          ));
        });

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await pumpSlotDetail(
          tester,
          cubit: cubit,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
          sections: sections,
          editorMode: SlotEditorMode.controller,
        );

        expect(sections.controllerFor('root/0').isExpanded, isTrue);
        expect(sections.controllerFor('root/1').isExpanded, isFalse);

        // Manually collapse Channel 1.
        await tester.tap(find.text('Channel 1'));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sections.controllerFor('root/0').isExpanded, isFalse);
        expect(
          find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
          findsNothing,
        );
        expect(writes, isEmpty);

        // Same-slot parameter refresh must NOT reopen Channel 1.
        final slotsAfterCh1Refresh = List<Slot>.from(currentState.slots);
        slotsAfterCh1Refresh[slot.algorithm.algorithmIndex] = _withParamValues(
          slotsAfterCh1Refresh[slot.algorithm.algorithmIndex],
          {ch1Gain: 60},
        );
        currentState = currentState.copyWith(slots: slotsAfterCh1Refresh);
        stateStream.add(currentState);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        expect(sections.controllerFor('root/0').isExpanded, isFalse);
        expect(sections.controllerFor('root/1').isExpanded, isFalse);
        expect(
          find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
          findsNothing,
        );

        // Manually expand Channel 2.
        await tester.tap(find.text('Channel 2'));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sections.controllerFor('root/0').isExpanded, isFalse);
        expect(sections.controllerFor('root/1').isExpanded, isTrue);
        expect(
          find.textContaining('Channel 2 · Select or drag a numbered band'),
          findsOneWidget,
        );
        expect(writes, isEmpty);

        // Another same-slot parameter refresh preserves Channel 1 collapsed & Channel 2 expanded.
        final slotsAfterCh2Refresh = List<Slot>.from(currentState.slots);
        slotsAfterCh2Refresh[slot.algorithm.algorithmIndex] = _withParamValues(
          slotsAfterCh2Refresh[slot.algorithm.algorithmIndex],
          {ch2Gain: 50},
        );
        currentState = currentState.copyWith(slots: slotsAfterCh2Refresh);
        stateStream.add(currentState);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        expect(sections.controllerFor('root/0').isExpanded, isFalse);
        expect(sections.controllerFor('root/1').isExpanded, isTrue);
        expect(
          find.byKey(const ValueKey('algorithm-controller-canvas-surface')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Channel 2 · Select or drag a numbered band'),
          findsOneWidget,
        );
        expect(writes, isEmpty);
      },
    );

    testWidgets(
      'mode/slot re-entry preserves saved expansion choice, fresh independent slot gets default, and non-EQ/Standard defaults stay unchanged',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        SharedPreferences.setMockInitialValues({'start_pages_collapsed': true});
        await SettingsService().init();

        final eqSlotA = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 2,
          overrides: {'1:1:Enable': 1, '2:1:Enable': 1},
        );
        final eqSlotB = eqSlotA.copyWith(
          algorithm: eqSlotA.algorithm.copyWith(algorithmIndex: 5),
        );
        final eucpResolved = await resolver.resolve('eucp', const [2]);
        final eucpSnap = eucpResolved.snapshot;
        final eucpSlot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 6,
            guid: 'eucp',
            name: 'Euclidean Patterns',
            specifications: const [2],
          ),
          routing: RoutingInfo.filler(),
          pages: ParameterPages(
            algorithmIndex: 6,
            pages: [
              for (
                var pageIndex = 0;
                pageIndex < eucpSnap.pages.length;
                pageIndex++
              )
                ParameterPage(
                  name: eucpSnap.pages[pageIndex].name,
                  parameters: [
                    for (final membership in eucpSnap.pageMemberships)
                      if (membership.pageIndex == pageIndex)
                        membership.parameterNumber,
                  ]..sort(),
                ),
            ],
          ),
          parameters: [
            for (var i = 0; i < eucpSnap.parameters.length; i++)
              ParameterInfo(
                algorithmIndex: 6,
                parameterNumber: i,
                min: eucpSnap.parameters[i].min,
                max: eucpSnap.parameters[i].max,
                defaultValue: eucpSnap.parameters[i].defaultValue,
                unit: eucpSnap.parameters[i].rawUnitIndex,
                name: eucpSnap.parameters[i].name,
                powerOfTen: eucpSnap.parameters[i].powerOfTen,
                ioFlags: eucpSnap.parameters[i].ioFlags,
              ),
          ],
          values: [
            for (var i = 0; i < eucpSnap.parameters.length; i++)
              ParameterValue(
                algorithmIndex: 6,
                parameterNumber: i,
                value: eucpSnap.parameters[i].defaultValue,
              ),
          ],
          enums: [
            for (var i = 0; i < eucpSnap.parameters.length; i++)
              ParameterEnumStrings(
                algorithmIndex: 6,
                parameterNumber: i,
                values: eucpSnap.parameters[i].enumStrings,
              ),
          ],
          mappings: [for (final _ in eucpSnap.parameters) Mapping.filler()],
          valueStrings: [
            for (var i = 0; i < eucpSnap.parameters.length; i++)
              ParameterValueString(
                algorithmIndex: 6,
                parameterNumber: i,
                value: '',
              ),
          ],
        );

        final cubit = _MockDistingCubit();
        final stateStream = StreamController<DistingState>.broadcast();
        addTearDown(stateStream.close);
        final slots = List<Slot>.generate(
          7,
          (i) => i == 4
              ? eqSlotA
              : i == 5
              ? eqSlotB
              : i == 6
              ? eucpSlot
              : Slot(
                  algorithm: Algorithm(
                    algorithmIndex: i,
                    guid: 'noop',
                    name: 'Empty $i',
                  ),
                  routing: RoutingInfo.filler(),
                  pages: ParameterPages(algorithmIndex: i, pages: const []),
                  parameters: const [],
                  values: const [],
                  enums: const [],
                  mappings: const [],
                  valueStrings: const [],
                ),
        );
        final syncedState = DistingState.synchronized(
          disting: _MockMidiManager(),
          distingVersion: '1.19.0',
          firmwareVersion: FirmwareVersion('1.19.0'),
          presetName: 'EQ Reentry',
          algorithms: const [],
          slots: slots,
          unitStrings: metadataUnits,
        );
        when(() => cubit.state).thenReturn(syncedState);
        when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
        when(() => cubit.isClosed).thenReturn(false);

        final sectionsA = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        final sectionsB = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        final sectionsEucpCollapsed = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        final sectionsEucpExpanded = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sectionsA.dispose);
        addTearDown(sectionsB.dispose);
        addTearDown(sectionsEucpCollapsed.dispose);
        addTearDown(sectionsEucpExpanded.dispose);

        var activeSlotIndex = 4;
        var activeMode = SlotEditorMode.standard;
        late StateSetter setHostState;

        AlgorithmControllerSectionController activeSections() =>
            switch (activeSlotIndex) {
              4 => sectionsA,
              5 => sectionsB,
              _ => sectionsEucpCollapsed,
            };

        rootBundle.clear();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) {
                    setHostState = setState;
                    return SlotDetailView(
                      key: ValueKey('slot-$activeSlotIndex'),
                      slot: slots[activeSlotIndex],
                      slotIndex: activeSlotIndex,
                      units: metadataUnits,
                      firmwareVersion: FirmwareVersion('1.19.0'),
                      algorithmControllerSections: activeSections(),
                      editorMode: activeMode,
                      onEditorModeChanged: (mode) =>
                          setState(() => activeMode = mode),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Standard mode respects startPagesCollapsed = true (first page collapsed).
        expect(find.byType(LuaAlgorithmControllerView), findsNothing);
        expect(find.byTooltip('Expand all'), findsOneWidget);

        // Switch Slot A to Controller mode: Channel 1 expanded, Channel 2 collapsed.
        await tester.tap(
          find.byKey(const ValueKey('slot-editor-mode-controller')),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sectionsA.controllerFor('root/0').isExpanded, isTrue);
        expect(sectionsA.controllerFor('root/1').isExpanded, isFalse);

        // Collapse Channel 1 and expand Channel 2 on Slot A.
        await tester.tap(find.text('Channel 1'));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        await tester.tap(find.text('Channel 2'));
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sectionsA.controllerFor('root/0').isExpanded, isFalse);
        expect(sectionsA.controllerFor('root/1').isExpanded, isTrue);

        // Leave Controller mode -> Standard mode -> return to Controller mode on Slot A.
        await tester.tap(
          find.byKey(const ValueKey('slot-editor-mode-standard')),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(find.byType(LuaAlgorithmControllerView), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('slot-editor-mode-controller')),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sectionsA.controllerFor('root/0').isExpanded, isFalse);
        expect(sectionsA.controllerFor('root/1').isExpanded, isTrue);
        expect(
          find.textContaining('Channel 2 · Select or drag a numbered band'),
          findsOneWidget,
        );

        // Switch to fresh independent EQ Slot B: must get default (Ch 1 expanded, Ch 2 collapsed).
        setHostState(() => activeSlotIndex = 5);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sectionsB.controllerFor('root/0').isExpanded, isTrue);
        expect(sectionsB.controllerFor('root/1').isExpanded, isFalse);
        expect(
          find.textContaining('Channel 1 · Select or drag a numbered band'),
          findsOneWidget,
        );

        // Return to Slot A: Slot A's saved choice still wins.
        setHostState(() => activeSlotIndex = 4);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(sectionsA.controllerFor('root/0').isExpanded, isFalse);
        expect(sectionsA.controllerFor('root/1').isExpanded, isTrue);

        // Non-EQ controller (eucp) with initiallyCollapsed=true: ALL sections stay collapsed.
        setHostState(() => activeSlotIndex = 6);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          sectionsEucpCollapsed.controllerFor('root/1/0').isExpanded,
          isFalse,
        );
        expect(
          sectionsEucpCollapsed.controllerFor('root/1/1').isExpanded,
          isFalse,
        );
        expect(find.text('Steps'), findsNothing);

        // Non-EQ controller (eucp) with initiallyCollapsed=false: ALL sections stay expanded.
        await pumpSlotDetail(
          tester,
          cubit: cubit,
          slotIndex: 6,
          units: metadataUnits,
          sections: sectionsEucpExpanded,
          editorMode: SlotEditorMode.controller,
          appKey: const ValueKey('eucp-expanded-default'),
        );
        expect(
          sectionsEucpExpanded.controllerFor('root/1/0').isExpanded,
          isTrue,
        );
        expect(
          sectionsEucpExpanded.controllerFor('root/1/1').isExpanded,
          isTrue,
        );
        expect(find.text('Steps'), findsNWidgets(2));
      },
    );

    testWidgets(
      'initial asynchronous document availability does not reset an explicit bulk toggle made before load completes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(960, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 2,
          overrides: {'1:1:Enable': 1, '2:1:Enable': 1},
        );
        final cubit = _MockDistingCubit();
        final stateStream = StreamController<DistingState>.broadcast();
        addTearDown(stateStream.close);
        when(() => cubit.state)
            .thenReturn(_synchronizedState(_MockMidiManager(), slot));
        when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
        when(() => cubit.isClosed).thenReturn(false);

        // Case 1: initiallyCollapsed=false, user clicks Collapse All before async source finishes.
        final collapseCompleter = Completer<String>();
        final collapseSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(collapseSections.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: LuaAlgorithmControllerView(
                  definition: const AlgorithmControllerDefinition(
                    id: 'builtin.parametric-eq',
                    algorithmGuid: 'eqpa',
                    name: 'Parametric EQ controller',
                    assetPath: 'assets/algorithm_controllers/parametric_eq.lua',
                  ),
                  slot: slot,
                  slotIndex: slot.algorithm.algorithmIndex,
                  units: metadataUnits,
                  sectionController: collapseSections,
                  sourceLoader: (_) => collapseCompleter.future,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        collapseSections.toggleAll();
        expect(collapseSections.sectionsCollapsed, isTrue);

        collapseCompleter.complete(eqSource);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(
          collapseSections.controllerFor('root/0').isExpanded,
          isFalse,
          reason: 'async document load must not override explicit Collapse All choice',
        );
        expect(collapseSections.controllerFor('root/1').isExpanded, isFalse);

        // Case 2: initiallyCollapsed=true, user clicks Expand All before async source finishes.
        final expandCompleter = Completer<String>();
        final expandSections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(expandSections.dispose);

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('async-expand-all'),
            theme: ThemeData.dark(useMaterial3: true),
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: LuaAlgorithmControllerView(
                  definition: const AlgorithmControllerDefinition(
                    id: 'builtin.parametric-eq',
                    algorithmGuid: 'eqpa',
                    name: 'Parametric EQ controller',
                    assetPath: 'assets/algorithm_controllers/parametric_eq.lua',
                  ),
                  slot: slot,
                  slotIndex: slot.algorithm.algorithmIndex,
                  units: metadataUnits,
                  sectionController: expandSections,
                  sourceLoader: (_) => expandCompleter.future,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expandSections.toggleAll();
        expect(expandSections.sectionsCollapsed, isFalse);

        expandCompleter.complete(eqSource);
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        expect(expandSections.controllerFor('root/0').isExpanded, isTrue);
        expect(
          expandSections.controllerFor('root/1').isExpanded,
          isTrue,
          reason: 'async document load must not override explicit Expand All choice',
        );
      },
    );
  });

  group('EQ chart follows active Material theme', () {
    testWidgets(
      'repaints mounted EQ chart immediately across same-brightness seed swaps without moving geometry, resetting selection/expansion, or writing parameters, and honors Material roles across light/dark/high-contrast',
      (tester) async {
        final slot = await _eqpaSlot(
          resolver,
          channels: 2,
          bands: 4,
          overrides: {
            '1:1:Enable': 1,
            '1:1:Type': 6, // Peak
            '1:1:Frequency': 3400,
            '1:1:Gain': 60, // +6.0 dB
            '1:1:Q': 48,
            '1:2:Enable': 1,
            '1:2:Type': 5, // High shelf
            '1:2:Frequency': 12400,
            '1:2:Gain': 40, // +4.0 dB
            '1:3:Enable': 1,
            '1:3:Type': 2, // Low pass 2nd
            '1:3:Frequency': 7800,
            '1:3:Q': 58,
            '1:4:Enable': 1,
            '1:4:Type': 6, // Peak
            '1:4:Frequency': 9800,
            '1:4:Gain': -55, // -5.5 dB
            '1:4:Q': 54,
          },
          displayStrings: {
            '1:1:Frequency': '180 Hz',
            '1:1:Gain': '+6.0 dB',
            '1:1:Q': '0.71',
            '1:2:Frequency': '6.00 kHz',
            '1:2:Gain': '+4.0 dB',
          },
        );

        final doc = engine.evaluate(
          source: eqSource,
          slot: slot,
          slotIndex: slot.algorithm.algorithmIndex,
          units: metadataUnits,
        );
        final ch1FrameModel = _flatten(doc.root)
            .whereType<AlgorithmControllerCanvas>()
            .first
            .plotFrame!;

        await tester.binding.setSurfaceSize(const Size(900, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final tealDark = AppTheme.build(
          seedColor: AppTheme.defaultSeedColor,
          brightness: Brightness.dark,
        );
        final purpleDark = AppTheme.build(
          seedColor: Colors.deepPurple.shade500,
          brightness: Brightness.dark,
        );
        final themeNotifier = ValueNotifier<ThemeData>(tealDark);
        addTearDown(themeNotifier.dispose);

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        final repaintKey = GlobalKey();
        Future<String> loadEqSource(String _) async => eqSource;
        await tester.pumpWidget(
          ValueListenableBuilder<ThemeData>(
            valueListenable: themeNotifier,
            builder: (context, theme, _) => MaterialApp(
              theme: theme,
              home: BlocProvider<DistingCubit>.value(
                value: cubit,
                child: Scaffold(
                  body: RepaintBoundary(
                    key: repaintKey,
                    child: LuaAlgorithmControllerView(
                      definition: const AlgorithmControllerDefinition(
                        id: 'builtin.parametric-eq',
                        algorithmGuid: 'eqpa',
                        name: 'Parametric EQ controller',
                        assetPath:
                            'assets/algorithm_controllers/parametric_eq.lua',
                      ),
                      slot: slot,
                      slotIndex: slot.algorithm.algorithmIndex,
                      units: metadataUnits,
                      sectionController: sections,
                      sourceLoader: loadEqSource,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Channel 1 expanded by default; Channel 2 collapsed.
        expect(sections.controllerFor('root/0').isExpanded, isTrue);
        expect(sections.controllerFor('root/1').isExpanded, isFalse);

        final frameFinder = find.byKey(
          const ValueKey('algorithm-controller-canvas-plot-frame'),
        );
        final surfaceFinder = find.byKey(
          const ValueKey('algorithm-controller-canvas-surface'),
        );
        final readoutFinder = find.byKey(
          const ValueKey('algorithm-controller-canvas-readout'),
        );
        final railFinder = find.byKey(
          const ValueKey('algorithm-controller-canvas-choice-rail'),
        );
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-selection-slider'),
          ),
          findsNothing,
        );

        final surfaceRectBefore = tester.getRect(surfaceFinder);
        final frameRectBefore = tester.getRect(frameFinder);
        final readoutRectBefore = tester.getRect(readoutFinder);
        final railRectBefore = tester.getRect(railFinder);
        final b1Center = _bandPoint(surfaceRectBefore, 3400 / 16383.0, 6.0);
        final b2Center = _bandPoint(surfaceRectBefore, 12400 / 16383.0, 4.0);
        final radiusPx =
            0.072 * math.min(surfaceRectBefore.width, surfaceRectBefore.height);

        // Select Band 1 without writing parameters.
        await _mouseClick(tester, b1Center);
        expect(writes, isEmpty);
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );

        final origin = tester.getTopLeft(find.byKey(repaintKey));
        final surfaceLocal = surfaceRectBefore.shift(-origin);
        final frameLocal = frameRectBefore.shift(-origin);
        final b1Local = b1Center - origin;
        final b2Local = b2Center - origin;

        Future<void> verifyPaintedScheme(
          ColorScheme cs,
          String label, {
          bool checkDimmedBand2 = false,
        }) async {
          const dpr = 2.0;
          final snap = await _captureImage(tester, repaintKey, pixelRatio: dpr);
          Offset px(Offset logical) =>
              Offset(logical.dx * dpr, logical.dy * dpr);
          Rect pxRect(Rect logical) => Rect.fromLTRB(
            logical.left * dpr,
            logical.top * dpr,
            logical.right * dpr,
            logical.bottom * dpr,
          );

          final expectedField = cs.surfaceContainerLowest;
          final expectedFillComposite = _compositeColor(
            cs.primary.withValues(alpha: 0.12),
            expectedField,
          );
          final expectedGridComposite = _compositeColor(
            cs.outlineVariant.withValues(alpha: 0.65),
            expectedField,
          );

          // 1) Quiet plot field in open interior region.
          final fieldPt = Offset(
            surfaceLocal.left + surfaceLocal.width * 0.86,
            surfaceLocal.top + surfaceLocal.height * 0.24,
          );
          final actualField = _pixelAt(snap, px(fieldPt));
          expect(
            _maxChannelDiff(actualField, expectedField),
            lessThanOrEqualTo(3),
            reason:
                '$label: plot field should match surfaceContainerLowest ($expectedField, got $actualField)',
          );

          // 2) Subtle translucent fill between curve and 0 dB line.
          final fillPt = Offset(
            surfaceLocal.left + surfaceLocal.width * 0.86,
            surfaceLocal.top + surfaceLocal.height * 0.65,
          );
          final actualFill = _pixelAt(snap, px(fillPt));
          expect(
            _maxChannelDiff(actualFill, expectedFillComposite),
            lessThanOrEqualTo(4),
            reason:
                '$label: plot fill should match primary@12% over field ($expectedFillComposite, got $actualFill)',
          );

          // Sample the trace on the low-pass rolloff between the handles.
          final tracePixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromLTRB(
                surfaceLocal.left + surfaceLocal.width * 0.54 - 2,
                surfaceLocal.top + surfaceLocal.height * 0.40,
                surfaceLocal.left + surfaceLocal.width * 0.54 + 2,
                surfaceLocal.top + surfaceLocal.height * 0.96,
              ),
            ),
            cs.primary,
          );
          expect(
            _maxChannelDiff(tracePixel, cs.primary),
            lessThanOrEqualTo(8),
            reason:
                '$label: composite trace should match primary (${cs.primary}, got $tracePixel)',
          );

          // 4) Zero reference line (dashed at y=0.5) matches outline and is
          // visibly stronger against field than vertical gridline (outlineVariant@65%).
          final zeroPixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromLTRB(
                surfaceLocal.left + surfaceLocal.width * 0.80,
                surfaceLocal.top + surfaceLocal.height * 0.50 - 1.5,
                surfaceLocal.left + surfaceLocal.width * 0.90,
                surfaceLocal.top + surfaceLocal.height * 0.50 + 1.5,
              ),
            ),
            cs.outline,
          );
          expect(
            _maxChannelDiff(zeroPixel, cs.outline),
            lessThanOrEqualTo(12),
            reason:
                '$label: zero line should follow outline (${cs.outline}, got $zeroPixel)',
          );
          final grid1kPlotX =
              0.04 +
              (math.log(1000.0 / 10.0) / math.log(22000.0 / 10.0)) *
                  (0.96 - 0.04);
          final gridPixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromLTRB(
                surfaceLocal.left + surfaceLocal.width * grid1kPlotX - 1.5,
                surfaceLocal.top + surfaceLocal.height * 0.22,
                surfaceLocal.left + surfaceLocal.width * grid1kPlotX + 1.5,
                surfaceLocal.top + surfaceLocal.height * 0.26,
              ),
            ),
            expectedGridComposite,
          );
          expect(
            _maxChannelDiff(gridPixel, expectedGridComposite),
            lessThanOrEqualTo(12),
            reason:
                '$label: grid line should follow outlineVariant@65% ($expectedGridComposite, got $gridPixel)',
          );
          expect(
            _wcagContrast(zeroPixel, actualField),
            greaterThan(_wcagContrast(gridPixel, actualField)),
            reason: '$label: zero line must be visibly stronger than grid',
          );

          // 5) Selected handle (Band 1): primary fill, onPrimary text, onSurface outer ring.
          final b1FillPixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromCenter(
                center: b1Local + Offset(radiusPx * 0.52, 0),
                width: radiusPx * 0.36,
                height: radiusPx * 0.8,
              ),
            ),
            cs.primary,
          );
          expect(
            _maxChannelDiff(b1FillPixel, cs.primary),
            lessThanOrEqualTo(6),
            reason:
                '$label: selected handle fill should match primary (${cs.primary}, got $b1FillPixel)',
          );
          final b1RingPixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromLTRB(
                b1Local.dx + radiusPx,
                b1Local.dy - 2,
                b1Local.dx + radiusPx + 4.5,
                b1Local.dy + 2,
              ),
            ),
            cs.onSurface,
          );
          expect(
            _maxChannelDiff(b1RingPixel, cs.onSurface),
            lessThanOrEqualTo(18),
            reason:
                '$label: selected handle outer ring should match onSurface (${cs.onSurface}, got $b1RingPixel)',
          );

          // 6) Sibling handle (Band 2): normal vs dimmed state.
          final b2FillPixel = _pixelAt(
            snap,
            px(b2Local + Offset(radiusPx * 0.52, 0)),
          );
          final expectedB2Fill = checkDimmedBand2
              ? cs.surfaceContainer
              : cs.surfaceContainerHigh;
          final expectedB2Border = checkDimmedBand2 ? cs.outline : cs.primary;
          expect(
            _maxChannelDiff(b2FillPixel, expectedB2Fill),
            lessThanOrEqualTo(6),
            reason:
                '$label: Band 2 fill (${checkDimmedBand2 ? 'dimmed' : 'normal'}) should match $expectedB2Fill, got $b2FillPixel',
          );
          final b2BorderPixel = _closestColorInRect(
            snap,
            pxRect(
              Rect.fromLTRB(
                b2Local.dx + radiusPx - 3,
                b2Local.dy - 2,
                b2Local.dx + radiusPx + 1.5,
                b2Local.dy + 2,
              ),
            ),
            expectedB2Border,
          );
          expect(
            _maxChannelDiff(b2BorderPixel, expectedB2Border),
            lessThanOrEqualTo(18),
            reason:
                '$label: Band 2 border (${checkDimmedBand2 ? 'dimmed' : 'normal'}) should match $expectedB2Border, got $b2BorderPixel',
          );

          // 7) Axis labels in left gutter use onSurface / onSurfaceVariant.
          final layout = resolvePlotFrameLayout(
            plotFrame: ch1FrameModel,
            maxWidth: frameRectBefore.width,
            aspectRatio: 3.0,
            textTheme: Theme.of(tester.element(frameFinder)).textTheme,
            textScaler: TextScaler.noScaling,
            textDirection: TextDirection.ltr,
          );
          final zeroTick = layout.yTicks.singleWhere((t) => t.tick.emphasized);
          final zeroLabelGlobal = zeroTick.labelRect.shift(frameLocal.topLeft);
          final zeroLabelInk = _closestColorInRect(
            snap,
            pxRect(zeroLabelGlobal.inflate(1)),
            cs.onSurface,
          );
          expect(
            _wcagContrast(zeroLabelInk, cs.surfaceContainerLow),
            greaterThan(3.0),
            reason: '$label: 0 dB label ink should be clearly visible on card',
          );
        }

        // Verify initial Teal dark mounted chart.
        final tealSnap = await _captureImage(tester, repaintKey);
        await verifyPaintedScheme(tealDark.colorScheme, 'teal-dark');

        // Swap live theme to same brightness (dark), different seed (Deep Purple)
        // WITHOUT unmounting the chart.
        themeNotifier.value = purpleDark;
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        final purpleSnap = await _captureImage(tester, repaintKey);
        final fieldSamplePt = Offset(
          surfaceLocal.left + surfaceLocal.width * 0.86,
          surfaceLocal.top + surfaceLocal.height * 0.24,
        );
        expect(
          _pixelAt(purpleSnap, b1Local + Offset(radiusPx * 0.52, 0)),
          isNot(_pixelAt(tealSnap, b1Local + Offset(radiusPx * 0.52, 0))),
          reason: 'live same-brightness seed change must repaint selected handle immediately',
        );
        expect(
          _pixelAt(purpleSnap, fieldSamplePt),
          isNot(const Color(0xFF141A16)),
          reason: 'plot field must not stay hardcoded dark green',
        );
        await verifyPaintedScheme(purpleDark.colorScheme, 'purple-dark');

        // Prove zero geometry movement, preserved selection & expansion, zero writes.
        expect(tester.getRect(frameFinder), frameRectBefore);
        expect(tester.getRect(surfaceFinder), surfaceRectBefore);
        expect(tester.getRect(readoutFinder), readoutRectBefore);
        expect(tester.getRect(railFinder), railRectBefore);
        expect(sections.controllerFor('root/0').isExpanded, isTrue);
        expect(sections.controllerFor('root/1').isExpanded, isFalse);
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        expect(writes, isEmpty);

        // Verify dimmed sibling handle (Band 2) while dragging Band 1 under Purple dark.
        final drag = await tester.startGesture(
          b1Center,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(18, 0));
        await tester.pump();
        await verifyPaintedScheme(
          purpleDark.colorScheme,
          'purple-dark-dragging-dimmed',
          checkDimmedBand2: true,
        );
        await drag.up();
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Verify all-bands-disabled channel renders a legible Material-themed flat 0 dB trace.
        final disabledSlot = await _eqpaSlot(
          resolver,
          channels: 1,
          bands: 2,
          overrides: {'1:1:Enable': 0, '1:2:Enable': 0},
        );
        final disabledKey = GlobalKey();
        final disabledSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(disabledSections.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: purpleDark,
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: RepaintBoundary(
                  key: disabledKey,
                  child: LuaAlgorithmControllerView(
                    definition: const AlgorithmControllerDefinition(
                      id: 'builtin.parametric-eq',
                      algorithmGuid: 'eqpa',
                      name: 'Parametric EQ controller',
                      assetPath:
                          'assets/algorithm_controllers/parametric_eq.lua',
                    ),
                    slot: disabledSlot,
                    slotIndex: disabledSlot.algorithm.algorithmIndex,
                    units: metadataUnits,
                    sectionController: disabledSections,
                    sourceLoader: loadEqSource,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        final disSurf = tester
            .getRect(surfaceFinder)
            .shift(-tester.getTopLeft(find.byKey(disabledKey)));
        final disSnap = await _captureImage(
          tester,
          disabledKey,
          pixelRatio: 2.0,
        );
        final disTrace = _closestColorInRect(
          disSnap,
          Rect.fromLTRB(
            (disSurf.left + disSurf.width * 0.40) * 2.0,
            (disSurf.top + disSurf.height * 0.50 - 2.0) * 2.0,
            (disSurf.left + disSurf.width * 0.60) * 2.0,
            (disSurf.top + disSurf.height * 0.50 + 2.0) * 2.0,
          ),
          purpleDark.colorScheme.primary,
        );
        expect(
          _maxChannelDiff(disTrace, purpleDark.colorScheme.primary),
          lessThanOrEqualTo(8),
          reason:
              'all-bands-disabled flat 0 dB trace should follow active primary',
        );

        // Restore mounted live theme harness for light/dark/high-contrast matrix.
        await tester.pumpWidget(
          ValueListenableBuilder<ThemeData>(
            valueListenable: themeNotifier,
            builder: (context, theme, _) => MaterialApp(
              theme: theme,
              home: BlocProvider<DistingCubit>.value(
                value: cubit,
                child: Scaffold(
                  body: RepaintBoundary(
                    key: repaintKey,
                    child: LuaAlgorithmControllerView(
                      definition: const AlgorithmControllerDefinition(
                        id: 'builtin.parametric-eq',
                        algorithmGuid: 'eqpa',
                        name: 'Parametric EQ controller',
                        assetPath:
                            'assets/algorithm_controllers/parametric_eq.lua',
                      ),
                      slot: slot,
                      slotIndex: slot.algorithm.algorithmIndex,
                      units: metadataUnits,
                      sectionController: sections,
                      sourceLoader: loadEqSource,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));

        // Representative light/dark and high-contrast matrix (desktop + compact)
        // + WCAG contrast verification on actual composed palette colors.
        for (final mode in [
          (
            label: 'light-orange-desktop',
            size: const Size(900, 820),
            theme: AppTheme.build(
              seedColor: Colors.orange.shade500,
              brightness: Brightness.light,
            ),
          ),
          (
            label: 'hc-dark-blue-desktop',
            size: const Size(900, 820),
            theme: AppTheme.build(
              seedColor: Colors.blue.shade500,
              brightness: Brightness.dark,
              contrastLevel: 1.0,
            ),
          ),
          (
            label: 'hc-light-red-compact',
            size: const Size(360, 820),
            theme: AppTheme.build(
              seedColor: Colors.red.shade500,
              brightness: Brightness.light,
              contrastLevel: 1.0,
            ),
          ),
        ]) {
          await tester.binding.setSurfaceSize(mode.size);
          themeNotifier.value = mode.theme;
          await tester.pumpAndSettle(const Duration(milliseconds: 500));
          expect(tester.takeException(), isNull, reason: mode.label);

          final cs = mode.theme.colorScheme;
          final field = cs.surfaceContainerLowest;
          final fillComposite = _compositeColor(
            cs.primary.withValues(alpha: 0.12),
            field,
          );
          // Text contrast >= 4.5:1
          expect(
            _wcagContrast(cs.onSurfaceVariant, cs.surfaceContainerLow),
            greaterThanOrEqualTo(4.5),
            reason: '${mode.label}: axis label on card',
          );
          expect(
            _wcagContrast(cs.onSurface, cs.surfaceContainerLow),
            greaterThanOrEqualTo(4.5),
            reason: '${mode.label}: 0 dB label on card',
          );
          expect(
            _wcagContrast(cs.onSurface, cs.surfaceContainerHigh),
            greaterThanOrEqualTo(4.5),
            reason: '${mode.label}: normal handle text',
          );
          expect(
            _wcagContrast(cs.onPrimary, cs.primary),
            greaterThanOrEqualTo(4.5),
            reason: '${mode.label}: active handle text',
          );
          expect(
            _wcagContrast(cs.onSurfaceVariant, cs.surfaceContainer),
            greaterThanOrEqualTo(4.5),
            reason: '${mode.label}: dimmed handle text',
          );
          // Essential graphic contrast >= 3.0:1
          expect(
            _wcagContrast(cs.primary, field),
            greaterThanOrEqualTo(3.0),
            reason: '${mode.label}: trace vs field',
          );
          expect(
            _wcagContrast(cs.primary, fillComposite),
            greaterThanOrEqualTo(3.0),
            reason: '${mode.label}: trace vs composited fill',
          );
          expect(
            _wcagContrast(cs.outline, field),
            greaterThanOrEqualTo(3.0),
            reason: '${mode.label}: zero line vs field',
          );
          expect(
            _wcagContrast(cs.outline, field),
            greaterThan(
              _wcagContrast(cs.outlineVariant.withValues(alpha: 0.65), field),
            ),
            reason: '${mode.label}: zero line stronger than grid',
          );
          expect(
            _wcagContrast(cs.onSurface, field),
            greaterThanOrEqualTo(3.0),
            reason: '${mode.label}: active outer ring vs field',
          );

          // Verify actual painted field & no clipping at this viewport.
          final mFrameRect = tester.getRect(frameFinder);
          final mSurfaceRect = tester.getRect(surfaceFinder);
          final mOrigin = tester.getTopLeft(find.byKey(repaintKey));
          final mSurfaceLocal = mSurfaceRect.shift(-mOrigin);
          expect(mFrameRect.right, lessThanOrEqualTo(mode.size.width));
          final mSnap = await _captureImage(tester, repaintKey);
          final mFieldPixel = _pixelAt(
            mSnap,
            Offset(
              mSurfaceLocal.left + mSurfaceLocal.width * 0.86,
              mSurfaceLocal.top + mSurfaceLocal.height * 0.24,
            ),
          );
          expect(
            _maxChannelDiff(mFieldPixel, field),
            lessThanOrEqualTo(3),
            reason: '${mode.label}: painted field follows Material theme',
          );
        }

        // Generic non-plotFrame canvas with literal hex color stays untouched.
        const literalCanvasLua = '''
return {
  version = 1,
  title = "Literal Canvas",
  root = ui.column {
    padding = 8,
    children = {
      ui.canvas {
        semantics_label = "Literal color canvas",
        aspect_ratio = 2.0,
        shapes = {
          ui.rect { x = 0, y = 0, width = 1, height = 1, fill = "#224488" },
          ui.line { x1 = 0, y1 = 0.5, x2 = 1, y2 = 0.5, stroke = "#FF5500", stroke_width = 6 }
        }
      }
    }
  }
}
''';
        await tester.binding.setSurfaceSize(const Size(600, 400));
        final literalKey = GlobalKey();
        final literalSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(literalSections.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: purpleDark,
            home: BlocProvider<DistingCubit>.value(
              value: cubit,
              child: Scaffold(
                body: RepaintBoundary(
                  key: literalKey,
                  child: LuaAlgorithmControllerView(
                    definition: const AlgorithmControllerDefinition(
                      id: 'test.literal-canvas',
                      algorithmGuid: 'eqpa',
                      name: 'Literal Canvas',
                      assetPath: 'literal.lua',
                    ),
                    slot: slot,
                    slotIndex: slot.algorithm.algorithmIndex,
                    units: metadataUnits,
                    sectionController: literalSections,
                    sourceLoader: (_) async => literalCanvasLua,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 500));
        final canvasRect = tester.getRect(find.byType(CustomPaint).last);
        final litOrigin = tester.getTopLeft(find.byKey(literalKey));
        final litLocal = canvasRect.shift(-litOrigin);
        final litSnap = await _captureImage(tester, literalKey);
        expect(
          _maxChannelDiff(
            _pixelAt(litSnap, Offset(litLocal.center.dx, litLocal.top + 12)),
            const Color(0xFF224488),
          ),
          lessThanOrEqualTo(2),
        );
        expect(
          _maxChannelDiff(
            _pixelAt(litSnap, litLocal.center),
            const Color(0xFFFF5500),
          ),
          lessThanOrEqualTo(2),
        );
      },
    );
  });
}

String _modelFrequencyLabel(int raw) {
  final hz = 10 * math.pow(2200, raw / 16383);
  return hz.round() < 1000
      ? '${hz.round()} Hz'
      : '${(hz / 1000).toStringAsFixed(2)} kHz';
}

Offset _bandPoint(Rect rect, double normalizedFreq, double gainDb) {
  final x = 0.04 + normalizedFreq.clamp(0.0, 1.0) * 0.92;
  final y = (0.5 - gainDb / 36.0).clamp(0.08, 0.92);
  return Offset(rect.left + rect.width * x, rect.top + rect.height * y);
}

int _paramNum(Slot slot, String name) {
  return slot.parameters.singleWhere((p) => p.name == name).parameterNumber;
}

Slot _withParamValues(Slot slot, Map<int, int> updates) {
  return slot.copyWith(
    values: [
      for (final entry in slot.values)
        if (updates.containsKey(entry.parameterNumber))
          ParameterValue(
            algorithmIndex: entry.algorithmIndex,
            parameterNumber: entry.parameterNumber,
            value: updates[entry.parameterNumber]!,
            isDisabled: entry.isDisabled,
          )
        else
          entry,
    ],
  );
}

Slot _withDisplayStrings(Slot slot, Map<int, String> updates) {
  return slot.copyWith(
    valueStrings: [
      for (final entry in slot.valueStrings)
        if (updates.containsKey(entry.parameterNumber))
          ParameterValueString(
            algorithmIndex: entry.algorithmIndex,
            parameterNumber: entry.parameterNumber,
            value: updates[entry.parameterNumber]!,
          )
        else
          entry,
    ],
  );
}

Slot _withDisabledParams(Slot slot, Set<int> disabledParamNumbers) {
  return slot.copyWith(
    values: [
      for (final entry in slot.values)
        if (disabledParamNumbers.contains(entry.parameterNumber))
          ParameterValue(
            algorithmIndex: entry.algorithmIndex,
            parameterNumber: entry.parameterNumber,
            value: entry.value,
            isDisabled: true,
          )
        else
          entry,
    ],
  );
}

final _eqpaShapeCache =
    <(OfflineAlgorithmShapeResolver, int, int), ResolvedAlgorithmShape>{};

Future<Slot> _eqpaSlot(
  OfflineAlgorithmShapeResolver resolver, {
  int channels = 2,
  int bands = 4,
  Map<String, int> overrides = const {},
  Map<String, String> displayStrings = const {},
}) async {
  const algorithmIndex = 4;
  final specifications = [channels, bands];
  final cacheKey = (resolver, channels, bands);
  final resolved = _eqpaShapeCache[cacheKey] ??= await resolver.resolve(
    'eqpa',
    specifications,
  );
  final snapshot = resolved.snapshot;
  final parameters = snapshot.parameters;

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: algorithmIndex,
      guid: 'eqpa',
      name: 'EQ Parametric',
      specifications: specifications,
    ),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(
      algorithmIndex: algorithmIndex,
      pages: [
        for (var pageIndex = 0; pageIndex < snapshot.pages.length; pageIndex++)
          ParameterPage(
            name: snapshot.pages[pageIndex].name,
            parameters: [
              for (final membership in snapshot.pageMemberships)
                if (membership.pageIndex == pageIndex)
                  membership.parameterNumber,
            ]..sort(),
          ),
      ],
    ),
    parameters: [
      for (var number = 0; number < parameters.length; number++)
        ParameterInfo(
          algorithmIndex: algorithmIndex,
          parameterNumber: number,
          min: parameters[number].min,
          max: parameters[number].max,
          defaultValue: parameters[number].defaultValue,
          unit: parameters[number].rawUnitIndex,
          name: parameters[number].name,
          powerOfTen: parameters[number].powerOfTen,
          ioFlags: parameters[number].ioFlags,
        ),
    ],
    values: [
      for (var number = 0; number < parameters.length; number++)
        ParameterValue(
          algorithmIndex: algorithmIndex,
          parameterNumber: number,
          value:
              overrides[parameters[number].name] ??
              parameters[number].defaultValue,
        ),
    ],
    enums: [
      for (var number = 0; number < parameters.length; number++)
        ParameterEnumStrings(
          algorithmIndex: algorithmIndex,
          parameterNumber: number,
          values: parameters[number].enumStrings,
        ),
    ],
    mappings: [for (final _ in parameters) Mapping.filler()],
    valueStrings: [
      for (var number = 0; number < parameters.length; number++)
        ParameterValueString(
          algorithmIndex: algorithmIndex,
          parameterNumber: number,
          value: displayStrings[parameters[number].name] ?? '',
        ),
    ],
  );
}

DistingStateSynchronized _synchronizedState(
  IDistingMidiManager manager,
  Slot slot, {
  bool loading = false,
}) {
  final slots = List<Slot>.generate(
    slot.algorithm.algorithmIndex + 1,
    (index) => index == slot.algorithm.algorithmIndex ? slot : slot,
  );
  return DistingState.synchronized(
    disting: manager,
    distingVersion: '1.19.0',
    firmwareVersion: FirmwareVersion('1.19.0'),
    presetName: 'Test',
    algorithms: const [],
    slots: slots,
    unitStrings: const [],
    loading: loading,
  ) as DistingStateSynchronized;
}

List<AlgorithmControllerNode> _flatten(AlgorithmControllerNode root) {
  final nodes = <AlgorithmControllerNode>[];
  void visit(AlgorithmControllerNode node) {
    nodes.add(node);
    switch (node) {
      case AlgorithmControllerColumn(:final children):
      case AlgorithmControllerRow(:final children):
      case AlgorithmControllerSection(:final children):
        children.forEach(visit);
      case AlgorithmControllerText():
      case AlgorithmControllerSlider():
      case AlgorithmControllerChoice():
      case AlgorithmControllerToggle():
      case AlgorithmControllerButton():
      case AlgorithmControllerDivider():
      case AlgorithmControllerSpacer():
      case AlgorithmControllerCanvas():
      case AlgorithmControllerXYPad():
      case AlgorithmControllerNoteMask():
      case AlgorithmControllerMixerStrip():
      case AlgorithmControllerRoutingField():
      case AlgorithmControllerMixerSends():
        break;
    }
  }

  visit(root);
  return nodes;
}

Future<void> _mouseClick(WidgetTester tester, Offset position) async {
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.up();
  await tester.pump();
}

Future<({int width, int height, Uint8List bytes})> _captureImage(
  WidgetTester tester,
  GlobalKey repaintKey, {
  String? savePath,
  double pixelRatio = 1.0,
}) async {
  final boundary =
      repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(
    () => boundary.toImage(pixelRatio: pixelRatio),
  );
  final rgba = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  if (savePath != null) {
    final png = await tester.runAsync(
      () => image!.toByteData(format: ui.ImageByteFormat.png),
    );
    if (png != null) {
      final file = File(savePath);
      await tester.runAsync(() async {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(png.buffer.asUint8List());
      });
    }
  }
  final result = (
    width: image!.width,
    height: image.height,
    bytes: rgba!.buffer.asUint8List(),
  );
  image.dispose();
  return result;
}

Color _pixelAt(({int width, int height, Uint8List bytes}) img, Offset point) {
  final x = point.dx.round().clamp(0, img.width - 1);
  final y = point.dy.round().clamp(0, img.height - 1);
  final idx = (y * img.width + x) * 4;
  return Color.fromARGB(
    img.bytes[idx + 3],
    img.bytes[idx],
    img.bytes[idx + 1],
    img.bytes[idx + 2],
  );
}

int _maxChannelDiff(Color a, Color b) {
  final dr = ((a.r - b.r).abs() * 255).round();
  final dg = ((a.g - b.g).abs() * 255).round();
  final db = ((a.b - b.b).abs() * 255).round();
  return math.max(dr, math.max(dg, db));
}

Color _closestColorInRect(
  ({int width, int height, Uint8List bytes}) img,
  Rect rect,
  Color target,
) {
  final x0 = rect.left.floor().clamp(0, img.width - 1);
  final x1 = rect.right.ceil().clamp(0, img.width - 1);
  final y0 = rect.top.floor().clamp(0, img.height - 1);
  final y1 = rect.bottom.ceil().clamp(0, img.height - 1);
  var best = _pixelAt(img, Offset(x0.toDouble(), y0.toDouble()));
  var bestScore = 1 << 30;
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final idx = (y * img.width + x) * 4;
      final candidate = Color.fromARGB(
        img.bytes[idx + 3],
        img.bytes[idx],
        img.bytes[idx + 1],
        img.bytes[idx + 2],
      );
      final dr = ((candidate.r - target.r) * 255).round();
      final dg = ((candidate.g - target.g) * 255).round();
      final db = ((candidate.b - target.b) * 255).round();
      final score = dr * dr + dg * dg + db * db;
      if (score < bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
  }
  return best;
}

Color _compositeColor(Color fg, Color bg) {
  final a = fg.a;
  return Color.from(
    alpha: 1.0,
    red: fg.r * a + bg.r * (1.0 - a),
    green: fg.g * a + bg.g * (1.0 - a),
    blue: fg.b * a + bg.b * (1.0 - a),
  );
}

double _relativeLuminance(Color c) {
  double linear(double channel) => channel <= 0.03928
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
}

double _wcagContrast(Color fg, Color bg) {
  final effectiveFg = fg.a < 1.0 ? _compositeColor(fg, bg) : fg;
  final l1 = _relativeLuminance(effectiveFg);
  final l2 = _relativeLuminance(bg);
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

List<int> _regionSignature(
  ({int width, int height, Uint8List bytes}) img,
  Offset center,
  int halfSize,
) {
  final cx = center.dx.round();
  final cy = center.dy.round();
  final signature = <int>[];
  for (var dy = -halfSize; dy <= halfSize; dy += 2) {
    for (var dx = -halfSize; dx <= halfSize; dx += 2) {
      final x = math.max(0, math.min(img.width - 1, cx + dx));
      final y = math.max(0, math.min(img.height - 1, cy + dy));
      final idx = (y * img.width + x) * 4;
      signature
        ..add(img.bytes[idx])
        ..add(img.bytes[idx + 1])
        ..add(img.bytes[idx + 2])
        ..add(img.bytes[idx + 3]);
    }
  }
  return signature;
}

class _EqHarness extends StatefulWidget {
  const _EqHarness({
    super.key,
    required this.cubit,
    required this.slot,
    required this.source,
    required this.units,
    this.onCanvasInteraction,
  });

  final DistingCubit cubit;
  final Slot slot;
  final String source;
  final List<String> units;
  final ValueChanged<AlgorithmControllerCanvasInteractionEvent>?
  onCanvasInteraction;

  @override
  State<_EqHarness> createState() => _EqHarnessState();
}

class _EqHarnessState extends State<_EqHarness> {
  late final AlgorithmControllerSectionController _controller =
      AlgorithmControllerSectionController(initiallyCollapsed: false);

  Future<String> _loadSource(String _) async => widget.source;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: BlocProvider<DistingCubit>.value(
        value: widget.cubit,
        child: Scaffold(
          body: LuaAlgorithmControllerView(
            definition: const AlgorithmControllerDefinition(
              id: 'builtin.parametric-eq',
              algorithmGuid: 'eqpa',
              name: 'Parametric EQ controller',
              assetPath: 'assets/algorithm_controllers/parametric_eq.lua',
            ),
            slot: widget.slot,
            slotIndex: widget.slot.algorithm.algorithmIndex,
            units: widget.units,
            sectionController: _controller,
            sourceLoader: _loadSource,
            onCanvasInteraction: widget.onCanvasInteraction,
          ),
        ),
      ),
    );
  }
}

class _LiveEqHarness extends StatefulWidget {
  const _LiveEqHarness({
    super.key,
    required this.cubit,
    required this.slotIndex,
    required this.source,
    required this.units,
    this.sectionController,
    this.onCanvasInteraction,
    this.brightness = Brightness.dark,
  });

  final DistingCubit cubit;
  final int slotIndex;
  final String source;
  final List<String> units;
  final AlgorithmControllerSectionController? sectionController;
  final Brightness brightness;
  final ValueChanged<AlgorithmControllerCanvasInteractionEvent>?
  onCanvasInteraction;

  @override
  State<_LiveEqHarness> createState() => _LiveEqHarnessState();
}

class _LiveEqHarnessState extends State<_LiveEqHarness> {
  AlgorithmControllerSectionController? _ownedController;

  AlgorithmControllerSectionController get _controller =>
      widget.sectionController ??
      (_ownedController ??= AlgorithmControllerSectionController(
        initiallyCollapsed: false,
      ));

  Future<String> _loadSource(String _) async => widget.source;

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(brightness: widget.brightness, useMaterial3: true),
      home: BlocProvider<DistingCubit>.value(
        value: widget.cubit,
        child: Scaffold(
          body: BlocBuilder<DistingCubit, DistingState>(
            builder: (context, state) {
              final slot =
                  (state as DistingStateSynchronized).slots[widget.slotIndex];
              return LuaAlgorithmControllerView(
                definition: const AlgorithmControllerDefinition(
                  id: 'builtin.parametric-eq',
                  algorithmGuid: 'eqpa',
                  name: 'Parametric EQ controller',
                  assetPath: 'assets/algorithm_controllers/parametric_eq.lua',
                ),
                slot: slot,
                slotIndex: widget.slotIndex,
                units: widget.units,
                sectionController: _controller,
                sourceLoader: _loadSource,
                onCanvasInteraction: widget.onCanvasInteraction,
              );
            },
          ),
        ),
      ),
    );
  }
}

Future<T> _awaitEqWhilePumping<T>(
  WidgetTester tester,
  Future<T> future, {
  int maxPumps = 200,
  Duration step = const Duration(milliseconds: 10),
}) async {
  var done = false;
  late T result;
  Object? error;
  StackTrace? stackTrace;
  unawaited(
    future.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object e, StackTrace st) {
        error = e;
        stackTrace = st;
        done = true;
      },
    ),
  );
  for (var i = 0; i < maxPumps && !done; i++) {
    await tester.pump(step);
  }
  if (!done) {
    fail('Future did not complete after $maxPumps pumps');
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return result;
}

MidiDevice _makeEqEndpoint(String id, String name, MidiPortType type) {
  final device = MidiDevice(id, name, MidiDeviceType.serial, false);
  if (type == MidiPortType.IN) {
    device.inputPorts.add(MidiPort(0, MidiPortType.IN));
  } else {
    device.outputPorts.add(MidiPort(0, MidiPortType.OUT));
  }
  return device;
}

class _FakeEqMidiCommand extends Fake implements MidiCommand {
  _FakeEqMidiCommand({this.stringReply});

  final String? Function(int algoIdx, int paramNum)? stringReply;
  final List<String> traffic = [];
  final Map<int, Map<int, int>> deviceValues = {};
  final Set<String> _openDeviceIds = {};
  final List<MidiDevice> availableDevices = [];
  final StreamController<MidiSetupChange> _setupController =
      StreamController<MidiSetupChange>.broadcast();
  final StreamController<MidiPacket> _packetController =
      StreamController<MidiPacket>.broadcast();
  MidiDevice? _activeInputDevice;

  @override
  Future<List<MidiDevice>?> get devices async =>
      List<MidiDevice>.of(availableDevices);

  @override
  Stream<MidiSetupChange>? get onMidiSetupChanged => _setupController.stream;

  @override
  Stream<MidiPacket>? get onMidiPacketReceived => _packetController.stream;

  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    Duration? awaitConnectionTimeout = const Duration(seconds: 30),
  }) async {
    _openDeviceIds.add(device.id);
    if (device.inputPorts.isNotEmpty) {
      _activeInputDevice = device;
    }
    device.connected = true;
  }

  @override
  void disconnectDevice(MidiDevice device) {
    _openDeviceIds.remove(device.id);
    device.connected = false;
  }

  @override
  void sendData(Uint8List data, {String? deviceId, int? timestamp}) {
    final input = _activeInputDevice;
    if (input == null || !_openDeviceIds.contains(input.id)) return;
    if (data.length < 8 || data[0] != 0xF0 || data[4] != 0x6D) return;

    final sysExId = data[5];
    final command = data[6];

    if (command == 0x63 || command == 0x64 || command == 0x65) {
      final settingId = data.length >= 11 ? decode16(data, 7) : 0;
      final payload = switch (command) {
        0x63 => settingsGroupsPayload(),
        0x64 => settingInfoPayload(settingId),
        0x65 => settingValuePayload(settingId, 0),
        _ => const <int>[],
      };
      _packetController.add(
        MidiPacket(
          ModuleSettingsCodec.packet(sysExId, command, payload),
          0,
          input,
        ),
      );
      return;
    }

    if (command == DistingNTRequestMessageType.sdCardOperation.value) {
      final opCode = data[7];
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respDirectoryListing.value,
        [0, opCode],
      );
      return;
    }

    if (command == DistingNTRequestMessageType.setParameterValue.value) {
      final algoIdx = data[7];
      final paramNum = decode16(data, 8);
      final value = decode16(data, 11);
      deviceValues.putIfAbsent(algoIdx, () => {})[paramNum] = value;
      traffic.add('set:$algoIdx/$paramNum=$value');
      return;
    }

    if (command ==
        DistingNTRequestMessageType.requestAllParameterValues.value) {
      final algoIdx = data[7];
      traffic.add('readAll:$algoIdx');
      final slotMap = deviceValues[algoIdx] ?? const <int, int>{};
      final paramCount = slotMap.isEmpty
          ? 2
          : (slotMap.keys.reduce((a, b) => a > b ? a : b) + 1);
      final payload = <int>[algoIdx & 0x7F];
      for (var p = 0; p < paramCount; p++) {
        payload.addAll(encode16(slotMap[p] ?? 0));
      }
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respAllParameterValues.value,
        payload,
      );
      return;
    }

    if (command ==
        DistingNTRequestMessageType.requestParameterValueString.value) {
      final algoIdx = data[7];
      final paramNum = decode16(data, 8);
      traffic.add('str:$algoIdx/$paramNum');
      final reply = stringReply?.call(algoIdx, paramNum);
      if (reply != null) {
        _reply(
          input,
          sysExId,
          DistingNTRespMessageType.respParameterValueString.value,
          [algoIdx & 0x7F, ...encode16(paramNum), ...ascii.encode(reply), 0],
        );
      }
      return;
    }

    if (command == DistingNTRequestMessageType.requestNumAlgorithms.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respNumAlgorithms.value, [
        0x00,
        0x00,
        0x00,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestNumAlgorithmsInPreset.value) {
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respNumAlgorithmsInPreset.value,
        [0x00, 12, 8, 8],
      );
    } else if (command ==
        DistingNTRequestMessageType.requestVersionString.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respMessage.value, [
        ...ascii.encode('1.19.0'),
        0,
      ]);
    } else if (command == DistingNTRequestMessageType.requestPresetName.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respPresetName.value, [
        ...ascii.encode('Test'),
        0,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestUnitStrings.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respUnitStrings.value, [
        0x00,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestPerfPageItem.value) {
      final itemIndex = data.length > 7 ? data[7] : 0;
      _reply(input, sysExId, DistingNTRespMessageType.respPerfPageItem.value, [
        1,
        itemIndex,
        0,
      ]);
    }
  }

  @override
  void teardown() {}

  @override
  void dispose() {}

  void _reply(MidiDevice input, int sysExId, int respType, List<int> payload) {
    _packetController.add(
      MidiPacket(
        Uint8List.fromList([
          0xF0,
          0x00,
          0x21,
          0x27,
          0x6D,
          sysExId,
          respType,
          ...payload,
          0xF7,
        ]),
        0,
        input,
      ),
    );
  }

  Future<void> closeControllers() async {
    await _setupController.close();
    await _packetController.close();
  }
}
