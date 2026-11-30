import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_choice_rail.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_plot_frame.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_selection_slider.dart';

void main() {
  group('canvas hit geometry and deterministic ordering', () {
    test(
      'excludes background, out-of-bounds, disabled, and invalid targets',
      () {
        const targets = [
          AlgorithmControllerCanvasTarget(
            id: 'invalid-radius',
            label: 'Invalid radius',
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'invalid-rect',
            label: 'Invalid rect',
            hitArea: AlgorithmControllerCanvasRectHitArea(
              x: 0.0,
              y: 0.0,
              width: -0.2,
              height: 0.5,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'invalid-nan',
            label: 'NaN circle',
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: double.nan,
              y: 0.5,
              radius: 0.1,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'disabled',
            label: 'Disabled',
            enabled: false,
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.2,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'valid-circle',
            label: 'Valid circle',
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.1,
            ),
          ),
        ];

        const size = Size(400, 200);
        expect(
          hitTestCanvasTargets(
            targets,
            const Offset(200, 100),
            size,
          ).map((target) => target.id),
          ['valid-circle'],
        );
        expect(
          hitTestCanvasTargets(targets, const Offset(10, 10), size),
          isEmpty,
        );
        expect(
          hitTestCanvasTargets(targets, const Offset(-5, 100), size),
          isEmpty,
        );
        expect(
          hitTestCanvasTargets(targets, const Offset(405, 100), size),
          isEmpty,
        );
        expect(canvasHitAreaBounds(targets.first.hitArea, size), Rect.zero);
      },
    );

    test(
      'orders overlapping targets deterministically by order then index',
      () {
        const targets = [
          AlgorithmControllerCanvasTarget(
            id: 'unordered-first',
            label: 'Unordered first',
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.2,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'order-2',
            label: 'Order 2',
            order: 2,
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.2,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'order-1',
            label: 'Order 1',
            order: 1,
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.2,
            ),
          ),
          AlgorithmControllerCanvasTarget(
            id: 'order-2-second',
            label: 'Order 2 second',
            order: 2,
            hitArea: AlgorithmControllerCanvasCircleHitArea(
              x: 0.5,
              y: 0.5,
              radius: 0.2,
            ),
          ),
        ];

        final hits = hitTestCanvasTargets(
          targets,
          const Offset(200, 100),
          const Size(400, 200),
        );
        expect(hits.map((target) => target.id), [
          'order-1',
          'order-2',
          'order-2-second',
          'unordered-first',
        ]);
      },
    );
  });

  group('canvas axis and wheel quantization and validation', () {
    test('maps, clamps, inverts, and quantizes axis bindings', () {
      final slot = _syntheticSlot(xValue: 50, yValue: 0);
      const xAxis = AlgorithmControllerCanvasAxisBinding(
        parameterNumber: 1,
        from: 0.1,
        to: 0.9,
        step: 5,
      );
      const yAxis = AlgorithmControllerCanvasAxisBinding(
        parameterNumber: 2,
        from: 0.1,
        to: 0.9,
        step: 10,
        invert: true,
      );

      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: xAxis,
          normalizedCoordinate: 0,
        ),
        0,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: xAxis,
          normalizedCoordinate: 0.5,
        ),
        50,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: xAxis,
          normalizedCoordinate: 0.53,
        ),
        55,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: xAxis,
          normalizedCoordinate: 1.5,
        ),
        100,
      );

      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: yAxis,
          normalizedCoordinate: 0.1,
        ),
        100,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: yAxis,
          normalizedCoordinate: 0.9,
        ),
        -100,
      );
    });

    test('rejects missing, disabled, constant, or I/O descriptors', () {
      final slot = _syntheticSlot(
        xDisabled: true,
        yMin: 10,
        yMax: 10,
        qIoFlags: 1,
      );

      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: const AlgorithmControllerCanvasAxisBinding(parameterNumber: 99),
          normalizedCoordinate: 0.5,
        ),
        isNull,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: const AlgorithmControllerCanvasAxisBinding(parameterNumber: 1),
          normalizedCoordinate: 0.5,
        ),
        isNull,
      );
      expect(
        resolveCanvasAxisValue(
          slot: slot,
          axis: const AlgorithmControllerCanvasAxisBinding(parameterNumber: 2),
          normalizedCoordinate: 0.5,
        ),
        isNull,
      );
      expect(
        resolveCanvasWheelValue(
          slot: slot,
          wheel: const AlgorithmControllerCanvasWheelBinding(
            parameterNumber: 3,
          ),
          scrollDelta: const Offset(0, -120),
        ),
        isNull,
      );
    });

    test('computes wheel steps, clamping, and unchanged no-op detection', () {
      final slot = _syntheticSlot(qValue: 100);
      const wheel = AlgorithmControllerCanvasWheelBinding(
        parameterNumber: 3,
        step: 5,
      );

      final atMax = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -120),
      );
      expect(atMax, isNotNull);
      expect(atMax!.nextValue, 100);
      expect(atMax.changed, isFalse);

      final steppedDown = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 120),
      );
      expect(steppedDown, isNotNull);
      expect(steppedDown!.nextValue, 95);
      expect(steppedDown.changed, isTrue);

      final zeroDelta = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(40, 0),
      );
      expect(zeroDelta, isNull);

      final diagonalHorizontal = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(120, -120),
      );
      expect(diagonalHorizontal, isNull);
    });

    test('W1: treats discrete vertical wheel events at or above 40 logical px as one step with no carry, and accumulates sub-floor fragments', () {
      final slot = _syntheticSlot(qValue: 50);
      const wheel = AlgorithmControllerCanvasWheelBinding(
        parameterNumber: 3,
        step: 1,
      );

      // Parameterized embedder-derived samples (macOS ~40, Linux ~53,
      // Windows ~66.7-100) plus a large coalesced/accelerated sample (240):
      // each single event takes exactly one step with zero leftover fraction.
      for (final magnitude in const [40.0, 53.0, 66.7, 100.0, 240.0]) {
        final up = resolveCanvasWheelValue(
          slot: slot,
          wheel: wheel,
          scrollDelta: Offset(0, -magnitude),
        );
        expect(up, isNotNull, reason: 'up -$magnitude');
        expect(up!.changed, isTrue, reason: 'up -$magnitude');
        expect(up.stepCount, 1, reason: 'up -$magnitude');
        expect(up.nextValue, 51, reason: 'up -$magnitude');
        expect(up.remainingDy, 0.0, reason: 'up -$magnitude');

        final down = resolveCanvasWheelValue(
          slot: slot,
          wheel: wheel,
          scrollDelta: Offset(0, magnitude),
        );
        expect(down, isNotNull, reason: 'down +$magnitude');
        expect(down!.changed, isTrue, reason: 'down +$magnitude');
        expect(down.stepCount, 1, reason: 'down +$magnitude');
        expect(down.nextValue, 49, reason: 'down +$magnitude');
        expect(down.remainingDy, 0.0, reason: 'down +$magnitude');

        // A discrete event also discards any earlier sub-floor carry.
        final withCarry = resolveCanvasWheelValue(
          slot: slot,
          wheel: wheel,
          scrollDelta: Offset(0, -magnitude),
          priorAccumulatedDy: -30.0,
        )!;
        expect(withCarry.changed, isTrue, reason: 'carry -$magnitude');
        expect(withCarry.stepCount, 1, reason: 'carry -$magnitude');
        expect(withCarry.nextValue, 51, reason: 'carry -$magnitude');
        expect(withCarry.remainingDy, 0.0, reason: 'carry -$magnitude');
      }

      // Sub-floor fragments (4 x -10): zero change on first 3, one step on #4.
      var acc = 0.0;
      for (var i = 0; i < 3; i++) {
        final res = resolveCanvasWheelValue(
          slot: slot,
          wheel: wheel,
          scrollDelta: const Offset(0, -10),
          priorAccumulatedDy: acc,
        )!;
        expect(res.changed, isFalse);
        expect(res.stepCount, 0);
        acc = res.remainingDy;
      }
      expect(acc, closeTo(-30.0, 1e-6));

      final fourth = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -10),
        priorAccumulatedDy: acc,
      )!;
      expect(fourth.changed, isTrue);
      expect(fourth.stepCount, 1);
      expect(fourth.nextValue, 51);
      expect(fourth.remainingDy, 0.0);

      // Sub-floor overshoot keeps only the unused sub-floor fraction.
      final part1 = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -25),
      )!;
      expect(part1.changed, isFalse);
      expect(part1.remainingDy, closeTo(-25.0, 1e-6));

      final part2 = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -25),
        priorAccumulatedDy: part1.remainingDy,
      )!;
      expect(part2.changed, isTrue);
      expect(part2.stepCount, 1);
      expect(part2.nextValue, 51);
      expect(part2.remainingDy, closeTo(-10.0, 1e-6));

      final part3 = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -30),
        priorAccumulatedDy: part2.remainingDy,
        currentValueOverride: part2.nextValue,
      )!;
      expect(part3.changed, isTrue);
      expect(part3.stepCount, 1);
      expect(part3.nextValue, 52);
      expect(part3.remainingDy, 0.0);
    });

    test('handles wheel direction reversal, invert, step scaling, and at-limit reset under the 40-logical-px floor', () {
      final slot = _syntheticSlot(qValue: 50);
      const wheel = AlgorithmControllerCanvasWheelBinding(
        parameterNumber: 3,
        step: 1,
      );

      // Direction reversal clears opposite-direction sub-floor carry.
      final reversedSubFloor = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 25),
        priorAccumulatedDy: -30.0,
        currentValueOverride: 52,
      )!;
      expect(reversedSubFloor.changed, isFalse);
      expect(reversedSubFloor.remainingDy, closeTo(25.0, 1e-6));

      final reversedComplete = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 15),
        priorAccumulatedDy: reversedSubFloor.remainingDy,
        currentValueOverride: 52,
      )!;
      expect(reversedComplete.changed, isTrue);
      expect(reversedComplete.nextValue, 51);
      expect(reversedComplete.remainingDy, 0.0);

      // Reversal with a discrete event clears opposite carry and steps once.
      final reversedDiscrete = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 40),
        priorAccumulatedDy: -30.0,
        currentValueOverride: 52,
      )!;
      expect(reversedDiscrete.changed, isTrue);
      expect(reversedDiscrete.stepCount, 1);
      expect(reversedDiscrete.nextValue, 51);
      expect(reversedDiscrete.remainingDy, 0.0);

      // Configured step > 1 still steps once per discrete event (even for large delta).
      final stepped = resolveCanvasWheelValue(
        slot: slot,
        wheel: const AlgorithmControllerCanvasWheelBinding(
          parameterNumber: 3,
          step: 5,
        ),
        scrollDelta: const Offset(0, -100),
      )!;
      expect(stepped.changed, isTrue);
      expect(stepped.stepCount, 1);
      expect(stepped.nextValue, 55);
      expect(stepped.remainingDy, 0.0);

      // Inverted wheel reverses direction.
      final inverted = resolveCanvasWheelValue(
        slot: slot,
        wheel: const AlgorithmControllerCanvasWheelBinding(
          parameterNumber: 3,
          step: 5,
          invert: true,
        ),
        scrollDelta: const Offset(0, -40),
      )!;
      expect(inverted.changed, isTrue);
      expect(inverted.nextValue, 45);
      expect(inverted.remainingDy, 0.0);

      // At-limit clears accumulation immediately without writing.
      final atLimit = resolveCanvasWheelValue(
        slot: _syntheticSlot(qValue: 100),
        wheel: wheel,
        scrollDelta: const Offset(0, -10),
        priorAccumulatedDy: -25.0,
      )!;
      expect(atLimit.changed, isFalse);
      expect(atLimit.remainingDy, 0.0);

      // Stepping into max via sub-floor carry clears over-limit remainder.
      final hitMax = resolveCanvasWheelValue(
        slot: _syntheticSlot(qValue: 98),
        wheel: const AlgorithmControllerCanvasWheelBinding(
          parameterNumber: 3,
          step: 5,
        ),
        scrollDelta: const Offset(0, -25),
        priorAccumulatedDy: -25.0,
      )!;
      expect(hitMax.changed, isTrue);
      expect(hitMax.nextValue, 100);
      expect(hitMax.remainingDy, 0.0);
    });

    test('supports fine sub-floor step floor and continuous PanZoom accumulation without altering coarse discrete single-step behavior', () {
      final slot = _syntheticSlot(qValue: 50);
      const wheel = AlgorithmControllerCanvasWheelBinding(
        parameterNumber: 3,
        step: 1,
        acceptPanZoom: true,
      );

      // Coarse discrete event (>= 40 logical px) still takes 1 step with 0 carry.
      final coarse = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -40),
        priorAccumulatedDy: -8.0,
        accumulationFloor: kCanvasWheelFineStepFloor,
        allowDiscreteSingleStep: true,
      )!;
      expect(coarse.changed, isTrue);
      expect(coarse.stepCount, 1);
      expect(coarse.nextValue, 51);
      expect(coarse.remainingDy, 0.0);

      // Slow macOS wheel (~4 logical px per tick): 3 ticks reach 12px -> 1 step.
      var acc = 0.0;
      for (var i = 0; i < 2; i++) {
        final partial = resolveCanvasWheelValue(
          slot: slot,
          wheel: wheel,
          scrollDelta: const Offset(0, -4),
          priorAccumulatedDy: acc,
          accumulationFloor: kCanvasWheelFineStepFloor,
          allowDiscreteSingleStep: true,
        )!;
        expect(partial.changed, isFalse);
        acc = partial.remainingDy;
      }
      expect(acc, closeTo(-8.0, 1e-6));
      final third = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, -4),
        priorAccumulatedDy: acc,
        accumulationFloor: kCanvasWheelFineStepFloor,
        allowDiscreteSingleStep: true,
      )!;
      expect(third.changed, isTrue);
      expect(third.stepCount, 1);
      expect(third.nextValue, 51);
      expect(third.remainingDy, 0.0);

      // Continuous pan/zoom (allowDiscreteSingleStep: false) coalesces a 60px update into 5 steps once.
      final coalesced = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 60),
        accumulationFloor: kCanvasWheelFineStepFloor,
        allowDiscreteSingleStep: false,
      )!;
      expect(coalesced.changed, isTrue);
      expect(coalesced.stepCount, 5);
      expect(coalesced.nextValue, 45);
      expect(coalesced.remainingDy, 0.0);

      // Direction reversal clears carry cleanly under the fine floor.
      final reversed = resolveCanvasWheelValue(
        slot: slot,
        wheel: wheel,
        scrollDelta: const Offset(0, 6),
        priorAccumulatedDy: -8.0,
        accumulationFloor: kCanvasWheelFineStepFloor,
        allowDiscreteSingleStep: false,
      )!;
      expect(reversed.changed, isFalse);
      expect(reversed.remainingDy, closeTo(6.0, 1e-6));
    });

    test('formats canvas parameter values with device strings, enums, scaling/units, and rejects I/O', () {
      final slot = Slot(
        algorithm: Algorithm(algorithmIndex: 1, guid: 'test', name: 'Test'),
        routing: RoutingInfo.filler(),
        pages: ParameterPages(algorithmIndex: 1, pages: const []),
        parameters: [
          ParameterInfo(
            algorithmIndex: 1,
            parameterNumber: 1,
            min: -100,
            max: 100,
            defaultValue: 0,
            unit: 2,
            name: 'Gain',
            powerOfTen: -1,
          ),
          ParameterInfo(
            algorithmIndex: 1,
            parameterNumber: 2,
            min: 0,
            max: 1,
            defaultValue: 0,
            unit: 1,
            name: 'Mode',
            powerOfTen: 0,
          ),
          ParameterInfo(
            algorithmIndex: 1,
            parameterNumber: 3,
            min: 0,
            max: 100,
            defaultValue: 50,
            unit: 0,
            name: 'IO Param',
            powerOfTen: 0,
            ioFlags: 1,
          ),
        ],
        values: [
          ParameterValue(algorithmIndex: 1, parameterNumber: 1, value: 35),
          ParameterValue(algorithmIndex: 1, parameterNumber: 2, value: 1),
          ParameterValue(algorithmIndex: 1, parameterNumber: 3, value: 50),
        ],
        enums: [
          ParameterEnumStrings(
            algorithmIndex: 1,
            parameterNumber: 1,
            values: const [],
          ),
          ParameterEnumStrings(
            algorithmIndex: 1,
            parameterNumber: 2,
            values: const ['Off', 'Peak'],
          ),
          ParameterEnumStrings(
            algorithmIndex: 1,
            parameterNumber: 3,
            values: const [],
          ),
        ],
        mappings: [Mapping.filler(), Mapping.filler(), Mapping.filler()],
        valueStrings: [
          ParameterValueString(
            algorithmIndex: 1,
            parameterNumber: 1,
            value: '+3.5 dB',
          ),
          ParameterValueString(
            algorithmIndex: 1,
            parameterNumber: 2,
            value: '',
          ),
          ParameterValueString(
            algorithmIndex: 1,
            parameterNumber: 3,
            value: '',
          ),
        ],
      );

      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 1,
          value: 35,
          units: const ['%', 'dB'],
        ),
        '+3.5 dB',
      );
      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 1,
          value: 40,
          units: const ['%', 'dB'],
        ),
        '4.0 dB',
      );
      expect(
        formatCanvasParameterValue(slot: slot, parameterNumber: 2, value: 1),
        'Peak',
      );
      expect(
        formatCanvasParameterValue(slot: slot, parameterNumber: 3, value: 50),
        isNull,
      );
      expect(
        formatCanvasParameterValue(slot: slot, parameterNumber: 99, value: 10),
        isNull,
      );
    });

    test('formats string-type parameters with explicit raw fallback when device string is untrusted or absent', () {
      final slot = Slot(
        algorithm: Algorithm(algorithmIndex: 1, guid: 'eqpa', name: 'EQ'),
        routing: RoutingInfo.filler(),
        pages: ParameterPages(algorithmIndex: 1, pages: const []),
        parameters: [
          ParameterInfo(
            algorithmIndex: 1,
            parameterNumber: 7,
            min: 0,
            max: 16383,
            defaultValue: 2800,
            unit: 16, // modernHasStrings
            name: '1:1:Frequency',
            powerOfTen: 0,
          ),
          ParameterInfo(
            algorithmIndex: 1,
            parameterNumber: 9,
            min: -120,
            max: 120,
            defaultValue: 0,
            unit: 2, // dB
            name: '1:1:Gain',
            powerOfTen: -1,
          ),
        ],
        values: [
          ParameterValue(algorithmIndex: 1, parameterNumber: 7, value: 7747),
          ParameterValue(algorithmIndex: 1, parameterNumber: 9, value: 50),
        ],
        enums: [
          ParameterEnumStrings(
            algorithmIndex: 1,
            parameterNumber: 7,
            values: const [],
          ),
          ParameterEnumStrings(
            algorithmIndex: 1,
            parameterNumber: 9,
            values: const [],
          ),
        ],
        mappings: [Mapping.filler(), Mapping.filler()],
        valueStrings: [
          ParameterValueString(
            algorithmIndex: 1,
            parameterNumber: 7,
            value: '140 Hz',
          ),
          ParameterValueString(
            algorithmIndex: 1,
            parameterNumber: 9,
            value: '+5.0 dB',
          ),
        ],
      );

      // Stale string must not be paired with an optimistic/unconfirmed value.
      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 7,
          value: 7747,
          units: const ['', 'dB'],
          allowDeviceDisplayString: false,
        ),
        '7747 (raw)',
      );
      // Authoritative dB unit formatting stays intact when device string is untrusted,
      // even when the parameter value has changed from what the stale string represented.
      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 9,
          value: 80,
          units: const ['', 'dB'],
          allowDeviceDisplayString: false,
        ),
        '8.0 dB',
      );
      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 9,
          value: 50,
          units: const ['', 'dB'],
          allowDeviceDisplayString: false,
        ),
        '5.0 dB',
      );
      // Trusted string is returned when allowed and matching slot value.
      expect(
        formatCanvasParameterValue(
          slot: slot,
          parameterNumber: 7,
          value: 7747,
          units: const ['', 'dB'],
          allowDeviceDisplayString: true,
        ),
        '140 Hz',
      );
    });

    test('computes relative grab-offset axis values with zero-delta preservation, inversion, quantization, and clamping', () {
      final slot = _syntheticSlot(xValue: 50, yValue: 0);
      const xAxis = AlgorithmControllerCanvasAxisBinding(
        parameterNumber: 1,
        from: 0.1,
        to: 0.9,
        step: 5,
      );
      const yAxis = AlgorithmControllerCanvasAxisBinding(
        parameterNumber: 2,
        from: 0.1,
        to: 0.9,
        step: 10,
        invert: true,
      );

      // Zero displacement preserves exact start value regardless of grab offset.
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: xAxis,
          initialValue: 50,
          normalizedDelta: 0.0,
        ),
        50,
      );
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: yAxis,
          initialValue: 0,
          normalizedDelta: 0.0,
        ),
        0,
      );
      // Positive X displacement increases by proportional fraction of span.
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: xAxis,
          initialValue: 50,
          normalizedDelta: 0.2, // 0.2 / 0.8 = +25% of 100 -> 75
        ),
        75,
      );
      // Upward (negative dy) increases inverted Y axis; downward decreases it.
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: yAxis,
          initialValue: 0,
          normalizedDelta: -0.2, // +25% of 200 -> +50
        ),
        50,
      );
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: yAxis,
          initialValue: 0,
          normalizedDelta: 0.4, // -50% of 200 -> -100
        ),
        -100,
      );
      // Clamps beyond bounds.
      expect(
        resolveCanvasRelativeAxisValue(
          slot: slot,
          axis: xAxis,
          initialValue: 90,
          normalizedDelta: 0.5,
        ),
        100,
      );
    });
  });

  group('canvas badge paint order and visual emphasis', () {
    const t1 = AlgorithmControllerCanvasTarget(
      id: 'b1',
      label: 'Band 1',
      badge: '1',
      order: 1,
      selectable: true,
      hitArea: AlgorithmControllerCanvasCircleHitArea(
        x: 0.5,
        y: 0.5,
        radius: 0.08,
      ),
    );
    const t2 = AlgorithmControllerCanvasTarget(
      id: 'b2',
      label: 'Band 2',
      badge: '2',
      order: 2,
      selectable: true,
      hitArea: AlgorithmControllerCanvasCircleHitArea(
        x: 0.5,
        y: 0.5,
        radius: 0.08,
      ),
    );
    const t3 = AlgorithmControllerCanvasTarget(
      id: 'b3',
      label: 'Band 3',
      badge: '3',
      order: 3,
      selectable: true,
      hitArea: AlgorithmControllerCanvasCircleHitArea(
        x: 0.5,
        y: 0.5,
        radius: 0.08,
      ),
    );

    test('paints lowest-order hit last when idle and raises selected < focused < dragging', () {
      const targets = [t3, t1, t2];
      expect(orderCanvasTargetsForPaint(targets).map((t) => t.id), [
        'b3',
        'b2',
        'b1',
      ]);
      expect(
        orderCanvasTargetsForPaint(
          targets,
          selectedTargetId: 'b2',
        ).map((t) => t.id),
        ['b3', 'b1', 'b2'],
      );
      expect(
        orderCanvasTargetsForPaint(
          targets,
          selectedTargetId: 'b2',
          focusedTargetId: 'b3',
        ).map((t) => t.id),
        ['b1', 'b2', 'b3'],
      );
      expect(
        orderCanvasTargetsForPaint(
          targets,
          selectedTargetId: 'b2',
          focusedTargetId: 'b3',
          activeDragTargetId: 'b1',
        ).map((t) => t.id),
        ['b2', 'b3', 'b1'],
      );
      expect(
        orderCanvasTargetsForPaint(
          targets,
          selectedTargetId: 'b3',
          focusedTargetId: 'b2',
          promoteActiveTargets: false,
        ).map((t) => t.id),
        ['b3', 'b2', 'b1'],
      );
    });

    test(
      'dims siblings only during active drag when opt-in dimming is enabled',
      () {
        expect(
          resolveCanvasTargetVisualEmphasis(
            t2,
            selectedTargetId: 'b1',
            focusedTargetId: 'b1',
            activeDragTargetId: null,
            dimOtherTargetsOnDrag: true,
          ),
          CanvasTargetVisualEmphasis.normal,
        );
        expect(
          resolveCanvasTargetVisualEmphasis(
            t2,
            selectedTargetId: 'b1',
            focusedTargetId: 'b1',
            activeDragTargetId: 'b1',
            dimOtherTargetsOnDrag: true,
          ),
          CanvasTargetVisualEmphasis.dimmed,
        );
        expect(
          resolveCanvasTargetVisualEmphasis(
            t1,
            selectedTargetId: 'b1',
            focusedTargetId: 'b1',
            activeDragTargetId: 'b1',
            dimOtherTargetsOnDrag: true,
          ),
          CanvasTargetVisualEmphasis.dragging,
        );
        expect(
          resolveCanvasTargetVisualEmphasis(
            t2,
            selectedTargetId: 'b1',
            focusedTargetId: 'b1',
            activeDragTargetId: 'b1',
            dimOtherTargetsOnDrag: false,
          ),
          CanvasTargetVisualEmphasis.normal,
        );
      },
    );
  });

  _registerChoiceRailResolverTests();
  _registerPlotFrameLayoutTests();
  _registerSelectionSliderResolverTests();
}

