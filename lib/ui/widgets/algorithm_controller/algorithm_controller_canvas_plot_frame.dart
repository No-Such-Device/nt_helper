import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';

/// Quiet instrument plot palette derived directly from the active Material 3
/// [ColorScheme] so light, dark, high-contrast, and user-selected theme seeds
/// repaint the scientific plot without introducing separate theme generators.
final class ScientificPlotPalette {
  const ScientificPlotPalette({
    required this.field,
    required this.frameBorder,
    required this.gridLine,
    required this.zeroLine,
    required this.trace,
    required this.fill,
    required this.axisLabel,
    required this.axisLabelEmphasized,
    required this.tickMark,
    required this.handleFill,
    required this.handleBorder,
    required this.handleText,
    required this.handleActiveFill,
    required this.handleActiveBorder,
    required this.handleActiveText,
    required this.handleActiveOuterRing,
    required this.handleDimmedFill,
    required this.handleDimmedBorder,
    required this.handleDimmedText,
    required this.bandTrace1,
    required this.bandTrace2,
    required this.bandTrace3,
    required this.bandTrace4,
  });

  factory ScientificPlotPalette.fromColorScheme(ColorScheme colorScheme) {
    final isDark = colorScheme.brightness == Brightness.dark;
    final bandAlpha = isDark ? 0.52 : 0.48;
    return ScientificPlotPalette(
      field: colorScheme.surfaceContainerLowest,
      frameBorder: colorScheme.outline,
      gridLine: colorScheme.outlineVariant.withValues(alpha: 0.65),
      zeroLine: colorScheme.outline,
      trace: colorScheme.primary,
      fill: colorScheme.primary.withValues(alpha: 0.12),
      axisLabel: colorScheme.onSurfaceVariant,
      axisLabelEmphasized: colorScheme.onSurface,
      tickMark: colorScheme.outline,
      handleFill: colorScheme.surfaceContainerHigh,
      handleBorder: colorScheme.primary,
      handleText: colorScheme.onSurface,
      handleActiveFill: colorScheme.primary,
      handleActiveBorder: colorScheme.onPrimary,
      handleActiveText: colorScheme.onPrimary,
      handleActiveOuterRing: colorScheme.onSurface,
      handleDimmedFill: colorScheme.surfaceContainer,
      handleDimmedBorder: colorScheme.outline,
      handleDimmedText: colorScheme.onSurfaceVariant,
      bandTrace1: colorScheme.secondary.withValues(alpha: bandAlpha),
      bandTrace2: colorScheme.tertiary.withValues(alpha: bandAlpha),
      bandTrace3: Color.lerp(
        colorScheme.primary,
        colorScheme.tertiary,
        0.55,
      )!.withValues(alpha: bandAlpha),
      bandTrace4: colorScheme.onSurfaceVariant.withValues(alpha: bandAlpha),
    );
  }

  final Color field;
  final Color frameBorder;
  final Color gridLine;
  final Color zeroLine;
  final Color trace;
  final Color fill;
  final Color axisLabel;
  final Color axisLabelEmphasized;
  final Color tickMark;
  final Color handleFill;
  final Color handleBorder;
  final Color handleText;
  final Color handleActiveFill;
  final Color handleActiveBorder;
  final Color handleActiveText;
  final Color handleActiveOuterRing;
  final Color handleDimmedFill;
  final Color handleDimmedBorder;
  final Color handleDimmedText;
  final Color bandTrace1;
  final Color bandTrace2;
  final Color bandTrace3;
  final Color bandTrace4;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ScientificPlotPalette &&
            other.field == field &&
            other.frameBorder == frameBorder &&
            other.gridLine == gridLine &&
            other.zeroLine == zeroLine &&
            other.trace == trace &&
            other.fill == fill &&
            other.axisLabel == axisLabel &&
            other.axisLabelEmphasized == axisLabelEmphasized &&
            other.tickMark == tickMark &&
            other.handleFill == handleFill &&
            other.handleBorder == handleBorder &&
            other.handleText == handleText &&
            other.handleActiveFill == handleActiveFill &&
            other.handleActiveBorder == handleActiveBorder &&
            other.handleActiveText == handleActiveText &&
            other.handleActiveOuterRing == handleActiveOuterRing &&
            other.handleDimmedFill == handleDimmedFill &&
            other.handleDimmedBorder == handleDimmedBorder &&
            other.handleDimmedText == handleDimmedText &&
            other.bandTrace1 == bandTrace1 &&
            other.bandTrace2 == bandTrace2 &&
            other.bandTrace3 == bandTrace3 &&
            other.bandTrace4 == bandTrace4;
  }

  @override
  int get hashCode => Object.hashAll([
    field,
    frameBorder,
    gridLine,
    zeroLine,
    trace,
    fill,
    axisLabel,
    axisLabelEmphasized,
    tickMark,
    handleFill,
    handleBorder,
    handleText,
    handleActiveFill,
    handleActiveBorder,
    handleActiveText,
    handleActiveOuterRing,
    handleDimmedFill,
    handleDimmedBorder,
    handleDimmedText,
    bandTrace1,
    bandTrace2,
    bandTrace3,
    bandTrace4,
  ]);
}

