import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/parameter_number_lookup.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_choice_rail.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_plot_frame.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_selection_slider.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/parametric_eq_q_readout.dart';
import 'package:nt_helper/ui/widgets/parameter_numeric_editing.dart';
import 'package:nt_helper/util/ui_helpers.dart';

/// Maximum width in logical pixels for the canvas plot, readout, and choice rail.
const double kAlgorithmControllerCanvasMaxWidth = 720.0;

/// Discrete vertical logical-pixel scroll floor for mouse-wheel input.
///
/// Pinned Flutter desktop embedder sources emit approximately 40 logical pixels
/// for a macOS line-wheel event, 53 on Linux, and 66.7–100 on Windows at
/// reviewed scales (derived from pinned engine source, not measured across
/// physical hardware/OS configurations). Any single vertical mouse-wheel event
/// at or above this floor steps once with no fractional carry; smaller
/// same-direction deltas accumulate to this floor without per-event boosting.
const double kCanvasWheelDiscreteEventFloor = 40.0;

/// Fine / continuous logical-pixel step quantum for wheel targets that opt into
/// phased pan/zoom and fine scroll accumulation (e.g. Parametric EQ Q).
///
/// Retains the 40-logical-px single-step floor for coarse discrete mouse-wheel
/// signals while allowing smaller sub-floor mouse-wheel deltas (~4 logical px
/// slow macOS detents) and continuous `PointerPanZoomUpdateEvent` streams to
/// advance at a usable rate without stepping on every tiny 1–4 px update.
const double kCanvasWheelFineStepFloor = 12.0;

/// Vertical pan distance in logical pixels required before a pan/zoom gesture
/// over an eligible opted-in wheel target claims the gesture arena ahead of an
/// ancestor `Scrollable` (whose trackpad drag slop is `kTouchSlop = 18.0`).
const double kCanvasWheelPanZoomSlop = 4.0;

/// Maximum idle interval before unused sub-floor `PointerScrollEvent` carry
/// expires so stale residuals never leak across pauses.
const Duration kCanvasWheelResidualTimeout = Duration(milliseconds: 500);

const double _kCanvasWheelEpsilon = 1e-9;
const double _kPanZoomScaleEpsilon = 1e-3;
const double _kPanZoomRotationEpsilon = 1e-3;

/// Maximum logical-pixel pointer distance between consecutive clicks on the
/// same overlapping target stack to treat the second click as a cycle repeat.
const double kCanvasSameSpotClickRadius = 5.0;

/// Deterministic visual emphasis state for a canvas target handle.
enum CanvasTargetVisualEmphasis { normal, dimmed, selected, focused, dragging }

/// Presentation status for the opt-in canvas readout bar.
///
/// Shows `Editing` during an active drag and remains neutral otherwise, never
/// claiming device confirmation (`Synced` or `Adjusted`) from optimistic state,
/// equality, rebuilds, or timers.
enum CanvasReadbackStatus { idle, neutral, editing }

typedef AlgorithmControllerCanvasWriteCallback = void Function(
  int parameterNumber,
  int value, {
  required bool changing,
});

/// Identifies a live slot schema so value updates preserve capture while slot
/// or descriptor replacements invalidate it immediately.
final class AlgorithmControllerCanvasSlotIdentity {
  AlgorithmControllerCanvasSlotIdentity({
    required this.slotIndex,
    required this.instanceIdentity,
    required this.guid,
    required List<int> specifications,
    required List<ParameterInfo> parameters,
  }) : specifications = List.unmodifiable(specifications),
       parameters = List.unmodifiable(parameters);

  factory AlgorithmControllerCanvasSlotIdentity.fromSlot(
    int slotIndex,
    Slot slot,
  ) {
    return AlgorithmControllerCanvasSlotIdentity(
      slotIndex: slotIndex,
      instanceIdentity: slot.algorithm.instanceIdentity,
      guid: slot.algorithm.guid,
      specifications: slot.algorithm.specifications,
      parameters: slot.parameters,
    );
  }

  final int slotIndex;
  final Object instanceIdentity;
  final String guid;
  final List<int> specifications;
  final List<ParameterInfo> parameters;

  @override
  bool operator ==(Object other) =>
      other is AlgorithmControllerCanvasSlotIdentity &&
      other.slotIndex == slotIndex &&
      identical(other.instanceIdentity, instanceIdentity) &&
      other.guid == guid &&
      const ListEquality<int>().equals(other.specifications, specifications) &&
      const ListEquality<ParameterInfo>().equals(other.parameters, parameters);

  @override
  int get hashCode => Object.hash(
    slotIndex,
    instanceIdentity,
    guid,
    Object.hashAll(specifications),
    Object.hashAll(parameters),
  );
}

typedef ResolvedCanvasParameterRange = ({
  int minimum,
  int maximum,
  int value,
  int step,
});

typedef ResolvedCanvasWheelEdit = ({
  int currentValue,
  int nextValue,
  bool changed,
  double remainingDy,
  int stepCount,
});

bool isCanvasHitAreaValid(AlgorithmControllerCanvasHitArea hitArea) {
  return switch (hitArea) {
    AlgorithmControllerCanvasCircleHitArea(:final x, :final y, :final radius) =>
      x.isFinite && y.isFinite && radius.isFinite && radius > 0,
    AlgorithmControllerCanvasRectHitArea(
      :final x,
      :final y,
      :final width,
      :final height,
    ) =>
      x.isFinite &&
          y.isFinite &&
          width.isFinite &&
          height.isFinite &&
          width > 0 &&
          height > 0,
  };
}

bool isCanvasTargetValid(AlgorithmControllerCanvasTarget target) {
  return target.id.trim().isNotEmpty &&
      target.label.trim().isNotEmpty &&
      (target.badge == null || target.badge!.trim().isNotEmpty) &&
      isCanvasHitAreaValid(target.hitArea);
}

bool canvasHitAreaContains(
  AlgorithmControllerCanvasHitArea hitArea,
  Offset localPosition,
  Size canvasSize,
) {
  if (!isCanvasHitAreaValid(hitArea) ||
      canvasSize.width <= 0 ||
      canvasSize.height <= 0) {
    return false;
  }
  if (!localPosition.dx.isFinite ||
      !localPosition.dy.isFinite ||
      localPosition.dx < 0 ||
      localPosition.dx > canvasSize.width ||
      localPosition.dy < 0 ||
      localPosition.dy > canvasSize.height) {
    return false;
  }

  return switch (hitArea) {
    AlgorithmControllerCanvasCircleHitArea(:final x, :final y, :final radius) =>
      () {
        final scale = math.min(canvasSize.width, canvasSize.height);
        final center = Offset(x * canvasSize.width, y * canvasSize.height);
        final radiusPx = radius * scale;
        return (localPosition - center).distanceSquared <= radiusPx * radiusPx;
      }(),
    AlgorithmControllerCanvasRectHitArea(
      :final x,
      :final y,
      :final width,
      :final height,
    ) =>
      () {
        final rect = Rect.fromLTWH(
          x * canvasSize.width,
          y * canvasSize.height,
          width * canvasSize.width,
          height * canvasSize.height,
        );
        return localPosition.dx >= rect.left &&
            localPosition.dx <= rect.right &&
            localPosition.dy >= rect.top &&
            localPosition.dy <= rect.bottom;
      }(),
  };
}

Rect canvasHitAreaBounds(
  AlgorithmControllerCanvasHitArea hitArea,
  Size canvasSize,
) {
  if (!isCanvasHitAreaValid(hitArea) ||
      canvasSize.width <= 0 ||
      canvasSize.height <= 0) {
    return Rect.zero;
  }
  final raw = switch (hitArea) {
    AlgorithmControllerCanvasCircleHitArea(:final x, :final y, :final radius) =>
      Rect.fromCircle(
        center: Offset(x * canvasSize.width, y * canvasSize.height),
        radius: radius * math.min(canvasSize.width, canvasSize.height),
      ),
    AlgorithmControllerCanvasRectHitArea(
      :final x,
      :final y,
      :final width,
      :final height,
    ) =>
      Rect.fromLTWH(
        x * canvasSize.width,
        y * canvasSize.height,
        width * canvasSize.width,
        height * canvasSize.height,
      ),
  };
  final bounds = Offset.zero & canvasSize;
  final intersected = raw.intersect(bounds);
  return intersected.isEmpty ? Rect.zero : intersected;
}

List<AlgorithmControllerCanvasTarget> orderCanvasTargets(
  List<AlgorithmControllerCanvasTarget> targets,
) {
  final indexed = [
    for (var index = 0; index < targets.length; index++)
      (target: targets[index], index: index),
  ];
  indexed.sort((a, b) {
    final orderA = a.target.order;
    final orderB = b.target.order;
    if (orderA != null && orderB != null && orderA != orderB) {
      return orderA.compareTo(orderB);
    }
    if (orderA != null && orderB == null) return -1;
    if (orderA == null && orderB != null) return 1;
    return a.index.compareTo(b.index);
  });
  return [for (final entry in indexed) entry.target];
}

List<AlgorithmControllerCanvasTarget> hitTestCanvasTargets(
  List<AlgorithmControllerCanvasTarget> targets,
  Offset localPosition,
  Size canvasSize,
) {
  if (canvasSize.width <= 0 || canvasSize.height <= 0) {
    return const [];
  }
  final ordered = orderCanvasTargets(targets);
  return [
    for (final target in ordered)
      if (target.enabled &&
          isCanvasTargetValid(target) &&
          canvasHitAreaContains(target.hitArea, localPosition, canvasSize))
        target,
  ];
}

/// Returns enabled, valid targets in bottom-to-top paint order so the visually
/// frontmost target (drawn last) agrees with hit, focus, and drag priority.
List<AlgorithmControllerCanvasTarget> orderCanvasTargetsForPaint(
  List<AlgorithmControllerCanvasTarget> targets, {
  String? selectedTargetId,
  String? focusedTargetId,
  String? activeDragTargetId,
  bool promoteActiveTargets = true,
}) {
  final ordered = [
    for (final target in orderCanvasTargets(targets))
      if (target.enabled && isCanvasTargetValid(target)) target,
  ];
  final promotedIds = <String>{
    ?activeDragTargetId,
    if (promoteActiveTargets) ?focusedTargetId,
    if (promoteActiveTargets) ?selectedTargetId,
  };

  final paintOrder = <AlgorithmControllerCanvasTarget>[
    for (final target in ordered.reversed)
      if (!promotedIds.contains(target.id)) target,
  ];

  void appendPromoted(String? id) {
    if (id == null) return;
    final target = ordered.firstWhereOrNull((candidate) => candidate.id == id);
    if (target != null && !paintOrder.any((entry) => entry.id == id)) {
      paintOrder.add(target);
    }
  }

  if (promoteActiveTargets) {
    if (selectedTargetId != focusedTargetId &&
        selectedTargetId != activeDragTargetId) {
      appendPromoted(selectedTargetId);
    }
    if (focusedTargetId != activeDragTargetId) {
      appendPromoted(focusedTargetId);
    }
  }
  appendPromoted(activeDragTargetId);
  return paintOrder;
}

/// Resolves the deterministic visual emphasis for a single canvas target.
CanvasTargetVisualEmphasis resolveCanvasTargetVisualEmphasis(
  AlgorithmControllerCanvasTarget target, {
  required String? selectedTargetId,
  required String? focusedTargetId,
  required String? activeDragTargetId,
  required bool dimOtherTargetsOnDrag,
}) {
  if (target.id == activeDragTargetId) {
    return CanvasTargetVisualEmphasis.dragging;
  }
  if (dimOtherTargetsOnDrag && activeDragTargetId != null) {
    return CanvasTargetVisualEmphasis.dimmed;
  }
  if (target.id == focusedTargetId) {
    return CanvasTargetVisualEmphasis.focused;
  }
  if (target.id == selectedTargetId) {
    return CanvasTargetVisualEmphasis.selected;
  }
  return CanvasTargetVisualEmphasis.normal;
}

ResolvedCanvasParameterRange? resolveWritableParameterRange({
  required Slot slot,
  required int parameterNumber,
  required int? minimumOverride,
  required int? maximumOverride,
  required int step,
  required bool bindingEnabled,
}) {
  if (!bindingEnabled || step < 1) return null;
  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info == null || info.ioFlags != 0) return null;
  final value = slot.values.byParameterNumber(parameterNumber);
  if (value?.isDisabled ?? false) return null;

  final minimum = (minimumOverride ?? info.min).clamp(info.min, info.max);
  final maximum = (maximumOverride ?? info.max).clamp(info.min, info.max);
  if (minimum >= maximum) return null;

  final currentValue = (value?.value ?? info.defaultValue)
      .clamp(minimum, maximum)
      .toInt();
  return (minimum: minimum, maximum: maximum, value: currentValue, step: step);
}

int quantizeAndClampCanvasValue(
  double rawValue, {
  required int minimum,
  required int maximum,
  required int step,
}) {
  if (step <= 1) {
    return rawValue.round().clamp(minimum, maximum).toInt();
  }
  final stepsFromMin = ((rawValue - minimum) / step).round();
  return (minimum + stepsFromMin * step).clamp(minimum, maximum).toInt();
}

int? resolveCanvasAxisValue({
  required Slot slot,
  required AlgorithmControllerCanvasAxisBinding axis,
  required double normalizedCoordinate,
}) {
  if (!axis.from.isFinite ||
      !axis.to.isFinite ||
      axis.from >= axis.to ||
      !normalizedCoordinate.isFinite) {
    return null;
  }
  final range = resolveWritableParameterRange(
    slot: slot,
    parameterNumber: axis.parameterNumber,
    minimumOverride: axis.minimum,
    maximumOverride: axis.maximum,
    step: axis.step,
    bindingEnabled: axis.enabled,
  );
  if (range == null) return null;

  final rawFraction =
      ((normalizedCoordinate - axis.from) / (axis.to - axis.from)).clamp(
        0.0,
        1.0,
      );
  final fraction = axis.invert ? 1.0 - rawFraction : rawFraction;
  final rawValue = range.minimum + fraction * (range.maximum - range.minimum);
  return quantizeAndClampCanvasValue(
    rawValue,
    minimum: range.minimum,
    maximum: range.maximum,
    step: range.step,
  );
}

int? resolveCanvasRelativeAxisValue({
  required Slot slot,
  required AlgorithmControllerCanvasAxisBinding axis,
  required int initialValue,
  required double normalizedDelta,
}) {
  if (!axis.from.isFinite ||
      !axis.to.isFinite ||
      axis.from >= axis.to ||
      !normalizedDelta.isFinite) {
    return null;
  }
  final range = resolveWritableParameterRange(
    slot: slot,
    parameterNumber: axis.parameterNumber,
    minimumOverride: axis.minimum,
    maximumOverride: axis.maximum,
    step: axis.step,
    bindingEnabled: axis.enabled,
  );
  if (range == null) return null;

  final clampedStart = initialValue.clamp(range.minimum, range.maximum);
  if (normalizedDelta == 0.0) {
    return clampedStart.toInt();
  }
  final axisDeltaFraction = normalizedDelta / (axis.to - axis.from);
  final valueDeltaFraction = axis.invert
      ? -axisDeltaFraction
      : axisDeltaFraction;
  final rawValue =
      clampedStart + valueDeltaFraction * (range.maximum - range.minimum);
  return quantizeAndClampCanvasValue(
    rawValue,
    minimum: range.minimum,
    maximum: range.maximum,
    step: range.step,
  );
}

ResolvedCanvasWheelEdit? resolveCanvasWheelValue({
  required Slot slot,
  required AlgorithmControllerCanvasWheelBinding wheel,
  required Offset scrollDelta,
  double priorAccumulatedDy = 0.0,
  int? currentValueOverride,
  double accumulationFloor = kCanvasWheelDiscreteEventFloor,
  bool allowDiscreteSingleStep = true,
}) {
  if (!scrollDelta.dy.isFinite ||
      scrollDelta.dy == 0 ||
      !scrollDelta.dx.isFinite ||
      scrollDelta.dx.abs() >= scrollDelta.dy.abs()) {
    return null;
  }
  final range = resolveWritableParameterRange(
    slot: slot,
    parameterNumber: wheel.parameterNumber,
    minimumOverride: wheel.minimum,
    maximumOverride: wheel.maximum,
    step: wheel.step,
    bindingEnabled: wheel.enabled,
  );
  if (range == null) return null;

  final currentValue = (currentValueOverride ?? range.value)
      .clamp(range.minimum, range.maximum)
      .toInt();

  final rawDirection = scrollDelta.dy < 0 ? 1 : -1;
  final effectiveDirection = wheel.invert ? -rawDirection : rawDirection;
  final atLimit =
      (effectiveDirection > 0 && currentValue >= range.maximum) ||
      (effectiveDirection < 0 && currentValue <= range.minimum);
  if (atLimit) {
    return (
      currentValue: currentValue,
      nextValue: currentValue,
      changed: false,
      remainingDy: 0.0,
      stepCount: 0,
    );
  }

  final effectiveAccumulationFloor =
      accumulationFloor.isFinite && accumulationFloor > 0
      ? accumulationFloor
      : kCanvasWheelDiscreteEventFloor;

  final isDiscreteEvent =
      allowDiscreteSingleStep &&
      scrollDelta.dy.abs() + _kCanvasWheelEpsilon >=
          kCanvasWheelDiscreteEventFloor;

  final int stepCount;
  final double remainingDy;
  if (isDiscreteEvent) {
    // A discrete event at or above the floor takes one step in its direction,
    // discards any earlier fractional carry, and leaves no leftover fraction.
    stepCount = 1;
    remainingDy = 0.0;
  } else {
    var accumulatedDy = priorAccumulatedDy.isFinite ? priorAccumulatedDy : 0.0;
    if (accumulatedDy != 0 &&
        (accumulatedDy.isNegative != scrollDelta.dy.isNegative)) {
      accumulatedDy = 0.0;
    }
    accumulatedDy += scrollDelta.dy;

    final steps =
        ((accumulatedDy.abs() + _kCanvasWheelEpsilon) /
                effectiveAccumulationFloor)
            .floor();
    if (steps <= 0) {
      return (
        currentValue: currentValue,
        nextValue: currentValue,
        changed: false,
        remainingDy: accumulatedDy,
        stepCount: 0,
      );
    }

    final consumed = steps * effectiveAccumulationFloor;
    final residualMagnitude = accumulatedDy.abs() - consumed;
    stepCount = steps;
    remainingDy = residualMagnitude <= _kCanvasWheelEpsilon
        ? 0.0
        : (accumulatedDy.isNegative ? -residualMagnitude : residualMagnitude);
  }

  final rawNext = currentValue + effectiveDirection * stepCount * range.step;
  final nextValue = quantizeAndClampCanvasValue(
    rawNext.toDouble(),
    minimum: range.minimum,
    maximum: range.maximum,
    step: range.step,
  );
  final changed = nextValue != currentValue;
  final hitLimitAfterStep =
      (effectiveDirection > 0 && nextValue >= range.maximum) ||
      (effectiveDirection < 0 && nextValue <= range.minimum);

  return (
    currentValue: currentValue,
    nextValue: nextValue,
    changed: changed,
    remainingDy: !changed || hitLimitAfterStep ? 0.0 : remainingDy,
    stepCount: changed ? stepCount : 0,
  );
}

String? formatCanvasParameterValue({
  required Slot slot,
  required int parameterNumber,
  required int value,
  List<String> units = const [],
  bool allowDeviceDisplayString = true,
}) {
  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info == null || info.ioFlags != 0) return null;
  final slotValue = slot.values.byParameterNumber(parameterNumber);
  final currentSlotValue = slotValue?.value ?? info.defaultValue;
  final displayValue =
      slot.valueStrings.byParameterNumber(parameterNumber)?.value.trim() ?? '';
  if (allowDeviceDisplayString &&
      value == currentSlotValue &&
      displayValue.isNotEmpty) {
    return displayValue;
  }
  final enumValues = [
    for (final enumValue
        in slot.enums.byParameterNumber(parameterNumber)?.values ??
            const <String>[])
      enumValue.trim(),
  ];
  if (value >= 0 && value < enumValues.length && enumValues[value].isNotEmpty) {
    return enumValues[value];
  }
  if (ParameterEditorRegistry.isStringTypeUnit(info.unit)) {
    return '$value (raw)';
  }
  final rawUnit = info.getUnitString(units)?.trim();
  if (rawUnit == null || rawUnit.isEmpty) {
    return formatEditableNumericValue(value, info.powerOfTen);
  }
  return formatWithUnit(
    value,
    name: info.name,
    min: info.min,
    max: info.max,
    unit: rawUnit,
    powerOfTen: info.powerOfTen,
  );
}

final class InteractiveAlgorithmControllerCanvas extends StatefulWidget {
  const InteractiveAlgorithmControllerCanvas({
    super.key,
    required this.node,
    required this.slot,
    required this.slotIndex,
    required this.documentGeneration,
    required this.painter,
    required this.onWriteParameter,
    this.units = const [],
    this.onInteraction,
    this.onTargetDoubleClick,
    this.plotTrailing,
    this.essentialTooltipsOnly = false,
    this.formatSemanticsValue,
  });