Slot _syntheticSlot({
  int xValue = 50,
  int yValue = 0,
  int qValue = 50,
  bool xDisabled = false,
  int yMin = -100,
  int yMax = 100,
  int qIoFlags = 0,
}) {
  return Slot(
    algorithm: Algorithm(algorithmIndex: 1, guid: 'test', name: 'Synthetic'),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(algorithmIndex: 1, pages: const []),
    parameters: [
      ParameterInfo(
        algorithmIndex: 1,
        parameterNumber: 1,
        min: 0,
        max: 100,
        defaultValue: 50,
        unit: 0,
        name: 'X',
        powerOfTen: 0,
      ),
      ParameterInfo(
        algorithmIndex: 1,
        parameterNumber: 2,
        min: yMin,
        max: yMax,
        defaultValue: 0,
        unit: 0,
        name: 'Y',
        powerOfTen: 0,
      ),
      ParameterInfo(
        algorithmIndex: 1,
        parameterNumber: 3,
        min: 0,
        max: 100,
        defaultValue: 50,
        unit: 0,
        name: 'Q',
        powerOfTen: 0,
        ioFlags: qIoFlags,
      ),
    ],
    values: [
      ParameterValue(
        algorithmIndex: 1,
        parameterNumber: 1,
        value: xValue,
        isDisabled: xDisabled,
      ),
      ParameterValue(algorithmIndex: 1, parameterNumber: 2, value: yValue),
      ParameterValue(algorithmIndex: 1, parameterNumber: 3, value: qValue),
    ],
    enums: [
      ParameterEnumStrings(
        algorithmIndex: 1,
        parameterNumber: 1,
        values: const [],
      ),
      ParameterEnumStrings(
        algorithmIndex: 1,
        parameterNumber: 2,
        values: const [],
      ),
      ParameterEnumStrings(
        algorithmIndex: 1,
        parameterNumber: 3,
        values: const [],
      ),
    ],
    mappings: [Mapping.filler(), Mapping.filler(), Mapping.filler()],
    valueStrings: [
      ParameterValueString(algorithmIndex: 1, parameterNumber: 1, value: ''),
      ParameterValueString(algorithmIndex: 1, parameterNumber: 2, value: ''),
      ParameterValueString(algorithmIndex: 1, parameterNumber: 3, value: ''),
    ],
  );
}