/// Measured paint geometry for a single axis tick and its optional gutter label.
final class ResolvedAxisTickLayout {
  const ResolvedAxisTickLayout({
    required this.tick,
    required this.gridCoordinate,
    required this.labelRect,
    required this.labelVisible,
    this.tickVisible = true,
  });

  final AlgorithmControllerCanvasAxisTick tick;

  /// Exact x (for X ticks) or y (for Y ticks) in plot-frame coordinates.
  final double gridCoordinate;

  /// Measured label rectangle in plot-frame coordinates.
  final Rect labelRect;

  /// Whether this label fits without colliding with higher-priority labels.
  final bool labelVisible;

  /// Whether this tick's gridline and frame notch are drawn.
  final bool tickVisible;
}

/// Complete measured geometry for an opt-in framed scientific plot.
///
/// Computed solely from static tick definitions, container width, aspect ratio,
/// and text scale so geometry never shifts across selection, edits, or drags.
final class ResolvedPlotFrameLayout {
  const ResolvedPlotFrameLayout({
    required this.totalSize,
    required this.plotRect,
    required this.leftGutterWidth,
    required this.bottomGutterHeight,
    required this.axisTextStyle,
    required this.textScaler,
    required this.xTicks,
    required this.yTicks,
  });

  final Size totalSize;
  final Rect plotRect;
  final double leftGutterWidth;
  final double bottomGutterHeight;
  final TextStyle axisTextStyle;
  final TextScaler textScaler;
  final List<ResolvedAxisTickLayout> xTicks;
  final List<ResolvedAxisTickLayout> yTicks;
}

const double _kCompactPlotWidthBreakpoint = 360.0;
const double _kMinHorizontalLabelGap = 6.0;
const double _kMinVerticalLabelGap = 3.0;
const double _kTickNotchLength = 3.0;

TextPainter _layoutAxisText(
  String text,
  TextStyle style,
  TextScaler textScaler,
  TextDirection textDirection,
) {
  return TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: TextAlign.left,
    textDirection: textDirection,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();
}

