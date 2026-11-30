import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/parameter_number_lookup.dart';

/// Normalized enum label comparison used to map live descriptor strings to
/// declared rail options without assuming button indices or hardcoded enum IDs.
String normalizeCanvasChoiceLabel(String label) =>
    label.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Resolved live-descriptor state for one choice option on a fixed rail.
final class ResolvedCanvasChoiceOptionState {
  const ResolvedCanvasChoiceOptionState({
    required this.option,
    required this.resolvedEnumValue,
    required this.liveLabel,
    required this.isSelected,
    required this.isSupported,
    required this.isAmbiguous,
  });

  final AlgorithmControllerCanvasChoiceOption option;
  final int? resolvedEnumValue;
  final String? liveLabel;
  final bool isSelected;
  final bool isSupported;
  final bool isAmbiguous;
}

/// Resolved live-descriptor state for an entire fixed choice rail.
final class ResolvedCanvasChoiceRailState {
  const ResolvedCanvasChoiceRailState({
    required this.parameterNumber,
    required this.parameterWritable,
    required this.currentValue,
    required this.currentDisplayLabel,
    required this.liveEnumValues,
    required this.optionsById,
  });

  final int? parameterNumber;
  final bool parameterWritable;
  final int? currentValue;
  final String? currentDisplayLabel;
  final List<String> liveEnumValues;
  final Map<String, ResolvedCanvasChoiceOptionState> optionsById;
}

/// Resolves every option on [rail] against the live descriptor on [slot].
///
/// Never uses button index as parameter value and never invents options:
/// missing, out-of-range, blank, non-writable, or duplicate/ambiguous enum
/// entries resolve to `null` (unsupported/disabled).
ResolvedCanvasChoiceRailState resolveCanvasChoiceRailState({
  required AlgorithmControllerCanvasChoiceRail rail,
  required Slot slot,
  required int? parameterNumber,
}) {
  final allOptions = rail.allOptions;

  Map<String, ResolvedCanvasChoiceOptionState> emptyMap() => {
    for (final option in allOptions)
      option.id: ResolvedCanvasChoiceOptionState(
        option: option,
        resolvedEnumValue: null,
        liveLabel: null,
        isSelected: false,
        isSupported: false,
        isAmbiguous: false,
      ),
  };

  if (parameterNumber == null) {
    return ResolvedCanvasChoiceRailState(
      parameterNumber: null,
      parameterWritable: false,
      currentValue: null,
      currentDisplayLabel: null,
      liveEnumValues: const [],
      optionsById: emptyMap(),
    );
  }

  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info == null || info.ioFlags != 0) {
    return ResolvedCanvasChoiceRailState(
      parameterNumber: parameterNumber,
      parameterWritable: false,
      currentValue: null,
      currentDisplayLabel: null,
      liveEnumValues: const [],
      optionsById: emptyMap(),
    );
  }

  final slotValue = slot.values.byParameterNumber(parameterNumber);
  final isDisabled = slotValue?.isDisabled ?? false;
  final currentValue = slotValue?.value ?? info.defaultValue;
  final rawEnums =
      slot.enums.byParameterNumber(parameterNumber)?.values ?? const <String>[];
  final trimmedEnums = List<String>.unmodifiable([
    for (final value in rawEnums) value.trim(),
  ]);

  final writableRange = info.min < info.max;
  final parameterWritable = !isDisabled && writableRange;

  final indicesByNormalized = <String, List<int>>{};
  final lowerBound = math.max(0, info.min);
  final upperBound = math.min(info.max, trimmedEnums.length - 1);
  for (var value = lowerBound; value <= upperBound; value++) {
    final label = trimmedEnums[value];
    if (label.isEmpty) continue;
    final normalized = normalizeCanvasChoiceLabel(label);
    indicesByNormalized.putIfAbsent(normalized, () => <int>[]).add(value);
  }

  final candidateValues = <String, int?>{};
  final ambiguousIds = <String>{};
  final valueClaimCounts = <int, int>{};

  for (final option in allOptions) {
    final normalizedTarget = normalizeCanvasChoiceLabel(option.matchLabel);
    final matches = indicesByNormalized[normalizedTarget];
    if (matches == null || matches.isEmpty) {
      candidateValues[option.id] = null;
    } else if (matches.length > 1) {
      candidateValues[option.id] = null;
      ambiguousIds.add(option.id);
    } else {
      final matchedValue = matches.single;
      candidateValues[option.id] = matchedValue;
      valueClaimCounts[matchedValue] =
          (valueClaimCounts[matchedValue] ?? 0) + 1;
    }
  }

  final optionsById = <String, ResolvedCanvasChoiceOptionState>{};
  for (final option in allOptions) {
    final candidate = candidateValues[option.id];
    final sharedClaim =
        candidate != null && (valueClaimCounts[candidate] ?? 0) > 1;
    final isAmbiguous = ambiguousIds.contains(option.id) || sharedClaim;
    final resolvedValue = isAmbiguous ? null : candidate;
    final liveLabel =
        resolvedValue != null &&
            resolvedValue >= 0 &&
            resolvedValue < trimmedEnums.length
        ? trimmedEnums[resolvedValue]
        : null;
    optionsById[option.id] = ResolvedCanvasChoiceOptionState(
      option: option,
      resolvedEnumValue: resolvedValue,
      liveLabel: liveLabel,
      isSelected: resolvedValue != null && currentValue == resolvedValue,
      isSupported: resolvedValue != null,
      isAmbiguous: isAmbiguous,
    );
  }

  String? currentDisplayLabel;
  if (currentValue >= 0 &&
      currentValue < trimmedEnums.length &&
      trimmedEnums[currentValue].isNotEmpty) {
    currentDisplayLabel = trimmedEnums[currentValue];
  } else {
    final displayString =
        slot.valueStrings.byParameterNumber(parameterNumber)?.value.trim() ??
        '';
    if (displayString.isNotEmpty) {
      currentDisplayLabel = displayString;
    }
  }

  return ResolvedCanvasChoiceRailState(
    parameterNumber: parameterNumber,
    parameterWritable: parameterWritable,
    currentValue: currentValue,
    currentDisplayLabel: currentDisplayLabel,
    liveEnumValues: trimmedEnums,
    optionsById: Map.unmodifiable(optionsById),
  );
}