void _registerChoiceRailResolverTests() {
  const eqRail = AlgorithmControllerCanvasChoiceRail(
    label: 'Type',
    families: [
      AlgorithmControllerCanvasChoiceFamily(
        label: 'Low cut',
        tone: AlgorithmControllerCanvasChoiceFamilyTone.lowCut,
        options: [
          AlgorithmControllerCanvasChoiceOption(
            id: 'hp1',
            label: 'High pass · 1st order',
            matchLabel: 'High pass (1st)',
            glyph: AlgorithmControllerCanvasChoiceGlyph.highPass1st,
            orderBadge: '1',
          ),
          AlgorithmControllerCanvasChoiceOption(
            id: 'hp2',
            label: 'High pass · 2nd order',
            matchLabel: 'High pass (2nd)',
            glyph: AlgorithmControllerCanvasChoiceGlyph.highPass2nd,
            orderBadge: '2',
          ),
        ],
      ),
      AlgorithmControllerCanvasChoiceFamily(
        label: 'Shape',
        tone: AlgorithmControllerCanvasChoiceFamilyTone.shape,
        options: [
          AlgorithmControllerCanvasChoiceOption(
            id: 'ls',
            label: 'Low shelf',
            matchLabel: 'Low shelf',
            glyph: AlgorithmControllerCanvasChoiceGlyph.lowShelf,
          ),
          AlgorithmControllerCanvasChoiceOption(
            id: 'pk',
            label: 'Peak',
            matchLabel: 'Peak',
            glyph: AlgorithmControllerCanvasChoiceGlyph.peak,
          ),
          AlgorithmControllerCanvasChoiceOption(
            id: 'hs',
            label: 'High shelf',
            matchLabel: 'High shelf',
            glyph: AlgorithmControllerCanvasChoiceGlyph.highShelf,
          ),
        ],
      ),
      AlgorithmControllerCanvasChoiceFamily(
        label: 'High cut',
        tone: AlgorithmControllerCanvasChoiceFamilyTone.highCut,
        options: [
          AlgorithmControllerCanvasChoiceOption(
            id: 'lp1',
            label: 'Low pass · 1st order',
            matchLabel: 'Low pass (1st)',
            glyph: AlgorithmControllerCanvasChoiceGlyph.lowPass1st,
            orderBadge: '1',
          ),
          AlgorithmControllerCanvasChoiceOption(
            id: 'lp2',
            label: 'Low pass · 2nd order',
            matchLabel: 'Low pass (2nd)',
            glyph: AlgorithmControllerCanvasChoiceGlyph.lowPass2nd,
            orderBadge: '2',
          ),
        ],
      ),
    ],
  );

  Slot enumSlot({
    required List<String> enums,
    int min = 0,
    int? max,
    int value = 0,
    bool disabled = false,
    int ioFlags = 0,
  }) {
    final effectiveMax = max ?? (enums.isEmpty ? 0 : enums.length - 1);
    return Slot(
      algorithm: Algorithm(algorithmIndex: 1, guid: 'eqpa', name: 'EQ'),
      routing: RoutingInfo.filler(),
      pages: ParameterPages(algorithmIndex: 1, pages: const []),
      parameters: [
        ParameterInfo(
          algorithmIndex: 1,
          parameterNumber: 6,
          min: min,
          max: effectiveMax,
          defaultValue: value,
          unit: 1,
          name: '1:1:Type',
          powerOfTen: 0,
          ioFlags: ioFlags,
        ),
      ],
      values: [
        ParameterValue(
          algorithmIndex: 1,
          parameterNumber: 6,
          value: value,
          isDisabled: disabled,
        ),
      ],
      enums: [
        ParameterEnumStrings(
          algorithmIndex: 1,
          parameterNumber: 6,
          values: enums,
        ),
      ],
      mappings: [Mapping.filler()],
      valueStrings: [
        ParameterValueString(algorithmIndex: 1, parameterNumber: 6, value: ''),
      ],
    );
  }

  group('canvas choice rail descriptor resolver', () {
    test('maps canonical eqpa enum labels to true enum values, never button indices', () {
      final slot = enumSlot(
        enums: const [
          'Low pass (1st)',
          'High pass (1st)',
          'Low pass (2nd)',
          'High pass (2nd)',
          'Low shelf',
          'High shelf',
          'Peak',
        ],
        value: 6,
      );
      final resolved = resolveCanvasChoiceRailState(
        rail: eqRail,
        slot: slot,
        parameterNumber: 6,
      );
      expect(resolved.parameterWritable, isTrue);
      expect(resolved.currentValue, 6);
      expect(resolved.currentDisplayLabel, 'Peak');
      expect(resolved.optionsById['hp1']!.resolvedEnumValue, 1);
      expect(resolved.optionsById['hp2']!.resolvedEnumValue, 3);
      expect(resolved.optionsById['ls']!.resolvedEnumValue, 4);
      expect(resolved.optionsById['pk']!.resolvedEnumValue, 6);
      expect(resolved.optionsById['hs']!.resolvedEnumValue, 5);
      expect(resolved.optionsById['lp1']!.resolvedEnumValue, 0);
      expect(resolved.optionsById['lp2']!.resolvedEnumValue, 2);
      expect(resolved.optionsById['pk']!.isSelected, isTrue);
      expect(resolved.optionsById['ls']!.isSelected, isFalse);
    });

    test('handles reordered, sparse, out-of-range, ambiguous, disabled, and I/O descriptors honestly', () {
      // Sparse + reordered + duplicate ('Peak' appears twice -> ambiguous)
      final sparseSlot = enumSlot(
        enums: const [
          'Peak',
          'Low shelf',
          '',
          'High pass (1st)',
          'Peak',
          'High shelf',
        ],
        min: 0,
        max: 4, // Excludes index 5 ('High shelf')
        value: 1,
      );
      final resolved = resolveCanvasChoiceRailState(
        rail: eqRail,
        slot: sparseSlot,
        parameterNumber: 6,
      );
      expect(resolved.parameterWritable, isTrue);
      expect(resolved.optionsById['ls']!.resolvedEnumValue, 1);
      expect(resolved.optionsById['ls']!.isSelected, isTrue);
      expect(resolved.optionsById['hp1']!.resolvedEnumValue, 3);
      // Duplicate 'Peak' is rejected as ambiguous.
      expect(resolved.optionsById['pk']!.resolvedEnumValue, isNull);
      expect(resolved.optionsById['pk']!.isAmbiguous, isTrue);
      expect(resolved.optionsById['pk']!.isSupported, isFalse);
      // Out-of-range 'High shelf' and missing pass filters resolve to null.
      expect(resolved.optionsById['hs']!.resolvedEnumValue, isNull);
      expect(resolved.optionsById['hp2']!.resolvedEnumValue, isNull);
      expect(resolved.optionsById['lp1']!.resolvedEnumValue, isNull);
      expect(resolved.optionsById['lp2']!.resolvedEnumValue, isNull);

      // Disabled / I/O / constant range are non-writable.
      final disabledRes = resolveCanvasChoiceRailState(
        rail: eqRail,
        slot: enumSlot(enums: const ['Low shelf', 'Peak'], disabled: true),
        parameterNumber: 6,
      );
      expect(disabledRes.parameterWritable, isFalse);

      final ioRes = resolveCanvasChoiceRailState(
        rail: eqRail,
        slot: enumSlot(enums: const ['Low shelf', 'Peak'], ioFlags: 1),
        parameterNumber: 6,
      );
      expect(ioRes.parameterWritable, isFalse);
      expect(ioRes.optionsById['pk']!.isSupported, isFalse);

      final constantRes = resolveCanvasChoiceRailState(
        rail: eqRail,
        slot: enumSlot(enums: const ['Peak'], min: 0, max: 0),
        parameterNumber: 6,
      );
      expect(constantRes.parameterWritable, isFalse);
    });
  });
}

