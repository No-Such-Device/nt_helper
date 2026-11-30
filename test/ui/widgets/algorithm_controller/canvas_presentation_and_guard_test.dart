import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockMidiManager extends Mock implements IDistingMidiManager {}

typedef _RecordedWrite = ({
  int algorithmIndex,
  int parameterNumber,
  int value,
  bool changing,
});

const _twoCanvasOptInSource = r'''
return {
  version = 1,
  title = "Opt-In Presentation Host",
  root = ui.column {
    gap = 12,
    padding = 16,
    children = {
      ui.canvas {
        semantics_label = "Primary badge surface",
        aspect_ratio = 3,
        drag_threshold = 4,
        cycle_overlapping_selection = true,
        dim_other_targets_on_drag = true,
        show_readout = true,
        idle_readout = "Channel 1 · Select or drag a band",
        shapes = {
          ui.rect {
            x = 0,
            y = 0,
            width = 1,
            height = 1,
            fill = "surface_container_highest"
          }
        },
        targets = {
          {
            id = "ch1-b1",
            label = "Channel 1 · Band 1",
            badge = "1",
            detail_parameter = 1,
            guard_parameters = { 1 },
            shape = "circle",
            x = 0.25,
            y = 0.5,
            radius = 0.14,
            selectable = true,
            order = 1,
            x_axis = { parameter = 2, from = 0.05, to = 0.95, step = 1 },
            y_axis = { parameter = 3, from = 0.1, to = 0.9, step = 1, invert = true },
            wheel = { parameter = 4, step = 1 }
          },
          {
            id = "ch1-b2",
            label = "Channel 1 · Band 2",
            badge = "2",
            detail_parameter = 1,
            guard_parameters = { 1 },
            shape = "circle",
            x = 0.75,
            y = 0.5,
            radius = 0.14,
            selectable = true,
            order = 2,
            x_axis = { parameter = 5, from = 0.05, to = 0.95, step = 1 },
            y_axis = { parameter = 6, from = 0.1, to = 0.9, step = 1, invert = true },
            wheel = { parameter = 7, step = 1 }
          }
        }
      },
      ui.canvas {
        semantics_label = "Secondary badge surface",
        aspect_ratio = 3,
        drag_threshold = 4,
        cycle_overlapping_selection = true,
        dim_other_targets_on_drag = true,
        show_readout = true,
        idle_readout = "Channel 2 · Select or drag a band",
        shapes = {
          ui.rect {
            x = 0,
            y = 0,
            width = 1,
            height = 1,
            fill = "surface_container_highest"
          }
        },
        targets = {
          {
            id = "ch2-b1",
            label = "Channel 2 · Band 1",
            badge = "1",
            detail_parameter = 1,
            guard_parameters = { 1 },
            shape = "circle",
            x = 0.5,
            y = 0.5,
            radius = 0.14,
            selectable = true,
            order = 1,
            x_axis = { parameter = 5, from = 0.05, to = 0.95, step = 1 }
          }
        }
      }
    }
  }
}
''';

