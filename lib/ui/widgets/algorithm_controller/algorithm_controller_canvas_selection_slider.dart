import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/parameter_number_lookup.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';

/// Availability state for an opt-in selection-bound canvas slider.
enum CanvasSelectionSliderAvailability {
  idle,
  notApplicable,
  unavailable,
  available,
}

/// Resolved live-descriptor state for one opt-in selection-bound canvas slider.
final class ResolvedCanvasSelectionSliderState {
  const ResolvedCanvasSelectionSliderState({
    required this.availability,
    required this.parameterNumber,
    required this.minimum,
    required this.maximum,
    required this.step,
    required this.defaultValue,
    required this.currentValue,
    required this.displayValue,
    required this.bandSubtitle,
    required this.semanticLabel,
    required this.semanticValue,
    required this.tooltipMessage,
    required this.isInteractive,
    required this.canResetToDefault,
  });

  final CanvasSelectionSliderAvailability availability;
  final int? parameterNumber;
  final int? minimum;
  final int? maximum;
  final int step;
  final int? defaultValue;
  final int? currentValue;
  final String displayValue;
  final String bandSubtitle;
  final String semanticLabel;
  final String semanticValue;
  final String tooltipMessage;
  final bool isInteractive;
  final bool canResetToDefault;
}

/// Resolves [slider] strictly for the active selected [target] in this canvas
/// against [slot]'s live parameter descriptor.
///
/// Never defaults to another band or channel when [target] is null, disabled,
/// ineligible, or missing a valid writable descriptor.
ResolvedCanvasSelectionSliderState resolveCanvasSelectionSliderState({
  required AlgorithmControllerCanvasSelectionSlider slider,
  required Slot slot,
  required AlgorithmControllerCanvasTarget? target,
  required bool sessionLive,
  required bool isDraggingCanvas,
  List<String> units = const [],
  int? effectiveValueOverride,
  String Function(int value)? formatValue,
  bool allowDeviceDisplayString = true,
  bool wheelShortcutEligible = false,
}) {
  if (target == null) {
    return ResolvedCanvasSelectionSliderState(
      availability: CanvasSelectionSliderAvailability.idle,
      parameterNumber: null,
      minimum: null,
      maximum: null,
      step: 1,
      defaultValue: null,
      currentValue: null,
      displayValue: '—',
      bandSubtitle: slider.idleHint,
      semanticLabel: slider.label,
      semanticValue: 'No band selected',
      tooltipMessage: '${slider.idleHint} to change ${slider.label}',
      isInteractive: false,
      canResetToDefault: false,
    );
  }

  final badge = target.badge?.trim();
  final bandSubtitle = (badge != null && badge.isNotEmpty)
      ? 'Band $badge'
      : target.label;
  final semanticLabel = '${target.label} ${slider.label}';

  final binding = target.selectionSlider;
  if (binding == null) {
    String? detailLabel;
    if (target.detailParameterNumber case final detailParam?) {
      final detailInfo = slot.parameters.byParameterNumber(detailParam);
      if (detailInfo != null) {
        final detailVal =
            slot.values.byParameterNumber(detailParam)?.value ??
            detailInfo.defaultValue;
        detailLabel = formatCanvasParameterValue(
          slot: slot,
          parameterNumber: detailParam,
          value: detailVal,
          units: units,
        );
      }
    }
    final detailSuffix = (detailLabel != null && detailLabel.isNotEmpty)
        ? ' ($detailLabel)'
        : '';
    return ResolvedCanvasSelectionSliderState(
      availability: CanvasSelectionSliderAvailability.notApplicable,
      parameterNumber: null,
      minimum: null,
      maximum: null,
      step: 1,
      defaultValue: null,
      currentValue: null,
      displayValue: slider.unavailableLabel,
      bandSubtitle: bandSubtitle,
      semanticLabel: semanticLabel,
      semanticValue: 'Not applicable',
      tooltipMessage:
          '${target.label}$detailSuffix does not use ${slider.label}',
      isInteractive: false,
      canResetToDefault: false,
    );
  }

  final range = resolveWritableParameterRange(
    slot: slot,
    parameterNumber: binding.parameterNumber,
    minimumOverride: binding.minimum,
    maximumOverride: binding.maximum,
    step: binding.step,
    bindingEnabled: binding.enabled,
  );
  final info = slot.parameters.byParameterNumber(binding.parameterNumber);
  if (range == null || info == null) {
    return ResolvedCanvasSelectionSliderState(
      availability: CanvasSelectionSliderAvailability.unavailable,
      parameterNumber: binding.parameterNumber,
      minimum: null,
      maximum: null,
      step: binding.step,
      defaultValue: null,
      currentValue: null,
      displayValue: '—',
      bandSubtitle: bandSubtitle,
      semanticLabel: semanticLabel,
      semanticValue: 'Unavailable',
      tooltipMessage: '$semanticLabel is unavailable',
      isInteractive: false,
      canResetToDefault: false,
    );
  }

  final currentValue = (effectiveValueOverride ?? range.value)
      .clamp(range.minimum, range.maximum)
      .toInt();
  final defaultValue = info.defaultValue
      .clamp(range.minimum, range.maximum)
      .toInt();
  final displayValue =
      formatValue?.call(currentValue) ??
      formatCanvasParameterValue(
        slot: slot,
        parameterNumber: binding.parameterNumber,
        value: currentValue,
        units: units,
        allowDeviceDisplayString: allowDeviceDisplayString,
      ) ??
      '$currentValue';
  final isInteractive = sessionLive && !isDraggingCanvas;
  final String tooltipMessage;
  if (!sessionLive) {
    tooltipMessage = '$semanticLabel: $displayValue (unavailable)';
  } else if (isDraggingCanvas) {
    tooltipMessage = '$semanticLabel: $displayValue';
  } else if (wheelShortcutEligible && badge != null && badge.isNotEmpty) {
    tooltipMessage =
        '$semanticLabel: $displayValue · Scroll wheel over badge $badge';
  } else {
    tooltipMessage = '$semanticLabel: $displayValue';
  }

  return ResolvedCanvasSelectionSliderState(
    availability: CanvasSelectionSliderAvailability.available,
    parameterNumber: binding.parameterNumber,
    minimum: range.minimum,
    maximum: range.maximum,
    step: range.step,
    defaultValue: defaultValue,
    currentValue: currentValue,
    displayValue: displayValue,
    bandSubtitle: bandSubtitle,
    semanticLabel: semanticLabel,
    semanticValue: displayValue,
    tooltipMessage: tooltipMessage,
    isInteractive: isInteractive,
    canResetToDefault: isInteractive,
  );
}

