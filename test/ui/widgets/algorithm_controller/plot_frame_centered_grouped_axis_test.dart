import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/lua_algorithm_controller_engine.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_plot_frame.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

typedef _RecordedWrite = ({
  int algorithmIndex,
  int parameterNumber,
  int value,
  bool changing,
});

// Matches parametric_eq.lua's first-party horizontal plot inset:
// plot_x_for_position(s) = 0.04 + 0.92 * s.
const double _kPlotXMin = 0.04;
const double _kPlotXMax = 0.96;
const int _kRawFreqMax = 16383;

// Synthetic test-only raw anchor coordinates (not hardware-calibrated Hz).
const int _kSynthLeftRaw = 3277; // ~0.2000 normalized
const int _kSynthCenterRaw = 9011; // ~0.5500 normalized
const int _kSynthRightRaw = 14745; // ~0.9000 normalized

// Display-model frequency sweep bounds (10 Hz..22 kHz log axis across 0..16383).
const double _kDisplayFreqMinHz = 10.0;
const double _kDisplayFreqMaxHz = 22000.0;

double _displayNormalizedForHz(double hz) {
  final clamped = hz.clamp(_kDisplayFreqMinHz, _kDisplayFreqMaxHz);
  return math.log(clamped / _kDisplayFreqMinHz) /
      math.log(_kDisplayFreqMaxHz / _kDisplayFreqMinHz);
}

double _displayRawForHz(double hz, {int min = 0, int max = _kRawFreqMax}) {
  return min + _displayNormalizedForHz(hz) * (max - min);
}

double _displayPlotXForHz(double hz) {
  return _kPlotXMin + _displayNormalizedForHz(hz) * (_kPlotXMax - _kPlotXMin);
}

double _plotXForRaw(int raw) {
  final s = (raw / _kRawFreqMax).clamp(0.0, 1.0);
  return _kPlotXMin + s * (_kPlotXMax - _kPlotXMin);
}

Slot _syntheticEqSlot({
  int b1Freq = _kSynthCenterRaw,
  int b1Gain = 0,
  int b1Enable = 1,
  int b2Enable = 0,
  int b3Enable = 0,
  int b4Enable = 0,
}) {
  final defs =
      <
        ({
          String name,
          int min,
          int max,
          int def,
          int value,
          int pot,
          List<String> enums,
        })
      >[
        (
          name: 'Bypass',
          min: 0,
          max: 1,
          def: 0,
          value: 0,
          pot: 0,
          enums: const ['Off', 'On'],
        ),
        (
          name: '1:Width',
          min: 1,
          max: 12,
          def: 1,
          value: 1,
          pot: 0,
          enums: const [],
        ),
        for (var band = 1; band <= 4; band++) ...[
          (
            name: '1:$band:Enable',
            min: 0,
            max: 1,
            def: band == 1 ? 1 : 0,
            value: switch (band) {
              1 => b1Enable,
              2 => b2Enable,
              3 => b3Enable,
              _ => b4Enable,
            },
            pot: 0,
            enums: const ['Off', 'On'],
          ),
          (
            name: '1:$band:Type',
            min: 0,
            max: 6,
            def: 6,
            value: 6,
            pot: 0,
            enums: const [
              'Low pass (1st)',
              'High pass (1st)',
              'Low pass (2nd)',
              'High pass (2nd)',
              'Low shelf',
              'High shelf',
              'Peak',
            ],
          ),
          (
            name: '1:$band:Frequency',
            min: 0,
            max: _kRawFreqMax,
            def: 8192,
            value: band == 1 ? b1Freq : 8192,
            pot: 0,
            enums: const [],
          ),
          (
            name: '1:$band:Q',
            min: 0,
            max: 127,
            def: 48,
            value: 48,
            pot: 0,
            enums: const [],
          ),
          (
            name: '1:$band:Gain',
            min: -120,
            max: 120,
            def: 0,
            value: band == 1 ? b1Gain : 0,
            pot: -1,
            enums: const [],
          ),
        ],
      ];

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: 0,
      guid: 'eqpa',
      name: 'EQ Parametric',
      specifications: const [1, 4],
    ),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(
      algorithmIndex: 0,
      pages: [
        ParameterPage(
          name: 'Channel 1',
          parameters: [for (var i = 1; i < defs.length; i++) i],
        ),
      ],
    ),
    parameters: [
      for (var i = 0; i < defs.length; i++)
        ParameterInfo(
          algorithmIndex: 0,
          parameterNumber: i,
          min: defs[i].min,
          max: defs[i].max,
          defaultValue: defs[i].def,
          unit: defs[i].name.endsWith(':Gain') ? 1 : 0,
          name: defs[i].name,
          powerOfTen: defs[i].pot,
        ),
    ],
    values: [
      for (var i = 0; i < defs.length; i++)
        ParameterValue(
          algorithmIndex: 0,
          parameterNumber: i,
          value: defs[i].value,
        ),
    ],
    enums: [
      for (var i = 0; i < defs.length; i++)
        ParameterEnumStrings(
          algorithmIndex: 0,
          parameterNumber: i,
          values: defs[i].enums,
        ),
    ],
    mappings: [for (final _ in defs) Mapping.filler()],
    valueStrings: [
      for (var i = 0; i < defs.length; i++)
        ParameterValueString(algorithmIndex: 0, parameterNumber: i, value: ''),
    ],
  );
}

int _paramNumber(Slot slot, String name) =>
    slot.parameters.firstWhere((p) => p.name == name).parameterNumber;

Future<({Uint8List pixels, int width, int height})> _captureBoundaryRgba(
  WidgetTester tester,
  GlobalKey key,
) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage());
  expect(image, isNotNull);
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  final width = image!.width;
  final height = image.height;
  image.dispose();
  return (pixels: bytes!.buffer.asUint8List(), width: width, height: height);
}

int _pixelDiffSum(Uint8List pixels, int width, int x1, int y1, int x2, int y2) {
  final i1 = (y1 * width + x1) * 4;
  final i2 = (y2 * width + x2) * 4;
  return (pixels[i1] - pixels[i2]).abs() +
      (pixels[i1 + 1] - pixels[i2 + 1]).abs() +
      (pixels[i1 + 2] - pixels[i2 + 2]).abs() +
      (pixels[i1 + 3] - pixels[i2 + 3]).abs();
}