/// Callback invoked when the user deliberately activates a choice button via
/// mouse click, touch tap, or keyboard (`Enter`/`Space`).
typedef CanvasChoiceRailActivateCallback = void Function(
  AlgorithmControllerCanvasChoiceOption option,
  int resolvedEnumValue,
);

/// Stationary, always-visible choice rail grouped into fixed families.
///
/// All widths, row breaks, and heights are computed solely from available
/// width and text scale so nothing shifts across band selection, type changes,
/// disabled/sparse descriptors, or active drags.
final class AlgorithmControllerCanvasChoiceRailView extends StatelessWidget {
  const AlgorithmControllerCanvasChoiceRailView({
    super.key,
    required this.rail,
    required this.resolved,
    required this.activeTargetLabel,
    required this.activeTargetBadge,
    required this.hasActiveTarget,
    required this.sessionLive,
    required this.isDragging,
    required this.onActivateOption,
    this.essentialTooltipsOnly = false,
  });

  final AlgorithmControllerCanvasChoiceRail rail;
  final ResolvedCanvasChoiceRailState resolved;
  final String? activeTargetLabel;
  final String? activeTargetBadge;
  final bool hasActiveTarget;
  final bool sessionLive;
  final bool isDragging;
  final CanvasChoiceRailActivateCallback onActivateOption;
  final bool essentialTooltipsOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final isDark = theme.brightness == Brightness.dark;