  final AlgorithmControllerCanvas node;
  final Slot slot;
  final int slotIndex;
  final int documentGeneration;
  final CustomPainter painter;
  final AlgorithmControllerCanvasWriteCallback onWriteParameter;
  final List<String> units;
  final ValueChanged<AlgorithmControllerCanvasInteractionEvent>? onInteraction;
  final ValueChanged<String>? onTargetDoubleClick;
  final Widget? plotTrailing;
  final bool essentialTooltipsOnly;
  final String? Function(Slot slot, int parameterNumber, int value)?
  formatSemanticsValue;

  @override
  State<InteractiveAlgorithmControllerCanvas> createState() =>
      _InteractiveAlgorithmControllerCanvasState();
}

typedef _GuardParameterSnapshot = ({
  bool exists,
  int value,
  bool isDisabled,
  int min,
  int max,
});

final class _LastStackClick {
  const _LastStackClick({required this.stackIds, required this.localPosition});

  final List<String> stackIds;
  final Offset localPosition;
}

final class _LastTargetClick {
  const _LastTargetClick({
    required this.targetId,
    required this.localPosition,
    required this.timeStamp,
    required this.generation,
  });

  final String targetId;
  final Offset localPosition;
  final Duration timeStamp;
  final int generation;
}

final class _TrackedCanvasWrite {
  _TrackedCanvasWrite({
    required this.targetId,
    required this.parameterNumber,
    required this.requestedValue,
    required this.observedSlotValueAtWrite,
    required this.observedSlotParamAtWrite,
    required this.useRequestedOverride,
  });

  final String targetId;
  final int parameterNumber;
  final int requestedValue;
  int? observedSlotValueAtWrite;
  ParameterValue? observedSlotParamAtWrite;
  bool useRequestedOverride;
}

enum _CanvasModifierYDragMode { none, shift, alt }

final class _ActiveCanvasInteraction {
  _ActiveCanvasInteraction({
    required this.pointer,
    required this.generation,
    required this.downPosition,
    required this.downHitTargets,
    required this.capturedTarget,
    required this.capturedSlotIdentity,
    required this.capturedGuardValues,
    required this.wasSynchronized,
    required this.distingManager,
    required this.preserveGrabOffset,
    required this.initialX,
    required this.initialY,
    this.modifierYMode = _CanvasModifierYDragMode.none,
    this.initialModifierY,
  }) : lastX = initialX,
       lastY = initialY,
       lastModifierY = initialModifierY;

  final int pointer;
  final int generation;
  final Offset downPosition;
  final List<AlgorithmControllerCanvasTarget> downHitTargets;
  final AlgorithmControllerCanvasTarget capturedTarget;
  final AlgorithmControllerCanvasSlotIdentity capturedSlotIdentity;
  final Map<int, _GuardParameterSnapshot> capturedGuardValues;
  final bool wasSynchronized;
  final Object? distingManager;
  final bool preserveGrabOffset;
  final int? initialX;
  final int? initialY;
  final _CanvasModifierYDragMode modifierYMode;
  final int? initialModifierY;

  bool get isModifierYDrag => modifierYMode != _CanvasModifierYDragMode.none;

  bool dragging = false;
  int? lastX;
  int? lastY;
  int? lastModifierY;
  bool dirtyX = false;
  bool dirtyY = false;
  bool dirtyModifierY = false;
}

final class _CanvasWheelSession {
  _CanvasWheelSession({
    required this.targetId,
    required this.binding,
    required this.slotIdentity,
    required this.capturedGuardValues,
    required this.sessionGeneration,
    required this.lastObservedSlotValue,
    required this.lastSlotParamValue,
    required this.lastEventTimeStamp,
    required this.lastFrameTimeStamp,
  });

  final String targetId;
  final AlgorithmControllerCanvasWheelBinding binding;
  final AlgorithmControllerCanvasSlotIdentity slotIdentity;
  final Map<int, _GuardParameterSnapshot> capturedGuardValues;
  final int sessionGeneration;
  double accumulatedDy = 0.0;
  int? lastWrittenValue;
  int lastObservedSlotValue;
  ParameterValue? lastSlotParamValue;
  Duration lastEventTimeStamp;
  Duration lastFrameTimeStamp;
}

final class _ActivePanZoomWheelSession {
  _ActivePanZoomWheelSession({
    required this.pointer,
    required this.targetId,
    required this.binding,
    required this.guardParameterNumbers,
    required this.capturedGuardValues,
    required this.slotIdentity,
    required this.sessionGeneration,
    required this.lastObservedSlotValue,
    required this.lastSlotParamValue,
  });

  final int pointer;
  final String targetId;
  final AlgorithmControllerCanvasWheelBinding binding;
  final List<int> guardParameterNumbers;
  final Map<int, _GuardParameterSnapshot> capturedGuardValues;
  final AlgorithmControllerCanvasSlotIdentity slotIdentity;
  final int sessionGeneration;
  Offset pendingPan = Offset.zero;
  bool intentCommitted = false;
  double accumulatedDy = 0.0;
  int? lastWrittenValue;
  int lastObservedSlotValue;
  ParameterValue? lastSlotParamValue;
}

final class _ActiveSelectionSliderSession {
  _ActiveSelectionSliderSession({
    required this.sessionGeneration,
    required this.documentGeneration,
    required this.slotIdentity,
    required this.targetId,
    required this.binding,
    required this.guardParameterNumbers,
    required this.capturedGuardSnapshots,
    required this.minimum,
    required this.maximum,
    required this.step,
    required this.initialValue,
  }) : lastWrittenValue = initialValue;

  final int sessionGeneration;
  final int documentGeneration;
  final AlgorithmControllerCanvasSlotIdentity slotIdentity;
  final String targetId;
  final AlgorithmControllerCanvasTargetSliderBinding binding;
  final List<int> guardParameterNumbers;
  final Map<int, _GuardParameterSnapshot> capturedGuardSnapshots;
  final int minimum;
  final int maximum;
  final int step;
  final int initialValue;

  int lastWrittenValue;
  bool dirty = false;
  bool cancelled = false;
}

typedef _TargetSemanticsBinding = ({
  String role,
  int parameterNumber,
  String parameterName,
  ResolvedCanvasParameterRange range,
});