/// Computes deterministic gutters, single authoritative plot rectangle, exact
/// gridline coordinates, and collision-culled label bounds using real text
/// measurement.
ResolvedPlotFrameLayout resolvePlotFrameLayout({
  required AlgorithmControllerCanvasPlotFrame plotFrame,
  required double maxWidth,
  required double aspectRatio,
  required TextTheme textTheme,
  required TextScaler textScaler,
  required TextDirection textDirection,
  bool fitWidth = false,
}) {
  final safeWidth = maxWidth.isFinite && maxWidth > 0 ? maxWidth : 720.0;
  final safeAspect = aspectRatio.clamp(0.25, 20.0);
  final compact = safeWidth < _kCompactPlotWidthBreakpoint;
  final axisStyle = (textTheme.labelSmall ?? const TextStyle(fontSize: 10.5))
      .copyWith(
        fontSize: compact ? 10.0 : 10.5,
        height: 1.15,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  final yLabelGap = compact ? 6.0 : 7.0;
  final xLabelTopGap = compact ? 5.0 : 6.0;

  final ySizes = <Size>[
    for (final tick in plotFrame.yTicks)
      _layoutAxisText(
        tick.label,
        tick.emphasized
            ? axisStyle.copyWith(fontWeight: FontWeight.w600)
            : axisStyle,
        textScaler,
        textDirection,
      ).size,
  ];
  final xSizes = <Size>[
    for (final tick in plotFrame.xTicks)
      _layoutAxisText(
        tick.label,
        tick.emphasized
            ? axisStyle.copyWith(fontWeight: FontWeight.w600)
            : axisStyle,
        textScaler,
        textDirection,
      ).size,
  ];

  final maxYLabelWidth = ySizes.isEmpty
      ? 0.0
      : ySizes.fold<double>(0.0, (m, s) => math.max(m, s.width));
  final maxYLabelHeight = ySizes.isEmpty
      ? 0.0
      : ySizes.fold<double>(0.0, (m, s) => math.max(m, s.height));
  final maxXLabelHeight = xSizes.isEmpty
      ? 0.0
      : xSizes.fold<double>(0.0, (m, s) => math.max(m, s.height));

  final leftGutterWidth = plotFrame.yTicks.isEmpty
      ? 0.0
      : math.min(safeWidth * 0.44, maxYLabelWidth.ceilToDouble() + yLabelGap);
  final availableWidth = safeWidth - leftGutterWidth;
  final plotWidth = fitWidth ? availableWidth : math.max(80.0, availableWidth);
  // Preserve prior preview plot height (safeWidth / aspectRatio) so handles
  // stay equally usable at compact widths after adding the left axis gutter,
  // while capping height relative to plotWidth so edge handles stay inside.
  final maxSafeHeight = plotWidth * 0.56;
  final basePlotHeight = math.min(safeWidth / safeAspect, maxSafeHeight);

  double minComfortableYHeight = 0.0;
  if (plotFrame.yTicks.length >= 2 && maxYLabelHeight > 0) {
    final sortedPositions = [for (final tick in plotFrame.yTicks) tick.position]
      ..sort();
    var minDelta = 1.0;
    for (var i = 1; i < sortedPositions.length; i++) {
      final delta = sortedPositions[i] - sortedPositions[i - 1];
      if (delta > 1e-6 && delta < minDelta) {
        minDelta = delta;
      }
    }
    if (minDelta > 1e-6) {
      minComfortableYHeight = (maxYLabelHeight + 4.0) / minDelta;
    }
  }
  final plotHeight = math.max(
    basePlotHeight,
    math.min(minComfortableYHeight, maxSafeHeight),
  );

  final bottomGutterHeight = plotFrame.xTicks.isEmpty
      ? 0.0
      : maxXLabelHeight.ceilToDouble() + xLabelTopGap + 2.0;

  final plotRect = Rect.fromLTWH(leftGutterWidth, 0, plotWidth, plotHeight);

  final centeredGroupedX =
      plotFrame.xTickMode ==
      AlgorithmControllerCanvasAxisTickMode.centeredGrouped;
  final xCandidateRects = <Rect>[];
  final xGridCoords = <double>[];
  for (var i = 0; i < plotFrame.xTicks.length; i++) {
    final tick = plotFrame.xTicks[i];
    final size = xSizes[i];
    final gridX = plotRect.left + tick.position * plotRect.width;
    xGridCoords.add(gridX);

    double left;
    if (centeredGroupedX) {
      left = gridX - size.width / 2;
    } else {
      if (plotFrame.xTicks.length > 1 && i == 0) {
        left = gridX;
      } else if (plotFrame.xTicks.length > 1 &&
          i == plotFrame.xTicks.length - 1) {
        left = gridX - size.width;
      } else {
        left = gridX - size.width / 2;
      }
      if (left < plotRect.left) {
        left = plotRect.left;
      } else if (left + size.width > plotRect.right) {
        left = math.max(plotRect.left, plotRect.right - size.width);
      }
    }
    xCandidateRects.add(
      Rect.fromLTWH(
        left,
        plotRect.bottom + xLabelTopGap,
        size.width,
        size.height,
      ),
    );
  }

  final xVisible = List<bool>.filled(plotFrame.xTicks.length, false);
  final xTickVisible = List<bool>.filled(
    plotFrame.xTicks.length,
    !centeredGroupedX,
  );
  final keptXRects = <Rect>[];
  if (centeredGroupedX) {
    final priorityGroups = <int, List<int>>{};
    for (var i = 0; i < plotFrame.xTicks.length; i++) {
      priorityGroups.putIfAbsent(plotFrame.xTicks[i].priority, () => []).add(i);
    }
    final sortedPriorities = priorityGroups.keys.toList()..sort();
    for (final priority in sortedPriorities) {
      final group = priorityGroups[priority]!;
      var groupFits = true;
      final groupRects = <Rect>[];
      for (final index in group) {
        final rect = xCandidateRects[index];
        final insidePlotWidth =
            rect.left >= plotRect.left - 0.5 &&
            rect.right <= plotRect.right + 0.5;
        final clearsKept = keptXRects.every(
          (kept) =>
              rect.right + _kMinHorizontalLabelGap <= kept.left ||
              rect.left >= kept.right + _kMinHorizontalLabelGap,
        );
        final clearsGroup = groupRects.every(
          (other) =>
              rect.right + _kMinHorizontalLabelGap <= other.left ||
              rect.left >= other.right + _kMinHorizontalLabelGap,
        );
        if (!insidePlotWidth || !clearsKept || !clearsGroup) {
          groupFits = false;
          break;
        }
        groupRects.add(rect);
      }
      if (groupFits) {
        for (final index in group) {
          xVisible[index] = true;
          xTickVisible[index] = true;
        }
        keptXRects.addAll(groupRects);
      }
    }
  } else {
    final xOrder = [for (var i = 0; i < plotFrame.xTicks.length; i++) i]
      ..sort((a, b) {
        final prio = plotFrame.xTicks[a].priority.compareTo(
          plotFrame.xTicks[b].priority,
        );
        if (prio != 0) return prio;
        return a.compareTo(b);
      });
    for (final index in xOrder) {
      final rect = xCandidateRects[index];
      final insidePlotWidth =
          rect.left >= plotRect.left - 0.5 &&
          rect.right <= plotRect.right + 0.5;
      final fits =
          insidePlotWidth &&
          keptXRects.every(
            (kept) =>
                rect.right + _kMinHorizontalLabelGap <= kept.left ||
                rect.left >= kept.right + _kMinHorizontalLabelGap,
          );
      if (fits) {
        xVisible[index] = true;
        keptXRects.add(rect);
      }
    }
  }

  final resolvedXTicks = List<ResolvedAxisTickLayout>.unmodifiable([
    for (var i = 0; i < plotFrame.xTicks.length; i++)
      ResolvedAxisTickLayout(
        tick: plotFrame.xTicks[i],
        gridCoordinate: xGridCoords[i],
        labelRect: xCandidateRects[i],
        labelVisible: xVisible[i],
        tickVisible: xTickVisible[i],
      ),
  ]);

  // Place and collision-cull Y labels in left gutter (emphasized zero line
  // first, then priority order), keeping all horizontal gridlines fixed.
  final yCandidateRects = <Rect>[];
  final yGridCoords = <double>[];
  for (var i = 0; i < plotFrame.yTicks.length; i++) {
    final tick = plotFrame.yTicks[i];
    final size = ySizes[i];
    final gridY = plotRect.top + tick.position * plotRect.height;
    yGridCoords.add(gridY);

    final maxTop = math.max(plotRect.top, plotRect.bottom - size.height);
    final top = (gridY - size.height / 2).clamp(plotRect.top, maxTop);
    final left = math.max(0.0, plotRect.left - yLabelGap - size.width);
    yCandidateRects.add(Rect.fromLTWH(left, top, size.width, size.height));
  }

  final yOrder = [for (var i = 0; i < plotFrame.yTicks.length; i++) i]
    ..sort((a, b) {
      final empA = plotFrame.yTicks[a].emphasized ? 0 : 1;
      final empB = plotFrame.yTicks[b].emphasized ? 0 : 1;
      if (empA != empB) return empA.compareTo(empB);
      final prio = plotFrame.yTicks[a].priority.compareTo(
        plotFrame.yTicks[b].priority,
      );
      if (prio != 0) return prio;
      return a.compareTo(b);
    });
  final yVisible = List<bool>.filled(plotFrame.yTicks.length, false);
  final keptYRects = <Rect>[];
  for (final index in yOrder) {
    final rect = yCandidateRects[index];
    final fits = keptYRects.every(
      (kept) =>
          rect.bottom + _kMinVerticalLabelGap <= kept.top ||
          rect.top >= kept.bottom + _kMinVerticalLabelGap,
    );
    if (fits) {
      yVisible[index] = true;
      keptYRects.add(rect);
    }
  }

  final resolvedYTicks = List<ResolvedAxisTickLayout>.unmodifiable([
    for (var i = 0; i < plotFrame.yTicks.length; i++)
      ResolvedAxisTickLayout(
        tick: plotFrame.yTicks[i],
        gridCoordinate: yGridCoords[i],
        labelRect: yCandidateRects[i],
        labelVisible: yVisible[i],
      ),
  ]);

  return ResolvedPlotFrameLayout(
    totalSize: Size(safeWidth, plotHeight + bottomGutterHeight),
    plotRect: plotRect,
    leftGutterWidth: leftGutterWidth,
    bottomGutterHeight: bottomGutterHeight,
    axisTextStyle: axisStyle,
    textScaler: textScaler,
    xTicks: resolvedXTicks,
    yTicks: resolvedYTicks,
  );
}

/// Renders an opt-in framed instrument plot with measured axis gutters,
/// non-interactive grid/zero-line/labels, and a single authoritative inner
/// surface rectangle for [surfaceChild].
final class AlgorithmControllerCanvasPlotFrameView extends StatelessWidget {
  const AlgorithmControllerCanvasPlotFrameView({
    super.key,
    required this.plotFrame,
    required this.aspectRatio,
    required this.surfaceChild,
    this.trailing,
  });

  final AlgorithmControllerCanvasPlotFrame plotFrame;
  final double aspectRatio;
  final Widget surfaceChild;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = ScientificPlotPalette.fromColorScheme(theme.colorScheme);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);

    final frame = LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 720.0;
        final layout = resolvePlotFrameLayout(
          plotFrame: plotFrame,
          maxWidth: maxWidth,
          aspectRatio: aspectRatio,
          textTheme: theme.textTheme,
          textScaler: textScaler,
          textDirection: textDirection,
          fitWidth: trailing != null,
        );

        return SizedBox(
          key: const ValueKey('algorithm-controller-canvas-plot-frame'),
          width: layout.totalSize.width,
          height: layout.totalSize.height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: CustomPaint(
                      painter: _ScientificPlotBackdropPainter(
                        layout: layout,
                        palette: palette,
                        textDirection: textDirection,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fromRect(rect: layout.plotRect, child: surfaceChild),
              Positioned.fromRect(
                rect: layout.plotRect,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: CustomPaint(
                      painter: _ScientificPlotBorderPainter(palette: palette),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    final gutter = trailing;
    if (gutter == null) return frame;
    return Row(
      textDirection: TextDirection.ltr,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: frame),
        const SizedBox(width: 6),
        gutter,
      ],
    );
  }
}

final class _ScientificPlotBackdropPainter extends CustomPainter {
  const _ScientificPlotBackdropPainter({
    required this.layout,
    required this.palette,
    required this.textDirection,
  });

  final ResolvedPlotFrameLayout layout;
  final ScientificPlotPalette palette;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final plotRect = layout.plotRect;
    final frameRRect = RRect.fromRectAndRadius(
      plotRect,
      const Radius.circular(3),
    );

    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = palette.field
        ..style = PaintingStyle.fill,
    );

    canvas.save();
    canvas.clipRRect(frameRRect);

    final gridPaint = Paint()
      ..color = palette.gridLine
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (final xTick in layout.xTicks) {
      if (!xTick.tickVisible) continue;
      final x = xTick.gridCoordinate;
      canvas.drawLine(
        Offset(x, plotRect.top),
        Offset(x, plotRect.bottom),
        gridPaint,
      );
    }

    for (final yTick in layout.yTicks) {
      final y = yTick.gridCoordinate;
      if (yTick.tick.emphasized) {
        _drawDashedHorizontalLine(
          canvas,
          y: y,
          left: plotRect.left,
          right: plotRect.right,
          paint: Paint()
            ..color = palette.zeroLine
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
          dashLength: 3.5,
          gapLength: 3.0,
        );
      } else {
        canvas.drawLine(
          Offset(plotRect.left, y),
          Offset(plotRect.right, y),
          gridPaint,
        );
      }
    }

    canvas.restore();

    final notchPaint = Paint()
      ..color = palette.tickMark
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (final yTick in layout.yTicks) {
      final y = yTick.gridCoordinate;
      canvas.drawLine(
        Offset(plotRect.left - _kTickNotchLength, y),
        Offset(plotRect.left, y),
        notchPaint,
      );
      if (!yTick.labelVisible) continue;
      final style = layout.axisTextStyle.copyWith(
        color: yTick.tick.emphasized
            ? palette.axisLabelEmphasized
            : palette.axisLabel,
        fontWeight: yTick.tick.emphasized ? FontWeight.w600 : FontWeight.w500,
      );
      final painter = _layoutAxisText(
        yTick.tick.label,
        style,
        layout.textScaler,
        textDirection,
      );
      painter.paint(canvas, yTick.labelRect.topLeft);
    }

    for (final xTick in layout.xTicks) {
      if (!xTick.tickVisible) continue;
      final x = xTick.gridCoordinate;
      canvas.drawLine(
        Offset(x, plotRect.bottom),
        Offset(x, plotRect.bottom + _kTickNotchLength),
        notchPaint,
      );
      if (!xTick.labelVisible) continue;
      final style = layout.axisTextStyle.copyWith(
        color: xTick.tick.emphasized
            ? palette.axisLabelEmphasized
            : palette.axisLabel,
        fontWeight: xTick.tick.emphasized ? FontWeight.w600 : FontWeight.w500,
      );
      final painter = _layoutAxisText(
        xTick.tick.label,
        style,
        layout.textScaler,
        textDirection,
      );
      painter.paint(canvas, xTick.labelRect.topLeft);
    }
  }

  void _drawDashedHorizontalLine(
    Canvas canvas, {
    required double y,
    required double left,
    required double right,
    required Paint paint,
    required double dashLength,
    required double gapLength,
  }) {
    final stride = dashLength + gapLength;
    for (var x = left; x < right; x += stride) {
      final end = math.min(x + dashLength, right);
      canvas.drawLine(Offset(x, y), Offset(end, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ScientificPlotBackdropPainter oldDelegate) {
    return oldDelegate.layout.totalSize != layout.totalSize ||
        oldDelegate.layout.plotRect != layout.plotRect ||
        oldDelegate.layout.xTicks.length != layout.xTicks.length ||
        oldDelegate.layout.yTicks.length != layout.yTicks.length ||
        oldDelegate.palette != palette ||
        oldDelegate.textDirection != textDirection ||
        !_sameTicks(oldDelegate.layout.xTicks, layout.xTicks) ||
        !_sameTicks(oldDelegate.layout.yTicks, layout.yTicks);
  }

  bool _sameTicks(
    List<ResolvedAxisTickLayout> a,
    List<ResolvedAxisTickLayout> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].tick != b[i].tick ||
          a[i].gridCoordinate != b[i].gridCoordinate ||
          a[i].labelRect != b[i].labelRect ||
          a[i].labelVisible != b[i].labelVisible ||
          a[i].tickVisible != b[i].tickVisible) {
        return false;
      }
    }
    return true;
  }
}

final class _ScientificPlotBorderPainter extends CustomPainter {
  const _ScientificPlotBorderPainter({required this.palette});

  final ScientificPlotPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.5);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()
        ..color = palette.frameBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  @override
  bool shouldRepaint(covariant _ScientificPlotBorderPainter oldDelegate) {
    return oldDelegate.palette != palette;
  }
}