    final allOptions = rail.allOptions;
    final ordinalById = {
      for (var i = 0; i < allOptions.length; i++) allOptions[i].id: i,
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 720.0;
        final compact = maxWidth < 340.0;
        final railHPad = compact ? 6.0 : 8.0;
        final familyHPad = compact ? 3.0 : 6.0;
        final buttonGap = compact ? 3.0 : 5.0;
        final familyGap = compact ? 4.0 : 6.0;
        final innerWidth = math.max(120.0, maxWidth - railHPad * 2 - 2.0);

        final headerStyle =
            (textTheme.labelSmall ?? const TextStyle(fontSize: 11)).copyWith(
              height: 1.3,
              fontFeatures: const [FontFeature.tabularFigures()],
            );
        final headerFontSize = headerStyle.fontSize ?? 11.0;
        final headerHeight = math.max(
          18.0,
          textScaler.scale(headerFontSize * 1.35) + 2.0,
        );

        final captionStyle =
            (textTheme.labelSmall ?? const TextStyle(fontSize: 10)).copyWith(
              fontSize: 10.0,
              height: 1.2,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            );
        final captionHeight = math.max(
          14.0,
          textScaler.scale(10.0 * 1.25) + 2.0,
        );

        final orderStyle =
            (textTheme.labelSmall ?? const TextStyle(fontSize: 10)).copyWith(
              fontSize: 10.0,
              height: 1.0,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            );
        final scaledOrderWidth = textScaler.scale(7.5);
        final glyphWidth = compact ? 14.0 : 16.0;
        const glyphHeight = 12.0;
        final orderGap = compact ? 1.5 : 2.5;
        final buttonHPad = compact ? 2.5 : 4.0;
        final minButtonWidth = math.max(
          32.0,
          glyphWidth + orderGap + scaledOrderWidth + buttonHPad * 2 + 2.0,
        );
        final buttonHeight = math.max(36.0, textScaler.scale(14.0) + 16.0);

        final ownerLabel = hasActiveTarget
            ? (activeTargetBadge != null && activeTargetBadge!.isNotEmpty
                  ? 'Band $activeTargetBadge · ${rail.label}'
                  : '${activeTargetLabel ?? ''} · ${rail.label}')
            : (rail.idleLabel ?? 'Select a band · ${rail.label}');

        final currentTypeText = hasActiveTarget
            ? (resolved.currentDisplayLabel ?? 'Unavailable')
            : '—';

        final Widget body;
        if (rail.isFlat) {
          final flatOptions = rail.options;
          final singleRowMin =
              flatOptions.length * minButtonWidth +
              math.max(0, flatOptions.length - 1) * buttonGap;
          final List<List<AlgorithmControllerCanvasChoiceOption>> optionRows;
          if (singleRowMin <= innerWidth) {
            optionRows = [flatOptions];
          } else {
            final columnsPerRow = math.max(
              1,
              ((innerWidth + buttonGap) / (minButtonWidth + buttonGap)).floor(),
            );
            optionRows = [
              for (var i = 0; i < flatOptions.length; i += columnsPerRow)
                flatOptions.sublist(
                  i,
                  math.min(i + columnsPerRow, flatOptions.length),
                ),
            ];
          }
          final maxRowCount = optionRows.fold<int>(
            1,
            (best, row) => math.max(best, row.length),
          );
          final flatAccent = colorScheme.primary;

          body = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var rowIdx = 0; rowIdx < optionRows.length; rowIdx++) ...[
                if (rowIdx > 0) SizedBox(height: buttonGap),
                Row(
                  children: [
                    for (var i = 0; i < optionRows[rowIdx].length; i++) ...[
                      if (i > 0) SizedBox(width: buttonGap),
                      Expanded(
                        child: FocusTraversalOrder(
                          order: NumericFocusOrder(
                            (ordinalById[optionRows[rowIdx][i].id] ?? i)
                                .toDouble(),
                          ),
                          child: _ChoiceRailButton(
                            key: ValueKey(
                              'algorithm-controller-canvas-choice-option:'
                              '${optionRows[rowIdx][i].id}',
                            ),
                            option: optionRows[rowIdx][i],
                            state:
                                resolved.optionsById[optionRows[rowIdx][i].id]!,
                            familyTint: flatAccent,
                            isDark: isDark,
                            height: buttonHeight,
                            horizontalPadding: buttonHPad,
                            glyphSize: Size(glyphWidth, glyphHeight),
                            orderGap: orderGap,
                            orderStyle: orderStyle,
                            activeTargetLabel: activeTargetLabel,
                            essentialTooltipsOnly: essentialTooltipsOnly,
                            interactive:
                                hasActiveTarget &&
                                sessionLive &&
                                !isDragging &&
                                resolved.parameterWritable &&
                                (resolved
                                        .optionsById[optionRows[rowIdx][i].id]
                                        ?.isSupported ??
                                    false),
                            onActivate: () {
                              final opt = optionRows[rowIdx][i];
                              final optionState = resolved.optionsById[opt.id];
                              final enumVal = optionState?.resolvedEnumValue;
                              if (enumVal == null) return;
                              onActivateOption(opt, enumVal);
                            },
                          ),
                        ),
                      ),
                    ],
                    if (optionRows[rowIdx].length < maxRowCount) ...[
                      SizedBox(width: buttonGap),
                      Spacer(flex: maxRowCount - optionRows[rowIdx].length),
                    ],
                  ],
                ),
              ],
            ],
          );
        } else {
          double minFamilyWidth(AlgorithmControllerCanvasChoiceFamily family) {
            final buttonsMin =
                family.options.length * minButtonWidth +
                math.max(0, family.options.length - 1) * buttonGap;
            final captionMin = textScaler.scale(family.label.length * 6.2);
            return math.max(buttonsMin, captionMin) + familyHPad * 2 + 2.0;
          }

          final familyMinWidths = [
            for (final family in rail.families) minFamilyWidth(family),
          ];
          final singleRowMin =
              familyMinWidths.fold<double>(0.0, (a, b) => a + b) +
              math.max(0, rail.families.length - 1) * familyGap;

          // Deterministic row grouping determined strictly by viewport width and
          // text scale — never by selected band, type, or enabled state.
          final List<List<int>> rows;
          if (singleRowMin <= innerWidth) {
            rows = [
              [for (var i = 0; i < rail.families.length; i++) i],
            ];
          } else {
            final grouped = <List<int>>[];
            var currentRow = <int>[];
            var currentWidth = 0.0;
            for (var i = 0; i < rail.families.length; i++) {
              final needed =
                  familyMinWidths[i] + (currentRow.isEmpty ? 0.0 : familyGap);
              if (currentRow.isNotEmpty && currentWidth + needed > innerWidth) {
                grouped.add(currentRow);
                currentRow = [i];
                currentWidth = familyMinWidths[i];
              } else {
                currentRow.add(i);
                currentWidth += needed;
              }
            }
            if (currentRow.isNotEmpty) {
              grouped.add(currentRow);
            }
            rows = grouped;
          }

          var maxRowOptions = 1;
          for (final row in rows) {
            var rowOptions = 0;
            for (final idx in row) {
              rowOptions += rail.families[idx].options.length;
            }
            if (rowOptions > maxRowOptions) {
              maxRowOptions = rowOptions;
            }
          }

          body = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var rowIdx = 0; rowIdx < rows.length; rowIdx++) ...[
                if (rowIdx > 0) SizedBox(height: familyGap),
                _buildFamilyRow(
                  context,
                  rowFamilyIndices: rows[rowIdx],
                  maxRowOptions: maxRowOptions,
                  ordinalById: ordinalById,
                  innerWidth: innerWidth,
                  familyHPad: familyHPad,
                  familyGap: familyGap,
                  buttonGap: buttonGap,
                  buttonHeight: buttonHeight,
                  buttonHPad: buttonHPad,
                  captionHeight: captionHeight,
                  captionStyle: captionStyle,
                  orderStyle: orderStyle,
                  glyphSize: Size(glyphWidth, glyphHeight),
                  orderGap: orderGap,
                  isDark: isDark,
                ),
              ],
            ],
          );
        }

        return Semantics(
          key: const ValueKey('algorithm-controller-canvas-choice-rail'),
          container: true,
          label: rail.label,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(railHPad, 6, railHPad, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    key: const ValueKey(
                      'algorithm-controller-canvas-choice-rail-header',
                    ),
                    height: headerHeight,
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Text(
                            ownerLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: headerStyle.copyWith(
                              color: hasActiveTarget
                                  ? colorScheme.onSurface
                                  : colorScheme.onSurfaceVariant,
                              fontWeight: hasActiveTarget
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Text(
                            currentTypeText,
                            maxLines: 1,
                            textAlign: TextAlign.end,
                            overflow: TextOverflow.ellipsis,
                            style: headerStyle.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  FocusTraversalGroup(
                    policy: OrderedTraversalPolicy(),
                    child: body,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildFamilyRow(
    BuildContext context, {
    required List<int> rowFamilyIndices,
    required int maxRowOptions,
    required Map<String, int> ordinalById,
    required double innerWidth,
    required double familyHPad,
    required double familyGap,
    required double buttonGap,
    required double buttonHeight,
    required double buttonHPad,
    required double captionHeight,
    required TextStyle captionStyle,
    required TextStyle orderStyle,
    required Size glyphSize,
    required double orderGap,
    required bool isDark,
  }) {
    final rowOptionCount = rowFamilyIndices.fold<int>(
      0,
      (sum, idx) => sum + rail.families[idx].options.length,
    );
    final trailingFlex = math.max(0, maxRowOptions - rowOptionCount);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < rowFamilyIndices.length; i++) ...[
          if (i > 0) SizedBox(width: familyGap),
          Expanded(
            flex: rail.families[rowFamilyIndices[i]].options.length,
            child: _buildFamilyCard(
              context,
              family: rail.families[rowFamilyIndices[i]],
              ordinalById: ordinalById,
              familyHPad: familyHPad,
              buttonGap: buttonGap,
              buttonHeight: buttonHeight,
              buttonHPad: buttonHPad,
              captionHeight: captionHeight,
              captionStyle: captionStyle,
              orderStyle: orderStyle,
              glyphSize: glyphSize,
              orderGap: orderGap,
              isDark: isDark,
            ),
          ),
        ],
        if (trailingFlex > 0) ...[
          SizedBox(width: familyGap),
          Spacer(flex: trailingFlex),
        ],
      ],
    );
  }

  Color _familyTint(
    AlgorithmControllerCanvasChoiceFamilyTone tone, {
    required bool isDark,
  }) {
    // Mixer-inspired restrained palette (dark tones mirror MixerTopStripView's
    // channel accents; light tones darken for crisp contrast on light panels).
    return switch ((tone, isDark)) {
      (AlgorithmControllerCanvasChoiceFamilyTone.lowCut, true) => const Color(
        0xFFB5C7EB,
      ),
      (AlgorithmControllerCanvasChoiceFamilyTone.shape, true) => const Color(
        0xFFC4DE9A,
      ),
      (AlgorithmControllerCanvasChoiceFamilyTone.highCut, true) => const Color(
        0xFFDEAE87,
      ),
      (AlgorithmControllerCanvasChoiceFamilyTone.lowCut, false) => const Color(
        0xFF2B5B9E,
      ),
      (AlgorithmControllerCanvasChoiceFamilyTone.shape, false) => const Color(
        0xFF3A6B22,
      ),
      (AlgorithmControllerCanvasChoiceFamilyTone.highCut, false) => const Color(
        0xFF9A5518,
      ),
    };
  }

  Widget _buildFamilyCard(
    BuildContext context, {
    required AlgorithmControllerCanvasChoiceFamily family,
    required Map<String, int> ordinalById,
    required double familyHPad,
    required double buttonGap,
    required double buttonHeight,
    required double buttonHPad,
    required double captionHeight,
    required TextStyle captionStyle,
    required TextStyle orderStyle,
    required Size glyphSize,
    required double orderGap,
    required bool isDark,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final tint = _familyTint(family.tone, isDark: isDark);
    final familyMuted =
        !hasActiveTarget || !sessionLive || !resolved.parameterWritable;

    return Semantics(
      key: ValueKey(
        'algorithm-controller-canvas-choice-family:${family.label}',
      ),
      container: true,
      label: family.label,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 2.5,
                color: tint.withValues(alpha: familyMuted ? 0.45 : 0.85),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(familyHPad, 4, familyHPad, 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: captionHeight,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          family.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: captionStyle.copyWith(
                            color: familyMuted
                                ? colorScheme.onSurfaceVariant
                                : tint,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        for (var i = 0; i < family.options.length; i++) ...[
                          if (i > 0) SizedBox(width: buttonGap),
                          Expanded(
                            child: FocusTraversalOrder(
                              order: NumericFocusOrder(
                                (ordinalById[family.options[i].id] ?? i)
                                    .toDouble(),
                              ),
                              child: _ChoiceRailButton(
                                key: ValueKey(
                                  'algorithm-controller-canvas-choice-option:'
                                  '${family.options[i].id}',
                                ),
                                option: family.options[i],
                                state:
                                    resolved.optionsById[family.options[i].id]!,
                                familyTint: tint,
                                isDark: isDark,
                                height: buttonHeight,
                                horizontalPadding: buttonHPad,
                                glyphSize: glyphSize,
                                orderGap: orderGap,
                                orderStyle: orderStyle,
                                activeTargetLabel: activeTargetLabel,
                                essentialTooltipsOnly: essentialTooltipsOnly,
                                interactive:
                                    hasActiveTarget &&
                                    sessionLive &&
                                    !isDragging &&
                                    resolved.parameterWritable &&
                                    (resolved
                                            .optionsById[family.options[i].id]
                                            ?.isSupported ??
                                        false),
                                onActivate: () {
                                  final optionState = resolved
                                      .optionsById[family.options[i].id];
                                  final enumVal =
                                      optionState?.resolvedEnumValue;
                                  if (enumVal == null) return;
                                  onActivateOption(family.options[i], enumVal);
                                },
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _ChoiceRailButton extends StatefulWidget {
  const _ChoiceRailButton({
    super.key,
    required this.option,
    required this.state,
    required this.familyTint,
    required this.isDark,
    required this.height,
    required this.horizontalPadding,
    required this.glyphSize,
    required this.orderGap,
    required this.orderStyle,
    required this.activeTargetLabel,
    required this.interactive,
    required this.onActivate,
    this.essentialTooltipsOnly = false,
  });

  final AlgorithmControllerCanvasChoiceOption option;
  final ResolvedCanvasChoiceOptionState state;
  final Color familyTint;
  final bool isDark;
  final double height;
  final double horizontalPadding;
  final Size glyphSize;
  final double orderGap;
  final TextStyle orderStyle;
  final String? activeTargetLabel;
  final bool interactive;
  final VoidCallback onActivate;
  final bool essentialTooltipsOnly;

  @override
  State<_ChoiceRailButton> createState() => _ChoiceRailButtonState();
}

final class _ChoiceRailButtonState extends State<_ChoiceRailButton> {
  late final FocusNode _focusNode = FocusNode(
    debugLabel: 'algorithm-controller-canvas-choice-option:${widget.option.id}',
  );
  bool _focused = false;
  bool _hovered = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(
    FocusNode _,
    KeyEvent event,
    VoidCallback? activate,
  ) {
    if (event is! KeyDownEvent || activate == null) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      activate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSelected = widget.state.isSelected;
    final interactive = widget.interactive;
    final VoidCallback? activate = interactive ? widget.onActivate : null;
    final displayLabel = widget.state.liveLabel ?? widget.option.label;
    final tooltipMessage = widget.essentialTooltipsOnly
        ? displayLabel
        : (widget.option.label == displayLabel
              ? displayLabel
              : '${widget.option.label} ($displayLabel)');
    final fullTooltip = widget.essentialTooltipsOnly || interactive
        ? tooltipMessage
        : '$tooltipMessage — unavailable';

    final semanticLabel = widget.activeTargetLabel != null
        ? '${widget.activeTargetLabel} Type: ${widget.option.label}'
        : 'Type: ${widget.option.label}';

    final Color bgColor;
    final Color fgColor;
    final Color borderColor;
    final double borderWidth;

    if (isSelected && interactive) {
      bgColor = widget.familyTint.withValues(
        alpha: widget.isDark ? 0.24 : 0.16,
      );
      fgColor = colorScheme.onSurface;
      borderColor = colorScheme.onSurface;
      borderWidth = 2.0;
    } else if (isSelected && !interactive) {
      bgColor = colorScheme.surfaceContainerHigh;
      fgColor = colorScheme.onSurfaceVariant.withValues(alpha: 0.72);
      borderColor = colorScheme.outline;
      borderWidth = 2.0;
    } else if (!interactive) {
      bgColor = colorScheme.surfaceContainer.withValues(alpha: 0.55);
      fgColor = colorScheme.onSurfaceVariant.withValues(alpha: 0.38);
      borderColor = colorScheme.outlineVariant.withValues(alpha: 0.65);
      borderWidth = 1.0;
    } else if (_hovered) {
      bgColor = colorScheme.surfaceContainerHighest;
      fgColor = colorScheme.onSurface;
      borderColor = colorScheme.outline;
      borderWidth = 1.25;
    } else {
      bgColor = colorScheme.surfaceContainerHigh;
      fgColor = colorScheme.onSurface.withValues(alpha: 0.9);
      borderColor = colorScheme.outline.withValues(alpha: 0.75);
      borderWidth = 1.0;
    }

    final effectiveBorderColor = _focused && interactive
        ? colorScheme.primary
        : borderColor;
    final effectiveBorderWidth = _focused && interactive ? 2.25 : borderWidth;

    return Tooltip(
      message: fullTooltip,
      child: Focus(
        focusNode: _focusNode,
        canRequestFocus: interactive,
        skipTraversal: !interactive,
        includeSemantics: false,
        onKeyEvent: (node, event) => _handleKeyEvent(node, event, activate),
        onFocusChange: (value) {
          if (_focused == value) return;
          setState(() => _focused = value);
        },
        child: MouseRegion(
          cursor: interactive
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: (_) {
            if (_hovered) return;
            setState(() => _hovered = true);
          },
          onExit: (_) {
            if (!_hovered) return;
            setState(() => _hovered = false);
          },
          child: Semantics(
            button: true,
            enabled: interactive,
            selected: isSelected,
            focusable: interactive,
            focused: _focused && interactive,
            label: semanticLabel,
            onTap: activate,
            child: ExcludeSemantics(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: activate,
                child: SizedBox(
                  height: widget.height,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: effectiveBorderColor,
                        width: effectiveBorderWidth,
                      ),
                      boxShadow: _focused && interactive
                          ? [
                              BoxShadow(
                                color: colorScheme.primary.withValues(
                                  alpha: 0.45,
                                ),
                                spreadRadius: 1.0,
                                blurRadius: 0,
                              ),
                            ]
                          : null,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (isSelected)
                          Positioned(
                            left: 3,
                            right: 3,
                            bottom: 2,
                            height: 2,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: interactive
                                    ? widget.familyTint
                                    : colorScheme.outline,
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                          ),
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: widget.horizontalPadding,
                          ),
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    key: ValueKey(
                                      'algorithm-controller-canvas-choice-glyph:'
                                      '${widget.option.id}',
                                    ),
                                    width: widget.glyphSize.width,
                                    height: widget.glyphSize.height,
                                    child: CustomPaint(
                                      painter: _FilterShapeGlyphPainter(
                                        glyph: widget.option.glyph,
                                        color: fgColor,
                                        strokeWidth: isSelected ? 1.9 : 1.5,
                                      ),
                                    ),
                                  ),
                                  if (widget.option.orderBadge
                                      case final orderBadge?) ...[
                                    SizedBox(width: widget.orderGap),
                                    Text(
                                      orderBadge,
                                      maxLines: 1,
                                      style: widget.orderStyle.copyWith(
                                        color: fgColor,
                                        fontWeight: isSelected
                                            ? FontWeight.w800
                                            : FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _FilterShapeGlyphPainter extends CustomPainter {
  const _FilterShapeGlyphPainter({
    required this.glyph,
    required this.color,
    required this.strokeWidth,
  });

  final AlgorithmControllerCanvasChoiceGlyph glyph;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 16.0;
    final sy = size.height / 12.0;

    Offset p(double x, double y) => Offset(x * sx, y * sy);

    final path = Path();
    switch (glyph) {
      case AlgorithmControllerCanvasChoiceGlyph.highPass1st:
        // Gentle 1st-order high-pass slope: M1 10 Q4 9 6 5 T15 3
        path
          ..moveTo(p(1, 10).dx, p(1, 10).dy)
          ..quadraticBezierTo(p(4, 9).dx, p(4, 9).dy, p(6, 5).dx, p(6, 5).dy)
          ..quadraticBezierTo(
            p(8, 2.5).dx,
            p(8, 2.5).dy,
            p(15, 3).dx,
            p(15, 3).dy,
          );
      case AlgorithmControllerCanvasChoiceGlyph.highPass2nd:
        // Steeper 2nd-order high-pass slope: M3 11 V8 Q3 3 9 3 H15
        path
          ..moveTo(p(3, 11).dx, p(3, 11).dy)
          ..lineTo(p(3, 8).dx, p(3, 8).dy)
          ..quadraticBezierTo(p(3, 3).dx, p(3, 3).dy, p(9, 3).dx, p(9, 3).dy)
          ..lineTo(p(15, 3).dx, p(15, 3).dy);
      case AlgorithmControllerCanvasChoiceGlyph.lowShelf:
        // Low shelf: M1 3 H5 Q7 3 8 6 T12 9 H15
        path
          ..moveTo(p(1, 3).dx, p(1, 3).dy)
          ..lineTo(p(5, 3).dx, p(5, 3).dy)
          ..quadraticBezierTo(p(7, 3).dx, p(7, 3).dy, p(8, 6).dx, p(8, 6).dy)
          ..quadraticBezierTo(p(9, 9).dx, p(9, 9).dy, p(12, 9).dx, p(12, 9).dy)
          ..lineTo(p(15, 9).dx, p(15, 9).dy);
      case AlgorithmControllerCanvasChoiceGlyph.peak:
        // Peak bell: M1 9 H3 C6 9 5 3 8 3 S10 9 13 9 H15
        path
          ..moveTo(p(1, 9).dx, p(1, 9).dy)
          ..lineTo(p(3, 9).dx, p(3, 9).dy)
          ..cubicTo(
            p(6, 9).dx,
            p(6, 9).dy,
            p(5.5, 3).dx,
            p(5.5, 3).dy,
            p(8, 3).dx,
            p(8, 3).dy,
          )
          ..cubicTo(
            p(10.5, 3).dx,
            p(10.5, 3).dy,
            p(10, 9).dx,
            p(10, 9).dy,
            p(13, 9).dx,
            p(13, 9).dy,
          )
          ..lineTo(p(15, 9).dx, p(15, 9).dy);
      case AlgorithmControllerCanvasChoiceGlyph.highShelf:
        // High shelf: M1 9 H4 Q7 9 8 6 T11 3 H15
        path
          ..moveTo(p(1, 9).dx, p(1, 9).dy)
          ..lineTo(p(4, 9).dx, p(4, 9).dy)
          ..quadraticBezierTo(p(7, 9).dx, p(7, 9).dy, p(8, 6).dx, p(8, 6).dy)
          ..quadraticBezierTo(p(9, 3).dx, p(9, 3).dy, p(11, 3).dx, p(11, 3).dy)
          ..lineTo(p(15, 3).dx, p(15, 3).dy);
      case AlgorithmControllerCanvasChoiceGlyph.lowPass1st:
        // Gentle 1st-order low-pass slope: M1 3 Q8 2 10 6 T15 10
        path
          ..moveTo(p(1, 3).dx, p(1, 3).dy)
          ..quadraticBezierTo(
            p(8, 2.5).dx,
            p(8, 2.5).dy,
            p(10, 6).dx,
            p(10, 6).dy,
          )
          ..quadraticBezierTo(
            p(12, 9).dx,
            p(12, 9).dy,
            p(15, 10).dx,
            p(15, 10).dy,
          );
      case AlgorithmControllerCanvasChoiceGlyph.lowPass2nd:
        // Steeper 2nd-order low-pass slope: M1 3 H7 Q13 3 13 8 V11
        path
          ..moveTo(p(1, 3).dx, p(1, 3).dy)
          ..lineTo(p(7, 3).dx, p(7, 3).dy)
          ..quadraticBezierTo(
            p(13, 3).dx,
            p(13, 3).dy,
            p(13, 8).dx,
            p(13, 8).dy,
          )
          ..lineTo(p(13, 11).dx, p(13, 11).dy);
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _FilterShapeGlyphPainter oldDelegate) {
    return oldDelegate.glyph != glyph ||
        oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