int _maxLineDiffInColumn(
  ({Uint8List pixels, int width, int height}) capture, {
  required int targetX,
  required int referenceX,
  required int yStart,
  required int yEnd,
}) {
  var maxDiff = 0;
  for (var dx = -1; dx <= 1; dx++) {
    final cx = (targetX + dx).clamp(0, capture.width - 1);
    for (var y = yStart; y <= yEnd; y++) {
      final cy = y.clamp(0, capture.height - 1);
      final diff = _pixelDiffSum(
        capture.pixels,
        capture.width,
        cx,
        cy,
        referenceX.clamp(0, capture.width - 1),
        cy,
      );
      if (diff > maxDiff) maxDiff = diff;
    }
  }
  return maxDiff;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const engine = LuaAlgorithmControllerEngine();

  group('Centered grouped scientific X axis layout', () {
    test('centers all anchors at roomy width and drops both outer pairs together when cramped without moving center', () {
      final frame = AlgorithmControllerCanvasPlotFrame(
        style: AlgorithmControllerCanvasPlotStyle.scientific,
        xTickMode: AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
        xTicks: [
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(_kSynthLeftRaw),
            label: 'Low A',
            priority: 1,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(_kSynthCenterRaw),
            label: 'Mid B',
            priority: 0,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(_kSynthRightRaw),
            label: 'High C',
            priority: 1,
          ),
        ],
        yTicks: const [
          AlgorithmControllerCanvasAxisTick(
            position: 0.1667,
            label: '+12 dB',
            priority: 0,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: 0.5,
            label: '0 dB',
            priority: 0,
            emphasized: true,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: 0.8333,
            label: '-12 dB',
            priority: 0,
          ),
        ],
      );

      final textTheme = ThemeData.dark(useMaterial3: true).textTheme;

      // Roomy width: all three synthetic anchors visible and strictly centered.
      final roomy = resolvePlotFrameLayout(
        plotFrame: frame,
        maxWidth: 700,
        aspectRatio: 2.9,
        textTheme: textTheme,
        textScaler: TextScaler.noScaling,
        textDirection: TextDirection.ltr,
        fitWidth: true,
      );
      for (final tick in roomy.xTicks) {
        expect(tick.labelVisible, isTrue);
        expect(tick.tickVisible, isTrue);
        expect(tick.labelRect.center.dx, closeTo(tick.gridCoordinate, 1e-9));
        expect(
          tick.labelRect.left,
          greaterThanOrEqualTo(roomy.plotRect.left - 0.5),
        );
        expect(
          tick.labelRect.right,
          lessThanOrEqualTo(roomy.plotRect.right + 0.5),
        );
      }
      expect(
        roomy.xTicks[0].labelRect.right + 6.0,
        lessThanOrEqualTo(roomy.xTicks[1].labelRect.left),
      );
      expect(
        roomy.xTicks[1].labelRect.right + 6.0,
        lessThanOrEqualTo(roomy.xTicks[2].labelRect.left),
      );

      // Narrow width where the right outer anchor clips plotRect.right while
      // the left outer anchor alone would still fit: BOTH outer ticks must
      // drop together, and center must remain strictly centered with 0 shift.
      final tightRightEdgeFrame = AlgorithmControllerCanvasPlotFrame(
        style: AlgorithmControllerCanvasPlotStyle.scientific,
        xTickMode: AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
        xTicks: [
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(4096), // well inside left edge
            label: 'Synth L',
            priority: 1,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(9011), // center anchor
            label: 'Mid B',
            priority: 0,
          ),
          AlgorithmControllerCanvasAxisTick(
            position: _plotXForRaw(15564), // near right edge -> clips first
            label: 'Synth Right',
            priority: 1,
          ),
        ],
        yTicks: frame.yTicks,
      );

      final compact = resolvePlotFrameLayout(
        plotFrame: tightRightEdgeFrame,
        maxWidth: 240,
        aspectRatio: 2.9,
        textTheme: textTheme,
        textScaler: TextScaler.noScaling,
        textDirection: TextDirection.ltr,
        fitWidth: true,
      );
      // Verify left outer label alone would have fit inside plotRect, proving
      // symmetric pair removal was triggered by the right outer label.
      expect(
        compact.xTicks[0].labelRect.left,
        greaterThanOrEqualTo(compact.plotRect.left),
      );
      expect(
        compact.xTicks[2].labelRect.right,
        greaterThan(compact.plotRect.right + 0.5),
      );
      expect(compact.xTicks[0].labelVisible, isFalse);
      expect(compact.xTicks[0].tickVisible, isFalse);
      expect(compact.xTicks[2].labelVisible, isFalse);
      expect(compact.xTicks[2].tickVisible, isFalse);
      expect(compact.xTicks[1].labelVisible, isTrue);
      expect(compact.xTicks[1].tickVisible, isTrue);
      expect(
        compact.xTicks[1].labelRect.center.dx,
        closeTo(compact.xTicks[1].gridCoordinate, 1e-9),
      );

      // Compact + 2x text scale: center remains strictly centered on its true
      // grid X without shifting; both outer pairs disappear cleanly.
      final compact2x = resolvePlotFrameLayout(
        plotFrame: frame,
        maxWidth: 270,
        aspectRatio: 2.9,
        textTheme: textTheme,
        textScaler: const TextScaler.linear(2.0),
        textDirection: TextDirection.ltr,
        fitWidth: true,
      );
      expect(compact2x.xTicks[0].labelVisible, isFalse);
      expect(compact2x.xTicks[0].tickVisible, isFalse);
      expect(compact2x.xTicks[2].labelVisible, isFalse);
      expect(compact2x.xTicks[2].tickVisible, isFalse);
      expect(compact2x.xTicks[1].labelVisible, isTrue);
      expect(compact2x.xTicks[1].tickVisible, isTrue);
      expect(
        compact2x.xTicks[1].labelRect.center.dx,
        closeTo(compact2x.xTicks[1].gridCoordinate, 1e-9),
      );
    });

    test('preserves default independent mode for plots omitting x_tick_mode and limits opt-in to parametric_eq.lua', () async {
      const defaultIndependentLua = r'''
return {
  version = 1,
  title = "Default independent plot",
  root = ui.canvas {
    semantics_label = "Default scientific plot",
    aspect_ratio = 3.0,
    shapes = {
      ui.polyline {
        points = {
          { x = 0.04, y = 0.5 },
          { x = 0.96, y = 0.5 }
        },
        stroke = "plot_trace",
        stroke_width = 2.2
      }
    },
    plot_frame = {
      style = "scientific",
      x_ticks = {
        { position = 0.04, label = "0%", priority = 0 },
        { position = 0.27, label = "25%", priority = 2 },
        { position = 0.50, label = "50%", priority = 1 },
        { position = 0.73, label = "75%", priority = 2 },
        { position = 0.96, label = "100%", priority = 0 }
      },
      y_ticks = {
        { position = 0.1667, label = "+12 dB", priority = 0 },
        { position = 0.5, label = "0 dB", priority = 0, emphasized = true },
        { position = 0.8333, label = "-12 dB", priority = 0 }
      }
    }
  }
}
''';
      final document = engine.evaluate(
        source: defaultIndependentLua,
        slot: _syntheticEqSlot(),
        slotIndex: 0,
        units: const ['', 'dB'],
      );
      final canvas = document.root as AlgorithmControllerCanvas;
      final plotFrame = canvas.plotFrame!;
      expect(
        plotFrame.xTickMode,
        AlgorithmControllerCanvasAxisTickMode.independent,
      );

      final compact2x = resolvePlotFrameLayout(
        plotFrame: plotFrame,
        maxWidth: 260,
        aspectRatio: 3.0,
        textTheme: ThemeData.dark(useMaterial3: true).textTheme,
        textScaler: const TextScaler.linear(2.0),
        textDirection: TextDirection.ltr,
        fitWidth: true,
      );
      // In independent mode, all gridlines remain visible even if interior
      // labels cull, and outer labels stay clamped to plot bounds.
      expect(compact2x.xTicks.every((t) => t.tickVisible), isTrue);
      expect(compact2x.xTicks.first.labelVisible, isTrue);
      expect(compact2x.xTicks.last.labelVisible, isTrue);

      // No other bundled controller opts into centered_grouped.
      final controllerFiles = Directory('assets/algorithm_controllers')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.lua'))
          .toList();
      expect(controllerFiles, isNotEmpty);
      for (final file in controllerFiles) {
        final content = await file.readAsString();
        if (file.path.endsWith('parametric_eq.lua')) {
          expect(content, contains('x_tick_mode = "centered_grouped"'));
        } else {
          expect(
            content,
            isNot(contains('centered_grouped')),
            reason: '${file.path} must not opt into centered_grouped',
          );
        }
      }
    });
  });

  group('Real Flutter renderer, pixel proof, and gesture parity', () {
    late _MockDistingCubit cubit;
    late List<_RecordedWrite> writes;
    late StreamController<DistingState> stateStream;

    setUp(() {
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

    const syntheticAxisLua = r'''
local PLOT_X_MIN = 0.04
local PLOT_X_MAX = 0.96
local PLOT_Y_MIN = 0.08
local PLOT_Y_MAX = 0.92
local HANDLE_RADIUS = 0.072

local function plot_x_for_position(position)
  return PLOT_X_MIN + math.max(0, math.min(1, position)) * (PLOT_X_MAX - PLOT_X_MIN)
end

local function plot_y_for_db(db)
  return math.max(PLOT_Y_MIN, math.min(PLOT_Y_MAX, 0.5 - db / 36))
end

local b1_enable = nt.parameter("1:1:Enable")
local b1_freq = nt.parameter("1:1:Frequency")
local b1_gain = nt.parameter("1:1:Gain")
local b2_enable = nt.parameter("1:2:Enable")
local b3_enable = nt.parameter("1:3:Enable")
local b4_enable = nt.parameter("1:4:Enable")

local freq_norm = (b1_freq.value - b1_freq.minimum) / (b1_freq.maximum - b1_freq.minimum)
local gain_db = b1_gain.value * (10 ^ b1_gain.power_of_ten)

local targets = {}
if b1_enable.value ~= 0 then
  table.insert(targets, {
    id = "eq-ch1-band1",
    label = "Channel 1 · Band 1",
    badge = "1",
    shape = "circle",
    x = plot_x_for_position(freq_norm),
    y = plot_y_for_db(gain_db),
    radius = HANDLE_RADIUS,
    selectable = true,
    order = 1,
    enabled = true,
    x_axis = {
      parameter = b1_freq.number,
      from = PLOT_X_MIN,
      to = PLOT_X_MAX,
      step = 1,
      invert = false
    },
    y_axis = {
      parameter = b1_gain.number,
      from = plot_y_for_db(12),
      to = plot_y_for_db(-12),
      step = 1,
      invert = true
    }
  })
end

return {
  version = 1,
  title = "Synthetic centered axis",
  root = ui.canvas {
    semantics_label = "Synthetic frequency axis plot",
    aspect_ratio = 2.9,
    drag_threshold = 4,
    preserve_grab_offset = true,
    shapes = {
      ui.polyline {
        points = {
          { x = PLOT_X_MIN, y = plot_y_for_db(0) },
          { x = PLOT_X_MAX, y = plot_y_for_db(0) }
        },
        stroke = "plot_trace",
        stroke_width = 2.2
      }
    },
    plot_frame = {
      style = "scientific",
      x_tick_mode = "centered_grouped",
      x_ticks = {
        { position = plot_x_for_position(3277 / 16383), label = "100 u", priority = 1 },
        { position = plot_x_for_position(9011 / 16383), label = "Mid u", priority = 0 },
        { position = plot_x_for_position(14745 / 16383), label = "10 ku", priority = 1 }
      },
      y_ticks = {
        { position = plot_y_for_db(12), label = "+12 dB", priority = 0 },
        { position = plot_y_for_db(0), label = "0 dB", priority = 0, emphasized = true },
        { position = plot_y_for_db(-12), label = "-12 dB", priority = 0 }
      }
    },
    plot_toggles = {
      {
        target_id = "eq-ch1-band1",
        badge = "1",
        label = "Channel 1 · Band 1 Enable",
        toggle = ui.toggle { label = "Enabled", parameter = b1_enable.number, enabled = true }
      },
      {
        target_id = "eq-ch1-band2",
        badge = "2",
        label = "Channel 1 · Band 2 Enable",
        toggle = ui.toggle { label = "Enabled", parameter = b2_enable.number, enabled = true }
      },
      {
        target_id = "eq-ch1-band3",
        badge = "3",
        label = "Channel 1 · Band 3 Enable",
        toggle = ui.toggle { label = "Enabled", parameter = b3_enable.number, enabled = true }
      },
      {
        target_id = "eq-ch1-band4",
        badge = "4",
        label = "Channel 1 · Band 4 Enable",
        toggle = ui.toggle { label = "Enabled", parameter = b4_enable.number, enabled = true }
      }
    },
    targets = targets
  }
}
''';

    testWidgets(
      'paints and removes outer gridlines/notches as paired units across roomy, compact, and 2x text while preserving exact anchor/drag/gutter parity',
      (tester) async {
        final slot = _syntheticEqSlot(b1Freq: _kSynthCenterRaw, b1Gain: 0);
        final freqParam = _paramNumber(slot, '1:1:Frequency');
        final enableParam = _paramNumber(slot, '1:1:Enable');

        Future<
          ({
            Rect frameRect,
            Rect surfaceRect,
            ResolvedPlotFrameLayout layout,
            ({Uint8List pixels, int width, int height}) capture,
          })
        >
        renderAndMeasure({
          required Size viewportSize,
          required double textScale,
          required ThemeData theme,
          required Slot activeSlot,
        }) async {
          await tester.binding.setSurfaceSize(viewportSize);
          final repaintKey = GlobalKey();
          final sectionController = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );
          addTearDown(sectionController.dispose);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: viewportSize,
                devicePixelRatio: 1.0,
                textScaler: TextScaler.linear(textScale),
              ),
              child: MaterialApp(
                theme: theme,
                home: BlocProvider<DistingCubit>.value(
                  value: cubit,
                  child: Scaffold(
                    body: RepaintBoundary(
                      key: repaintKey,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: LuaAlgorithmControllerView(
                          definition: const AlgorithmControllerDefinition(
                            id: 'test.synthetic-axis',
                            algorithmGuid: 'eqpa',
                            name: 'Synthetic EQ Axis',
                            assetPath: 'test/synthetic_axis.lua',
                          ),
                          slot: activeSlot,
                          slotIndex: 0,
                          units: const ['', 'dB'],
                          sectionController: sectionController,
                          sourceLoader: (_) async => syntheticAxisLua,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final frameFinder = find.byKey(
            const ValueKey('algorithm-controller-canvas-plot-frame'),
          );
          final surfaceFinder = find.byKey(
            const ValueKey('algorithm-controller-canvas-surface'),
          );
          final frameRect = tester.getRect(frameFinder);
          final surfaceRect = tester.getRect(surfaceFinder);
          final plotFrameWidget = tester
              .widget<AlgorithmControllerCanvasPlotFrameView>(
                find.byType(AlgorithmControllerCanvasPlotFrameView),
              );
          final resolvedTheme = Theme.of(tester.element(frameFinder));
          final layout = resolvePlotFrameLayout(
            plotFrame: plotFrameWidget.plotFrame,
            maxWidth: frameRect.width,
            aspectRatio: plotFrameWidget.aspectRatio,
            textTheme: resolvedTheme.textTheme,
            textScaler: TextScaler.linear(textScale),
            textDirection: TextDirection.ltr,
            fitWidth: true,
          );
          final capture = await _captureBoundaryRgba(tester, repaintKey);
          return (
            frameRect: frameRect,
            surfaceRect: surfaceRect,
            layout: layout,
            capture: capture,
          );
        }

        // 1) Roomy (840x800, 1x, dark): all 3 anchors visible, gridlines & notches painted.
        final roomy = await renderAndMeasure(
          viewportSize: const Size(840, 800),
          textScale: 1.0,
          theme: ThemeData.dark(useMaterial3: true),
          activeSlot: slot,
        );
        expect(roomy.layout.xTicks.every((t) => t.labelVisible), isTrue);
        expect(roomy.layout.xTicks.every((t) => t.tickVisible), isTrue);

        // Confirm real plotRect matches the interactive canvas surface rect.
        expect(
          roomy.surfaceRect.left,
          closeTo(roomy.frameRect.left + roomy.layout.plotRect.left, 0.5),
        );
        expect(
          roomy.surfaceRect.width,
          closeTo(roomy.layout.plotRect.width, 0.5),
        );

        // Sample upper interior plot band (away from 0 dB trace & center handle)
        // to prove vertical gridlines are actually painted at all 3 anchor X coords.
        final roomyGridYStart = (roomy.surfaceRect.top + 8).round();
        final roomyGridYEnd = (roomy.surfaceRect.top + 28).round();
        final roomyRefX = (roomy.surfaceRect.left + 12).round();
        final roomyNotchYStart = (roomy.surfaceRect.bottom + 1).round();
        final roomyNotchYEnd = (roomy.surfaceRect.bottom + 2).round();
        for (final tick in roomy.layout.xTicks) {
          final screenX = (roomy.frameRect.left + tick.gridCoordinate).round();
          expect(
            _maxLineDiffInColumn(
              roomy.capture,
              targetX: screenX,
              referenceX: roomyRefX,
              yStart: roomyGridYStart,
              yEnd: roomyGridYEnd,
            ),
            greaterThan(10),
            reason:
                'Roomy gridline for ${tick.tick.label} must paint inside plot',
          );
          expect(
            _maxLineDiffInColumn(
              roomy.capture,
              targetX: screenX,
              referenceX: roomyRefX,
              yStart: roomyNotchYStart,
              yEnd: roomyNotchYEnd,
            ),
            greaterThan(10),
            reason: 'Roomy notch for ${tick.tick.label} must paint below frame',
          );
        }

        // Verify raw anchor <-> handle X <-> drag inverse write parity!
        final centerGridScreenX =
            roomy.frameRect.left + roomy.layout.xTicks[1].gridCoordinate;
        final rightGridScreenX =
            roomy.frameRect.left + roomy.layout.xTicks[2].gridCoordinate;
        final handleCenterY =
            roomy.surfaceRect.top + roomy.surfaceRect.height * 0.5;
        final expectedHandleScreenX =
            roomy.surfaceRect.left +
            _plotXForRaw(_kSynthCenterRaw) * roomy.surfaceRect.width;
        expect(expectedHandleScreenX, closeTo(centerGridScreenX, 0.5));

        writes.clear();
        final drag = await tester.startGesture(
          Offset(centerGridScreenX, handleCenterY),
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(Offset(rightGridScreenX, handleCenterY));
        await tester.pump();
        await drag.up();
        await tester.pump();
        final freqWrites = writes
            .where((w) => w.parameterNumber == freqParam)
            .toList();
        expect(freqWrites, isNotEmpty);
        expect(
          (freqWrites.last.value - _kSynthRightRaw).abs(),
          lessThanOrEqualTo(1),
          reason: 'Dragging from center anchor to right anchor gridline must write right anchor raw value',
        );

        // Verify right-edge enable gutter toggle still writes only Enable and
        // does not shift plotRect or center tick X.
        writes.clear();
        final toggleFinder = find.bySemanticsLabel('Channel 1 · Band 1 Enable');
        expect(toggleFinder, findsOneWidget);
        await tester.tap(toggleFinder);
        await tester.pump();
        expect(writes.length, 1);
        expect(writes.single.parameterNumber, enableParam);
        expect(writes.single.value, 0);

        // 2) Compact (320x800, 1x, light) and Compact 2x (320x800, 2x, dark):
        // outer pair drops together (label + gridline + notch absent in pixels!)
        // while center anchor remains painted at exact mapped X without shifting.
        for (final cfg in [
          (
            label: 'compact-1x-light',
            scale: 1.0,
            theme: ThemeData.light(useMaterial3: true),
          ),
          (
            label: 'compact-2x-dark',
            scale: 2.0,
            theme: ThemeData.dark(useMaterial3: true),
          ),
        ]) {
          final measured = await renderAndMeasure(
            viewportSize: const Size(320, 800),
            textScale: cfg.scale,
            theme: cfg.theme,
            activeSlot: slot,
          );
          final leftTick = measured.layout.xTicks[0];
          final centerTick = measured.layout.xTicks[1];
          final rightTick = measured.layout.xTicks[2];

          expect(leftTick.labelVisible, isFalse, reason: cfg.label);
          expect(leftTick.tickVisible, isFalse, reason: cfg.label);
          expect(rightTick.labelVisible, isFalse, reason: cfg.label);
          expect(rightTick.tickVisible, isFalse, reason: cfg.label);
          expect(centerTick.labelVisible, isTrue, reason: cfg.label);
          expect(centerTick.tickVisible, isTrue, reason: cfg.label);
          expect(
            centerTick.labelRect.center.dx,
            closeTo(centerTick.gridCoordinate, 1e-9),
            reason: '${cfg.label}: center label must not shift',
          );

          final expectedCenterX =
              measured.layout.plotRect.left +
              _plotXForRaw(_kSynthCenterRaw) * measured.layout.plotRect.width;
          expect(centerTick.gridCoordinate, closeTo(expectedCenterX, 1e-9));

          // Pixel proof: outer gridlines and notches are completely absent
          // (diff == 0 vs undisturbed plot field / background), while center
          // gridline and notch remain visibly painted!
          final gridYStart = (measured.surfaceRect.top + 6).round();
          final gridYEnd = (measured.surfaceRect.top + 16).round();
          final refX = (measured.surfaceRect.left + 8).round();
          final notchYStart = (measured.surfaceRect.bottom + 1).round();
          final notchYEnd = (measured.surfaceRect.bottom + 2).round();

          for (final hiddenTick in [leftTick, rightTick]) {
            final x = (measured.frameRect.left + hiddenTick.gridCoordinate)
                .round();
            expect(
              _maxLineDiffInColumn(
                measured.capture,
                targetX: x,
                referenceX: refX,
                yStart: gridYStart,
                yEnd: gridYEnd,
              ),
              0,
              reason:
                  '${cfg.label}: hidden ${hiddenTick.tick.label} gridline must not paint',
            );
            expect(
              _maxLineDiffInColumn(
                measured.capture,
                targetX: x,
                referenceX: refX,
                yStart: notchYStart,
                yEnd: notchYEnd,
              ),
              0,
              reason:
                  '${cfg.label}: hidden ${hiddenTick.tick.label} notch must not paint',
            );
          }

          final centerScreenX =
              (measured.frameRect.left + centerTick.gridCoordinate).round();
          expect(
            _maxLineDiffInColumn(
              measured.capture,
              targetX: centerScreenX,
              referenceX: refX,
              yStart: gridYStart,
              yEnd: gridYEnd,
            ),
            greaterThan(10),
            reason: '${cfg.label}: center gridline must remain painted',
          );
          expect(
            _maxLineDiffInColumn(
              measured.capture,
              targetX: centerScreenX,
              referenceX: refX,
              yStart: notchYStart,
              yEnd: notchYEnd,
            ),
            greaterThan(10),
            reason: '${cfg.label}: center notch must remain painted',
          );
        }
      },
    );

    testWidgets(
      'bundled parametric_eq.lua renders exact 100 Hz / 1 kHz / 10 kHz frequency axis with paired pixel removal, stable 1 kHz x, and raw/drag/enable parity',
      (tester) async {
        final eqSource = File('assets/algorithm_controllers/parametric_eq.lua')
            .readAsStringSync();

        final expected100Raw = _displayRawForHz(100);
        final expected1kRaw = _displayRawForHz(1000);
        final expected10kRaw = _displayRawForHz(10000);
        // Nearest integer raw values for 100 Hz, 1 kHz (bracketed by 9803/9804),
        // and 10 kHz across 0..16383.
        expect(expected100Raw.round(), 4902);
        expect(expected1kRaw.floor(), 9803);
        expect(expected1kRaw.ceil(), 9804);
        expect(expected10kRaw.round(), 14705);

        final slot = _syntheticEqSlot(
          b1Freq: expected1kRaw.round(), // 9803 (~1 kHz)
          b1Gain: 0,
          b1Enable: 1,
          b2Enable: 0,
          b3Enable: 0,
          b4Enable: 0,
        );
        final freqParam = _paramNumber(slot, '1:1:Frequency');
        final enableParam = _paramNumber(slot, '1:1:Enable');

        // 1) Independent mapping assertion on the actual Lua engine output.
        final document = engine.evaluate(
          source: eqSource,
          slot: slot,
          slotIndex: 0,
          units: const ['', 'dB'],
        );

        AlgorithmControllerCanvas? findFirstCanvas(
          AlgorithmControllerNode node,
        ) {
          if (node is AlgorithmControllerCanvas) return node;
          if (node is AlgorithmControllerColumn) {
            for (final child in node.children) {
              final found = findFirstCanvas(child);
              if (found != null) return found;
            }
          }
          if (node is AlgorithmControllerSection) {
            for (final child in node.children) {
              final found = findFirstCanvas(child);
              if (found != null) return found;
            }
          }
          return null;
        }

        final canvas = findFirstCanvas(document.root)!;
        final plotFrame = canvas.plotFrame!;
        expect(
          plotFrame.xTickMode,
          AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
        );
        expect(
          [for (final t in plotFrame.xTicks) t.label],
          const ['100 Hz', '1 kHz', '10 kHz'],
        );
        expect([for (final t in plotFrame.xTicks) t.priority], const [1, 0, 1]);
        expect(
          plotFrame.xTicks[0].position,
          closeTo(_displayPlotXForHz(100), 1e-9),
        );
        expect(
          plotFrame.xTicks[1].position,
          closeTo(_displayPlotXForHz(1000), 1e-9),
        );
        expect(
          plotFrame.xTicks[2].position,
          closeTo(_displayPlotXForHz(10000), 1e-9),
        );

        // The 64-point trace and the thumb use the existing plot bounds.
        expect(
          [for (final t in plotFrame.yTicks) t.label],
          const ['+12 dB', '0 dB', '-12 dB'],
        );
        final polyline = canvas.shapes
            .whereType<AlgorithmControllerPolyline>()
            .where((shape) => shape.stroke == 'plot_trace')
            .single;
        expect(polyline.points, hasLength(64));
        expect(polyline.points.first.x, closeTo(_kPlotXMin, 1e-9));
        expect(polyline.points.last.x, closeTo(_kPlotXMax, 1e-9));
        expect(polyline.fillBaselineY, closeTo(0.5, 1e-9));
        expect(canvas.targets, hasLength(1));
        final band1Area =
            canvas.targets.single.hitArea
                as AlgorithmControllerCanvasCircleHitArea;
        expect(band1Area.x, closeTo(_plotXForRaw(expected1kRaw.round()), 1e-9));
        expect(canvas.targets.single.xAxis!.from, closeTo(_kPlotXMin, 1e-9));
        expect(canvas.targets.single.xAxis!.to, closeTo(_kPlotXMax, 1e-9));

        // Same-size fit vs non-fit comparison: dropping outer ticks never
        // shifts 1 kHz's gridCoordinate or labelRect center by even 1e-9 px.
        final darkTheme = ThemeData.dark(useMaterial3: true);
        final sameSizeWithOuter = resolvePlotFrameLayout(
          plotFrame: plotFrame,
          maxWidth: 420,
          aspectRatio: 3.0,
          textTheme: darkTheme.textTheme,
          textScaler: TextScaler.noScaling,
          textDirection: TextDirection.ltr,
          fitWidth: true,
        );
        final sameSizeOuterDropped = resolvePlotFrameLayout(
          plotFrame: AlgorithmControllerCanvasPlotFrame(
            style: plotFrame.style,
            xTickMode: plotFrame.xTickMode,
            xTicks: [
              AlgorithmControllerCanvasAxisTick(
                position: plotFrame.xTicks[0].position,
                label: '100 Hz',
                priority: 1,
              ),
              plotFrame.xTicks[1],
              AlgorithmControllerCanvasAxisTick(
                position: plotFrame.xTicks[2].position,
                // Wide right label forces outer pair drop at the exact same
                // plotWidth/textScaler where real outer labels fit.
                label: '10 kHz wide outer overflow',
                priority: 1,
              ),
            ],
            yTicks: plotFrame.yTicks,
          ),
          maxWidth: 420,
          aspectRatio: 3.0,
          textTheme: darkTheme.textTheme,
          textScaler: TextScaler.noScaling,
          textDirection: TextDirection.ltr,
          fitWidth: true,
        );
        expect(
          sameSizeWithOuter.xTicks.every(
            (t) => t.labelVisible && t.tickVisible,
          ),
          isTrue,
        );
        expect(sameSizeOuterDropped.xTicks[0].labelVisible, isFalse);
        expect(sameSizeOuterDropped.xTicks[0].tickVisible, isFalse);
        expect(sameSizeOuterDropped.xTicks[2].labelVisible, isFalse);
        expect(sameSizeOuterDropped.xTicks[2].tickVisible, isFalse);
        expect(sameSizeOuterDropped.xTicks[1].labelVisible, isTrue);
        expect(sameSizeOuterDropped.xTicks[1].tickVisible, isTrue);
        expect(
          sameSizeOuterDropped.xTicks[1].gridCoordinate,
          closeTo(sameSizeWithOuter.xTicks[1].gridCoordinate, 1e-9),
        );
        expect(
          sameSizeOuterDropped.xTicks[1].labelRect.center.dx,
          closeTo(sameSizeWithOuter.xTicks[1].labelRect.center.dx, 1e-9),
        );

        Future<
          ({
            Rect frameRect,
            Rect surfaceRect,
            Rect toggleRect,
            ResolvedPlotFrameLayout layout,
            ({Uint8List pixels, int width, int height}) capture,
          })
        >
        renderBundledEq({
          required Size viewportSize,
          required double textScale,
          required ThemeData theme,
          required Slot activeSlot,
        }) async {
          await tester.binding.setSurfaceSize(viewportSize);
          final repaintKey = GlobalKey();
          final sectionController = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );
          addTearDown(sectionController.dispose);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: viewportSize,
                devicePixelRatio: 1.0,
                textScaler: TextScaler.linear(textScale),
              ),
              child: MaterialApp(
                theme: theme,
                home: BlocProvider<DistingCubit>.value(
                  value: cubit,
                  child: Scaffold(
                    body: RepaintBoundary(
                      key: repaintKey,
                      child: LuaAlgorithmControllerView(
                        key: ValueKey(
                          'bundled-eq-${viewportSize.width}-$textScale-${theme.brightness}-${activeSlot.values.map((v) => v.value).join(",")}',
                        ),
                        definition: const AlgorithmControllerDefinition(
                          id: 'builtin.parametric-eq',
                          algorithmGuid: 'eqpa',
                          name: 'Parametric EQ controller',
                          assetPath:
                              'assets/algorithm_controllers/parametric_eq.lua',
                        ),
                        slot: activeSlot,
                        slotIndex: 0,
                        units: const ['', 'dB'],
                        sectionController: sectionController,
                        sourceLoader: (_) async => eqSource,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final frameFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-plot-frame'))
              .first;
          final surfaceFinder = find
              .byKey(const ValueKey('algorithm-controller-canvas-surface'))
              .first;
          final toggleFinder = find.bySemanticsLabel(
            'Channel 1 · Band 1 Enable',
          );
          final frameRect = tester.getRect(frameFinder);
          final surfaceRect = tester.getRect(surfaceFinder);
          final toggleRect = tester.getRect(toggleFinder);
          final plotFrameWidget = tester
              .widget<AlgorithmControllerCanvasPlotFrameView>(
                find.byType(AlgorithmControllerCanvasPlotFrameView).first,
              );
          final resolvedTheme = Theme.of(tester.element(frameFinder));
          final layout = resolvePlotFrameLayout(
            plotFrame: plotFrameWidget.plotFrame,
            maxWidth: frameRect.width,
            aspectRatio: plotFrameWidget.aspectRatio,
            textTheme: resolvedTheme.textTheme,
            textScaler: TextScaler.linear(textScale),
            textDirection: TextDirection.ltr,
            fitWidth: true,
          );
          final capture = await _captureBoundaryRgba(tester, repaintKey);
          return (
            frameRect: frameRect,
            surfaceRect: surfaceRect,
            toggleRect: toggleRect,
            layout: layout,
            capture: capture,
          );
        }

        // 2) Roomy bundled EQ (840x800, 1x, dark) with right-edge Enable gutter.
        final roomy = await renderBundledEq(
          viewportSize: const Size(840, 800),
          textScale: 1.0,
          theme: ThemeData.dark(useMaterial3: true),
          activeSlot: slot,
        );
        expect(roomy.frameRect.right, lessThan(roomy.toggleRect.left));
        expect(
          roomy.surfaceRect.left,
          closeTo(roomy.frameRect.left + roomy.layout.plotRect.left, 0.5),
        );
        expect(
          roomy.surfaceRect.width,
          closeTo(roomy.layout.plotRect.width, 0.5),
        );
        for (final tick in roomy.layout.xTicks) {
          expect(tick.labelVisible, isTrue, reason: tick.tick.label);
          expect(tick.tickVisible, isTrue, reason: tick.tick.label);
          expect(tick.labelRect.center.dx, closeTo(tick.gridCoordinate, 1e-9));
          expect(
            tick.labelRect.left,
            greaterThanOrEqualTo(roomy.layout.plotRect.left - 0.5),
          );
          expect(
            tick.labelRect.right,
            lessThanOrEqualTo(roomy.layout.plotRect.right + 0.5),
          );
        }
        expect(
          roomy.layout.xTicks[0].labelRect.right + 6.0,
          lessThanOrEqualTo(roomy.layout.xTicks[1].labelRect.left),
        );
        expect(
          roomy.layout.xTicks[1].labelRect.right + 6.0,
          lessThanOrEqualTo(roomy.layout.xTicks[2].labelRect.left),
        );

        // Pixel proof at roomy width: all 3 gridlines + all 3 bottom notches paint.
        final roomyGridYStart = (roomy.surfaceRect.top + 8).round();
        final roomyGridYEnd = (roomy.surfaceRect.top + 26).round();
        final roomyRefX = (roomy.surfaceRect.left + 12).round();
        final roomyNotchYStart = (roomy.surfaceRect.bottom + 1).round();
        final roomyNotchYEnd = (roomy.surfaceRect.bottom + 2).round();
        for (final tick in roomy.layout.xTicks) {
          final screenX = (roomy.frameRect.left + tick.gridCoordinate).round();
          expect(
            _maxLineDiffInColumn(
              roomy.capture,
              targetX: screenX,
              referenceX: roomyRefX,
              yStart: roomyGridYStart,
              yEnd: roomyGridYEnd,
            ),
            greaterThan(10),
            reason: 'Bundled EQ roomy gridline for ${tick.tick.label}',
          );
          expect(
            _maxLineDiffInColumn(
              roomy.capture,
              targetX: screenX,
              referenceX: roomyRefX,
              yStart: roomyNotchYStart,
              yEnd: roomyNotchYEnd,
            ),
            greaterThan(10),
            reason: 'Bundled EQ roomy notch for ${tick.tick.label}',
          );
        }

        // 3) Raw/drag/enable parity on real bundled EQ widget.
        final grid100ScreenX =
            roomy.frameRect.left + roomy.layout.xTicks[0].gridCoordinate;
        final grid1kScreenX =
            roomy.frameRect.left + roomy.layout.xTicks[1].gridCoordinate;
        final grid10kScreenX =
            roomy.frameRect.left + roomy.layout.xTicks[2].gridCoordinate;
        final handleCenterY =
            roomy.surfaceRect.top + roomy.surfaceRect.height * 0.5;
        final expectedHandleScreenX =
            roomy.surfaceRect.left +
            _plotXForRaw(expected1kRaw.round()) * roomy.surfaceRect.width;
        expect(expectedHandleScreenX, closeTo(grid1kScreenX, 0.5));

        writes.clear();
        final dragTo10k = await tester.startGesture(
          Offset(grid1kScreenX, handleCenterY),
          kind: PointerDeviceKind.mouse,
        );
        await dragTo10k.moveTo(Offset(grid10kScreenX, handleCenterY));
        await tester.pump();
        await dragTo10k.up();
        await tester.pump();
        final to10kWrites = writes
            .where((w) => w.parameterNumber == freqParam)
            .toList();
        expect(to10kWrites, isNotEmpty);
        expect(
          (to10kWrites.last.value - expected10kRaw.round()).abs(),
          lessThanOrEqualTo(1),
          reason: 'Dragging from 1 kHz gridline to 10 kHz gridline must write 10 kHz raw (~14705)',
        );

        writes.clear();
        final dragTo100 = await tester.startGesture(
          Offset(grid1kScreenX, handleCenterY),
          kind: PointerDeviceKind.mouse,
        );
        await dragTo100.moveTo(Offset(grid100ScreenX, handleCenterY));
        await tester.pump();
        await dragTo100.up();
        await tester.pump();
        final to100Writes = writes
            .where((w) => w.parameterNumber == freqParam)
            .toList();
        expect(to100Writes, isNotEmpty);
        expect(
          (to100Writes.last.value - expected100Raw.round()).abs(),
          lessThanOrEqualTo(1),
          reason: 'Dragging from 1 kHz gridline to 100 Hz gridline must write 100 Hz raw (~4902)',
        );

        // Right-edge Enable toggle writes ONLY Enable and does not shift 1 kHz.
        writes.clear();
        await tester.tap(find.bySemanticsLabel('Channel 1 · Band 1 Enable'));
        await tester.pump();
        expect(writes.length, 1);
        expect(writes.single.parameterNumber, enableParam);
        expect(writes.single.value, 0);

        final disabledRoomy = await renderBundledEq(
          viewportSize: const Size(840, 800),
          textScale: 1.0,
          theme: ThemeData.dark(useMaterial3: true),
          activeSlot: _syntheticEqSlot(
            b1Freq: expected1kRaw.round(),
            b1Gain: 0,
            b1Enable: 0,
          ),
        );
        expect(disabledRoomy.layout.plotRect, roomy.layout.plotRect);
        expect(
          disabledRoomy.layout.xTicks[1].gridCoordinate,
          closeTo(roomy.layout.xTicks[1].gridCoordinate, 1e-9),
        );

        // 4) Compact (320x800, 1x, light) & Compact increased text (360x800, 1.5x,
        // dark and 410x900, 2x, dark): outer pair (100 Hz & 10 kHz) drops together
        // with 0 pixel diff for hidden gridlines/notches while 1 kHz stays strictly
        // centered and painted.
        for (final cfg in [
          (
            label: 'bundled-eq-compact-320-1x-light',
            size: const Size(320, 800),
            scale: 1.0,
            theme: ThemeData.light(useMaterial3: true),
          ),
          (
            label: 'bundled-eq-compact-360-1.5x-dark',
            size: const Size(360, 800),
            scale: 1.5,
            theme: ThemeData.dark(useMaterial3: true),
          ),
          (
            label: 'bundled-eq-compact-410-2x-dark',
            size: const Size(410, 900),
            scale: 2.0,
            theme: ThemeData.dark(useMaterial3: true),
          ),
        ]) {
          final measured = await renderBundledEq(
            viewportSize: cfg.size,
            textScale: cfg.scale,
            theme: cfg.theme,
            activeSlot: slot,
          );
          final tick100 = measured.layout.xTicks[0];
          final tick1k = measured.layout.xTicks[1];
          final tick10k = measured.layout.xTicks[2];

          expect(tick100.labelVisible, isFalse, reason: cfg.label);
          expect(tick100.tickVisible, isFalse, reason: cfg.label);
          expect(tick10k.labelVisible, isFalse, reason: cfg.label);
          expect(tick10k.tickVisible, isFalse, reason: cfg.label);
          expect(tick1k.labelVisible, isTrue, reason: cfg.label);
          expect(tick1k.tickVisible, isTrue, reason: cfg.label);
          expect(
            tick1k.labelRect.center.dx,
            closeTo(tick1k.gridCoordinate, 1e-9),
            reason: '${cfg.label}: 1 kHz label must stay centered',
          );
          expect(
            tick1k.gridCoordinate,
            closeTo(
              measured.layout.plotRect.left +
                  _displayPlotXForHz(1000) * measured.layout.plotRect.width,
              1e-9,
            ),
            reason: '${cfg.label}: 1 kHz grid X matches exact display mapping',
          );

          final gridYStart = (measured.surfaceRect.top + 5).round();
          final gridYEnd = (measured.surfaceRect.top + 14).round();
          final refX = (measured.surfaceRect.left + 6).round();
          final notchYStart = (measured.surfaceRect.bottom + 1).round();
          final notchYEnd = (measured.surfaceRect.bottom + 2).round();

          for (final hiddenTick in [tick100, tick10k]) {
            final x = (measured.frameRect.left + hiddenTick.gridCoordinate)
                .round();
            expect(
              _maxLineDiffInColumn(
                measured.capture,
                targetX: x,
                referenceX: refX,
                yStart: gridYStart,
                yEnd: gridYEnd,
              ),
              0,
              reason:
                  '${cfg.label}: hidden ${hiddenTick.tick.label} gridline must not paint',
            );
            expect(
              _maxLineDiffInColumn(
                measured.capture,
                targetX: x,
                referenceX: refX,
                yStart: notchYStart,
                yEnd: notchYEnd,
              ),
              0,
              reason:
                  '${cfg.label}: hidden ${hiddenTick.tick.label} notch must not paint',
            );
          }

          final centerScreenX =
              (measured.frameRect.left + tick1k.gridCoordinate).round();
          expect(
            _maxLineDiffInColumn(
              measured.capture,
              targetX: centerScreenX,
              referenceX: refX,
              yStart: gridYStart,
              yEnd: gridYEnd,
            ),
            greaterThan(10),
            reason: '${cfg.label}: 1 kHz gridline must remain painted',
          );
          expect(
            _maxLineDiffInColumn(
              measured.capture,
              targetX: centerScreenX,
              referenceX: refX,
              yStart: notchYStart,
              yEnd: notchYEnd,
            ),
            greaterThan(10),
            reason: '${cfg.label}: 1 kHz notch must remain painted',
          );
        }

        // Ultra-cramped 320x800 @ 2x text (Ahem 20px square glyphs): even 1 kHz
        // cannot fit centered inside the narrowed plotRect without clipping
        // into the right-edge Enable gutter, so all X ticks/notches drop
        // cleanly as coupled units with zero overflow.
        final ultraCramped = await renderBundledEq(
          viewportSize: const Size(320, 800),
          textScale: 2.0,
          theme: ThemeData.dark(useMaterial3: true),
          activeSlot: slot,
        );
        expect(
          ultraCramped.frameRect.right,
          lessThan(ultraCramped.toggleRect.left),
        );
        for (final tick in ultraCramped.layout.xTicks) {
          expect(tick.tickVisible, tick.labelVisible);
          expect(tick.labelVisible, isFalse);
        }

        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