const _overlapBadgeSource = r'''
return {
  version = 1,
  title = "Overlap Badge Surface",
  root = ui.column {
    gap = 12,
    padding = 16,
    children = {
      ui.canvas {
        semantics_label = "Coincident badge stack",
        aspect_ratio = 3,
        drag_threshold = 6,
        cycle_overlapping_selection = true,
        dim_other_targets_on_drag = true,
        show_readout = true,
        idle_readout = "Select a band",
        shapes = {
          ui.rect {
            x = 0,
            y = 0,
            width = 1,
            height = 1,
            fill = "surface_container_highest"
          }
        },
        targets = {
          {
            id = "b2",
            label = "Channel 1 · Band 2",
            badge = "2",
            detail_parameter = 1,
            guard_parameters = { 1 },
            shape = "circle",
            x = 0.5,
            y = 0.5,
            radius = 0.16,
            selectable = true,
            order = 2,
            x_axis = { parameter = 5, from = 0.05, to = 0.95, step = 1 }
          },
          {
            id = "b1",
            label = "Channel 1 · Band 1",
            badge = "1",
            detail_parameter = 1,
            guard_parameters = { 1 },
            shape = "circle",
            x = 0.5,
            y = 0.5,
            radius = 0.16,
            selectable = true,
            order = 1,
            x_axis = { parameter = 2, from = 0.05, to = 0.95, step = 1 }
          }
        }
      }
    }
  }
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockDistingCubit cubit;
  late List<_RecordedWrite> writes;
  late StreamController<DistingState> stateStream;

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

  testWidgets(
    'guard_parameters cancels active drag immediately on live Type change in unchanged axis class with zero stale settle and preserves stable ID focus',
    (tester) async {
      final events = <AlgorithmControllerCanvasInteractionEvent>[];
      final manager = _MockMidiManager();
      final initialSlot = _guardSlot(typeValue: 4); // Low shelf
      final initialState = _synchronizedState(manager, initialSlot);
      when(() => cubit.state).thenReturn(initialState);

      await tester.binding.setSurfaceSize(const Size(900, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _Harness(
          cubit: cubit,
          slot: initialSlot,
          source: _twoCanvasOptInSource,
          onCanvasInteraction: events.add,
        ),
      );
      await tester.pumpAndSettle();

      final firstSurface = find
          .byKey(const ValueKey('algorithm-controller-canvas-surface'))
          .first;
      final rect = tester.getRect(firstSurface);
      final band1Pos = Offset(
        rect.left + rect.width * 0.25,
        rect.top + rect.height * 0.5,
      );

      final drag = await tester.startGesture(
        band1Pos,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(
        Offset(rect.left + rect.width * 0.45, rect.top + rect.height * 0.35),
      );
      await tester.pump();

      expect(writes, isNotEmpty);
      expect(
        events.any(
          (e) =>
              e.type == AlgorithmControllerCanvasInteractionEventType.dragStart,
        ),
        isTrue,
      );
      writes.clear();
      events.clear();

      // Live slot Type changes from Low shelf (4) -> High shelf (5) on the SAME slot identity:
      // shape, xAxis, yAxis, and wheel are completely identical!
      final updatedSlot = _withParamValue(initialSlot, 1, 5);
      final updatedState = _synchronizedState(manager, updatedSlot);
      when(() => cubit.state).thenReturn(updatedState);
      stateStream.add(updatedState);
      await tester.pump();

      // Must cancel immediately with bindingChanged and emit ZERO stale settle writes.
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

      // Subsequent late move and release must emit zero writes.
      await drag.moveTo(
        Offset(rect.left + rect.width * 0.65, rect.top + rect.height * 0.25),
      );
      await drag.up();
      await tester.pump();
      expect(writes, isEmpty);

      // Rebuild with updated slot: stable target ID 'ch1-b1' stays valid and focusable.
      await tester.pumpWidget(
        _Harness(
          cubit: cubit,
          slot: updatedSlot,
          source: _twoCanvasOptInSource,
          onCanvasInteraction: events.add,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('algorithm-controller-canvas-target:ch1-b1')),
        findsOneWidget,
      );
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'algorithm-controller-canvas-target:ch1-b1',
      );
      expect(find.textContaining('High shelf'), findsOneWidget);
    },
  );

  testWidgets(
    'overlap same-spot proximity cycles, adjacent click >5px resets repeat, and keyboard-focused hit owns drag',
    (tester) async {
      final events = <AlgorithmControllerCanvasInteractionEvent>[];
      await tester.binding.setSurfaceSize(const Size(900, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _Harness(
          cubit: cubit,
          slot: _guardSlot(),
          source: _overlapBadgeSource,
          onCanvasInteraction: events.add,
        ),
      );
      await tester.pumpAndSettle();

      final surface = find.byKey(
        const ValueKey('algorithm-controller-canvas-surface'),
      );
      final rect = tester.getRect(surface);
      final center = rect.center;

      // First click confirms frontmost target b1 (order 1) with zero writes.
      await _mouseClick(tester, center);
      expect(writes, isEmpty);
      expect(events.last.targetId, 'b1');

      // Repeat within 5px cycles b1 -> b2.
      await _mouseClick(tester, center + const Offset(3, 2));
      expect(writes, isEmpty);
      expect(events.last.targetId, 'b2');

      // Distinct spot >5px away (still inside both badges) resets repeat and confirms current front hit b2.
      final offsetSpot = center + const Offset(12, 0);
      await _mouseClick(tester, offsetSpot);
      expect(writes, isEmpty);
      expect(events.last.targetId, 'b2');

      // Second click at that new spot cycles b2 -> b1.
      await _mouseClick(tester, offsetSpot);
      expect(writes, isEmpty);
      expect(events.last.targetId, 'b1');

      // Move keyboard focus via Tab from b1 -> b2 (b1 stays selected, b2 is now focused).
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'algorithm-controller-canvas-target:b2',
      );

      // Drag from coincident center must be owned by keyboard-focused b2 (parameter 5), not b1 (parameter 2).
      events.clear();
      final drag = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset(rect.left + rect.width * 0.75, center.dy));
      await drag.up();
      await tester.pump();

      expect(writes, isNotEmpty);
      expect(writes.every((w) => w.parameterNumber == 5), isTrue);
      expect(events.map((e) => (e.type, e.targetId)), [
        (AlgorithmControllerCanvasInteractionEventType.dragStart, 'b2'),
        (AlgorithmControllerCanvasInteractionEventType.dragUpdate, 'b2'),
        (AlgorithmControllerCanvasInteractionEventType.dragEnd, 'b2'),
      ]);
    },
  );

  testWidgets(
    'drag dims only sibling badges on its own canvas and restores immediately on release and cancel without readback',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final repaintKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: repaintKey,
          child: _Harness(
            cubit: cubit,
            slot: _guardSlot(),
            source: _twoCanvasOptInSource,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaces = find.byKey(
        const ValueKey('algorithm-controller-canvas-surface'),
      );
      expect(surfaces, findsNWidgets(2));
      final ch1Rect = tester.getRect(surfaces.at(0));
      final ch2Rect = tester.getRect(surfaces.at(1));

      // Sample border pixels of Channel 1 Band 2 (x=0.75) and Channel 2 Band 1 (x=0.5).
      final ch1Band1 = Offset(
        ch1Rect.left + ch1Rect.width * 0.25,
        ch1Rect.top + ch1Rect.height * 0.5,
      );
      final ch1Band2Edge = Offset(
        ch1Rect.left + ch1Rect.width * 0.75 + 24,
        ch1Rect.top + ch1Rect.height * 0.5,
      );
      final ch2Band1Edge = Offset(
        ch2Rect.left + ch2Rect.width * 0.5 + 24,
        ch2Rect.top + ch2Rect.height * 0.5,
      );

      // Click selection alone must NOT dim ch1 Band 2.
      final beforeClick = await _captureRgba(tester, repaintKey);
      await _mouseClick(tester, ch1Band1);
      final afterClick = await _captureRgba(tester, repaintKey);
      expect(
        _regionSignature(afterClick, ch1Band2Edge, 14),
        _regionSignature(beforeClick, ch1Band2Edge, 14),
        reason: 'click selection must not dim sibling badge',
      );

      // Drag ch1 Band 1 -> ch1 Band 2 dims, ch2 Band 1 stays unchanged.
      final drag = await tester.startGesture(
        ch1Band1,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(24, 0));
      await tester.pump();

      final duringDrag = await _captureRgba(tester, repaintKey);
      expect(
        _regionSignature(duringDrag, ch1Band2Edge, 14),
        isNot(_regionSignature(beforeClick, ch1Band2Edge, 14)),
        reason: 'sibling badge on dragged canvas must dim during drag',
      );
      expect(
        _regionSignature(duringDrag, ch2Band1Edge, 14),
        _regionSignature(beforeClick, ch2Band1Edge, 14),
        reason: 'second canvas badge must not dim when first canvas drags',
      );

      // Release without any Slot readback -> sibling restores immediately!
      await drag.up();
      await tester.pump();
      final afterRelease = await _captureRgba(tester, repaintKey);
      expect(
        _regionSignature(afterRelease, ch1Band2Edge, 14),
        _regionSignature(beforeClick, ch1Band2Edge, 14),
        reason: 'dimming must restore immediately on release without readback',
      );

      // Start second drag and cancel with pointer-cancel -> restores immediately!
      final drag2 = await tester.startGesture(
        ch1Band1,
        kind: PointerDeviceKind.mouse,
      );
      await drag2.moveBy(const Offset(24, 0));
      await tester.pump();
      final duringDrag2 = await _captureRgba(tester, repaintKey);
      expect(
        _regionSignature(duringDrag2, ch1Band2Edge, 14),
        isNot(_regionSignature(beforeClick, ch1Band2Edge, 14)),
      );
      await drag2.cancel();
      await tester.pump();
      final afterCancel = await _captureRgba(tester, repaintKey);
      expect(
        _regionSignature(afterCancel, ch1Band2Edge, 14),
        _regionSignature(beforeClick, ch1Band2Edge, 14),
        reason: 'dimming must restore immediately on pointer cancel without readback',
      );
    },
  );

  testWidgets(
    'readout updates immediately on select, shows Editing during drag and neutral after release or wheel, follows Cubit updates without claiming Synced or Adjusted, and keeps stable height at narrow, wide, and 2x text scale',
    (tester) async {
      for (final config in const [
        (size: Size(360, 720), scale: 1.0, label: 'narrow-1x'),
        (size: Size(900, 720), scale: 1.0, label: 'wide-1x'),
        (size: Size(360, 820), scale: 2.0, label: 'narrow-2x'),
      ]) {
        writes.clear();
        await tester.binding.setSurfaceSize(config.size);

        final manager = _MockMidiManager();
        var currentState = _synchronizedState(
          manager,
          _guardSlot(typeValue: 6, freq: 50, gain: 0, q: 48),
        );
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
          slots[idx] = _withParamValue(slots[idx], p, v);
          currentState = currentState.copyWith(slots: slots);
          stateStream.add(currentState);
        });

        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: config.size,
              textScaler: TextScaler.linear(config.scale),
            ),
            child: _LiveHarness(
              key: ValueKey('readout:${config.label}'),
              cubit: cubit,
              slotIndex: 2,
              source: _twoCanvasOptInSource,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final readoutFinder = find
            .byKey(const ValueKey('algorithm-controller-canvas-readout'))
            .first;
        final surfaceFinder = find
            .byKey(const ValueKey('algorithm-controller-canvas-surface'))
            .first;

        final idleHeight = tester.getSize(readoutFinder).height;
        final idleSurfaceTop = tester.getTopLeft(surfaceFinder).dy;
        expect(
          find.text('Channel 1 · Select or drag a band'),
          findsOneWidget,
          reason: config.label,
        );

        final rect = tester.getRect(surfaceFinder);
        final band1 = Offset(
          rect.left + rect.width * 0.25,
          rect.top + rect.height * 0.5,
        );
        final band2 = Offset(
          rect.left + rect.width * 0.75,
          rect.top + rect.height * 0.5,
        );

        // Select band 1 -> neutral readout (no false Synced), zero height/position jump.
        await _mouseClick(tester, band1);
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);
        expect(
          find.textContaining('Channel 1 · Band 1 · Peak'),
          findsOneWidget,
        );
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Editing'), findsNothing);
        expect(find.text('Unconfirmed'), findsNothing);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:ch1-b1',
        );

        // Drag Band 1 -> Editing during gesture, neutral after release, zero layout jump.
        final drag = await tester.startGesture(
          band1,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(band1 + const Offset(40, 0));
        await tester.pump();
        expect(find.text('Editing'), findsOneWidget);
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Unconfirmed'), findsNothing);
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);

        await drag.up();
        await tester.pump();
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Editing'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);

        // Wheel over Band 2 (unambiguous eligible Q target): optimistic emit
        // updates slot immediately, status stays neutral (NEVER Unconfirmed/Synced/Pending!)
        // and focus stays on Band 1.
        writes.clear();
        final mouse = TestPointer(50, PointerDeviceKind.mouse);
        tester.binding.handlePointerEvent(mouse.hover(band2));
        tester.binding.handlePointerEvent(mouse.scroll(const Offset(0, -40)));
        await tester.pump();

        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, 7);
        expect(writes.single.value, 49);
        expect(
          find.textContaining('Channel 1 · Band 2 · Peak'),
          findsOneWidget,
        );
        expect(find.textContaining('Q 49'), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Pending'), findsNothing);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'algorithm-controller-canvas-target:ch1-b1',
          reason: 'wheel must not steal keyboard focus',
        );
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);

        // Elapsed time, state rebuilds with equal value, and unrelated stream emits
        // MUST NOT falsely confirm Synced or Adjusted or show Unconfirmed!
        await tester.pump(const Duration(seconds: 5));
        final rebuildSlots = List<Slot>.from(currentState.slots);
        rebuildSlots[2] = _withParamValue(rebuildSlots[2], 7, 49);
        currentState = currentState.copyWith(slots: rebuildSlots);
        stateStream.add(currentState);
        await tester.pump();
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Adjusted'), findsNothing);

        // Subsequent Cubit value change (e.g. from refresh or external slider) is
        // followed immediately without holding a hard local override AND without
        // implying device origin (stays neutral, never Synced or Adjusted).
        final externalSlots = List<Slot>.from(currentState.slots);
        externalSlots[2] = _withParamValue(externalSlots[2], 7, 47);
        currentState = currentState.copyWith(slots: externalSlots);
        stateStream.add(currentState);
        await tester.pump();
        expect(find.textContaining('Q 47'), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey('algorithm-controller-canvas-readout-status'),
          ),
          findsNothing,
        );
        expect(find.text('Unconfirmed'), findsNothing);
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Adjusted'), findsNothing);
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);

        // Same-session Type change on Band 1 keeps Band 1's edited Frequency honest
        // (neutral, never briefly Synced or Unconfirmed).
        await _mouseClick(tester, band1);
        final typeChangedSlots = List<Slot>.from(currentState.slots);
        typeChangedSlots[2] = _withParamValue(typeChangedSlots[2], 1, 0);
        currentState = currentState.copyWith(slots: typeChangedSlots);
        stateStream.add(currentState);
        await tester.pump();
        expect(find.text('Synced'), findsNothing);
        expect(find.text('Unconfirmed'), findsNothing);

        // Preset change clears interaction ownership back to idle.
        currentState = currentState.copyWith(presetName: 'Next Preset');
        stateStream.add(currentState);
        await tester.pump();
        expect(find.text('Channel 1 · Select or drag a band'), findsOneWidget);
        expect(find.text('Unconfirmed'), findsNothing);
        expect(tester.getSize(readoutFinder).height, idleHeight);
        expect(tester.getTopLeft(surfaceFinder).dy, idleSurfaceTop);
        expect(tester.takeException(), isNull);
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'preserve_grab_offset defaults to false (absolute mapping for legacy/non-opt-in canvases) and preserves grab point when opted in',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final legacySource =
          _twoCanvasOptInSource; // preserve_grab_offset omitted -> false
      final optInSource = _twoCanvasOptInSource.replaceFirst(
        'dim_other_targets_on_drag = true,',
        'dim_other_targets_on_drag = true,\n        preserve_grab_offset = true,',
      );

      final slot = _guardSlot(typeValue: 6, freq: 22, gain: 0, q: 48);

      // 1) Legacy/default canvas: off-centre vertical grab + horizontal move writes Gain (absolute).
      writes.clear();
      await tester.pumpWidget(
        _Harness(
          key: const ValueKey('grab:legacy'),
          cubit: cubit,
          slot: slot,
          source: legacySource,
        ),
      );
      await tester.pumpAndSettle();
      final legacyRect = tester.getRect(
        find.byKey(const ValueKey('algorithm-controller-canvas-surface')).first,
      );
      final b1Center = Offset(
        legacyRect.left + legacyRect.width * 0.25,
        legacyRect.top + legacyRect.height * 0.5,
      );
      final offCenterStart = b1Center + const Offset(0, -16);
      final legacyDrag = await tester.startGesture(
        offCenterStart,
        kind: PointerDeviceKind.mouse,
      );
      await legacyDrag.moveTo(offCenterStart + const Offset(40, 0));
      await legacyDrag.up();
      await tester.pump();
      expect(
        writes.where((w) => w.parameterNumber == 3),
        isNotEmpty,
        reason: 'non-opt-in canvas must preserve legacy absolute Y mapping',
      );

      // 2) Opt-in canvas: same off-centre grab + horizontal move writes ZERO Gain!
      writes.clear();
      await tester.pumpWidget(
        _Harness(
          key: const ValueKey('grab:optin'),
          cubit: cubit,
          slot: slot,
          source: optInSource,
        ),
      );
      await tester.pumpAndSettle();
      final optInRect = tester.getRect(
        find.byKey(const ValueKey('algorithm-controller-canvas-surface')).first,
      );
      final optInCenter = Offset(
        optInRect.left + optInRect.width * 0.25,
        optInRect.top + optInRect.height * 0.5,
      );
      final optInStart = optInCenter + const Offset(0, -16);
      final optInDrag = await tester.startGesture(
        optInStart,
        kind: PointerDeviceKind.mouse,
      );
      await optInDrag.moveTo(optInStart + const Offset(40, 0));
      await optInDrag.up();
      await tester.pump();
      expect(
        writes.where((w) => w.parameterNumber == 2),
        isNotEmpty,
        reason: 'horizontal displacement must write X parameter',
      );
      expect(
        writes.where((w) => w.parameterNumber == 3),
        isEmpty,
        reason: 'opt-in preserve_grab_offset must not write Gain on pure horizontal drag',
      );
    },
  );
}

Future<void> _mouseClick(WidgetTester tester, Offset position) async {
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.up();
  await tester.pump();
}

Future<({int width, int height, Uint8List bytes})> _captureRgba(
  WidgetTester tester,
  GlobalKey repaintKey,
) async {
  final boundary =
      repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
  final byteData = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  final result = (
    width: image!.width,
    height: image.height,
    bytes: byteData!.buffer.asUint8List(),
  );
  image.dispose();
  return result;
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
      final x = (cx + dx).clamp(0, img.width - 1);
      final y = (cy + dy).clamp(0, img.height - 1);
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

DistingStateSynchronized _synchronizedState(
  IDistingMidiManager manager,
  Slot slot,
) {
  final slots = List<Slot>.generate(
    slot.algorithm.algorithmIndex + 1,
    (index) => index == slot.algorithm.algorithmIndex
        ? slot
        : _guardSlot(slotIndex: index),
  );
  return DistingState.synchronized(
    disting: manager,
    distingVersion: '1.19.0',
    firmwareVersion: FirmwareVersion('1.19.0'),
    presetName: 'Test',
    algorithms: const [],
    slots: slots,
    unitStrings: const [],
  ) as DistingStateSynchronized;
}

Slot _withParamValue(Slot slot, int parameterNumber, int value) {
  return slot.copyWith(
    values: [
      for (final entry in slot.values)
        entry.parameterNumber == parameterNumber
            ? ParameterValue(
                algorithmIndex: entry.algorithmIndex,
                parameterNumber: entry.parameterNumber,
                value: value,
                isDisabled: entry.isDisabled,
              )
            : entry,
    ],
  );
}

Slot _guardSlot({
  int slotIndex = 2,
  int typeValue = 6,
  int freq = 50,
  int gain = 0,
  int q = 48,
  int b2Freq = 80,
  int b2Gain = 0,
  int b2Q = 48,
}) {
  const typeEnums = [
    'Low pass (1st)',
    'High pass (1st)',
    'Low pass (2nd)',
    'High pass (2nd)',
    'Low shelf',
    'High shelf',
    'Peak',
  ];
  final defs = [
    (name: 'Bypass', min: 0, max: 1, val: 0, enums: const ['Off', 'On']),
    (name: '1:1:Type', min: 0, max: 6, val: typeValue, enums: typeEnums),
    (
      name: '1:1:Frequency',
      min: 0,
      max: 100,
      val: freq,
      enums: const <String>[],
    ),
    (name: '1:1:Gain', min: -120, max: 120, val: gain, enums: const <String>[]),
    (name: '1:1:Q', min: 0, max: 127, val: q, enums: const <String>[]),
    (
      name: '1:2:Frequency',
      min: 0,
      max: 100,
      val: b2Freq,
      enums: const <String>[],
    ),
    (
      name: '1:2:Gain',
      min: -120,
      max: 120,
      val: b2Gain,
      enums: const <String>[],
    ),
    (name: '1:2:Q', min: 0, max: 127, val: b2Q, enums: const <String>[]),
  ];

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: slotIndex,
      guid: 'synt',
      name: 'Synthetic Guard',
    ),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(algorithmIndex: slotIndex, pages: const []),
    parameters: [
      for (var i = 0; i < defs.length; i++)
        ParameterInfo(
          algorithmIndex: slotIndex,
          parameterNumber: i,
          min: defs[i].min,
          max: defs[i].max,
          defaultValue: defs[i].val,
          unit: 0,
          name: defs[i].name,
          powerOfTen: 0,
        ),
    ],
    values: [
      for (var i = 0; i < defs.length; i++)
        ParameterValue(
          algorithmIndex: slotIndex,
          parameterNumber: i,
          value: defs[i].val,
        ),
    ],
    enums: [
      for (var i = 0; i < defs.length; i++)
        ParameterEnumStrings(
          algorithmIndex: slotIndex,
          parameterNumber: i,
          values: defs[i].enums,
        ),
    ],
    mappings: [for (final _ in defs) Mapping.filler()],
    valueStrings: [
      for (var i = 0; i < defs.length; i++)
        ParameterValueString(
          algorithmIndex: slotIndex,
          parameterNumber: i,
          value: '',
        ),
    ],
  );
}

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    required this.cubit,
    required this.slot,
    required this.source,
    this.onCanvasInteraction,
  });

  final DistingCubit cubit;
  final Slot slot;
  final String source;
  final ValueChanged<AlgorithmControllerCanvasInteractionEvent>?
  onCanvasInteraction;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late final AlgorithmControllerSectionController _sectionController =
      AlgorithmControllerSectionController(initiallyCollapsed: false);

  Future<String> _loadSource(String _) async => widget.source;

  @override
  void dispose() {
    _sectionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: BlocProvider<DistingCubit>.value(
        value: widget.cubit,
        child: Scaffold(
          body: LuaAlgorithmControllerView(
            definition: AlgorithmControllerDefinition(
              id: 'test.optin',
              algorithmGuid: widget.slot.algorithm.guid,
              name: 'Opt-in test controller',
              assetPath: 'synthetic_optin.lua',
            ),
            slot: widget.slot,
            slotIndex: widget.slot.algorithm.algorithmIndex,
            units: const [],
            sectionController: _sectionController,
            sourceLoader: _loadSource,
            onCanvasInteraction: widget.onCanvasInteraction,
          ),
        ),
      ),
    );
  }
}

class _LiveHarness extends StatefulWidget {
  const _LiveHarness({
    super.key,
    required this.cubit,
    required this.slotIndex,
    required this.source,
  });

  final DistingCubit cubit;
  final int slotIndex;
  final String source;

  @override
  State<_LiveHarness> createState() => _LiveHarnessState();
}

class _LiveHarnessState extends State<_LiveHarness> {
  late final AlgorithmControllerSectionController _sectionController =
      AlgorithmControllerSectionController(initiallyCollapsed: false);

  Future<String> _loadSource(String _) async => widget.source;

  @override
  void dispose() {
    _sectionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: BlocProvider<DistingCubit>.value(
        value: widget.cubit,
        child: Scaffold(
          body: BlocBuilder<DistingCubit, DistingState>(
            builder: (context, state) {
              final slot =
                  (state as DistingStateSynchronized).slots[widget.slotIndex];
              return LuaAlgorithmControllerView(
                definition: AlgorithmControllerDefinition(
                  id: 'test.optin',
                  algorithmGuid: slot.algorithm.guid,
                  name: 'Opt-in test controller',
                  assetPath: 'synthetic_optin.lua',
                ),
                slot: slot,
                slotIndex: widget.slotIndex,
                units: const [],
                sectionController: _sectionController,
                sourceLoader: _loadSource,
              );
            },
          ),
        ),
      ),
    );
  }
}