void _registerPlotFrameLayoutTests() {
  const eqPlotFrame = AlgorithmControllerCanvasPlotFrame(
    style: AlgorithmControllerCanvasPlotStyle.scientific,
    xTicks: [
      AlgorithmControllerCanvasAxisTick(
        position: 0.04,
        label: '0%',
        priority: 0,
      ),
      AlgorithmControllerCanvasAxisTick(
        position: 0.27,
        label: '25%',
        priority: 2,
      ),
      AlgorithmControllerCanvasAxisTick(
        position: 0.50,
        label: '50%',
        priority: 1,
      ),
      AlgorithmControllerCanvasAxisTick(
        position: 0.73,
        label: '75%',
        priority: 2,
      ),
      AlgorithmControllerCanvasAxisTick(
        position: 0.96,
        label: '100%',
        priority: 0,
      ),
    ],
    yTicks: [
      AlgorithmControllerCanvasAxisTick(
        position: 0.5 - 12.0 / 36.0,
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
        position: 0.5 + 12.0 / 36.0,
        label: '-12 dB',
        priority: 0,
      ),
    ],
  );

  group('scientific plot frame layout resolver', () {
    test('aligns gridlines and labels to exact plotRect transforms with zero overlap and deterministic collision thinning', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      final textTheme = ThemeData.dark(useMaterial3: true).textTheme;

      // Wide 1x: all 5 X labels and all 3 signed dB labels visible and exact.
      final wide = resolvePlotFrameLayout(
        plotFrame: eqPlotFrame,
        maxWidth: 656,
        aspectRatio: 3.0,
        textTheme: textTheme,
        textScaler: TextScaler.noScaling,
        textDirection: TextDirection.ltr,
      );
      expect(wide.xTicks.every((t) => t.labelVisible), isTrue);
      expect(wide.yTicks.every((t) => t.labelVisible), isTrue);
      for (final t in wide.xTicks) {
        expect(
          t.gridCoordinate,
          closeTo(
            wide.plotRect.left + t.tick.position * wide.plotRect.width,
            1e-6,
          ),
        );
        expect(
          t.labelRect.left,
          greaterThanOrEqualTo(wide.plotRect.left - 0.5),
        );
        expect(t.labelRect.right, lessThanOrEqualTo(wide.plotRect.right + 0.5));
      }
      for (final t in wide.yTicks) {
        expect(
          t.gridCoordinate,
          closeTo(
            wide.plotRect.top + t.tick.position * wide.plotRect.height,
            1e-6,
          ),
        );
        expect(
          (t.labelRect.center.dy - t.gridCoordinate).abs(),
          lessThanOrEqualTo(1.0),
        );
        expect(t.labelRect.left, greaterThanOrEqualTo(0.0));
        expect(t.labelRect.right, lessThanOrEqualTo(wide.plotRect.left));
      }

      // Narrow 2x: endpoints 0% and 100% + signed dB bounds stay visible;
      // colliding interior X labels thin while ALL 5 grid coordinates stay fixed.
      final narrow2x = resolvePlotFrameLayout(
        plotFrame: eqPlotFrame,
        maxWidth: 260,
        aspectRatio: 3.0,
        textTheme: textTheme,
        textScaler: const TextScaler.linear(2.0),
        textDirection: TextDirection.ltr,
      );
      expect(narrow2x.xTicks.first.labelVisible, isTrue);
      expect(narrow2x.xTicks.last.labelVisible, isTrue);
      expect(narrow2x.yTicks.every((t) => t.labelVisible), isTrue);
      for (final t in narrow2x.xTicks) {
        expect(
          t.gridCoordinate,
          closeTo(
            narrow2x.plotRect.left + t.tick.position * narrow2x.plotRect.width,
            1e-6,
          ),
        );
      }

      // Verify zero overlap among visible X labels and among visible Y labels.
      final visibleX = narrow2x.xTicks.where((t) => t.labelVisible).toList();
      for (var i = 1; i < visibleX.length; i++) {
        expect(
          visibleX[i].labelRect.left,
          greaterThanOrEqualTo(visibleX[i - 1].labelRect.right),
        );
      }
      final visibleY = narrow2x.yTicks.where((t) => t.labelVisible).toList();
      for (var i = 1; i < visibleY.length; i++) {
        expect(
          visibleY[i].labelRect.top,
          greaterThanOrEqualTo(visibleY[i - 1].labelRect.bottom),
        );
      }

      // Widening restores all 5 X labels cleanly.
      final restored = resolvePlotFrameLayout(
        plotFrame: eqPlotFrame,
        maxWidth: 656,
        aspectRatio: 3.0,
        textTheme: textTheme,
        textScaler: const TextScaler.linear(2.0),
        textDirection: TextDirection.ltr,
      );
      expect(restored.xTicks.first.labelVisible, isTrue);
      expect(restored.xTicks[2].labelVisible, isTrue);
      expect(restored.xTicks.last.labelVisible, isTrue);
      expect(restored.plotRect.width, greaterThan(narrow2x.plotRect.width));
    });
  });
}