final class _InteractiveAlgorithmControllerCanvasState
    extends State<InteractiveAlgorithmControllerCanvas> {
  final GlobalKey _canvasKey = GlobalKey();
  final Map<String, FocusNode> _focusNodes = {};
  late final FocusNode _canvasFocusNode = FocusNode(
    debugLabel: 'algorithm-controller-canvas:root',
  );
  late final FocusNode _selectionSliderFocusNode = FocusNode(
    debugLabel: 'algorithm-controller-canvas-selection-slider',
  );

  DistingCubit? _cubit;
  StreamSubscription<DistingState>? _cubitSubscription;
  bool _everSynchronized = false;
  Object? _lastSynchronizedDisting;
  String? _lastSynchronizedPresetName;
  bool _connectionInvalidated = false;

  int _sessionGeneration = 0;
  String? _selectedTargetId;
  String? _focusedTargetId;
  String? _activeDragTargetId;
  String? _wheelReadoutTargetId;
  String? _hoveredTargetId;
  bool _hoveredTargetWheelEligible = false;
  _LastStackClick? _lastStackClick;
  _LastTargetClick? _lastTargetClick;
  String? _expectedFocusTargetIdFromClick;
  final Map<int, _TrackedCanvasWrite> _trackedWrites = {};
  final Set<int> _untrustedDeviceStringParams = {};
  _ActiveCanvasInteraction? _activeInteraction;
  _CanvasWheelSession? _wheelSession;
  _ActivePanZoomWheelSession? _activePanZoomSession;
  _ActiveSelectionSliderSession? _activeSelectionSliderSession;
  _CanvasTargetGestureRecognizer? _recognizer;
  _CanvasTargetWheelPanZoomRecognizer? _panZoomRecognizer;
  bool _escapeKeyDownConsumed = false;
  bool _disposed = false;

  bool get _supportsPanZoomWheel => widget.node.targets.any(
    (target) =>
        target.enabled &&
        isCanvasTargetValid(target) &&
        (target.wheel?.acceptPanZoom ?? false),
  );

  void _cancelActivePanZoomSession() {
    _activePanZoomSession = null;
    _panZoomRecognizer?.cancelActivePointer();
  }

  bool get _hasHostChrome =>
      widget.node.showReadout ||
      widget.node.choiceRail != null ||
      widget.node.selectionSlider != null ||
      widget.node.plotFrame != null;

  late AlgorithmControllerCanvasSlotIdentity _slotIdentity =
      AlgorithmControllerCanvasSlotIdentity.fromSlot(
        widget.slotIndex,
        widget.slot,
      );

  @override
  void initState() {
    super.initState();
    _syncFocusNodes();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cubit = context.read<DistingCubit>();
    if (!identical(cubit, _cubit)) {
      _wheelSession = null;
      _cancelActivePanZoomSession();
      _invalidateSelectionSliderSession(clearNow: true);
      _lastStackClick = null;
      _lastTargetClick = null;
      _wheelReadoutTargetId = null;
      _hoveredTargetId = null;
      _hoveredTargetWheelEligible = false;
      _selectedTargetId = null;
      _focusedTargetId = null;
      _clearTrackedWrites();
      if (_activeInteraction != null) {
        _cancelActiveInteraction(
          AlgorithmControllerCanvasCancelReason.reconnect,
        );
      }
      unawaited(_cubitSubscription?.cancel());
      _cubit = cubit;
      _everSynchronized = false;
      _lastSynchronizedDisting = null;
      _lastSynchronizedPresetName = null;
      _connectionInvalidated = false;
      _observeCubitState(cubit.state, isStreamEvent: false);
      _cubitSubscription = cubit.stream.listen(
        (state) => _observeCubitState(state, isStreamEvent: true),
        onDone: () {
          _connectionInvalidated = true;
          _sessionGeneration++;
          _wheelSession = null;
          _cancelActivePanZoomSession();
          _invalidateSelectionSliderSession();
          _lastStackClick = null;
          _lastTargetClick = null;
          _wheelReadoutTargetId = null;
          _hoveredTargetId = null;
          _hoveredTargetWheelEligible = false;
          _selectedTargetId = null;
          _focusedTargetId = null;
          _clearTrackedWrites();
          _cancelActiveInteraction(
            AlgorithmControllerCanvasCancelReason.reconnect,
          );
        },
      );
    } else {
      _observeCubitState(cubit.state, isStreamEvent: false);
    }
  }

  @override
  void didUpdateWidget(
    covariant InteractiveAlgorithmControllerCanvas oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    final nextSlotIdentity = AlgorithmControllerCanvasSlotIdentity.fromSlot(
      widget.slotIndex,
      widget.slot,
    );
    final slotReplaced =
        nextSlotIdentity != _slotIdentity ||
        widget.documentGeneration != oldWidget.documentGeneration;
    _slotIdentity = nextSlotIdentity;

    if (slotReplaced) {
      _sessionGeneration++;
      _wheelSession = null;
      _cancelActivePanZoomSession();
      _invalidateSelectionSliderSession(clearNow: true);
      _lastStackClick = null;
      _lastTargetClick = null;
      _wheelReadoutTargetId = null;
      _hoveredTargetId = null;
      _hoveredTargetWheelEligible = false;
      _clearTrackedWrites();
      _cancelActiveInteraction(
        AlgorithmControllerCanvasCancelReason.slotChanged,
      );
      _selectedTargetId = null;
      _focusedTargetId = null;
    } else {
      final liveSlot = _currentLiveSlot();
      _reconcileTrackedWritesWithLiveSlot(liveSlot);
      _reconcileWheelSessionWithLiveSlot(liveSlot);
      _reconcilePanZoomSessionWithLiveSlot(liveSlot);
      if (_activeInteraction case final active?) {
        if (!_isCapturedTargetStillConsistent(
          active,
          liveSlotOverride: liveSlot,
        )) {
          _sessionGeneration++;
          _wheelSession = null;
          _cancelActivePanZoomSession();
          _invalidateSelectionSliderSession();
          _lastStackClick = null;
          _lastTargetClick = null;
          _releaseRequestedOverrideForTarget(active.capturedTarget.id);
          _cancelActiveInteraction(
            AlgorithmControllerCanvasCancelReason.bindingChanged,
          );
        }
      }
      if (_activeSelectionSliderSession case final sliderSession?) {
        if (!_isSelectionSliderSessionValid(
          sliderSession,
          liveSlotOverride: liveSlot,
        )) {
          sliderSession.cancelled = true;
        }
      }
      if (_activePanZoomSession case final panZoomSession?) {
        if (!_isPanZoomSessionStillValid(
          panZoomSession,
          liveSlotOverride: liveSlot,
        )) {
          _cancelActivePanZoomSession();
        }
      }
      if (_wheelSession case final wheelSession?) {
        final liveTarget = _findTargetById(wheelSession.targetId);
        final guardsUnchanged =
            liveTarget != null &&
            const ListEquality<int>().equals(
              liveTarget.guardParameterNumbers,
              wheelSession.capturedGuardValues.keys.toList(),
            ) &&
            _areGuardSnapshotsUnchanged(
              wheelSession.capturedGuardValues,
              liveSlot,
            );
        final range =
            liveTarget != null &&
                liveTarget.enabled &&
                isCanvasTargetValid(liveTarget) &&
                liveTarget.wheel == wheelSession.binding &&
                guardsUnchanged
            ? resolveWritableParameterRange(
                slot: liveSlot,
                parameterNumber: wheelSession.binding.parameterNumber,
                minimumOverride: wheelSession.binding.minimum,
                maximumOverride: wheelSession.binding.maximum,
                step: wheelSession.binding.step,
                bindingEnabled: wheelSession.binding.enabled,
              )
            : null;
        if (range == null ||
            wheelSession.slotIdentity != _slotIdentity ||
            wheelSession.sessionGeneration != _sessionGeneration) {
          _wheelSession = null;
        }
      }
    }

    _syncFocusNodes();

    if (_selectedTargetId != null) {
      final selected = _findTargetById(_selectedTargetId!);
      final selectionTemporarilyHidden =
          selected == null &&
          widget.node.plotToggles.any((item) {
            final toggle = item.toggle;
            if (item.targetId != _selectedTargetId || toggle == null) {
              return false;
            }
            final value = widget.slot.values.byParameterNumber(
              toggle.parameterNumber,
            );
            final info = widget.slot.parameters.byParameterNumber(
              toggle.parameterNumber,
            );
            return (value?.value ?? info?.defaultValue) == toggle.offValue;
          });
      if (!selectionTemporarilyHidden &&
          (selected == null ||
              !selected.enabled ||
              !selected.selectable ||
              !isCanvasTargetValid(selected))) {
        _selectedTargetId = null;
        _invalidateSelectionSliderSession();
      }
    }
    if (_focusedTargetId != null) {
      final focused = _findTargetById(_focusedTargetId!);
      if (focused == null ||
          !focused.enabled ||
          !isCanvasTargetValid(focused)) {
        _focusedTargetId = null;
      }
    }
    if (_wheelReadoutTargetId != null) {
      final wheeled = _findTargetById(_wheelReadoutTargetId!);
      if (wheeled == null ||
          !wheeled.enabled ||
          !isCanvasTargetValid(wheeled)) {
        _wheelReadoutTargetId = null;
      }
    }
    if (_hoveredTargetId != null) {
      final hovered = _findTargetById(_hoveredTargetId!);
      if (hovered == null ||
          !hovered.enabled ||
          !isCanvasTargetValid(hovered)) {
        _hoveredTargetId = null;
        _hoveredTargetWheelEligible = false;
      }
    }
  }

  @override
  void deactivate() {
    _hoveredTargetId = null;
    _hoveredTargetWheelEligible = false;
    _wheelSession = null;
    _cancelActivePanZoomSession();
    _invalidateSelectionSliderSession();
    super.deactivate();
  }

  @override
  void dispose() {
    _disposed = true;
    _escapeKeyDownConsumed = false;
    _sessionGeneration++;
    _wheelSession = null;
    _cancelActivePanZoomSession();
    _invalidateSelectionSliderSession(clearNow: true);
    _lastStackClick = null;
    _wheelReadoutTargetId = null;
    _hoveredTargetId = null;
    _hoveredTargetWheelEligible = false;
    _clearTrackedWrites();
    _cancelActiveInteraction(
      AlgorithmControllerCanvasCancelReason.disposed,
      notifyRebuild: false,
    );
    unawaited(_cubitSubscription?.cancel());
    _cubitSubscription = null;
    _canvasFocusNode.dispose();
    _selectionSliderFocusNode.dispose();
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    _focusNodes.clear();
    super.dispose();
  }

  void _observeCubitState(DistingState state, {required bool isStreamEvent}) {
    if (_disposed) return;

    switch (state) {
      case DistingStateSynchronized(
        :final disting,
        :final presetName,
        :final loading,
        :final slots,
      ):
        final reconnectDetected =
            loading ||
            (_everSynchronized &&
                !identical(disting, _lastSynchronizedDisting));
        final presetChanged =
            _everSynchronized &&
            _lastSynchronizedPresetName != null &&
            presetName != _lastSynchronizedPresetName;
        final slotMismatch =
            presetChanged ||
            widget.slotIndex < 0 ||
            widget.slotIndex >= slots.length ||
            AlgorithmControllerCanvasSlotIdentity.fromSlot(
                  widget.slotIndex,
                  slots[widget.slotIndex],
                ) !=
                _slotIdentity;

        if (!_everSynchronized && !loading) {
          _everSynchronized = true;
          _lastSynchronizedDisting = disting;
          _lastSynchronizedPresetName = presetName;
          _connectionInvalidated = false;
          if (isStreamEvent) {
            _wheelSession = null;
            _cancelActivePanZoomSession();
            _invalidateSelectionSliderSession();
            _lastStackClick = null;
            _lastTargetClick = null;
            _wheelReadoutTargetId = null;
            _hoveredTargetId = null;
            _hoveredTargetWheelEligible = false;
            _selectedTargetId = null;
            _focusedTargetId = null;
            _clearTrackedWrites();
            if (_activeInteraction != null) {
              _sessionGeneration++;
              _cancelActiveInteraction(
                AlgorithmControllerCanvasCancelReason.reconnect,
              );
            } else if (_hasHostChrome && mounted) {
              setState(() {});
            }
          }
          return;
        }

        if (reconnectDetected) {
          _connectionInvalidated = loading;
          if (!loading) {
            _lastSynchronizedDisting = disting;
            _lastSynchronizedPresetName = presetName;
          }
          _sessionGeneration++;
          _wheelSession = null;
          _cancelActivePanZoomSession();
          _invalidateSelectionSliderSession();
          _lastStackClick = null;
          _lastTargetClick = null;
          _wheelReadoutTargetId = null;
          _hoveredTargetId = null;
          _hoveredTargetWheelEligible = false;
          _selectedTargetId = null;
          _focusedTargetId = null;
          _clearTrackedWrites();
          if (_activeInteraction != null) {
            _cancelActiveInteraction(
              AlgorithmControllerCanvasCancelReason.reconnect,
            );
          } else if (isStreamEvent && _hasHostChrome && mounted) {
            setState(() {});
          }
          return;
        }

        _connectionInvalidated = false;
        if (slotMismatch) {
          _lastSynchronizedPresetName = presetName;
          _wheelSession = null;
          _cancelActivePanZoomSession();
          _invalidateSelectionSliderSession();
          _lastStackClick = null;
          _lastTargetClick = null;
          _wheelReadoutTargetId = null;
          _hoveredTargetId = null;
          _hoveredTargetWheelEligible = false;
          _selectedTargetId = null;
          _focusedTargetId = null;
          _clearTrackedWrites();
          if (_activeInteraction != null) {
            _sessionGeneration++;
            _cancelActiveInteraction(
              AlgorithmControllerCanvasCancelReason.slotChanged,
            );
          } else if (isStreamEvent && _hasHostChrome && mounted) {
            setState(() {});
          }
          return;
        }

        final liveSlot = slots[widget.slotIndex];
        final trackedChanged = _reconcileTrackedWritesWithLiveSlot(liveSlot);
        final wheelChanged = _reconcileWheelSessionWithLiveSlot(liveSlot);
        final panZoomChanged = _reconcilePanZoomSessionWithLiveSlot(liveSlot);
        if (_activeInteraction case final active?) {
          if (!_isCapturedTargetStillConsistent(
            active,
            liveSlotOverride: liveSlot,
          )) {
            _sessionGeneration++;
            _wheelSession = null;
            _cancelActivePanZoomSession();
            _invalidateSelectionSliderSession();
            _lastStackClick = null;
            _lastTargetClick = null;
            _releaseRequestedOverrideForTarget(active.capturedTarget.id);
            _cancelActiveInteraction(
              AlgorithmControllerCanvasCancelReason.bindingChanged,
            );
            return;
          }
        }
        if (_activeSelectionSliderSession case final sliderSession?) {
          if (!_isSelectionSliderSessionValid(
            sliderSession,
            liveSlotOverride: liveSlot,
          )) {
            sliderSession.cancelled = true;
          }
        }
        if (_activePanZoomSession case final panZoomSession?) {
          if (!_isPanZoomSessionStillValid(
            panZoomSession,
            liveSlotOverride: liveSlot,
          )) {
            _cancelActivePanZoomSession();
          }
        }
        if (_wheelSession case final ws?) {
          if (!_areGuardSnapshotsUnchanged(ws.capturedGuardValues, liveSlot)) {
            _wheelSession = null;
          }
        }
        if (isStreamEvent &&
            (trackedChanged ||
                wheelChanged ||
                panZoomChanged ||
                widget.node.choiceRail != null ||
                widget.node.selectionSlider != null) &&
            _hasHostChrome &&
            mounted) {
          setState(() {});
        }
      case DistingStateInitial():
        if (_everSynchronized || isStreamEvent) {
          _connectionInvalidated = true;
          _sessionGeneration++;
          _wheelSession = null;
          _cancelActivePanZoomSession();
          _invalidateSelectionSliderSession();
          _lastStackClick = null;
          _lastTargetClick = null;
          _wheelReadoutTargetId = null;
          _hoveredTargetId = null;
          _hoveredTargetWheelEligible = false;
          _selectedTargetId = null;
          _focusedTargetId = null;
          _clearTrackedWrites();
          if (_activeInteraction != null) {
            _cancelActiveInteraction(
              AlgorithmControllerCanvasCancelReason.reconnect,
            );
          } else if (isStreamEvent && _hasHostChrome && mounted) {
            setState(() {});
          }
        }
      case DistingStateSelectDevice():
      case DistingStateConnected():
        _connectionInvalidated = true;
        _sessionGeneration++;
        _wheelSession = null;
        _cancelActivePanZoomSession();
        _invalidateSelectionSliderSession();
        _lastStackClick = null;
        _lastTargetClick = null;
        _wheelReadoutTargetId = null;
        _hoveredTargetId = null;
        _hoveredTargetWheelEligible = false;
        _selectedTargetId = null;
        _focusedTargetId = null;
        _clearTrackedWrites();
        if (_activeInteraction != null) {
          _cancelActiveInteraction(
            AlgorithmControllerCanvasCancelReason.reconnect,
          );
        } else if (isStreamEvent && _hasHostChrome && mounted) {
          setState(() {});
        }
    }
  }

  Slot _currentLiveSlot() {
    final state = _cubit?.state;
    if (state is DistingStateSynchronized &&
        !state.loading &&
        (!_everSynchronized ||
            identical(state.disting, _lastSynchronizedDisting)) &&
        widget.slotIndex >= 0 &&
        widget.slotIndex < state.slots.length) {
      final liveSlot = state.slots[widget.slotIndex];
      if (AlgorithmControllerCanvasSlotIdentity.fromSlot(
            widget.slotIndex,
            liveSlot,
          ) ==
          _slotIdentity) {
        return liveSlot;
      }
    }
    return widget.slot;
  }

  bool _isSessionLive() {
    if (_disposed || !mounted) return false;
    final cubit = _cubit;
    if (cubit == null || cubit.isClosed) return false;

    final state = cubit.state;
    switch (state) {
      case DistingStateSynchronized(
        :final disting,
        :final loading,
        :final slots,
      ):
        if (loading) return false;
        if (_everSynchronized &&
            !identical(disting, _lastSynchronizedDisting)) {
          return false;
        }
        if (widget.slotIndex < 0 || widget.slotIndex >= slots.length) {
          return false;
        }
        final liveSlotIdentity = AlgorithmControllerCanvasSlotIdentity.fromSlot(
          widget.slotIndex,
          slots[widget.slotIndex],
        );
        if (liveSlotIdentity != _slotIdentity) return false;
        return true;
      case DistingStateInitial():
        return !_everSynchronized && !_connectionInvalidated;
      case DistingStateSelectDevice():
      case DistingStateConnected():
        return false;
    }
  }

  AlgorithmControllerCanvasCancelReason? _invalidationReasonFor(
    _ActiveCanvasInteraction active,
  ) {
    if (_disposed || !mounted) {
      return AlgorithmControllerCanvasCancelReason.disposed;
    }
    final cubit = _cubit;
    if (cubit == null || cubit.isClosed) {
      return AlgorithmControllerCanvasCancelReason.reconnect;
    }
    final state = cubit.state;
    if (active.wasSynchronized) {
      if (state is! DistingStateSynchronized ||
          state.loading ||
          !identical(state.disting, active.distingManager)) {
        return AlgorithmControllerCanvasCancelReason.reconnect;
      }
      if (widget.slotIndex < 0 ||
          widget.slotIndex >= state.slots.length ||
          AlgorithmControllerCanvasSlotIdentity.fromSlot(
                widget.slotIndex,
                state.slots[widget.slotIndex],
              ) !=
              active.capturedSlotIdentity) {
        return AlgorithmControllerCanvasCancelReason.slotChanged;
      }
    } else if (state is! DistingStateInitial || _connectionInvalidated) {
      return AlgorithmControllerCanvasCancelReason.reconnect;
    }

    if (active.capturedSlotIdentity != _slotIdentity) {
      return AlgorithmControllerCanvasCancelReason.slotChanged;
    }
    if (active.generation != _sessionGeneration ||
        !_isCapturedTargetStillConsistent(active)) {
      return AlgorithmControllerCanvasCancelReason.bindingChanged;
    }
    return null;
  }

  _GuardParameterSnapshot _readGuardSnapshot(Slot slot, int parameterNumber) {
    final info = slot.parameters.byParameterNumber(parameterNumber);
    if (info == null) {
      return (exists: false, value: 0, isDisabled: true, min: 0, max: 0);
    }
    final slotVal = slot.values.byParameterNumber(parameterNumber);
    return (
      exists: true,
      value: slotVal?.value ?? info.defaultValue,
      isDisabled: slotVal?.isDisabled ?? false,
      min: info.min,
      max: info.max,
    );
  }

  Map<int, _GuardParameterSnapshot> _captureGuardSnapshots(
    List<int> guardParameters,
    Slot slot,
  ) {
    if (guardParameters.isEmpty) return const {};
    return {
      for (final parameterNumber in guardParameters)
        parameterNumber: _readGuardSnapshot(slot, parameterNumber),
    };
  }

  bool _areGuardSnapshotsUnchanged(
    Map<int, _GuardParameterSnapshot> captured,
    Slot liveSlot,
  ) {
    for (final entry in captured.entries) {
      if (_readGuardSnapshot(liveSlot, entry.key) != entry.value) {
        return false;
      }
    }
    return true;
  }

  void _clearTrackedWrites({bool clearUntrustedStrings = true}) {
    _trackedWrites.clear();
    if (clearUntrustedStrings) {
      _untrustedDeviceStringParams.clear();
    }
  }

  void _releaseRequestedOverrideForTarget(String targetId) {
    for (final tracked in _trackedWrites.values) {
      if (tracked.targetId == targetId) {
        tracked.useRequestedOverride = false;
      }
    }
  }

  bool _reconcileTrackedWritesWithLiveSlot(Slot liveSlot) {
    if (_trackedWrites.isEmpty) return false;
    var changed = false;
    for (final entry in _trackedWrites.entries) {
      final parameterNumber = entry.key;
      final tracked = entry.value;
      final info = liveSlot.parameters.byParameterNumber(parameterNumber);
      final currentParam = liveSlot.values.byParameterNumber(parameterNumber);
      final currentValue = currentParam?.value ?? info?.defaultValue;
      if (currentValue != tracked.observedSlotValueAtWrite ||
          !identical(currentParam, tracked.observedSlotParamAtWrite)) {
        tracked.useRequestedOverride = false;
        tracked.observedSlotValueAtWrite = currentValue;
        tracked.observedSlotParamAtWrite = currentParam;
        changed = true;
      }
    }
    return changed;
  }

  bool _reconcileWheelSessionWithLiveSlot(Slot liveSlot) {
    final session = _wheelSession;
    if (session == null) return false;
    final parameterNumber = session.binding.parameterNumber;
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    final liveParamValue = liveSlot.values.byParameterNumber(parameterNumber);
    final liveValue = liveParamValue?.value ?? info?.defaultValue;
    if (liveValue == null) return false;
    if (!identical(liveParamValue, session.lastSlotParamValue) ||
        liveValue != session.lastObservedSlotValue) {
      final hadOverride = session.lastWrittenValue != null;
      session.lastWrittenValue = null;
      session.lastSlotParamValue = liveParamValue;
      session.lastObservedSlotValue = liveValue;
      return hadOverride;
    }
    return false;
  }

  bool _reconcilePanZoomSessionWithLiveSlot(Slot liveSlot) {
    final session = _activePanZoomSession;
    if (session == null) return false;
    final parameterNumber = session.binding.parameterNumber;
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    final liveParamValue = liveSlot.values.byParameterNumber(parameterNumber);
    final liveValue = liveParamValue?.value ?? info?.defaultValue;
    if (liveValue == null) return false;
    if (!identical(liveParamValue, session.lastSlotParamValue) ||
        liveValue != session.lastObservedSlotValue) {
      final hadOverride = session.lastWrittenValue != null;
      session.lastWrittenValue = null;
      session.lastSlotParamValue = liveParamValue;
      session.lastObservedSlotValue = liveValue;
      return hadOverride;
    }
    return false;
  }

  bool _isPanZoomSessionStillValid(
    _ActivePanZoomWheelSession session, {
    Slot? liveSlotOverride,
  }) {
    if (!_isSessionLive() ||
        session.sessionGeneration != _sessionGeneration ||
        session.slotIdentity != _slotIdentity) {
      return false;
    }
    final liveTarget = _findTargetById(session.targetId);
    if (liveTarget == null ||
        !liveTarget.enabled ||
        !isCanvasTargetValid(liveTarget) ||
        liveTarget.wheel == null ||
        !liveTarget.wheel!.acceptPanZoom ||
        liveTarget.wheel != session.binding ||
        !const ListEquality<int>().equals(
          liveTarget.guardParameterNumbers,
          session.guardParameterNumbers,
        )) {
      return false;
    }
    final liveSlot = liveSlotOverride ?? _currentLiveSlot();
    if (!_areGuardSnapshotsUnchanged(session.capturedGuardValues, liveSlot)) {
      return false;
    }
    final liveRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: session.binding.parameterNumber,
      minimumOverride: session.binding.minimum,
      maximumOverride: session.binding.maximum,
      step: session.binding.step,
      bindingEnabled: session.binding.enabled,
    );
    return liveRange != null;
  }

  void _recordAndDispatchWrite({
    required String targetId,
    required int parameterNumber,
    required int value,
    required bool changing,
    required Slot liveSlot,
    required List<int> guardParameters,
  }) {
    if (!widget.node.showReadout && widget.node.selectionSlider == null) {
      widget.onWriteParameter(parameterNumber, value, changing: changing);
      return;
    }

    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    final preParam = liveSlot.values.byParameterNumber(parameterNumber);
    final preValue = preParam?.value ?? info?.defaultValue;

    // Any canvas-edited parameter's cached device display string may no longer
    // correspond to the requested or optimistically emitted value. Marking it
    // untrusted ensures string-backed parameters display explicit raw values
    // and metadata-backed parameters (e.g. Gain in dB) format directly from
    // metadata rather than showing a stale string.
    _untrustedDeviceStringParams.add(parameterNumber);

    final tracked = _TrackedCanvasWrite(
      targetId: targetId,
      parameterNumber: parameterNumber,
      requestedValue: value,
      observedSlotValueAtWrite: preValue,
      observedSlotParamAtWrite: preParam,
      useRequestedOverride: true,
    );
    _trackedWrites[parameterNumber] = tracked;

    widget.onWriteParameter(parameterNumber, value, changing: changing);

    final postSlot = _currentLiveSlot();
    final postParam = postSlot.values.byParameterNumber(parameterNumber);
    final postValue = postParam?.value ?? info?.defaultValue;
    if (postValue == value ||
        postValue != preValue ||
        !identical(postParam, preParam)) {
      // App/Cubit state already moved past the pre-write snapshot (e.g.
      // synchronous optimistic emit). Follow app state rather than holding a
      // hard local override, without claiming device confirmation.
      tracked.useRequestedOverride = false;
      tracked.observedSlotValueAtWrite = postValue;
      tracked.observedSlotParamAtWrite = postParam;
    }
  }

  int? _resolveDragAxisValue({
    required Slot slot,
    required AlgorithmControllerCanvasAxisBinding axis,
    required _ActiveCanvasInteraction active,
    required Offset localPosition,
    required Size canvasSize,
    required bool isX,
  }) {
    if (active.preserveGrabOffset) {
      final initialValue = isX ? active.initialX : active.initialY;
      if (initialValue == null) return null;
      final normalizedDelta = isX
          ? (localPosition.dx - active.downPosition.dx) / canvasSize.width
          : (localPosition.dy - active.downPosition.dy) / canvasSize.height;
      return resolveCanvasRelativeAxisValue(
        slot: slot,
        axis: axis,
        initialValue: initialValue,
        normalizedDelta: normalizedDelta,
      );
    }
    final normalizedCoordinate = isX
        ? localPosition.dx / canvasSize.width
        : localPosition.dy / canvasSize.height;
    return resolveCanvasAxisValue(
      slot: slot,
      axis: axis,
      normalizedCoordinate: normalizedCoordinate,
    );
  }

  _CanvasModifierYDragMode _resolveModifierYDragMode() {
    if (widget.node.enableAltYDrag && HardwareKeyboard.instance.isAltPressed) {
      return _CanvasModifierYDragMode.alt;
    }
    if (widget.node.enableShiftYDrag &&
        HardwareKeyboard.instance.isShiftPressed) {
      return _CanvasModifierYDragMode.shift;
    }
    return _CanvasModifierYDragMode.none;
  }

  AlgorithmControllerCanvasAxisBinding? _modifierYAxisForTarget(
    AlgorithmControllerCanvasTarget target,
    _CanvasModifierYDragMode mode,
  ) {
    return switch (mode) {
      _CanvasModifierYDragMode.none => null,
      _CanvasModifierYDragMode.alt => target.altYAxis,
      _CanvasModifierYDragMode.shift => target.shiftYAxis,
    };
  }

  bool _isCapturedTargetStillConsistent(
    _ActiveCanvasInteraction active, {
    Slot? liveSlotOverride,
  }) {
    final current = _findTargetById(active.capturedTarget.id);
    if (current == null || !current.enabled || !isCanvasTargetValid(current)) {
      return false;
    }
    if (current.xAxis != active.capturedTarget.xAxis ||
        current.yAxis != active.capturedTarget.yAxis ||
        current.shiftYAxis != active.capturedTarget.shiftYAxis ||
        current.altYAxis != active.capturedTarget.altYAxis ||
        current.wheel != active.capturedTarget.wheel ||
        !const ListEquality<int>().equals(
          current.guardParameterNumbers,
          active.capturedTarget.guardParameterNumbers,
        )) {
      return false;
    }
    final liveSlot = liveSlotOverride ?? _currentLiveSlot();
    if (!_areGuardSnapshotsUnchanged(active.capturedGuardValues, liveSlot)) {
      return false;
    }
    if (active.initialX != null && current.xAxis != null) {
      final range = resolveWritableParameterRange(
        slot: liveSlot,
        parameterNumber: current.xAxis!.parameterNumber,
        minimumOverride: current.xAxis!.minimum,
        maximumOverride: current.xAxis!.maximum,
        step: current.xAxis!.step,
        bindingEnabled: current.xAxis!.enabled,
      );
      if (range == null) return false;
    }
    if (active.initialY != null && current.yAxis != null) {
      final range = resolveWritableParameterRange(
        slot: liveSlot,
        parameterNumber: current.yAxis!.parameterNumber,
        minimumOverride: current.yAxis!.minimum,
        maximumOverride: current.yAxis!.maximum,
        step: current.yAxis!.step,
        bindingEnabled: current.yAxis!.enabled,
      );
      if (range == null) return false;
    }
    final modifierAxis = _modifierYAxisForTarget(current, active.modifierYMode);
    if (active.initialModifierY != null && modifierAxis != null) {
      final range = resolveWritableParameterRange(
        slot: liveSlot,
        parameterNumber: modifierAxis.parameterNumber,
        minimumOverride: modifierAxis.minimum,
        maximumOverride: modifierAxis.maximum,
        step: modifierAxis.step,
        bindingEnabled: modifierAxis.enabled,
      );
      if (range == null) return false;
    }
    return true;
  }

  AlgorithmControllerCanvasTarget? _findTargetById(String id) {
    for (final target in widget.node.targets) {
      if (target.id == id) return target;
    }
    return null;
  }

  void _syncFocusNodes() {
    final activeIds = {
      for (final target in widget.node.targets)
        if (isCanvasTargetValid(target)) target.id,
    };
    final removedIds = _focusNodes.keys
        .where((id) => !activeIds.contains(id))
        .toList();
    for (final id in removedIds) {
      _focusNodes.remove(id)?.dispose();
    }
    for (final target in widget.node.targets) {
      if (!isCanvasTargetValid(target)) continue;
      _focusNodes.putIfAbsent(
        target.id,
        () => FocusNode(
          debugLabel: 'algorithm-controller-canvas-target:${target.id}',
        ),
      );
    }
  }

  RenderBox? _canvasRenderBox() {
    final renderObject = _canvasKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject;
    }
    return null;
  }

  Offset? _localPositionFromGlobal(Offset globalPosition) {
    final box = _canvasRenderBox();
    if (box == null) return null;
    return box.globalToLocal(globalPosition);
  }

  bool _isPrimaryMouseDown(PointerDownEvent event) {
    return event.kind == PointerDeviceKind.mouse &&
        event.buttons == kPrimaryMouseButton;
  }

  bool _canAcceptPointerDown(PointerDownEvent event) {
    if (!_isPrimaryMouseDown(event)) return false;
    if (_activeInteraction != null || !_isSessionLive()) return false;
    final box = _canvasRenderBox();
    if (box == null) return false;
    final localPosition = box.globalToLocal(event.position);
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    return hits.isNotEmpty;
  }

  bool _hasWritableAxis(
    AlgorithmControllerCanvasTarget target,
    Slot liveSlot, {
    _CanvasModifierYDragMode modifierYMode = _CanvasModifierYDragMode.none,
  }) {
    if (modifierYMode != _CanvasModifierYDragMode.none) {
      final modifierAxis = _modifierYAxisForTarget(target, modifierYMode);
      if (modifierAxis != null) {
        return resolveWritableParameterRange(
              slot: liveSlot,
              parameterNumber: modifierAxis.parameterNumber,
              minimumOverride: modifierAxis.minimum,
              maximumOverride: modifierAxis.maximum,
              step: modifierAxis.step,
              bindingEnabled: modifierAxis.enabled,
            ) !=
            null;
      }
      return false;
    }
    if (target.xAxis case final xAxis?) {
      if (resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: xAxis.parameterNumber,
            minimumOverride: xAxis.minimum,
            maximumOverride: xAxis.maximum,
            step: xAxis.step,
            bindingEnabled: xAxis.enabled,
          ) !=
          null) {
        return true;
      }
    }
    if (target.yAxis case final yAxis?) {
      if (resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: yAxis.parameterNumber,
            minimumOverride: yAxis.minimum,
            maximumOverride: yAxis.maximum,
            step: yAxis.step,
            bindingEnabled: yAxis.enabled,
          ) !=
          null) {
        return true;
      }
    }
    return false;
  }

  AlgorithmControllerCanvasTarget _resolveFrontHit(
    List<AlgorithmControllerCanvasTarget> hits,
  ) {
    if (!widget.node.cycleOverlappingSelection) {
      return hits.first;
    }
    if (_focusedTargetId != null) {
      final focused = hits.firstWhereOrNull((t) => t.id == _focusedTargetId);
      if (focused != null) return focused;
    }
    if (_selectedTargetId != null) {
      final selected = hits.firstWhereOrNull((t) => t.id == _selectedTargetId);
      if (selected != null) return selected;
    }
    return hits.first;
  }

  AlgorithmControllerCanvasTarget _resolveDragTarget(
    List<AlgorithmControllerCanvasTarget> hits,
    Slot liveSlot, {
    _CanvasModifierYDragMode modifierYMode = _CanvasModifierYDragMode.none,
  }) {
    if (!widget.node.cycleOverlappingSelection) {
      return hits.first;
    }
    if (_focusedTargetId != null) {
      final focused = hits.firstWhereOrNull((t) => t.id == _focusedTargetId);
      if (focused != null &&
          _hasWritableAxis(focused, liveSlot, modifierYMode: modifierYMode)) {
        return focused;
      }
    }
    if (_selectedTargetId != null) {
      final selected = hits.firstWhereOrNull((t) => t.id == _selectedTargetId);
      if (selected != null &&
          _hasWritableAxis(selected, liveSlot, modifierYMode: modifierYMode)) {
        return selected;
      }
    }
    if (_focusedTargetId != null) {
      final focused = hits.firstWhereOrNull((t) => t.id == _focusedTargetId);
      if (focused != null) return focused;
    }
    if (_selectedTargetId != null) {
      final selected = hits.firstWhereOrNull((t) => t.id == _selectedTargetId);
      if (selected != null) return selected;
    }
    return hits.first;
  }

  void _handleBackgroundPointerDown(PointerDownEvent event) {
    if (!_isPrimaryMouseDown(event)) return;
    final box = _canvasRenderBox();
    if (box == null) return;
    final localPosition = box.globalToLocal(event.position);
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    if (hits.isEmpty) {
      _lastStackClick = null;
      _lastTargetClick = null;
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!_isPrimaryMouseDown(event)) return;
    if (_activeInteraction != null || !_isSessionLive()) return;
    final box = _canvasRenderBox();
    if (box == null) return;
    final localPosition = box.globalToLocal(event.position);
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    if (hits.isEmpty) return;

    _wheelSession = null;
    _cancelActivePanZoomSession();
    _invalidateSelectionSliderSession();

    final liveSlot = _currentLiveSlot();
    final modifierYMode = _resolveModifierYDragMode();
    final isModifierYDrag = modifierYMode != _CanvasModifierYDragMode.none;
    final capturedTarget = _resolveDragTarget(
      hits,
      liveSlot,
      modifierYMode: modifierYMode,
    );

    final xRange = isModifierYDrag || capturedTarget.xAxis == null
        ? null
        : resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: capturedTarget.xAxis!.parameterNumber,
            minimumOverride: capturedTarget.xAxis!.minimum,
            maximumOverride: capturedTarget.xAxis!.maximum,
            step: capturedTarget.xAxis!.step,
            bindingEnabled: capturedTarget.xAxis!.enabled,
          );
    final yRange = isModifierYDrag || capturedTarget.yAxis == null
        ? null
        : resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: capturedTarget.yAxis!.parameterNumber,
            minimumOverride: capturedTarget.yAxis!.minimum,
            maximumOverride: capturedTarget.yAxis!.maximum,
            step: capturedTarget.yAxis!.step,
            bindingEnabled: capturedTarget.yAxis!.enabled,
          );
    final modifierYAxis = _modifierYAxisForTarget(
      capturedTarget,
      modifierYMode,
    );
    final modifierYRange = modifierYAxis == null
        ? null
        : resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: modifierYAxis.parameterNumber,
            minimumOverride: modifierYAxis.minimum,
            maximumOverride: modifierYAxis.maximum,
            step: modifierYAxis.step,
            bindingEnabled: modifierYAxis.enabled,
          );

    final state = _cubit?.state;
    final wasSynchronized = state is DistingStateSynchronized;
    final distingManager = state is DistingStateSynchronized
        ? state.disting
        : null;

    _activeInteraction = _ActiveCanvasInteraction(
      pointer: event.pointer,
      generation: _sessionGeneration,
      downPosition: localPosition,
      downHitTargets: hits,
      capturedTarget: capturedTarget,
      capturedSlotIdentity: _slotIdentity,
      capturedGuardValues: _captureGuardSnapshots(
        capturedTarget.guardParameterNumbers,
        liveSlot,
      ),
      wasSynchronized: wasSynchronized,
      distingManager: distingManager,
      preserveGrabOffset: widget.node.preserveGrabOffset,
      initialX: xRange?.value,
      initialY: yRange?.value,
      modifierYMode: modifierYMode,
      initialModifierY: modifierYRange?.value,
    );
    if (!_canvasFocusNode.hasFocus && _canvasFocusNode.canRequestFocus) {
      _canvasFocusNode.requestFocus();
    }
  }

  /// Returns `true` when drag capture is active, `false` when still below
  /// threshold, and `null` when the interaction was cancelled/rejected.
  bool? _handlePointerMove(PointerMoveEvent event) {
    final active = _activeInteraction;
    if (active == null || active.pointer != event.pointer) return null;
    final invalidReason = _invalidationReasonFor(active);
    if (invalidReason != null) {
      _cancelActiveInteraction(invalidReason);
      return null;
    }

    final box = _canvasRenderBox();
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      _cancelActiveInteraction(
        AlgorithmControllerCanvasCancelReason.bindingChanged,
      );
      return null;
    }
    final localPosition = box.globalToLocal(event.position);
    final target = active.capturedTarget;

    if (!active.dragging) {
      final threshold =
          widget.node.dragThreshold.isFinite && widget.node.dragThreshold >= 0
          ? widget.node.dragThreshold
          : 4.0;
      if ((localPosition - active.downPosition).distance < threshold) {
        return false;
      }

      final modifierAxis = _modifierYAxisForTarget(
        target,
        active.modifierYMode,
      );
      final hasWritableAxis = active.isModifierYDrag
          ? (modifierAxis != null && active.initialModifierY != null)
          : ((target.xAxis != null && active.initialX != null) ||
                (target.yAxis != null && active.initialY != null));
      if (!hasWritableAxis) {
        _activeInteraction = null;
        return null;
      }

      active.dragging = true;
      _lastStackClick = null;
      _lastTargetClick = null;
      _wheelReadoutTargetId = null;
      setState(() {
        _activeDragTargetId = target.id;
        if (target.selectable) {
          _selectedTargetId = target.id;
        }
      });
      _focusTarget(target);
      widget.onInteraction?.call(
        AlgorithmControllerCanvasInteractionEvent(
          type: AlgorithmControllerCanvasInteractionEventType.dragStart,
          targetId: target.id,
          pointer: active.pointer,
        ),
      );
    }

    _applyDragPosition(active, localPosition, box.size, changing: true);
    return true;
  }

  void _handlePointerUp(PointerUpEvent event) {
    final active = _activeInteraction;
    if (active == null || active.pointer != event.pointer) return;

    // Clear active state before any callbacks or writes so late or re-entrant
    // events can never observe or repeat a terminal transition.
    _activeInteraction = null;
    final wasDragging = active.dragging;
    if (_activeDragTargetId != null) {
      setState(() => _activeDragTargetId = null);
    }

    final invalidReason = _invalidationReasonFor(active);
    if (invalidReason != null) {
      _lastStackClick = null;
      _lastTargetClick = null;
      if (invalidReason ==
          AlgorithmControllerCanvasCancelReason.bindingChanged) {
        _releaseRequestedOverrideForTarget(active.capturedTarget.id);
      } else {
        _clearTrackedWrites();
      }
      if (wasDragging) {
        widget.onInteraction?.call(
          AlgorithmControllerCanvasInteractionEvent(
            type: AlgorithmControllerCanvasInteractionEventType.dragCancel,
            targetId: active.capturedTarget.id,
            pointer: active.pointer,
            cancelReason: invalidReason,
          ),
        );
      }
      return;
    }

    if (!wasDragging) {
      final onDoubleClick = widget.onTargetDoubleClick;
      final clickedTarget = active.capturedTarget;
      _handleClickSelection(active);
      if (onDoubleClick != null && _isSessionLive()) {
        final previousClick = _lastTargetClick;
        final isDoubleClick =
            previousClick != null &&
            previousClick.targetId == clickedTarget.id &&
            previousClick.generation == _sessionGeneration &&
            event.timeStamp >= previousClick.timeStamp &&
            (event.timeStamp - previousClick.timeStamp) <= kDoubleTapTimeout &&
            (active.downPosition - previousClick.localPosition).distance <=
                kDoubleTapSlop;
        if (isDoubleClick) {
          _lastTargetClick = null;
          final liveTarget = _findTargetById(clickedTarget.id);
          if (liveTarget != null &&
              liveTarget.enabled &&
              isCanvasTargetValid(liveTarget)) {
            onDoubleClick(clickedTarget.id);
          }
        } else {
          _lastTargetClick = _LastTargetClick(
            targetId: clickedTarget.id,
            localPosition: active.downPosition,
            timeStamp: event.timeStamp,
            generation: _sessionGeneration,
          );
        }
      }
      return;
    }

    final box = _canvasRenderBox();
    final target = active.capturedTarget;
    final liveSlot = _currentLiveSlot();

    if (active.isModifierYDrag) {
      final modifierAxis = _modifierYAxisForTarget(
        target,
        active.modifierYMode,
      );
      int? finalModifierY = active.lastModifierY;
      if (box != null &&
          box.size.width > 0 &&
          box.size.height > 0 &&
          modifierAxis != null &&
          active.initialModifierY != null) {
        final localPosition = box.globalToLocal(event.position);
        final computed = resolveCanvasRelativeAxisValue(
          slot: liveSlot,
          axis: modifierAxis,
          initialValue: active.initialModifierY!,
          normalizedDelta:
              (localPosition.dy - active.downPosition.dy) / box.size.height,
        );
        if (computed != null) {
          if (computed != active.lastModifierY) {
            active.dirtyModifierY = true;
          }
          finalModifierY = computed;
        }
      }

      if (modifierAxis != null &&
          active.dirtyModifierY &&
          finalModifierY != null) {
        _recordAndDispatchWrite(
          targetId: target.id,
          parameterNumber: modifierAxis.parameterNumber,
          value: finalModifierY,
          changing: false,
          liveSlot: liveSlot,
          guardParameters: target.guardParameterNumbers,
        );
      }
      if ((widget.node.showReadout || widget.node.selectionSlider != null) &&
          mounted) {
        setState(() {});
      }

      widget.onInteraction?.call(
        AlgorithmControllerCanvasInteractionEvent(
          type: AlgorithmControllerCanvasInteractionEventType.dragEnd,
          targetId: target.id,
          pointer: active.pointer,
          yValue: active.dirtyModifierY ? finalModifierY : null,
        ),
      );
      return;
    }

    int? finalX = active.lastX;
    int? finalY = active.lastY;

    if (box != null && box.size.width > 0 && box.size.height > 0) {
      final localPosition = box.globalToLocal(event.position);
      if (target.xAxis case final xAxis? when active.initialX != null) {
        final computed = _resolveDragAxisValue(
          slot: liveSlot,
          axis: xAxis,
          active: active,
          localPosition: localPosition,
          canvasSize: box.size,
          isX: true,
        );
        if (computed != null) {
          if (computed != active.lastX) {
            active.dirtyX = true;
          }
          finalX = computed;
        }
      }
      if (target.yAxis case final yAxis? when active.initialY != null) {
        final computed = _resolveDragAxisValue(
          slot: liveSlot,
          axis: yAxis,
          active: active,
          localPosition: localPosition,
          canvasSize: box.size,
          isX: false,
        );
        if (computed != null) {
          if (computed != active.lastY) {
            active.dirtyY = true;
          }
          finalY = computed;
        }
      }
    }

    if (target.xAxis case final xAxis? when active.dirtyX && finalX != null) {
      _recordAndDispatchWrite(
        targetId: target.id,
        parameterNumber: xAxis.parameterNumber,
        value: finalX,
        changing: false,
        liveSlot: liveSlot,
        guardParameters: target.guardParameterNumbers,
      );
    }
    if (target.yAxis case final yAxis?
        when active.dirtyY &&
            finalY != null &&
            _invalidationReasonFor(active) == null) {
      final currentSlot = _currentLiveSlot();
      _recordAndDispatchWrite(
        targetId: target.id,
        parameterNumber: yAxis.parameterNumber,
        value: finalY,
        changing: false,
        liveSlot: currentSlot,
        guardParameters: target.guardParameterNumbers,
      );
    }
    if (widget.node.showReadout && mounted) {
      setState(() {});
    }

    widget.onInteraction?.call(
      AlgorithmControllerCanvasInteractionEvent(
        type: AlgorithmControllerCanvasInteractionEventType.dragEnd,
        targetId: target.id,
        pointer: active.pointer,
        xValue: active.dirtyX ? finalX : null,
        yValue: active.dirtyY ? finalY : null,
      ),
    );
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    final active = _activeInteraction;
    if (active == null || active.pointer != event.pointer) return;
    _cancelActiveInteraction(
      AlgorithmControllerCanvasCancelReason.pointerCancel,
    );
  }

  void _handleGestureRejected(int pointer) {
    final active = _activeInteraction;
    if (active == null || active.pointer != pointer) return;
    _cancelActiveInteraction(
      AlgorithmControllerCanvasCancelReason.gestureRejected,
    );
  }

  bool _isSameSessionCancelReason(
    AlgorithmControllerCanvasCancelReason reason,
  ) {
    return switch (reason) {
      AlgorithmControllerCanvasCancelReason.escapeKey ||
      AlgorithmControllerCanvasCancelReason.pointerCancel ||
      AlgorithmControllerCanvasCancelReason.gestureRejected => true,
      AlgorithmControllerCanvasCancelReason.slotChanged ||
      AlgorithmControllerCanvasCancelReason.bindingChanged ||
      AlgorithmControllerCanvasCancelReason.reconnect ||
      AlgorithmControllerCanvasCancelReason.disposed => false,
    };
  }

  void _cancelActiveInteraction(
    AlgorithmControllerCanvasCancelReason reason, {
    bool notifyRebuild = true,
  }) {
    final active = _activeInteraction;
    _activeInteraction = null;
    _lastStackClick = null;
    _lastTargetClick = null;
    if (!_isSameSessionCancelReason(reason)) {
      if (reason == AlgorithmControllerCanvasCancelReason.bindingChanged &&
          active != null) {
        _releaseRequestedOverrideForTarget(active.capturedTarget.id);
      } else {
        _clearTrackedWrites();
      }
    }
    _recognizer?.cancelActivePointer();

    if (active == null) {
      if (_activeDragTargetId != null && notifyRebuild && mounted) {
        setState(() => _activeDragTargetId = null);
      } else {
        _activeDragTargetId = null;
      }
      return;
    }

    final wasDragging = active.dragging;
    if (_activeDragTargetId != null) {
      if (notifyRebuild && mounted) {
        setState(() => _activeDragTargetId = null);
      } else {
        _activeDragTargetId = null;
      }
    }

    int? finalizedX;
    int? finalizedY;
    if (wasDragging &&
        _isSameSessionCancelReason(reason) &&
        _invalidationReasonFor(active) == null) {
      final target = active.capturedTarget;
      if (active.isModifierYDrag) {
        final modifierAxis = _modifierYAxisForTarget(
          target,
          active.modifierYMode,
        );
        if (modifierAxis != null &&
            active.dirtyModifierY &&
            active.lastModifierY != null) {
          final liveSlot = _currentLiveSlot();
          final modifierYRange = resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: modifierAxis.parameterNumber,
            minimumOverride: modifierAxis.minimum,
            maximumOverride: modifierAxis.maximum,
            step: modifierAxis.step,
            bindingEnabled: modifierAxis.enabled,
          );
          if (modifierYRange != null) {
            final settledModifierY = active.lastModifierY!
                .clamp(modifierYRange.minimum, modifierYRange.maximum)
                .toInt();
            finalizedY = settledModifierY;
            _recordAndDispatchWrite(
              targetId: target.id,
              parameterNumber: modifierAxis.parameterNumber,
              value: settledModifierY,
              changing: false,
              liveSlot: liveSlot,
              guardParameters: target.guardParameterNumbers,
            );
          }
        }
        if (notifyRebuild &&
            (widget.node.showReadout || widget.node.selectionSlider != null) &&
            mounted) {
          setState(() {});
        }
      } else {
        if (target.xAxis case final xAxis?
            when active.dirtyX && active.lastX != null) {
          final liveSlot = _currentLiveSlot();
          final xRange = resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: xAxis.parameterNumber,
            minimumOverride: xAxis.minimum,
            maximumOverride: xAxis.maximum,
            step: xAxis.step,
            bindingEnabled: xAxis.enabled,
          );
          if (xRange != null) {
            final settledX = active.lastX!
                .clamp(xRange.minimum, xRange.maximum)
                .toInt();
            finalizedX = settledX;
            _recordAndDispatchWrite(
              targetId: target.id,
              parameterNumber: xAxis.parameterNumber,
              value: settledX,
              changing: false,
              liveSlot: liveSlot,
              guardParameters: target.guardParameterNumbers,
            );
          }
        }
        if (target.yAxis case final yAxis?
            when active.dirtyY &&
                active.lastY != null &&
                _invalidationReasonFor(active) == null) {
          final liveSlot = _currentLiveSlot();
          final yRange = resolveWritableParameterRange(
            slot: liveSlot,
            parameterNumber: yAxis.parameterNumber,
            minimumOverride: yAxis.minimum,
            maximumOverride: yAxis.maximum,
            step: yAxis.step,
            bindingEnabled: yAxis.enabled,
          );
          if (yRange != null) {
            final settledY = active.lastY!
                .clamp(yRange.minimum, yRange.maximum)
                .toInt();
            finalizedY = settledY;
            _recordAndDispatchWrite(
              targetId: target.id,
              parameterNumber: yAxis.parameterNumber,
              value: settledY,
              changing: false,
              liveSlot: liveSlot,
              guardParameters: target.guardParameterNumbers,
            );
          }
        }
        if (notifyRebuild && widget.node.showReadout && mounted) {
          setState(() {});
        }
      }
    }

    if (wasDragging) {
      widget.onInteraction?.call(
        AlgorithmControllerCanvasInteractionEvent(
          type: AlgorithmControllerCanvasInteractionEventType.dragCancel,
          targetId: active.capturedTarget.id,
          pointer: active.pointer,
          xValue: finalizedX,
          yValue: finalizedY,
          cancelReason: reason,
        ),
      );
    }
  }

  void _applyDragPosition(
    _ActiveCanvasInteraction active,
    Offset localPosition,
    Size canvasSize, {
    required bool changing,
  }) {
    final invalidBeforeX = _invalidationReasonFor(active);
    if (invalidBeforeX != null) {
      _cancelActiveInteraction(invalidBeforeX);
      return;
    }

    final target = active.capturedTarget;
    final liveSlot = _currentLiveSlot();

    if (active.isModifierYDrag) {
      final modifierAxis = _modifierYAxisForTarget(
        target,
        active.modifierYMode,
      );
      int? writtenModifierY;
      if (modifierAxis != null && active.initialModifierY != null) {
        final nextModifierY = resolveCanvasRelativeAxisValue(
          slot: liveSlot,
          axis: modifierAxis,
          initialValue: active.initialModifierY!,
          normalizedDelta:
              (localPosition.dy - active.downPosition.dy) / canvasSize.height,
        );
        if (nextModifierY != null && nextModifierY != active.lastModifierY) {
          active.lastModifierY = nextModifierY;
          active.dirtyModifierY = true;
          writtenModifierY = nextModifierY;
          _recordAndDispatchWrite(
            targetId: target.id,
            parameterNumber: modifierAxis.parameterNumber,
            value: nextModifierY,
            changing: changing,
            liveSlot: liveSlot,
            guardParameters: target.guardParameterNumbers,
          );
        }
      }
      if (identical(_activeInteraction, active) && writtenModifierY != null) {
        if ((widget.node.showReadout || widget.node.selectionSlider != null) &&
            mounted) {
          setState(() {});
        }
        widget.onInteraction?.call(
          AlgorithmControllerCanvasInteractionEvent(
            type: AlgorithmControllerCanvasInteractionEventType.dragUpdate,
            targetId: target.id,
            pointer: active.pointer,
            yValue: writtenModifierY,
          ),
        );
      }
      return;
    }

    int? writtenX;
    int? writtenY;

    if (target.xAxis case final xAxis? when active.initialX != null) {
      final nextX = _resolveDragAxisValue(
        slot: liveSlot,
        axis: xAxis,
        active: active,
        localPosition: localPosition,
        canvasSize: canvasSize,
        isX: true,
      );
      if (nextX != null && nextX != active.lastX) {
        active.lastX = nextX;
        active.dirtyX = true;
        writtenX = nextX;
        _recordAndDispatchWrite(
          targetId: target.id,
          parameterNumber: xAxis.parameterNumber,
          value: nextX,
          changing: changing,
          liveSlot: liveSlot,
          guardParameters: target.guardParameterNumbers,
        );
      }
    }

    if (identical(_activeInteraction, active)) {
      final invalidBeforeY = _invalidationReasonFor(active);
      if (invalidBeforeY != null) {
        _cancelActiveInteraction(invalidBeforeY);
        return;
      }
      final currentSlot = _currentLiveSlot();
      if (target.yAxis case final yAxis? when active.initialY != null) {
        final nextY = _resolveDragAxisValue(
          slot: currentSlot,
          axis: yAxis,
          active: active,
          localPosition: localPosition,
          canvasSize: canvasSize,
          isX: false,
        );
        if (nextY != null && nextY != active.lastY) {
          active.lastY = nextY;
          active.dirtyY = true;
          writtenY = nextY;
          _recordAndDispatchWrite(
            targetId: target.id,
            parameterNumber: yAxis.parameterNumber,
            value: nextY,
            changing: changing,
            liveSlot: currentSlot,
            guardParameters: target.guardParameterNumbers,
          );
        }
      }
    }

    if (identical(_activeInteraction, active) &&
        (writtenX != null || writtenY != null)) {
      if (widget.node.showReadout && mounted) {
        setState(() {});
      }
      widget.onInteraction?.call(
        AlgorithmControllerCanvasInteractionEvent(
          type: AlgorithmControllerCanvasInteractionEventType.dragUpdate,
          targetId: target.id,
          pointer: active.pointer,
          xValue: writtenX,
          yValue: writtenY,
        ),
      );
    }
  }

  void _handleClickSelection(_ActiveCanvasInteraction active) {
    final selectableHits = [
      for (final target in active.downHitTargets)
        if (target.enabled && target.selectable) target,
    ];
    if (selectableHits.isEmpty) {
      _lastStackClick = null;
      return;
    }

    final AlgorithmControllerCanvasTarget chosen;
    if (widget.node.cycleOverlappingSelection && selectableHits.length > 1) {
      final stackIds = [for (final target in selectableHits) target.id];
      final previous = _lastStackClick;
      final isRepeat =
          previous != null &&
          const ListEquality<String>().equals(previous.stackIds, stackIds) &&
          (active.downPosition - previous.localPosition).distance <=
              kCanvasSameSpotClickRadius;
      final frontHit = _resolveFrontHit(selectableHits);
      if (isRepeat) {
        final currentIndex = selectableHits.indexWhere(
          (target) => target.id == frontHit.id,
        );
        chosen = currentIndex == -1
            ? selectableHits.first
            : selectableHits[(currentIndex + 1) % selectableHits.length];
      } else {
        chosen = frontHit;
      }
      _lastStackClick = _LastStackClick(
        stackIds: stackIds,
        localPosition: active.downPosition,
      );
    } else {
      _lastStackClick = null;
      chosen = selectableHits.first;
    }

    _selectTargetById(
      chosen.id,
      pointer: active.pointer,
      announce: false,
      preserveStackClick: true,
    );
  }

  void _selectTargetById(
    String targetId, {
    int? pointer,
    bool announce = true,
    bool preserveStackClick = false,
  }) {
    if (!_isSessionLive()) return;
    final target = _findTargetById(targetId);
    if (target == null ||
        !target.enabled ||
        !target.selectable ||
        !isCanvasTargetValid(target)) {
      return;
    }
    if (!preserveStackClick) {
      _lastStackClick = null;
      _lastTargetClick = null;
      _expectedFocusTargetIdFromClick = null;
    } else {
      _expectedFocusTargetIdFromClick = target.id;
    }
    if (_selectedTargetId != target.id || _wheelReadoutTargetId != null) {
      if (_selectedTargetId != target.id) {
        _invalidateSelectionSliderSession();
      }
      setState(() {
        _selectedTargetId = target.id;
        _wheelReadoutTargetId = null;
      });
    }
    _focusTarget(target);
    widget.onInteraction?.call(
      AlgorithmControllerCanvasInteractionEvent(
        type: AlgorithmControllerCanvasInteractionEventType.selected,
        targetId: target.id,
        pointer: pointer,
      ),
    );
    if (announce && mounted) {
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${target.label} selected',
        Directionality.of(context),
      );
    }
  }

  void _handleSemanticsAdjust(String targetId, String role, int direction) {
    if (!_isSessionLive()) return;
    final target = _findTargetById(targetId);
    if (target == null || !target.enabled || !isCanvasTargetValid(target)) {
      return;
    }
    final liveSlot = _currentLiveSlot();
    final ({int parameterNumber, ResolvedCanvasParameterRange range})? resolved;
    switch (role) {
      case 'X':
        final axis = target.xAxis;
        if (axis == null ||
            !axis.from.isFinite ||
            !axis.to.isFinite ||
            axis.from >= axis.to) {
          return;
        }
        final range = resolveWritableParameterRange(
          slot: liveSlot,
          parameterNumber: axis.parameterNumber,
          minimumOverride: axis.minimum,
          maximumOverride: axis.maximum,
          step: axis.step,
          bindingEnabled: axis.enabled,
        );
        resolved = range == null
            ? null
            : (parameterNumber: axis.parameterNumber, range: range);
      case 'Y':
        final axis = target.yAxis;
        if (axis == null ||
            !axis.from.isFinite ||
            !axis.to.isFinite ||
            axis.from >= axis.to) {
          return;
        }
        final range = resolveWritableParameterRange(
          slot: liveSlot,
          parameterNumber: axis.parameterNumber,
          minimumOverride: axis.minimum,
          maximumOverride: axis.maximum,
          step: axis.step,
          bindingEnabled: axis.enabled,
        );
        resolved = range == null
            ? null
            : (parameterNumber: axis.parameterNumber, range: range);
      case 'Wheel':
        final wheel = target.wheel;
        if (wheel == null) return;
        final range = resolveWritableParameterRange(
          slot: liveSlot,
          parameterNumber: wheel.parameterNumber,
          minimumOverride: wheel.minimum,
          maximumOverride: wheel.maximum,
          step: wheel.step,
          bindingEnabled: wheel.enabled,
        );
        resolved = range == null
            ? null
            : (parameterNumber: wheel.parameterNumber, range: range);
      default:
        return;
    }

    if (resolved == null) return;
    final range = resolved.range;
    final info = liveSlot.parameters.byParameterNumber(
      resolved.parameterNumber,
    );
    final currentValue = info == null
        ? range.value
        : _effectiveParameterValue(
            target.id,
            resolved.parameterNumber,
            liveSlot,
            info,
          ).clamp(range.minimum, range.maximum).toInt();
    final rawNext = currentValue + direction * range.step;
    final nextValue = quantizeAndClampCanvasValue(
      rawNext.toDouble(),
      minimum: range.minimum,
      maximum: range.maximum,
      step: range.step,
    );
    if (nextValue == currentValue) return;

    _wheelSession = null;
    _recordAndDispatchWrite(
      targetId: target.id,
      parameterNumber: resolved.parameterNumber,
      value: nextValue,
      changing: false,
      liveSlot: liveSlot,
      guardParameters: target.guardParameterNumbers,
    );
    if (widget.node.showReadout && mounted) {
      setState(() => _wheelReadoutTargetId = target.id);
    }
    if (mounted) {
      final postSlot = _currentLiveSlot();
      final formatted =
          widget.formatSemanticsValue?.call(
            postSlot,
            resolved.parameterNumber,
            nextValue,
          ) ??
          _formatReadoutValue(
            target,
            postSlot,
            resolved.parameterNumber,
            nextValue,
          );
      if (info != null && formatted != null) {
        SemanticsService.sendAnnouncement(
          View.of(context),
          '${target.label} ${info.name} $formatted',
          Directionality.of(context),
        );
      }
    }
  }

  void _focusTarget(AlgorithmControllerCanvasTarget target) {
    if (!target.enabled) return;
    final focusNode = _focusNodes[target.id];
    if (focusNode != null && focusNode.canRequestFocus) {
      focusNode.requestFocus();
    } else if (_canvasFocusNode.canRequestFocus) {
      _canvasFocusNode.requestFocus();
    }
  }

  void _handleTargetFocusChange(
    AlgorithmControllerCanvasTarget target,
    bool hasFocus,
  ) {
    if (_disposed || !mounted) return;
    if (hasFocus) {
      if (_expectedFocusTargetIdFromClick == target.id) {
        _expectedFocusTargetIdFromClick = null;
      } else {
        _expectedFocusTargetIdFromClick = null;
        _lastStackClick = null;
        _lastTargetClick = null;
      }
      if (_focusedTargetId != target.id || _wheelReadoutTargetId != null) {
        setState(() {
          _focusedTargetId = target.id;
          _wheelReadoutTargetId = null;
        });
      }
    } else if (_focusedTargetId == target.id) {
      setState(() => _focusedTargetId = null);
    }
  }

  void _handlePointerHover(PointerEvent event) {
    if (_disposed || !mounted || !widget.node.isInteractive) return;
    final box = _canvasRenderBox();
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      if (_hoveredTargetId != null || _hoveredTargetWheelEligible) {
        setState(() {
          _hoveredTargetId = null;
          _hoveredTargetWheelEligible = false;
        });
      }
      return;
    }
    final localPosition = box.globalToLocal(event.position);
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    final String? nextHoveredId;
    final bool nextWheelEligible;
    if (hits.isEmpty) {
      nextHoveredId = null;
      nextWheelEligible = false;
    } else {
      nextHoveredId = _resolveFrontHit(hits).id;
      if (hits.length == 1 && hits.single.wheel != null && _isSessionLive()) {
        final wheel = hits.single.wheel!;
        nextWheelEligible =
            resolveWritableParameterRange(
              slot: _currentLiveSlot(),
              parameterNumber: wheel.parameterNumber,
              minimumOverride: wheel.minimum,
              maximumOverride: wheel.maximum,
              step: wheel.step,
              bindingEnabled: wheel.enabled,
            ) !=
            null;
      } else {
        nextWheelEligible = false;
      }
    }
    if (nextHoveredId != _hoveredTargetId ||
        nextWheelEligible != _hoveredTargetWheelEligible) {
      setState(() {
        _hoveredTargetId = nextHoveredId;
        _hoveredTargetWheelEligible = nextWheelEligible;
      });
    }
  }

  void _handlePointerExit(PointerExitEvent event) {
    if (_disposed || !mounted) return;
    _wheelSession?.accumulatedDy = 0.0;
    if (_hoveredTargetId != null || _hoveredTargetWheelEligible) {
      setState(() {
        _hoveredTargetId = null;
        _hoveredTargetWheelEligible = false;
      });
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (event.kind != PointerDeviceKind.mouse) return;
    if (!event.scrollDelta.dy.isFinite ||
        event.scrollDelta.dy == 0 ||
        !event.scrollDelta.dx.isFinite ||
        event.scrollDelta.dx.abs() >= event.scrollDelta.dy.abs()) {
      return;
    }
    if (!_isSessionLive()) {
      _wheelSession = null;
      return;
    }

    final box = _canvasRenderBox();
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      _wheelSession = null;
      return;
    }

    final localPosition = _localPositionFromGlobal(event.position);
    if (localPosition == null) {
      _wheelSession = null;
      return;
    }

    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    // Only consume wheel when exactly one enabled target is unambiguously hit.
    if (hits.length != 1) {
      _wheelSession = null;
      return;
    }

    final target = hits.single;
    final wheel = target.wheel;
    if (wheel == null) {
      _wheelSession = null;
      return;
    }

    final liveSlot = _currentLiveSlot();
    final previewRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: wheel.parameterNumber,
      minimumOverride: wheel.minimum,
      maximumOverride: wheel.maximum,
      step: wheel.step,
      bindingEnabled: wheel.enabled,
    );
    if (previewRange == null) {
      _wheelSession = null;
      return;
    }

    final capturedGuardsAtSignal = _captureGuardSnapshots(
      target.guardParameterNumbers,
      liveSlot,
    );

    if (_wheelSession case final existing?) {
      if (existing.targetId != target.id ||
          existing.binding != wheel ||
          existing.slotIdentity != _slotIdentity ||
          existing.sessionGeneration != _sessionGeneration ||
          !_areGuardSnapshotsUnchanged(
            existing.capturedGuardValues,
            liveSlot,
          )) {
        _wheelSession = null;
      }
    }

    final generation = _sessionGeneration;
    final targetId = target.id;
    final expectedSlotIdentity = _slotIdentity;
    GestureBinding.instance.pointerSignalResolver.register(event, (signal) {
      if (signal is! PointerScrollEvent) return;
      if (signal.kind != PointerDeviceKind.mouse) return;
      if (!_isSessionLive() ||
          generation != _sessionGeneration ||
          expectedSlotIdentity != _slotIdentity) {
        _wheelSession = null;
        return;
      }
      _cancelActivePanZoomSession();
      final liveTarget = _findTargetById(targetId);
      if (liveTarget == null ||
          !liveTarget.enabled ||
          !isCanvasTargetValid(liveTarget) ||
          liveTarget.wheel == null ||
          liveTarget.wheel != wheel ||
          !const ListEquality<int>().equals(
            liveTarget.guardParameterNumbers,
            target.guardParameterNumbers,
          )) {
        _wheelSession = null;
        return;
      }

      final currentSlot = _currentLiveSlot();
      if (!_areGuardSnapshotsUnchanged(capturedGuardsAtSignal, currentSlot)) {
        _wheelSession = null;
        return;
      }
      final liveRange = resolveWritableParameterRange(
        slot: currentSlot,
        parameterNumber: wheel.parameterNumber,
        minimumOverride: wheel.minimum,
        maximumOverride: wheel.maximum,
        step: wheel.step,
        bindingEnabled: wheel.enabled,
      );
      if (liveRange == null) {
        _wheelSession = null;
        return;
      }

      final liveParamValue = currentSlot.values.byParameterNumber(
        wheel.parameterNumber,
      );
      final frameNow = SchedulerBinding.instance.currentSystemFrameTimeStamp;
      var session = _wheelSession;
      if (session == null ||
          session.targetId != targetId ||
          session.binding != wheel ||
          session.slotIdentity != _slotIdentity ||
          session.sessionGeneration != _sessionGeneration ||
          !_areGuardSnapshotsUnchanged(
            session.capturedGuardValues,
            currentSlot,
          )) {
        session = _CanvasWheelSession(
          targetId: targetId,
          binding: wheel,
          slotIdentity: _slotIdentity,
          capturedGuardValues: capturedGuardsAtSignal,
          sessionGeneration: _sessionGeneration,
          lastObservedSlotValue: liveRange.value,
          lastSlotParamValue: liveParamValue,
          lastEventTimeStamp: signal.timeStamp,
          lastFrameTimeStamp: frameNow,
        );
        _wheelSession = session;
      } else {
        if (!identical(liveParamValue, session.lastSlotParamValue) ||
            liveRange.value != session.lastObservedSlotValue) {
          // Fresh readback or external update arrived: reconcile immediately.
          session.lastWrittenValue = null;
          session.lastSlotParamValue = liveParamValue;
          session.lastObservedSlotValue = liveRange.value;
        }
        final eventGap = signal.timeStamp - session.lastEventTimeStamp;
        final frameGap = frameNow - session.lastFrameTimeStamp;
        if (eventGap < Duration.zero ||
            eventGap > kCanvasWheelResidualTimeout ||
            frameGap < Duration.zero ||
            frameGap > kCanvasWheelResidualTimeout) {
          session.accumulatedDy = 0.0;
        }
        session.lastEventTimeStamp = signal.timeStamp;
        session.lastFrameTimeStamp = frameNow;
      }

      final resolved = resolveCanvasWheelValue(
        slot: currentSlot,
        wheel: wheel,
        scrollDelta: signal.scrollDelta,
        priorAccumulatedDy: session.accumulatedDy,
        currentValueOverride: session.lastWrittenValue,
        accumulationFloor: wheel.acceptPanZoom
            ? kCanvasWheelFineStepFloor
            : kCanvasWheelDiscreteEventFloor,
        allowDiscreteSingleStep: true,
      );
      if (resolved == null) return;
      session.accumulatedDy = resolved.remainingDy;
      if (!resolved.changed) {
        if (widget.node.showReadout &&
            _wheelReadoutTargetId != targetId &&
            mounted) {
          setState(() => _wheelReadoutTargetId = targetId);
        }
        return;
      }

      session.lastWrittenValue = resolved.nextValue;
      _recordAndDispatchWrite(
        targetId: targetId,
        parameterNumber: wheel.parameterNumber,
        value: resolved.nextValue,
        changing: false,
        liveSlot: currentSlot,
        guardParameters: liveTarget.guardParameterNumbers,
      );
      _reconcileWheelSessionWithLiveSlot(_currentLiveSlot());
      if (widget.node.showReadout && mounted) {
        setState(() => _wheelReadoutTargetId = targetId);
      }
      widget.onInteraction?.call(
        AlgorithmControllerCanvasInteractionEvent(
          type: AlgorithmControllerCanvasInteractionEventType.wheel,
          targetId: targetId,
          wheelValue: resolved.nextValue,
        ),
      );
    });
  }

  bool _canAcceptPointerPanZoom(PointerPanZoomStartEvent event) {
    if (!_supportsPanZoomWheel) return false;
    if (!_isSessionLive()) return false;
    if (_activeInteraction != null || _activePanZoomSession != null) {
      return false;
    }
    final box = _canvasRenderBox();
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      return false;
    }
    final localPosition = _localPositionFromGlobal(event.position);
    if (localPosition == null) return false;
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    if (hits.length != 1) return false;
    final target = hits.single;
    final wheel = target.wheel;
    if (wheel == null || !wheel.acceptPanZoom) return false;
    final liveSlot = _currentLiveSlot();
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: wheel.parameterNumber,
      minimumOverride: wheel.minimum,
      maximumOverride: wheel.maximum,
      step: wheel.step,
      bindingEnabled: wheel.enabled,
    );
    return range != null;
  }

  void _handlePointerPanZoomStart(PointerPanZoomStartEvent event) {
    _wheelSession = null;
    if (!_isSessionLive() || _activeInteraction != null) {
      _cancelActivePanZoomSession();
      return;
    }
    final box = _canvasRenderBox();
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      _cancelActivePanZoomSession();
      return;
    }
    final localPosition = _localPositionFromGlobal(event.position);
    if (localPosition == null) {
      _cancelActivePanZoomSession();
      return;
    }
    final hits = hitTestCanvasTargets(
      widget.node.targets,
      localPosition,
      box.size,
    );
    if (hits.length != 1) {
      _cancelActivePanZoomSession();
      return;
    }
    final target = hits.single;
    final wheel = target.wheel;
    if (wheel == null || !wheel.acceptPanZoom) {
      _cancelActivePanZoomSession();
      return;
    }
    final liveSlot = _currentLiveSlot();
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: wheel.parameterNumber,
      minimumOverride: wheel.minimum,
      maximumOverride: wheel.maximum,
      step: wheel.step,
      bindingEnabled: wheel.enabled,
    );
    if (range == null) {
      _cancelActivePanZoomSession();
      return;
    }
    final liveParamValue = liveSlot.values.byParameterNumber(
      wheel.parameterNumber,
    );
    _activePanZoomSession = _ActivePanZoomWheelSession(
      pointer: event.pointer,
      targetId: target.id,
      binding: wheel,
      guardParameterNumbers: List<int>.unmodifiable(
        target.guardParameterNumbers,
      ),
      capturedGuardValues: _captureGuardSnapshots(
        target.guardParameterNumbers,
        liveSlot,
      ),
      slotIdentity: _slotIdentity,
      sessionGeneration: _sessionGeneration,
      lastObservedSlotValue: range.value,
      lastSlotParamValue: liveParamValue,
    );
  }

  /// Returns `true` when vertical pan/zoom intent has committed for the target,
  /// `false` while waiting to cross slop, and `null` to reject/drop the stream.
  bool? _handlePointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    final session = _activePanZoomSession;
    if (session == null || session.pointer != event.pointer) return null;
    if (!_isPanZoomSessionStillValid(session)) {
      _activePanZoomSession = null;
      return null;
    }
    final currentSlot = _currentLiveSlot();
    _reconcilePanZoomSessionWithLiveSlot(currentSlot);
    final liveTarget = _findTargetById(session.targetId);
    if (liveTarget == null) {
      _activePanZoomSession = null;
      return null;
    }

    final hasPinchOrRotate =
        !event.scale.isFinite ||
        !event.rotation.isFinite ||
        (event.scale - 1.0).abs() > _kPanZoomScaleEpsilon ||
        event.rotation.abs() > _kPanZoomRotationEpsilon;
    final delta = event.localPanDelta;
    final deltaFinite = delta.dx.isFinite && delta.dy.isFinite;

    if (!session.intentCommitted) {
      if (hasPinchOrRotate || !deltaFinite) {
        _activePanZoomSession = null;
        return null;
      }
      session.pendingPan += delta;
      final absX = session.pendingPan.dx.abs();
      final absY = session.pendingPan.dy.abs();
      if (absX < kCanvasWheelPanZoomSlop && absY < kCanvasWheelPanZoomSlop) {
        return false;
      }
      if (absX >= absY) {
        _activePanZoomSession = null;
        return null;
      }
      session.intentCommitted = true;
      _panZoomRecognizer?.acceptActivePointer(event.pointer);
      final initialPan = session.pendingPan;
      session.pendingPan = Offset.zero;
      // AppKit phased scrollWheel accumulates +scrollingDeltaY into pan_y,
      // whereas unphased scrollWheel negates scrollingDeltaY into scroll_delta_y
      // (matching Scrollable's drag-vs-signal convention). Negating localPanDelta
      // gives identical scroll direction across both event families.
      _applyPanZoomWheelDelta(
        session: session,
        equivalentScrollDelta: Offset(-initialPan.dx, -initialPan.dy),
        currentSlot: currentSlot,
        liveTarget: liveTarget,
      );
      return true;
    }

    if (hasPinchOrRotate || !deltaFinite) {
      return true;
    }
    _applyPanZoomWheelDelta(
      session: session,
      equivalentScrollDelta: Offset(-delta.dx, -delta.dy),
      currentSlot: currentSlot,
      liveTarget: liveTarget,
    );
    return true;
  }

  void _applyPanZoomWheelDelta({
    required _ActivePanZoomWheelSession session,
    required Offset equivalentScrollDelta,
    required Slot currentSlot,
    required AlgorithmControllerCanvasTarget liveTarget,
  }) {
    final resolved = resolveCanvasWheelValue(
      slot: currentSlot,
      wheel: session.binding,
      scrollDelta: equivalentScrollDelta,
      priorAccumulatedDy: session.accumulatedDy,
      currentValueOverride: session.lastWrittenValue,
      accumulationFloor: kCanvasWheelFineStepFloor,
      allowDiscreteSingleStep: false,
    );
    if (resolved == null) return;
    session.accumulatedDy = resolved.remainingDy;
    if (!resolved.changed) {
      if (widget.node.showReadout &&
          _wheelReadoutTargetId != session.targetId &&
          mounted) {
        setState(() => _wheelReadoutTargetId = session.targetId);
      }
      return;
    }

    session.lastWrittenValue = resolved.nextValue;
    _recordAndDispatchWrite(
      targetId: session.targetId,
      parameterNumber: session.binding.parameterNumber,
      value: resolved.nextValue,
      changing: false,
      liveSlot: currentSlot,
      guardParameters: liveTarget.guardParameterNumbers,
    );
    _reconcilePanZoomSessionWithLiveSlot(_currentLiveSlot());
    if (widget.node.showReadout && mounted) {
      setState(() => _wheelReadoutTargetId = session.targetId);
    }
    widget.onInteraction?.call(
      AlgorithmControllerCanvasInteractionEvent(
        type: AlgorithmControllerCanvasInteractionEventType.wheel,
        targetId: session.targetId,
        wheelValue: resolved.nextValue,
      ),
    );
  }

  void _handlePointerPanZoomEnd(PointerPanZoomEndEvent event) {
    if (_activePanZoomSession?.pointer == event.pointer) {
      _activePanZoomSession = null;
    }
    _wheelSession = null;
  }

  void _handlePointerPanZoomRejected(int pointer) {
    if (_activePanZoomSession?.pointer == pointer) {
      _activePanZoomSession = null;
    }
  }

  KeyEventResult _handleEscapeKeyEvent(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      if (_activeInteraction != null) {
        _escapeKeyDownConsumed = true;
        _cancelActiveInteraction(
          AlgorithmControllerCanvasCancelReason.escapeKey,
        );
        return KeyEventResult.handled;
      }
      _escapeKeyDownConsumed = false;
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent && _escapeKeyDownConsumed) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      _escapeKeyDownConsumed = false;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleCanvasKeyEvent(FocusNode _, KeyEvent event) {
    return _handleEscapeKeyEvent(event);
  }

  KeyEventResult _handleTargetKeyEvent(
    AlgorithmControllerCanvasTarget target,
    KeyEvent event,
  ) {
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      return _handleEscapeKeyEvent(event);
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if ((event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter ||
            event.logicalKey == LogicalKeyboardKey.space) &&
        _activeInteraction == null &&
        target.enabled &&
        target.selectable) {
      _selectTargetById(target.id);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int _effectiveParameterValue(
    String targetId,
    int parameterNumber,
    Slot liveSlot,
    ParameterInfo info,
  ) {
    final active = _activeInteraction;
    if (active != null &&
        active.dragging &&
        active.capturedTarget.id == targetId) {
      if (active.isModifierYDrag) {
        final modifierAxis = _modifierYAxisForTarget(
          active.capturedTarget,
          active.modifierYMode,
        );
        if (modifierAxis?.parameterNumber == parameterNumber &&
            active.dirtyModifierY &&
            active.lastModifierY != null) {
          return active.lastModifierY!;
        }
      } else {
        if (active.capturedTarget.xAxis?.parameterNumber == parameterNumber &&
            active.dirtyX &&
            active.lastX != null) {
          return active.lastX!;
        }
        if (active.capturedTarget.yAxis?.parameterNumber == parameterNumber &&
            active.dirtyY &&
            active.lastY != null) {
          return active.lastY!;
        }
      }
    }
    final tracked = _trackedWrites[parameterNumber];
    if (tracked != null &&
        tracked.targetId == targetId &&
        tracked.useRequestedOverride) {
      final currentParam = liveSlot.values.byParameterNumber(parameterNumber);
      final currentVal = currentParam?.value ?? info.defaultValue;
      if (currentVal == tracked.observedSlotValueAtWrite &&
          identical(currentParam, tracked.observedSlotParamAtWrite)) {
        return tracked.requestedValue;
      }
    }
    final wheelSession = _wheelSession;
    if (wheelSession != null &&
        wheelSession.targetId == targetId &&
        wheelSession.binding.parameterNumber == parameterNumber &&
        wheelSession.lastWrittenValue != null) {
      final currentParam = liveSlot.values.byParameterNumber(parameterNumber);
      final currentVal = currentParam?.value ?? info.defaultValue;
      if (currentVal == wheelSession.lastObservedSlotValue &&
          identical(currentParam, wheelSession.lastSlotParamValue)) {
        return wheelSession.lastWrittenValue!;
      }
    }
    return liveSlot.values.byParameterNumber(parameterNumber)?.value ??
        info.defaultValue;
  }

  String? _formatReadoutValue(
    AlgorithmControllerCanvasTarget target,
    Slot slot,
    int parameterNumber,
    int value,
  ) {
    final frequency = target.frequencyReadout;
    final qReadout =
        target.parametricEqQReadoutParameterNumber == parameterNumber;
    final frequencyReadout = frequency?.parameterNumber == parameterNumber;
    if (!qReadout && !frequencyReadout) {
      return formatCanvasParameterValue(
        slot: slot,
        parameterNumber: parameterNumber,
        value: value,
        units: widget.units,
        allowDeviceDisplayString: !_untrustedDeviceStringParams.contains(
          parameterNumber,
        ),
      );
    }

    final info = slot.parameters.byParameterNumber(parameterNumber);
    final slotValue = slot.values.byParameterNumber(parameterNumber);
    if (info == null ||
        info.algorithmIndex != slot.algorithm.algorithmIndex ||
        slotValue?.algorithmIndex != slot.algorithm.algorithmIndex ||
        info.max <= info.min ||
        value < info.min ||
        value > info.max) {
      return '—';
    }

    // The EQ readouts use the active raw value. Slot strings carry no raw value.
    if (qReadout) {
      if (slot.algorithm.guid != 'eqpa' ||
          !info.name.endsWith(':Q') ||
          info.ioFlags != 0) {
        return '—';
      }
      return formatParametricEqQReadout(
        value,
        minimum: info.min,
        maximum: info.max,
      );
    }

    final position = (value - info.min) / (info.max - info.min);
    final minimumLog = math.log(frequency!.minimumHz);
    final hz = math.exp(
      minimumLog + position * (math.log(frequency.maximumHz) - minimumLog),
    );
    if (!hz.isFinite) return '—';
    if (hz < 999.5) return '${hz.round()} Hz';
    return '${(hz / 1000).toStringAsFixed(2)} kHz';
  }

  CanvasReadbackStatus _readbackStatusForParameter(
    String targetId,
    int parameterNumber,
  ) {
    final active = _activeInteraction;
    if (active != null &&
        active.dragging &&
        active.capturedTarget.id == targetId) {
      if (active.isModifierYDrag) {
        final modifierAxis = _modifierYAxisForTarget(
          active.capturedTarget,
          active.modifierYMode,
        );
        if (modifierAxis?.parameterNumber == parameterNumber &&
            active.dirtyModifierY) {
          return CanvasReadbackStatus.editing;
        }
      } else if ((active.capturedTarget.xAxis?.parameterNumber ==
                  parameterNumber &&
              active.dirtyX) ||
          (active.capturedTarget.yAxis?.parameterNumber == parameterNumber &&
              active.dirtyY)) {
        return CanvasReadbackStatus.editing;
      }
    }
    return CanvasReadbackStatus.neutral;
  }

  ({
    String summary,
    bool hasTarget,
    CanvasReadbackStatus status,
    String? wheelHint,
  })
  _buildReadoutContent() {
    final activeId =
        _activeDragTargetId ??
        _wheelReadoutTargetId ??
        _focusedTargetId ??
        _selectedTargetId;
    final candidate = activeId == null ? null : _findTargetById(activeId);
    final target =
        candidate != null && candidate.enabled && isCanvasTargetValid(candidate)
        ? candidate
        : null;
    if (target == null) {
      String? hoverWheelHint;
      if (_activeDragTargetId == null &&
          _hoveredTargetId != null &&
          _hoveredTargetWheelEligible) {
        final hovered = _findTargetById(_hoveredTargetId!);
        if (hovered != null && hovered.wheel != null) {
          final wheelInfo = _currentLiveSlot().parameters.byParameterNumber(
            hovered.wheel!.parameterNumber,
          );
          final wheelName =
              wheelInfo?.name.split(':').last.trim().isNotEmpty == true
              ? wheelInfo!.name.split(':').last.trim()
              : 'Q';
          final badge = hovered.badge?.trim();
          hoverWheelHint = (badge != null && badge.isNotEmpty)
              ? 'Scroll wheel over badge $badge for $wheelName'
              : 'Scroll wheel over handle for $wheelName';
        }
      }
      return (
        summary: widget.node.idleReadout ?? 'Select or drag a target',
        hasTarget: false,
        status: CanvasReadbackStatus.idle,
        wheelHint: hoverWheelHint,
      );
    }

    final liveSlot = _currentLiveSlot();
    final parts = <String>[target.label];
    var status = CanvasReadbackStatus.neutral;
    if (_activeInteraction case final active?
        when active.dragging && active.capturedTarget.id == target.id) {
      status = CanvasReadbackStatus.editing;
    }

    if (target.detailParameterNumber case final detailParam?) {
      final detailInfo = liveSlot.parameters.byParameterNumber(detailParam);
      if (detailInfo != null) {
        final detailVal =
            liveSlot.values.byParameterNumber(detailParam)?.value ??
            detailInfo.defaultValue;
        final formattedDetail = formatCanvasParameterValue(
          slot: liveSlot,
          parameterNumber: detailParam,
          value: detailVal,
          units: widget.units,
          allowDeviceDisplayString: !_untrustedDeviceStringParams.contains(
            detailParam,
          ),
        );
        if (formattedDetail != null && formattedDetail.isNotEmpty) {
          parts.add(formattedDetail);
        }
      }
    }

    final seenParams = <int>{};
    void appendParam(int parameterNumber) {
      if (!seenParams.add(parameterNumber)) return;
      final info = liveSlot.parameters.byParameterNumber(parameterNumber);
      if (info == null || info.ioFlags != 0) return;
      final effectiveVal = _effectiveParameterValue(
        target.id,
        parameterNumber,
        liveSlot,
        info,
      );
      final paramStatus = _readbackStatusForParameter(
        target.id,
        parameterNumber,
      );
      if (paramStatus == CanvasReadbackStatus.editing) {
        status = CanvasReadbackStatus.editing;
      }
      final formatted = _formatReadoutValue(
        target,
        liveSlot,
        parameterNumber,
        effectiveVal,
      );
      if (formatted != null && formatted.isNotEmpty) {
        final shortName = info.name.split(':').last.trim();
        parts.add(shortName.isEmpty ? formatted : '$shortName $formatted');
      }
    }

    final frequencyParameter =
        target.frequencyReadout?.parameterNumber ??
        target.xAxis?.parameterNumber;
    if (frequencyParameter != null) appendParam(frequencyParameter);
    if (target.yAxis case final yAxis?) {
      appendParam(yAxis.parameterNumber);
    }
    final wheelParameter =
        target.wheel?.parameterNumber ??
        target.altYAxis?.parameterNumber ??
        target.shiftYAxis?.parameterNumber ??
        target.parametricEqQReadoutParameterNumber;
    if (wheelParameter != null) appendParam(wheelParameter);

    String? wheelHint;
    if (status != CanvasReadbackStatus.editing && _isSessionLive()) {
      final AlgorithmControllerCanvasTarget? hintTarget;
      if (_hoveredTargetId != null && _hoveredTargetWheelEligible) {
        hintTarget = _findTargetById(_hoveredTargetId!);
      } else if (_focusedTargetId == target.id && target.wheel != null) {
        hintTarget = target;
      } else {
        hintTarget = null;
      }
      if (hintTarget != null && hintTarget.wheel != null) {
        final wheel = hintTarget.wheel!;
        final writable =
            resolveWritableParameterRange(
              slot: liveSlot,
              parameterNumber: wheel.parameterNumber,
              minimumOverride: wheel.minimum,
              maximumOverride: wheel.maximum,
              step: wheel.step,
              bindingEnabled: wheel.enabled,
            ) !=
            null;
        if (writable) {
          final wheelInfo = liveSlot.parameters.byParameterNumber(
            wheel.parameterNumber,
          );
          final wheelName =
              wheelInfo?.name.split(':').last.trim().isNotEmpty == true
              ? wheelInfo!.name.split(':').last.trim()
              : 'Q';
          final badge = hintTarget.badge?.trim();
          wheelHint = (badge != null && badge.isNotEmpty)
              ? 'Scroll wheel over badge $badge for $wheelName'
              : 'Scroll wheel over handle for $wheelName';
        }
      }
    }

    return (
      summary: parts.join(' · '),
      hasTarget: true,
      status: status,
      wheelHint: wheelHint,
    );
  }

  Widget _buildReadoutBar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final readout = _buildReadoutContent();

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 720.0;
        final baseStyle =
            textTheme.labelMedium ?? const TextStyle(fontSize: 12);
        final fontSize = baseStyle.fontSize ?? 12.0;
        final lineHeight = fontSize * (baseStyle.height ?? 1.35);
        final scaledLineHeight = textScaler.scale(lineHeight);
        final maxLines = maxWidth < 520 ? 2 : 1;
        final barHeight = math.max(36.0, scaledLineHeight * maxLines + 14.0);
        final statusWidth = math.min(
          maxWidth * 0.40,
          math.max(64.0, textScaler.scale(60.0)),
        );
        final statusLabel = switch (readout.status) {
          CanvasReadbackStatus.idle || CanvasReadbackStatus.neutral => '',
          CanvasReadbackStatus.editing => 'Editing',
        };
        final semanticStatus = switch (readout.status) {
          CanvasReadbackStatus.idle ||
          CanvasReadbackStatus.neutral => readout.summary,
          CanvasReadbackStatus.editing => '${readout.summary} (Editing)',
        };
        final borderColor = switch (readout.status) {
          CanvasReadbackStatus.editing => colorScheme.primary,
          CanvasReadbackStatus.idle ||
          CanvasReadbackStatus.neutral => colorScheme.outlineVariant,
        };
        final statusBgColor = switch (readout.status) {
          CanvasReadbackStatus.editing => colorScheme.primaryContainer,
          CanvasReadbackStatus.idle ||
          CanvasReadbackStatus.neutral => colorScheme.surfaceContainerHighest,
        };
        final statusFgColor = switch (readout.status) {
          CanvasReadbackStatus.editing => colorScheme.onPrimaryContainer,
          CanvasReadbackStatus.idle ||
          CanvasReadbackStatus.neutral => colorScheme.onSurfaceVariant,
        };

        final tooltipMessage = readout.wheelHint == null
            ? semanticStatus
            : '$semanticStatus · ${readout.wheelHint}';
        final summaryStyle = baseStyle.copyWith(
          color: readout.hasTarget
              ? colorScheme.onSurface
              : colorScheme.onSurfaceVariant,
          fontWeight: readout.hasTarget ? FontWeight.w600 : FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final summaryText = Text(
          readout.summary,
          maxLines: maxLines,
          softWrap: maxLines > 1,
          overflow: TextOverflow.ellipsis,
          style: summaryStyle,
        );
        final Widget summaryWidget;
        if (widget.essentialTooltipsOnly) {
          final textMaxWidth = math.max(
            0.0,
            maxWidth - 20.0 - 8.0 - statusWidth,
          );
          final painter = TextPainter(
            text: TextSpan(text: readout.summary, style: summaryStyle),
            maxLines: maxLines,
            textDirection: Directionality.of(context),
            textScaler: textScaler,
          )..layout(maxWidth: textMaxWidth);
          summaryWidget = painter.didExceedMaxLines
              ? Tooltip(
                  message: readout.summary,
                  excludeFromSemantics: true,
                  child: summaryText,
                )
              : summaryText;
        } else {
          summaryWidget = Tooltip(message: tooltipMessage, child: summaryText);
        }

        return Semantics(
          key: const ValueKey('algorithm-controller-canvas-readout'),
          container: true,
          label: 'Active target readout',
          value: semanticStatus,
          child: SizedBox(
            height: barHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: borderColor),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    Expanded(child: summaryWidget),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: statusWidth,
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: statusLabel.isEmpty
                            ? const SizedBox.shrink()
                            : DecoratedBox(
                                key: const ValueKey(
                                  'algorithm-controller-canvas-readout-status',
                                ),
                                decoration: BoxDecoration(
                                  color: statusBgColor,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    statusLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        (textTheme.labelSmall ??
                                                const TextStyle(fontSize: 11))
                                            .copyWith(
                                              color: statusFgColor,
                                              fontWeight: FontWeight.w600,
                                            ),
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final validOrderedTargets = [
      for (final target in orderCanvasTargets(widget.node.targets))
        if (isCanvasTargetValid(target)) target,
    ];
    final hasBadges = validOrderedTargets.any(
      (target) => target.enabled && target.badge != null,
    );
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textDirection = Directionality.of(context);

    final surfaceCursor = _activeDragTargetId != null
        ? SystemMouseCursors.grabbing
        : (_hoveredTargetId != null
              ? SystemMouseCursors.grab
              : MouseCursor.defer);

    final interactiveSurface = Focus(
      focusNode: _canvasFocusNode,
      canRequestFocus: true,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: (hasFocus) {
        if (!hasFocus) {
          _escapeKeyDownConsumed = false;
        }
      },
      onKeyEvent: _handleCanvasKeyEvent,
      child: Semantics(
        container: true,
        label: widget.node.semanticsLabel,
        child: MouseRegion(
          cursor: surfaceCursor,
          onEnter: _handlePointerHover,
          onHover: _handlePointerHover,
          onExit: _handlePointerExit,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _handleBackgroundPointerDown,
            onPointerSignal: _handlePointerSignal,
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                _CanvasTargetGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      _CanvasTargetGestureRecognizer
                    >(() => _CanvasTargetGestureRecognizer(), (instance) {
                      _recognizer = instance;
                      instance
                        ..onCheckPointerDown = _canAcceptPointerDown
                        ..onPointerDown = _handlePointerDown
                        ..onPointerMove = _handlePointerMove
                        ..onPointerUp = _handlePointerUp
                        ..onPointerCancel = _handlePointerCancel
                        ..onGestureRejected = _handleGestureRejected;
                    }),
                if (_supportsPanZoomWheel)
                  _CanvasTargetWheelPanZoomRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _CanvasTargetWheelPanZoomRecognizer
                      >(() => _CanvasTargetWheelPanZoomRecognizer(), (
                        instance,
                      ) {
                        _panZoomRecognizer = instance;
                        instance
                          ..onCheckPanZoomStart = _canAcceptPointerPanZoom
                          ..onPanZoomStart = _handlePointerPanZoomStart
                          ..onPanZoomUpdate = _handlePointerPanZoomUpdate
                          ..onPanZoomEnd = _handlePointerPanZoomEnd
                          ..onPanZoomRejected = _handlePointerPanZoomRejected;
                      }),
              },
              child: LayoutBuilder(
                key: _canvasKey,
                builder: (context, constraints) {
                  final size = Size(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(
                        child: CustomPaint(painter: widget.painter),
                      ),
                      if (hasBadges ||
                          _selectedTargetId != null ||
                          _focusedTargetId != null ||
                          _activeDragTargetId != null)
                        IgnorePointer(
                          child: ExcludeSemantics(
                            child: CustomPaint(
                              painter: _CanvasInteractionOverlayPainter(
                                targets: widget.node.targets,
                                selectedTargetId: _selectedTargetId,
                                focusedTargetId: _focusedTargetId,
                                activeDragTargetId: _activeDragTargetId,
                                dimOtherTargetsOnDrag:
                                    widget.node.dimOtherTargetsOnDrag,
                                promoteActiveTargets:
                                    widget.node.cycleOverlappingSelection,
                                scientificPlotStyle:
                                    widget.node.plotFrame != null,
                                opaqueEqThumbs:
                                    widget.slot.algorithm.guid == 'eqpa' &&
                                    widget.node.plotFrame != null &&
                                    widget.node.plotToggles.isNotEmpty,
                                colorScheme: colorScheme,
                                textTheme: theme.textTheme,
                                textDirection: textDirection,
                              ),
                            ),
                          ),
                        ),
                      FocusTraversalGroup(
                        policy: OrderedTraversalPolicy(),
                        child: Stack(
                          children: [
                            for (
                              var ordinal = 0;
                              ordinal < validOrderedTargets.length;
                              ordinal++
                            )
                              _buildTargetSemanticsNode(
                                validOrderedTargets[ordinal],
                                size,
                                ordinal: ordinal,
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    if (!_hasHostChrome) {
      return interactiveSurface;
    }

    final plotArea = switch (widget.node.plotFrame) {
      final plotFrame? => AlgorithmControllerCanvasPlotFrameView(
        plotFrame: plotFrame,
        aspectRatio: widget.node.aspectRatio.clamp(0.25, 20),
        trailing: widget.plotTrailing,
        surfaceChild: KeyedSubtree(
          key: const ValueKey('algorithm-controller-canvas-surface'),
          child: interactiveSurface,
        ),
      ),
      null => AspectRatio(
        key: const ValueKey('algorithm-controller-canvas-surface'),
        aspectRatio: widget.node.aspectRatio.clamp(0.25, 20),
        child: interactiveSurface,
      ),
    };

    final plotAndRailColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.node.showReadout) ...[
          if (widget.node.readoutTopSpacing > 0)
            SizedBox(height: widget.node.readoutTopSpacing),
          _buildReadoutBar(context),
          const SizedBox(height: 8),
        ],
        plotArea,
        if (widget.node.choiceRail case final rail?) ...[
          const SizedBox(height: 8),
          _buildChoiceRail(context, rail),
        ],
      ],
    );

    final selectionSlider = widget.node.selectionSlider;
    if (selectionSlider == null) {
      return plotAndRailColumn;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: kAlgorithmControllerCanvasMaxWidth,
            ),
            child: plotAndRailColumn,
          ),
        ),
        const SizedBox(height: 10),
        _buildSelectionSlider(context, selectionSlider),
      ],
    );
  }

  void _invalidateSelectionSliderSession({bool clearNow = false}) {
    final session = _activeSelectionSliderSession;
    if (session != null) {
      session.cancelled = true;
    }
    if (clearNow) {
      _activeSelectionSliderSession = null;
    }
  }

  void _clearCancelledSelectionSliderSession() {
    if (_activeSelectionSliderSession?.cancelled ?? false) {
      _activeSelectionSliderSession = null;
    }
  }

  bool _isSelectionSliderSessionValid(
    _ActiveSelectionSliderSession session, {
    Slot? liveSlotOverride,
  }) {
    if (_disposed || !mounted || !_isSessionLive()) return false;
    if (session.cancelled) return false;
    if (_activeInteraction != null || _activeDragTargetId != null) return false;
    if (session.sessionGeneration != _sessionGeneration ||
        session.documentGeneration != widget.documentGeneration ||
        session.slotIdentity != _slotIdentity) {
      return false;
    }
    final liveTarget = _activeChoiceRailTarget();
    if (liveTarget == null || liveTarget.id != session.targetId) return false;
    if (liveTarget.selectionSlider != session.binding ||
        !const ListEquality<int>().equals(
          liveTarget.guardParameterNumbers,
          session.guardParameterNumbers,
        )) {
      return false;
    }
    final liveSlot = liveSlotOverride ?? _currentLiveSlot();
    if (AlgorithmControllerCanvasSlotIdentity.fromSlot(
          widget.slotIndex,
          liveSlot,
        ) !=
        session.slotIdentity) {
      return false;
    }
    if (!_areGuardSnapshotsUnchanged(
      session.capturedGuardSnapshots,
      liveSlot,
    )) {
      return false;
    }
    final liveRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: session.binding.parameterNumber,
      minimumOverride: session.binding.minimum,
      maximumOverride: session.binding.maximum,
      step: session.binding.step,
      bindingEnabled: session.binding.enabled,
    );
    if (liveRange == null ||
        liveRange.minimum != session.minimum ||
        liveRange.maximum != session.maximum ||
        liveRange.step != session.step) {
      return false;
    }
    return true;
  }

  Widget _buildSelectionSlider(
    BuildContext context,
    AlgorithmControllerCanvasSelectionSlider slider,
  ) {
    final liveSlot = _currentLiveSlot();
    final sessionLive = _isSessionLive();
    final target = _activeChoiceRailTarget();
    final isDragging =
        _activeDragTargetId != null || (_activeInteraction?.dragging ?? false);
    final binding = target?.selectionSlider;

    int? effectiveValue;
    if (target != null && binding != null) {
      final info = liveSlot.parameters.byParameterNumber(
        binding.parameterNumber,
      );
      if (info != null && info.ioFlags == 0) {
        effectiveValue = _effectiveParameterValue(
          target.id,
          binding.parameterNumber,
          liveSlot,
          info,
        );
      }
    }

    final wheelEligible =
        target != null &&
        target.wheel != null &&
        sessionLive &&
        resolveWritableParameterRange(
              slot: liveSlot,
              parameterNumber: target.wheel!.parameterNumber,
              minimumOverride: target.wheel!.minimum,
              maximumOverride: target.wheel!.maximum,
              step: target.wheel!.step,
              bindingEnabled: target.wheel!.enabled,
            ) !=
            null;

    String formatValue(int value) {
      if (target == null || binding == null) return '$value';
      return _formatReadoutValue(
            target,
            _currentLiveSlot(),
            binding.parameterNumber,
            value,
          ) ??
          '$value';
    }

    final resolved = resolveCanvasSelectionSliderState(
      slider: slider,
      slot: liveSlot,
      target: target,
      sessionLive: sessionLive,
      isDraggingCanvas: isDragging,
      units: widget.units,
      effectiveValueOverride: effectiveValue,
      formatValue: (value) => formatValue(
        target?.parametricEqQReadoutParameterNumber == binding?.parameterNumber
            ? effectiveValue ?? value
            : value,
      ),
      wheelShortcutEligible: wheelEligible,
    );

    final capturedSessionGeneration = _sessionGeneration;
    final capturedDocumentGeneration = widget.documentGeneration;
    final capturedSlotIdentity = _slotIdentity;
    final capturedTargetId = target?.id;
    final capturedBinding = binding;
    final capturedGuardNumbers = target == null
        ? const <int>[]
        : List<int>.unmodifiable(target.guardParameterNumbers);
    final capturedGuardSnapshots = target == null
        ? const <int, _GuardParameterSnapshot>{}
        : _captureGuardSnapshots(target.guardParameterNumbers, liveSlot);
    final capturedMinimum = resolved.minimum;
    final capturedMaximum = resolved.maximum;
    final capturedStep = resolved.step;
    final capturedDefaultValue = resolved.defaultValue;
    final capturedCurrentValue = resolved.currentValue;

    bool matchesCapturedSnapshot(Slot currentSlot) {
      if (_disposed || !mounted || !_isSessionLive()) return false;
      if (_activeInteraction != null || _activeDragTargetId != null) {
        return false;
      }
      if (capturedSessionGeneration != _sessionGeneration ||
          capturedDocumentGeneration != widget.documentGeneration ||
          capturedSlotIdentity != _slotIdentity) {
        return false;
      }
      if (capturedTargetId == null ||
          capturedBinding == null ||
          capturedMinimum == null ||
          capturedMaximum == null ||
          capturedCurrentValue == null) {
        return false;
      }
      final liveTarget = _activeChoiceRailTarget();
      if (liveTarget == null || liveTarget.id != capturedTargetId) return false;
      if (liveTarget.selectionSlider != capturedBinding ||
          !const ListEquality<int>().equals(
            liveTarget.guardParameterNumbers,
            capturedGuardNumbers,
          )) {
        return false;
      }
      if (AlgorithmControllerCanvasSlotIdentity.fromSlot(
            widget.slotIndex,
            currentSlot,
          ) !=
          capturedSlotIdentity) {
        return false;
      }
      if (!_areGuardSnapshotsUnchanged(capturedGuardSnapshots, currentSlot)) {
        return false;
      }
      final liveRange = resolveWritableParameterRange(
        slot: currentSlot,
        parameterNumber: capturedBinding.parameterNumber,
        minimumOverride: capturedBinding.minimum,
        maximumOverride: capturedBinding.maximum,
        step: capturedBinding.step,
        bindingEnabled: capturedBinding.enabled,
      );
      if (liveRange == null ||
          liveRange.minimum != capturedMinimum ||
          liveRange.maximum != capturedMaximum ||
          liveRange.step != capturedStep) {
        return false;
      }
      return true;
    }

    return AlgorithmControllerCanvasSelectionSliderView(
      slider: slider,
      resolved: resolved,
      focusNode: _selectionSliderFocusNode,
      formatValue: formatValue,
      essentialTooltipsOnly: widget.essentialTooltipsOnly,
      onPointerFinished: _clearCancelledSelectionSliderSession,
      onChangeStart: (_) {
        final currentSlot = _currentLiveSlot();
        if (!matchesCapturedSnapshot(currentSlot)) {
          _activeSelectionSliderSession = null;
          return;
        }
        final info = currentSlot.parameters.byParameterNumber(
          capturedBinding!.parameterNumber,
        );
        final startValue = info == null
            ? capturedCurrentValue!
            : _effectiveParameterValue(
                capturedTargetId!,
                capturedBinding.parameterNumber,
                currentSlot,
                info,
              ).clamp(capturedMinimum!, capturedMaximum!).toInt();
        _activeSelectionSliderSession = _ActiveSelectionSliderSession(
          sessionGeneration: capturedSessionGeneration,
          documentGeneration: capturedDocumentGeneration,
          slotIdentity: capturedSlotIdentity,
          targetId: capturedTargetId!,
          binding: capturedBinding,
          guardParameterNumbers: capturedGuardNumbers,
          capturedGuardSnapshots: capturedGuardSnapshots,
          minimum: capturedMinimum!,
          maximum: capturedMaximum!,
          step: capturedStep,
          initialValue: startValue,
        );
      },
      onChanged: (rawValue) {
        final active = _activeSelectionSliderSession;
        if (active != null) {
          if (active.cancelled || !_isSelectionSliderSessionValid(active)) {
            active.cancelled = true;
            return;
          }
          final nextValue = quantizeAndClampCanvasValue(
            rawValue,
            minimum: active.minimum,
            maximum: active.maximum,
            step: active.step,
          );
          if (nextValue == active.lastWrittenValue) return;
          active.lastWrittenValue = nextValue;
          active.dirty = true;
          _wheelSession = null;
          _recordAndDispatchWrite(
            targetId: active.targetId,
            parameterNumber: active.binding.parameterNumber,
            value: nextValue,
            changing: true,
            liveSlot: _currentLiveSlot(),
            guardParameters: active.guardParameterNumbers,
          );
          if (mounted) setState(() {});
          return;
        }

        // Discrete keyboard or assistive adjustment outside a pointer drag.
        final currentSlot = _currentLiveSlot();
        if (!matchesCapturedSnapshot(currentSlot)) return;
        final info = currentSlot.parameters.byParameterNumber(
          capturedBinding!.parameterNumber,
        );
        final currentVal = info == null
            ? capturedCurrentValue!
            : _effectiveParameterValue(
                capturedTargetId!,
                capturedBinding.parameterNumber,
                currentSlot,
                info,
              ).clamp(capturedMinimum!, capturedMaximum!).toInt();
        final nextValue = quantizeAndClampCanvasValue(
          rawValue,
          minimum: capturedMinimum!,
          maximum: capturedMaximum!,
          step: capturedStep,
        );
        if (nextValue == currentVal) return;
        _wheelSession = null;
        _recordAndDispatchWrite(
          targetId: capturedTargetId!,
          parameterNumber: capturedBinding.parameterNumber,
          value: nextValue,
          changing: false,
          liveSlot: currentSlot,
          guardParameters: capturedGuardNumbers,
        );
        if (mounted) setState(() {});
      },
      onChangeEnd: (rawValue) {
        final active = _activeSelectionSliderSession;
        _activeSelectionSliderSession = null;
        if (active == null ||
            active.cancelled ||
            !_isSelectionSliderSessionValid(active)) {
          return;
        }
        final finalValue = quantizeAndClampCanvasValue(
          rawValue,
          minimum: active.minimum,
          maximum: active.maximum,
          step: active.step,
        );
        if (finalValue != active.lastWrittenValue) {
          active.dirty = true;
          active.lastWrittenValue = finalValue;
        }
        if (!active.dirty) return;
        _wheelSession = null;
        _recordAndDispatchWrite(
          targetId: active.targetId,
          parameterNumber: active.binding.parameterNumber,
          value: finalValue,
          changing: false,
          liveSlot: _currentLiveSlot(),
          guardParameters: active.guardParameterNumbers,
        );
        if (mounted) setState(() {});
      },
      onResetToDefault: () {
        _clearCancelledSelectionSliderSession();
        if (_activeSelectionSliderSession != null) return;
        final currentSlot = _currentLiveSlot();
        if (!matchesCapturedSnapshot(currentSlot) ||
            capturedDefaultValue == null) {
          return;
        }
        final info = currentSlot.parameters.byParameterNumber(
          capturedBinding!.parameterNumber,
        );
        final currentVal = info == null
            ? capturedCurrentValue!
            : _effectiveParameterValue(
                capturedTargetId!,
                capturedBinding.parameterNumber,
                currentSlot,
                info,
              ).clamp(capturedMinimum!, capturedMaximum!).toInt();
        final resetValue = quantizeAndClampCanvasValue(
          capturedDefaultValue.toDouble(),
          minimum: capturedMinimum!,
          maximum: capturedMaximum!,
          step: capturedStep,
        );
        if (resetValue == currentVal) return;
        _wheelSession = null;
        _recordAndDispatchWrite(
          targetId: capturedTargetId!,
          parameterNumber: capturedBinding.parameterNumber,
          value: resetValue,
          changing: false,
          liveSlot: currentSlot,
          guardParameters: capturedGuardNumbers,
        );
        if (mounted) {
          setState(() {});
          final formatted = formatValue(resetValue);
          SemanticsService.sendAnnouncement(
            View.of(context),
            '${resolved.semanticLabel} reset to $formatted',
            Directionality.of(context),
          );
        }
      },
    );
  }

  AlgorithmControllerCanvasTarget? _activeChoiceRailTarget() {
    final activeId = _activeDragTargetId ?? _selectedTargetId;
    if (activeId == null) return null;
    final candidate = _findTargetById(activeId);
    if (candidate == null ||
        !candidate.enabled ||
        !isCanvasTargetValid(candidate)) {
      return null;
    }
    return candidate;
  }

  Widget _buildChoiceRail(
    BuildContext context,
    AlgorithmControllerCanvasChoiceRail rail,
  ) {
    final liveSlot = _currentLiveSlot();
    final sessionLive = _isSessionLive();
    final target = _activeChoiceRailTarget();
    final isDragging =
        _activeDragTargetId != null || (_activeInteraction?.dragging ?? false);
    final choiceParam = target?.choiceParameterNumber;
    final resolved = resolveCanvasChoiceRailState(
      rail: rail,
      slot: liveSlot,
      parameterNumber: choiceParam,
    );

    final capturedSessionGeneration = _sessionGeneration;
    final capturedDocumentGeneration = widget.documentGeneration;
    final capturedSlotIdentity = _slotIdentity;
    final capturedTargetId = target?.id;
    final capturedChoiceParam = choiceParam;
    final capturedGuardNumbers = target == null
        ? const <int>[]
        : List<int>.unmodifiable(target.guardParameterNumbers);
    final capturedGuardSnapshots = target == null
        ? const <int, _GuardParameterSnapshot>{}
        : _captureGuardSnapshots(target.guardParameterNumbers, liveSlot);
    final capturedEnumValues = resolved.liveEnumValues;
    final capturedCurrentValue = resolved.currentValue;

    return AlgorithmControllerCanvasChoiceRailView(
      rail: rail,
      resolved: resolved,
      activeTargetLabel: target?.label,
      activeTargetBadge: target?.badge,
      hasActiveTarget: target != null,
      sessionLive: sessionLive,
      isDragging: isDragging,
      essentialTooltipsOnly: widget.essentialTooltipsOnly,
      onActivateOption: (option, resolvedEnumValue) {
        _activateChoiceRailOption(
          rail: rail,
          option: option,
          expectedEnumValue: resolvedEnumValue,
          capturedSessionGeneration: capturedSessionGeneration,
          capturedDocumentGeneration: capturedDocumentGeneration,
          capturedSlotIdentity: capturedSlotIdentity,
          capturedTargetId: capturedTargetId,
          capturedChoiceParam: capturedChoiceParam,
          capturedGuardNumbers: capturedGuardNumbers,
          capturedGuardSnapshots: capturedGuardSnapshots,
          capturedEnumValues: capturedEnumValues,
          capturedCurrentValue: capturedCurrentValue,
        );
      },
    );
  }

  void _activateChoiceRailOption({
    required AlgorithmControllerCanvasChoiceRail rail,
    required AlgorithmControllerCanvasChoiceOption option,
    required int expectedEnumValue,
    required int capturedSessionGeneration,
    required int capturedDocumentGeneration,
    required AlgorithmControllerCanvasSlotIdentity capturedSlotIdentity,
    required String? capturedTargetId,
    required int? capturedChoiceParam,
    required List<int> capturedGuardNumbers,
    required Map<int, _GuardParameterSnapshot> capturedGuardSnapshots,
    required List<String> capturedEnumValues,
    required int? capturedCurrentValue,
  }) {
    if (_disposed || !mounted || !_isSessionLive()) return;
    if (_activeInteraction != null || _activeDragTargetId != null) return;
    if (capturedSessionGeneration != _sessionGeneration ||
        capturedDocumentGeneration != widget.documentGeneration ||
        capturedSlotIdentity != _slotIdentity) {
      return;
    }
    if (capturedTargetId == null ||
        capturedChoiceParam == null ||
        capturedCurrentValue == null) {
      return;
    }

    final liveActiveTarget = _activeChoiceRailTarget();
    if (liveActiveTarget == null || liveActiveTarget.id != capturedTargetId) {
      return;
    }
    if (liveActiveTarget.choiceParameterNumber != capturedChoiceParam ||
        !const ListEquality<int>().equals(
          liveActiveTarget.guardParameterNumbers,
          capturedGuardNumbers,
        )) {
      return;
    }

    final liveSlot = _currentLiveSlot();
    if (AlgorithmControllerCanvasSlotIdentity.fromSlot(
          widget.slotIndex,
          liveSlot,
        ) !=
        capturedSlotIdentity) {
      return;
    }
    if (!_areGuardSnapshotsUnchanged(capturedGuardSnapshots, liveSlot)) {
      return;
    }

    final liveResolved = resolveCanvasChoiceRailState(
      rail: rail,
      slot: liveSlot,
      parameterNumber: capturedChoiceParam,
    );
    if (!liveResolved.parameterWritable) return;
    if (!const ListEquality<String>().equals(
      liveResolved.liveEnumValues,
      capturedEnumValues,
    )) {
      return;
    }
    if (liveResolved.currentValue != capturedCurrentValue) return;

    final liveOption = liveResolved.optionsById[option.id];
    if (liveOption == null ||
        !liveOption.isSupported ||
        liveOption.isAmbiguous ||
        liveOption.resolvedEnumValue != expectedEnumValue) {
      return;
    }
    if (expectedEnumValue == liveResolved.currentValue) return;

    _wheelSession = null;
    _cancelActivePanZoomSession();
    _invalidateSelectionSliderSession();
    _untrustedDeviceStringParams.add(capturedChoiceParam);
    widget.onWriteParameter(
      capturedChoiceParam,
      expectedEnumValue,
      changing: false,
    );

    if (mounted) {
      final spokenLabel = liveOption.liveLabel ?? option.label;
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${liveActiveTarget.label} ${rail.label} $spokenLabel selected',
        Directionality.of(context),
      );
    }
  }

  Widget _buildTargetSemanticsNode(
    AlgorithmControllerCanvasTarget target,
    Size canvasSize, {
    required int ordinal,
  }) {
    final rect = canvasHitAreaBounds(target.hitArea, canvasSize);
    final focusNode = _focusNodes[target.id];
    final isFocused =
        target.enabled &&
        (_focusedTargetId == target.id || (focusNode?.hasFocus ?? false));
    final isSelected = target.selectable && _selectedTargetId == target.id;
    final liveSlot = _currentLiveSlot();
    final sessionLive = _isSessionLive();

    final valueParts = <String>[];
    final seenDisplayParams = <int>{};
    final writableBindings = <_TargetSemanticsBinding>[];
    final seenWritableParams = <int>{};

    if (target.detailParameterNumber case final detailParam?) {
      final detailInfo = liveSlot.parameters.byParameterNumber(detailParam);
      if (detailInfo != null && seenDisplayParams.add(detailParam)) {
        final detailVal =
            liveSlot.values.byParameterNumber(detailParam)?.value ??
            detailInfo.defaultValue;
        final formattedDetail = formatCanvasParameterValue(
          slot: liveSlot,
          parameterNumber: detailParam,
          value: detailVal,
          units: widget.units,
          allowDeviceDisplayString: !_untrustedDeviceStringParams.contains(
            detailParam,
          ),
        );
        if (formattedDetail != null && formattedDetail.isNotEmpty) {
          valueParts.add(formattedDetail);
        }
      }
    }

    void inspectBinding({
      required String role,
      required int parameterNumber,
      required int? minimumOverride,
      required int? maximumOverride,
      required int step,
      required bool bindingEnabled,
      bool validCoordinateRange = true,
    }) {
      final info = liveSlot.parameters.byParameterNumber(parameterNumber);
      if (info == null || info.ioFlags != 0) return;

      final liveRange = target.enabled && sessionLive && validCoordinateRange
          ? resolveWritableParameterRange(
              slot: liveSlot,
              parameterNumber: parameterNumber,
              minimumOverride: minimumOverride,
              maximumOverride: maximumOverride,
              step: step,
              bindingEnabled: bindingEnabled,
            )
          : null;

      final effectiveVal = _effectiveParameterValue(
        target.id,
        parameterNumber,
        liveSlot,
        info,
      );

      if (seenDisplayParams.add(parameterNumber)) {
        final formatted =
            widget.formatSemanticsValue?.call(
              liveSlot,
              parameterNumber,
              effectiveVal,
            ) ??
            _formatReadoutValue(
              target,
              liveSlot,
              parameterNumber,
              effectiveVal,
            );
        if (formatted != null) {
          valueParts.add('${info.name} $formatted');
        }
      }

      if (liveRange != null) {
        final adjustedRange = (
          minimum: liveRange.minimum,
          maximum: liveRange.maximum,
          value: effectiveVal
              .clamp(liveRange.minimum, liveRange.maximum)
              .toInt(),
          step: liveRange.step,
        );
        if (seenWritableParams.add(parameterNumber)) {
          writableBindings.add((
            role: role,
            parameterNumber: parameterNumber,
            parameterName: info.name,
            range: adjustedRange,
          ));
        } else if (role == 'Wheel') {
          final idx = writableBindings.indexWhere(
            (b) => b.parameterNumber == parameterNumber,
          );
          if (idx >= 0) {
            writableBindings[idx] = (
              role: role,
              parameterNumber: parameterNumber,
              parameterName: info.name,
              range: adjustedRange,
            );
          }
        }
      }
    }

    if (target.xAxis case final xAxis?) {
      inspectBinding(
        role: 'X',
        parameterNumber: xAxis.parameterNumber,
        minimumOverride: xAxis.minimum,
        maximumOverride: xAxis.maximum,
        step: xAxis.step,
        bindingEnabled: xAxis.enabled,
        validCoordinateRange:
            xAxis.from.isFinite && xAxis.to.isFinite && xAxis.from < xAxis.to,
      );
    }
    if (target.yAxis case final yAxis?) {
      inspectBinding(
        role: 'Y',
        parameterNumber: yAxis.parameterNumber,
        minimumOverride: yAxis.minimum,
        maximumOverride: yAxis.maximum,
        step: yAxis.step,
        bindingEnabled: yAxis.enabled,
        validCoordinateRange:
            yAxis.from.isFinite && yAxis.to.isFinite && yAxis.from < yAxis.to,
      );
    }
    if (target.wheel case final wheel?) {
      inspectBinding(
        role: 'Wheel',
        parameterNumber: wheel.parameterNumber,
        minimumOverride: wheel.minimum,
        maximumOverride: wheel.maximum,
        step: wheel.step,
        bindingEnabled: wheel.enabled,
      );
    }

    final semanticsValue = valueParts.isEmpty ? null : valueParts.join(', ');
    final canSelect = target.enabled && target.selectable && sessionLive;

    VoidCallback? onIncrease;
    VoidCallback? onDecrease;
    String? increasedValue;
    String? decreasedValue;
    Map<CustomSemanticsAction, VoidCallback>? customActions;
    String? semanticsHint;

    if (writableBindings.length == 1) {
      final binding = writableBindings.single;
      final nextUp = quantizeAndClampCanvasValue(
        (binding.range.value + binding.range.step).toDouble(),
        minimum: binding.range.minimum,
        maximum: binding.range.maximum,
        step: binding.range.step,
      );
      final nextDown = quantizeAndClampCanvasValue(
        (binding.range.value - binding.range.step).toDouble(),
        minimum: binding.range.minimum,
        maximum: binding.range.maximum,
        step: binding.range.step,
      );
      final formattedUp =
          widget.formatSemanticsValue?.call(
            liveSlot,
            binding.parameterNumber,
            nextUp,
          ) ??
          _formatReadoutValue(
            target,
            liveSlot,
            binding.parameterNumber,
            nextUp,
          ) ??
          '$nextUp';
      final formattedDown =
          widget.formatSemanticsValue?.call(
            liveSlot,
            binding.parameterNumber,
            nextDown,
          ) ??
          _formatReadoutValue(
            target,
            liveSlot,
            binding.parameterNumber,
            nextDown,
          ) ??
          '$nextDown';
      increasedValue = '${binding.parameterName} $formattedUp';
      decreasedValue = '${binding.parameterName} $formattedDown';
      onIncrease = () => _handleSemanticsAdjust(target.id, binding.role, 1);
      onDecrease = () => _handleSemanticsAdjust(target.id, binding.role, -1);
    } else if (writableBindings.length > 1) {
      final nameCounts = <String, int>{};
      for (final binding in writableBindings) {
        nameCounts[binding.parameterName] =
            (nameCounts[binding.parameterName] ?? 0) + 1;
      }
      final actionsMap = <CustomSemanticsAction, VoidCallback>{};
      final actionTargetNames = <String>[];
      for (final binding in writableBindings) {
        final actionName = (nameCounts[binding.parameterName] ?? 0) > 1
            ? '${binding.role} (${binding.parameterName})'
            : binding.parameterName;
        actionTargetNames.add(actionName);
        actionsMap[CustomSemanticsAction(label: 'Decrease $actionName')] = () =>
            _handleSemanticsAdjust(target.id, binding.role, -1);
        actionsMap[CustomSemanticsAction(label: 'Increase $actionName')] = () =>
            _handleSemanticsAdjust(target.id, binding.role, 1);
      }
      customActions = actionsMap;
      semanticsHint =
          'Use custom actions or parameter controls to adjust '
          '${actionTargetNames.join(', ')}.';
    }

    final wheelBinding = writableBindings.firstWhereOrNull(
      (binding) => binding.role == 'Wheel',
    );
    if (wheelBinding != null) {
      final shortName = wheelBinding.parameterName.split(':').last.trim();
      final wheelLabel = shortName.isEmpty
          ? wheelBinding.parameterName
          : shortName;
      final wheelNote = 'Scroll wheel over handle changes $wheelLabel.';
      semanticsHint = semanticsHint == null
          ? wheelNote
          : '$semanticsHint $wheelNote';
    }

    return Positioned.fromRect(
      rect: rect,
      child: FocusTraversalOrder(
        order: NumericFocusOrder(ordinal.toDouble()),
        child: Focus(
          focusNode: focusNode,
          canRequestFocus: target.enabled,
          skipTraversal: !target.enabled,
          includeSemantics: false,
          onKeyEvent: (_, event) => _handleTargetKeyEvent(target, event),
          onFocusChange: (hasFocus) =>
              _handleTargetFocusChange(target, hasFocus),
          child: Semantics(
            key: ValueKey('algorithm-controller-canvas-target:${target.id}'),
            sortKey: OrdinalSortKey(ordinal.toDouble()),
            container: true,
            enabled: target.enabled,
            focusable: target.enabled,
            focused: isFocused,
            selected: target.selectable ? isSelected : null,
            label: target.label,
            value: semanticsValue,
            hint: semanticsHint,
            onTap: canSelect ? () => _selectTargetById(target.id) : null,
            onTapHint: canSelect ? 'Select ${target.label}' : null,
            increasedValue: increasedValue,
            decreasedValue: decreasedValue,
            onIncrease: onIncrease,
            onDecrease: onDecrease,
            customSemanticsActions: customActions,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

final class _CanvasInteractionOverlayPainter extends CustomPainter {
  const _CanvasInteractionOverlayPainter({
    required this.targets,
    required this.selectedTargetId,
    required this.focusedTargetId,
    required this.activeDragTargetId,
    required this.dimOtherTargetsOnDrag,
    required this.promoteActiveTargets,
    required this.scientificPlotStyle,
    required this.opaqueEqThumbs,
    required this.colorScheme,
    required this.textTheme,
    required this.textDirection,
  });

  final List<AlgorithmControllerCanvasTarget> targets;
  final String? selectedTargetId;
  final String? focusedTargetId;
  final String? activeDragTargetId;
  final bool dimOtherTargetsOnDrag;
  final bool promoteActiveTargets;
  final bool scientificPlotStyle;
  final bool opaqueEqThumbs;
  final ColorScheme colorScheme;
  final TextTheme textTheme;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final orderedTargets = orderCanvasTargetsForPaint(
      targets,
      selectedTargetId: selectedTargetId,
      focusedTargetId: focusedTargetId,
      activeDragTargetId: activeDragTargetId,
      promoteActiveTargets: promoteActiveTargets,
    );
    for (final target in orderedTargets) {
      final isDragging = target.id == activeDragTargetId;
      final isSelected = target.id == selectedTargetId;
      final isFocused = target.id == focusedTargetId;
      if (target.badge case final badge?) {
        final emphasis = resolveCanvasTargetVisualEmphasis(
          target,
          selectedTargetId: selectedTargetId,
          focusedTargetId: focusedTargetId,
          activeDragTargetId: activeDragTargetId,
          dimOtherTargetsOnDrag: dimOtherTargetsOnDrag,
        );
        _paintBadge(canvas, size, target.hitArea, badge, emphasis);
        continue;
      }

      if (!isDragging && !isSelected && !isFocused) continue;

      if (isSelected && !isDragging) {
        _paintRing(
          canvas,
          size,
          target.hitArea,
          Paint()
            ..color = colorScheme.outline
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
          circlePadding: 2,
          rectInflate: 1,
        );
      }

      if (isDragging || isFocused) {
        _paintRing(
          canvas,
          size,
          target.hitArea,
          Paint()
            ..color = colorScheme.primary
            ..style = PaintingStyle.stroke
            ..strokeWidth = isDragging ? 2.5 : 2.0,
          circlePadding: isFocused && !isDragging ? 4 : 2,
          rectInflate: isFocused && !isDragging ? 2.5 : 1,
        );
      }
    }
  }

  void _paintBadge(
    Canvas canvas,
    Size size,
    AlgorithmControllerCanvasHitArea hitArea,
    String badge,
    CanvasTargetVisualEmphasis emphasis,
  ) {
    final Offset center;
    final double radiusPx;
    switch (hitArea) {
      case AlgorithmControllerCanvasCircleHitArea(
        :final x,
        :final y,
        :final radius,
      ):
        final scale = math.min(size.width, size.height);
        center = Offset(x * size.width, y * size.height);
        radiusPx = radius * scale;
      case AlgorithmControllerCanvasRectHitArea(
        :final x,
        :final y,
        :final width,
        :final height,
      ):
        final rect = Rect.fromLTWH(
          x * size.width,
          y * size.height,
          width * size.width,
          height * size.height,
        );
        center = rect.center;
        radiusPx = math.min(rect.width, rect.height) / 2;
    }
    if (!radiusPx.isFinite || radiusPx <= 0) return;

    final isProminent =
        emphasis == CanvasTargetVisualEmphasis.dragging ||
        emphasis == CanvasTargetVisualEmphasis.focused ||
        emphasis == CanvasTargetVisualEmphasis.selected;
    final isDimmed = emphasis == CanvasTargetVisualEmphasis.dimmed;

    final Color fillColor;
    final Color borderColor;
    final Color textColor;
    final Color outerRingColor;
    final double borderWidth;

    if (scientificPlotStyle) {
      final palette = ScientificPlotPalette.fromColorScheme(colorScheme);
      outerRingColor = palette.handleActiveOuterRing;
      if (isProminent) {
        fillColor = palette.handleActiveFill;
        borderColor = palette.handleActiveBorder;
        textColor = palette.handleActiveText;
        borderWidth = emphasis == CanvasTargetVisualEmphasis.dragging
            ? 2.0
            : 1.5;
      } else if (isDimmed) {
        fillColor = palette.handleDimmedFill;
        borderColor = palette.handleDimmedBorder;
        textColor = palette.handleDimmedText;
        borderWidth = 1.25;
      } else {
        fillColor = palette.handleFill;
        borderColor = palette.handleBorder;
        textColor = palette.handleText;
        borderWidth = 1.75;
      }
    } else if (isProminent) {
      fillColor = colorScheme.primary;
      borderColor = colorScheme.onPrimary;
      textColor = colorScheme.onPrimary;
      outerRingColor = colorScheme.onSurface;
      borderWidth = emphasis == CanvasTargetVisualEmphasis.dragging ? 2.0 : 1.5;
    } else if (isDimmed) {
      fillColor = Color.lerp(
        colorScheme.surface,
        colorScheme.surfaceContainerHighest,
        0.45,
      )!;
      borderColor = colorScheme.outlineVariant;
      textColor = Color.lerp(
        colorScheme.onSurface,
        colorScheme.onSurfaceVariant,
        0.45,
      )!;
      outerRingColor = colorScheme.onSurface;
      borderWidth = 1.25;
    } else {
      fillColor = colorScheme.surface;
      borderColor = colorScheme.primary;
      textColor = colorScheme.onSurface;
      outerRingColor = colorScheme.onSurface;
      borderWidth = 1.75;
    }

    if (!opaqueEqThumbs) {
      canvas.drawCircle(
        center,
        radiusPx,
        Paint()
          ..color = fillColor
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        center,
        math.max(0.5, radiusPx - borderWidth / 2),
        Paint()
          ..color = borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = borderWidth,
      );
    }

    if (isProminent) {
      final compactBadge = scientificPlotStyle && radiusPx < 9.0;
      final outerWidth = emphasis == CanvasTargetVisualEmphasis.dragging
          ? (compactBadge ? 2.0 : 2.5)
          : (emphasis == CanvasTargetVisualEmphasis.focused ? 2.0 : 1.5);
      final outerOffset = emphasis == CanvasTargetVisualEmphasis.dragging
          ? (compactBadge ? 1.75 : 2.5)
          : (emphasis == CanvasTargetVisualEmphasis.focused
                ? (compactBadge ? 1.75 : 2.5)
                : 1.5);
      canvas.drawCircle(
        center,
        radiusPx + outerOffset + (opaqueEqThumbs ? outerWidth / 2 : 0),
        Paint()
          ..color = outerRingColor
          ..style = opaqueEqThumbs ? PaintingStyle.fill : PaintingStyle.stroke
          ..strokeWidth = outerWidth,
      );
    }

    if (opaqueEqThumbs) {
      canvas.drawCircle(center, radiusPx, Paint()..color = borderColor);
      canvas.drawCircle(
        center,
        math.max(0.0, radiusPx - borderWidth),
        Paint()..color = fillColor,
      );
    }

    final baseStyle = textTheme.labelMedium ?? const TextStyle(fontSize: 12);
    final fontSize = (radiusPx * 1.15).clamp(9.0, 16.0);
    final painter = TextPainter(
      text: TextSpan(
        text: badge,
        style: baseStyle.copyWith(
          color: textColor,
          fontSize: fontSize,
          height: 1.0,
          fontWeight: isProminent ? FontWeight.w800 : FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      maxLines: 1,
    )..layout();

    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );
  }

  void _paintRing(
    Canvas canvas,
    Size size,
    AlgorithmControllerCanvasHitArea hitArea,
    Paint paint, {
    required double circlePadding,
    required double rectInflate,
  }) {
    switch (hitArea) {
      case AlgorithmControllerCanvasCircleHitArea(
        :final x,
        :final y,
        :final radius,
      ):
        final scale = math.min(size.width, size.height);
        canvas.drawCircle(
          Offset(x * size.width, y * size.height),
          radius * scale + circlePadding,
          paint,
        );
      case AlgorithmControllerCanvasRectHitArea(
        :final x,
        :final y,
        :final width,
        :final height,
      ):
        canvas.drawRect(
          Rect.fromLTWH(
            x * size.width,
            y * size.height,
            width * size.width,
            height * size.height,
          ).inflate(rectInflate),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _CanvasInteractionOverlayPainter oldDelegate) {
    return oldDelegate.targets != targets ||
        oldDelegate.selectedTargetId != selectedTargetId ||
        oldDelegate.focusedTargetId != focusedTargetId ||
        oldDelegate.activeDragTargetId != activeDragTargetId ||
        oldDelegate.dimOtherTargetsOnDrag != dimOtherTargetsOnDrag ||
        oldDelegate.promoteActiveTargets != promoteActiveTargets ||
        oldDelegate.scientificPlotStyle != scientificPlotStyle ||
        oldDelegate.opaqueEqThumbs != opaqueEqThumbs ||
        oldDelegate.colorScheme != colorScheme ||
        oldDelegate.textTheme != textTheme ||
        oldDelegate.textDirection != textDirection;
  }
}

final class _CanvasTargetGestureRecognizer
    extends OneSequenceGestureRecognizer {
  bool Function(PointerDownEvent event)? onCheckPointerDown;
  void Function(PointerDownEvent event)? onPointerDown;
  bool? Function(PointerMoveEvent event)? onPointerMove;
  void Function(PointerUpEvent event)? onPointerUp;
  void Function(PointerCancelEvent event)? onPointerCancel;
  void Function(int pointer)? onGestureRejected;

  int? _activePointer;
  bool _accepted = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_activePointer != null) return false;
    if (event.kind != PointerDeviceKind.mouse) return false;
    if (event.buttons != kPrimaryMouseButton) return false;
    final check = onCheckPointerDown;
    if (check == null || !check(event)) return false;
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _activePointer = event.pointer;
    _accepted = false;
    onPointerDown?.call(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_activePointer != event.pointer) return;

    if (event is PointerMoveEvent) {
      final result = onPointerMove?.call(event);
      if (_activePointer != event.pointer) return;
      if (result == null) {
        final pointer = event.pointer;
        _activePointer = null;
        _accepted = false;
        resolve(GestureDisposition.rejected);
        stopTrackingPointer(pointer);
      } else if (result && !_accepted) {
        _accepted = true;
        resolve(GestureDisposition.accepted);
      }
    } else if (event is PointerUpEvent) {
      final pointer = event.pointer;
      _activePointer = null;
      final alreadyAccepted = _accepted;
      _accepted = false;
      if (!alreadyAccepted) {
        resolve(GestureDisposition.accepted);
      }
      stopTrackingPointer(pointer);
      onPointerUp?.call(event);
    } else if (event is PointerCancelEvent) {
      final pointer = event.pointer;
      _activePointer = null;
      _accepted = false;
      stopTrackingPointer(pointer);
      onPointerCancel?.call(event);
    }
  }

  void cancelActivePointer() {
    final pointer = _activePointer;
    if (pointer == null) return;
    _activePointer = null;
    _accepted = false;
    resolvePointer(pointer, GestureDisposition.rejected);
    stopTrackingPointer(pointer);
  }

  @override
  void acceptGesture(int pointer) {
    if (_activePointer == pointer) {
      _accepted = true;
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (_activePointer != pointer) return;
    _activePointer = null;
    _accepted = false;
    stopTrackingPointer(pointer);
    onGestureRejected?.call(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  void dispose() {
    cancelActivePointer();
    super.dispose();
  }

  @override
  String get debugDescription => 'algorithmControllerCanvasTarget';
}

final class _CanvasTargetWheelPanZoomRecognizer
    extends OneSequenceGestureRecognizer {
  bool Function(PointerPanZoomStartEvent event)? onCheckPanZoomStart;
  void Function(PointerPanZoomStartEvent event)? onPanZoomStart;
  bool? Function(PointerPanZoomUpdateEvent event)? onPanZoomUpdate;
  void Function(PointerPanZoomEndEvent event)? onPanZoomEnd;
  void Function(int pointer)? onPanZoomRejected;

  int? _activePointer;
  bool _arenaAccepted = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) => false;

  @override
  void handleNonAllowedPointer(PointerDownEvent event) {}

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) {
    if (_activePointer != null) return false;
    final check = onCheckPanZoomStart;
    if (check == null || !check(event)) return false;
    return super.isPointerPanZoomAllowed(event);
  }

  @override
  void handleNonAllowedPointerPanZoom(PointerPanZoomStartEvent event) {}

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    super.addAllowedPointerPanZoom(event);
    startTrackingPointer(event.pointer, event.transform);
    _activePointer = event.pointer;
    _arenaAccepted = false;
    onPanZoomStart?.call(event);
  }

  void acceptActivePointer(int pointer) {
    if (_activePointer != pointer || _arenaAccepted) return;
    _arenaAccepted = true;
    resolvePointer(pointer, GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_activePointer != event.pointer) return;

    if (event is PointerPanZoomUpdateEvent) {
      final result = onPanZoomUpdate?.call(event);
      if (_activePointer != event.pointer) return;
      if (result == null) {
        final pointer = event.pointer;
        _activePointer = null;
        final wasAccepted = _arenaAccepted;
        _arenaAccepted = false;
        if (!wasAccepted) {
          resolvePointer(pointer, GestureDisposition.rejected);
        }
        stopTrackingPointer(pointer);
      } else if (result && !_arenaAccepted) {
        _arenaAccepted = true;
        resolvePointer(event.pointer, GestureDisposition.accepted);
      }
    } else if (event is PointerPanZoomEndEvent) {
      final pointer = event.pointer;
      _activePointer = null;
      final wasAccepted = _arenaAccepted;
      _arenaAccepted = false;
      if (!wasAccepted) {
        resolvePointer(pointer, GestureDisposition.rejected);
      }
      stopTrackingPointer(pointer);
      onPanZoomEnd?.call(event);
    }
  }

  void cancelActivePointer() {
    final pointer = _activePointer;
    if (pointer == null) return;
    _activePointer = null;
    final wasAccepted = _arenaAccepted;
    _arenaAccepted = false;
    if (!wasAccepted) {
      resolvePointer(pointer, GestureDisposition.rejected);
    }
    stopTrackingPointer(pointer);
  }

  @override
  void acceptGesture(int pointer) {
    if (_activePointer == pointer) {
      _arenaAccepted = true;
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (_activePointer != pointer) return;
    _activePointer = null;
    _arenaAccepted = false;
    stopTrackingPointer(pointer);
    onPanZoomRejected?.call(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  void dispose() {
    cancelActivePointer();
    super.dispose();
  }

  @override
  String get debugDescription => 'algorithmControllerCanvasTargetWheelPanZoom';
}