/// Native horizontal slider row reserved directly above a channel's Bus width
/// slider, bound strictly to the currently selected eligible band in this
/// canvas.
///
/// Row height is computed deterministically from text theme and text scale so
/// geometry never shifts across idle, selection, ineligible, disabled, or live
/// edit transitions.
final class AlgorithmControllerCanvasSelectionSliderView
    extends StatelessWidget {
  const AlgorithmControllerCanvasSelectionSliderView({
    super.key,
    required this.slider,
    required this.resolved,
    required this.focusNode,
    required this.formatValue,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onResetToDefault,
    required this.onPointerFinished,
    this.essentialTooltipsOnly = false,
  });

  final AlgorithmControllerCanvasSelectionSlider slider;
  final ResolvedCanvasSelectionSliderState resolved;
  final FocusNode focusNode;
  final String Function(int value) formatValue;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback onResetToDefault;
  final VoidCallback onPointerFinished;
  final bool essentialTooltipsOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final textScaler = MediaQuery.textScalerOf(context);

    final primaryStyle = (textTheme.bodyLarge ?? const TextStyle(fontSize: 16))
        .copyWith(
          color: resolved.isInteractive
              ? colorScheme.onSurface
              : colorScheme.onSurfaceVariant,
        );
    final secondaryStyle =
        (textTheme.labelSmall ?? const TextStyle(fontSize: 11)).copyWith(
          color: colorScheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
    final valueStyle = (textTheme.titleMedium ?? const TextStyle(fontSize: 16))
        .copyWith(
          color: resolved.isInteractive
              ? colorScheme.onSurface
              : colorScheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        );

    final primaryHeight =
        (primaryStyle.fontSize ?? 16.0) * (primaryStyle.height ?? 1.25);
    final secondaryHeight =
        (secondaryStyle.fontSize ?? 11.0) * (secondaryStyle.height ?? 1.2);
    final rowHeight = math.max(
      48.0,
      textScaler.scale(primaryHeight + secondaryHeight) + 4.0,
    );

    final hasRange =
        resolved.minimum != null &&
        resolved.maximum != null &&
        resolved.currentValue != null &&
        resolved.minimum! < resolved.maximum!;
    final min = hasRange ? resolved.minimum! : 0;
    final max = hasRange ? resolved.maximum! : 1;
    final value = hasRange ? resolved.currentValue!.clamp(min, max).toInt() : 0;
    final span = max - min;
    final step = resolved.step > 0 ? resolved.step : 1;
    final divisions =
        hasRange && span > 0 && span % step == 0 && span ~/ step <= 256
        ? span ~/ step
        : null;

    final leftLabel = SizedBox(
      width: 88,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            slider.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: primaryStyle,
          ),
          Text(
            resolved.bandSubtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: secondaryStyle,
          ),
        ],
      ),
    );

    final rightValue = SizedBox(
      width: 96,
      child: Text(
        resolved.displayValue,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.end,
        style: valueStyle,
      ),
    );

    final sliderWidget = Listener(
      onPointerUp: (_) => onPointerFinished(),
      onPointerCancel: (_) => onPointerFinished(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: resolved.canResetToDefault ? onResetToDefault : null,
        child: Slider(
          key: const ValueKey(
            'algorithm-controller-canvas-selection-slider-input',
          ),
          focusNode: focusNode,
          value: value.toDouble(),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: divisions,
          label: resolved.isInteractive ? resolved.displayValue : null,
          semanticFormatterCallback: (newValue) =>
              formatValue(newValue.round()),
          onChangeStart: resolved.isInteractive ? onChangeStart : null,
          onChanged: resolved.isInteractive ? onChanged : null,
          onChangeEnd: resolved.isInteractive ? onChangeEnd : null,
        ),
      ),
    );

    final Widget rowContent;
    if (resolved.isInteractive) {
      rowContent = MergeSemantics(
        key: const ValueKey('algorithm-controller-canvas-selection-slider'),
        child: Semantics(
          customSemanticsActions: resolved.canResetToDefault
              ? {
                  CustomSemanticsAction(
                    label: 'Reset ${resolved.semanticLabel} to default',
                  ): onResetToDefault,
                }
              : null,
          child: SizedBox(
            height: rowHeight,
            child: Row(
              children: [
                Semantics(
                  label: resolved.semanticLabel,
                  child: ExcludeSemantics(child: leftLabel),
                ),
                Expanded(child: sliderWidget),
                ExcludeSemantics(child: rightValue),
              ],
            ),
          ),
        ),
      );
    } else {
      rowContent = Semantics(
        key: const ValueKey('algorithm-controller-canvas-selection-slider'),
        container: true,
        enabled: false,
        label: resolved.semanticLabel,
        value: resolved.semanticValue,
        child: ExcludeSemantics(
          child: SizedBox(
            height: rowHeight,
            child: Row(
              children: [
                leftLabel,
                Expanded(child: sliderWidget),
                rightValue,
              ],
            ),
          ),
        ),
      );
    }

    if (essentialTooltipsOnly) {
      return rowContent;
    }
    return Tooltip(message: resolved.tooltipMessage, child: rowContent);
  }
}