void _registerSelectionSliderResolverTests() {
  const qSlider = AlgorithmControllerCanvasSelectionSlider(
    label: 'Q',
    idleHint: 'Select band',
    unavailableLabel: 'N/A',
  );

  Slot makeQSlot({
    int qValue = 48,
    int qMin = 0,
    int qMax = 127,
    int qDefault = 48,
    bool qDisabled = false,
    int qIoFlags = 0,
    String qDisplay = '0.71',
    int typeValue = 6,
  }) {
    return Slot(
      algorithm: Algorithm(algorithmIndex: 1, guid: 'eqpa', name: 'EQ'),
      routing: RoutingInfo.filler(),
      pages: ParameterPages(algorithmIndex: 1, pages: const []),
      parameters: [
        ParameterInfo(
          algorithmIndex: 1,
          parameterNumber: 6,
          min: 0,
          max: 6,
          defaultValue: 6,
          unit: 1,
          name: '1:1:Type',
          powerOfTen: 0,
          ioFlags: 0,
        ),
        ParameterInfo(
          algorithmIndex: 1,
          parameterNumber: 8,
          min: qMin,
          max: qMax,
          defaultValue: qDefault,
          unit: 16,
          name: '1:1:Q',
          powerOfTen: 0,
          ioFlags: qIoFlags,
        ),
      ],
      values: [
        ParameterValue(algorithmIndex: 1, parameterNumber: 6, value: typeValue),
        ParameterValue(
          algorithmIndex: 1,
          parameterNumber: 8,
          value: qValue,
          isDisabled: qDisabled,
        ),
      ],
      enums: [
        ParameterEnumStrings(
          algorithmIndex: 1,
          parameterNumber: 6,
          values: const [
            'Low pass (1st)',
            'High pass (1st)',
            'Low pass (2nd)',
            'High pass (2nd)',
            'Low shelf',
            'High shelf',
            'Peak',
          ],
        ),
        ParameterEnumStrings(
          algorithmIndex: 1,
          parameterNumber: 8,
          values: const [],
        ),
      ],
      mappings: [Mapping.filler(), Mapping.filler()],
      valueStrings: [
        ParameterValueString(algorithmIndex: 1, parameterNumber: 6, value: ''),
        ParameterValueString(
          algorithmIndex: 1,
          parameterNumber: 8,
          value: qDisplay,
        ),
      ],
    );
  }

  group('canvas selection slider resolver', () {
    test('reports idle, notApplicable, unavailable, and live available states truthfully', () {
      const peakTarget = AlgorithmControllerCanvasTarget(
        id: 'eq-ch1-band1',
        label: 'Channel 1 · Band 1',
        badge: '1',
        detailParameterNumber: 6,
        hitArea: AlgorithmControllerCanvasCircleHitArea(
          x: 0.5,
          y: 0.5,
          radius: 0.072,
        ),
        selectable: true,
        selectionSlider: AlgorithmControllerCanvasTargetSliderBinding(
          parameterNumber: 8,
          step: 1,
        ),
      );
      const shelfTarget = AlgorithmControllerCanvasTarget(
        id: 'eq-ch1-band2',
        label: 'Channel 1 · Band 2',
        badge: '2',
        detailParameterNumber: 6,
        hitArea: AlgorithmControllerCanvasCircleHitArea(
          x: 0.3,
          y: 0.5,
          radius: 0.072,
        ),
        selectable: true,
      );

      // 1) Idle (no selection) -> never defaults to Band 1.
      final idle = resolveCanvasSelectionSliderState(
        slider: qSlider,
        slot: makeQSlot(),
        target: null,
        sessionLive: true,
        isDraggingCanvas: false,
      );
      expect(idle.availability, CanvasSelectionSliderAvailability.idle);
      expect(idle.isInteractive, isFalse);
      expect(idle.parameterNumber, isNull);
      expect(idle.bandSubtitle, 'Select band');
      expect(idle.displayValue, '—');

      // 2) Not applicable (Low shelf) -> N/A with truthful tooltip.
      final shelf = resolveCanvasSelectionSliderState(
        slider: qSlider,
        slot: makeQSlot(typeValue: 4),
        target: shelfTarget,
        sessionLive: true,
        isDraggingCanvas: false,
      );
      expect(
        shelf.availability,
        CanvasSelectionSliderAvailability.notApplicable,
      );
      expect(shelf.isInteractive, isFalse);
      expect(shelf.bandSubtitle, 'Band 2');
      expect(shelf.displayValue, 'N/A');
      expect(shelf.tooltipMessage, contains('Low shelf'));

      // 3) Disabled / I/O / constant descriptor -> unavailable & inactive.
      for (final badSlot in [
        makeQSlot(qDisabled: true),
        makeQSlot(qIoFlags: 1),
        makeQSlot(qMin: 48, qMax: 48),
      ]) {
        final unavailable = resolveCanvasSelectionSliderState(
          slider: qSlider,
          slot: badSlot,
          target: peakTarget,
          sessionLive: true,
          isDraggingCanvas: false,
        );
        expect(
          unavailable.availability,
          CanvasSelectionSliderAvailability.unavailable,
        );
        expect(unavailable.isInteractive, isFalse);
        expect(unavailable.displayValue, '—');
      }

      // 4) Available Peak -> exact bounds, trusted display string, and raw fallback when untrusted.
      final live = resolveCanvasSelectionSliderState(
        slider: qSlider,
        slot: makeQSlot(qMin: 10, qMax: 90, qValue: 48, qDisplay: '0.71'),
        target: peakTarget,
        sessionLive: true,
        isDraggingCanvas: false,
        wheelShortcutEligible: true,
      );
      expect(live.availability, CanvasSelectionSliderAvailability.available);
      expect(live.isInteractive, isTrue);
      expect(live.minimum, 10);
      expect(live.maximum, 90);
      expect(live.currentValue, 48);
      expect(live.bandSubtitle, 'Band 1');
      expect(live.displayValue, '0.71');
      expect(live.semanticLabel, 'Channel 1 · Band 1 Q');
      expect(live.tooltipMessage, contains('Scroll wheel over badge 1'));

      final raw = resolveCanvasSelectionSliderState(
        slider: qSlider,
        slot: makeQSlot(qValue: 64, qDisplay: '0.71'),
        target: peakTarget,
        sessionLive: true,
        isDraggingCanvas: false,
        allowDeviceDisplayString: false,
      );
      expect(raw.displayValue, '64 (raw)');

      // 5) Disconnected session or active canvas drag disables interactivity without losing truthful value.
      final duringDrag = resolveCanvasSelectionSliderState(
        slider: qSlider,
        slot: makeQSlot(qValue: 48, qDisplay: '0.71'),
        target: peakTarget,
        sessionLive: true,
        isDraggingCanvas: true,
      );
      expect(duringDrag.isInteractive, isFalse);
      expect(duringDrag.displayValue, '0.71');
    });
  });
}
