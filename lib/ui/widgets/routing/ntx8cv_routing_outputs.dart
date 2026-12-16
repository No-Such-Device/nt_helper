import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nt_helper/core/routing/ntx8cv_routing.dart';
import 'package:nt_helper/cubit/routing_editor_cubit.dart';
import 'package:nt_helper/domain/ntx_8cv/ntx_8cv_channel_group.dart';
import 'package:nt_helper/models/device_io_profile.dart';

class Ntx8cvRoutingHeader extends StatelessWidget {
  const Ntx8cvRoutingHeader({
    super.key,
    required this.config,
    this.canvasTitle,
  });

  final Ntx8cvRouting config;
  final Widget? canvasTitle;
  static const double groupHeight = 22;

  @override
  Widget build(BuildContext context) {
    final canChoose = config.available && config.enabledGroups.length > 1;
    final theme = Theme.of(context);
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          canvasTitle == null
              ? config.scopeLabel
              : config.available
              ? config.channelGroup.label
              : '—',
          style: canvasTitle == null
              ? theme.textTheme.titleSmall
              : theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
        ),
        if (canChoose) const Icon(Icons.arrow_drop_down, size: 16),
      ],
    );
    final content = ExcludeSemantics(
      child: canvasTitle == null
          ? SizedBox(
              height: kMinInteractiveDimension,
              child: FittedBox(fit: BoxFit.scaleDown, child: label),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                canvasTitle!,
                // Let the existing header set the intrinsic width before stretching this row.
                SizedBox(
                  width: 0,
                  height: groupHeight,
                  child: FittedBox(fit: BoxFit.scaleDown, child: label),
                ),
              ],
            ),
    );
    return MergeSemantics(
      child: Semantics(
        liveRegion: true,
        header: true,
        button: canChoose,
        label: 'NTX-8CV channel group',
        value: config.available ? config.channelGroup.label : 'Unavailable',
        child: canChoose
            ? PopupMenuButton<Ntx8cvChannelGroup>(
                tooltip: 'Choose which NTX-8CV channels to display',
                initialValue: config.channelGroup,
                onSelected: context
                    .read<RoutingEditorCubit>()
                    .selectNtx8cvGroup,
                itemBuilder: (context) => [
                  for (final group in config.enabledGroups)
                    CheckedPopupMenuItem(
                      value: group,
                      checked: group == config.channelGroup,
                      child: Text('Channels ${group.label}'),
                    ),
                ],
                child: content,
              )
            : Tooltip(
                message: '${config.scopeLabel}. ${config.description}',
                child: content,
              ),
      ),
    );
  }
}

class Ntx8cvRoutingOutputs extends StatelessWidget {
  const Ntx8cvRoutingOutputs({
    super.key,
    required this.config,
    required this.profile,
    this.reserveOnly = false,
  });

  /// Measures the same row height without creating hidden scroll targets.
  final bool reserveOnly;
  final Ntx8cvRouting config;
  final DeviceIoProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Ntx8cvRoutingHeader(config: config),
            const SizedBox(height: 4),
            Builder(
              builder: (context) {
                final row = Row(
                  children: [
                    for (final port
                        in config.ports(profile).take(reserveOnly ? 1 : 8))
                      Semantics(
                        label: port.description,
                        child: Focus(
                          child: Tooltip(
                            message: port.description!,
                            child: Container(
                              key: ValueKey(
                                'ntx8cv_summary_${port.hardwareIndex}',
                              ),
                              width: 116,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant,
                                ),
                              ),
                              child: ExcludeSemantics(
                                child: Text(
                                  '${port.name} · ${profile.labelForBus(port.busValue!)}${!config.available
                                      ? ' ?'
                                      : !port.isActive
                                      ? ' —'
                                      : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
                return reserveOnly
                    ? row
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: row,
                      );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A read-only physical output aligned beneath its bus label.
class Ntx8cvBusAssignment extends StatelessWidget {
  const Ntx8cvBusAssignment({
    super.key,
    required this.config,
    required this.profile,
    required this.jack,
    this.onFocus,
  });

  final Ntx8cvRouting? config;
  final DeviceIoProfile profile;
  final int jack;
  final VoidCallback? onFocus;

  static Map<int, int> jacksByBus(
    Ntx8cvRouting? config,
    DeviceIoProfile profile,
  ) {
    if (!profile.hasSameBusLayout(DeviceIoProfile.distingExtended)) {
      return const {};
    }
    final routing = config ?? const Ntx8cvRouting.unresolved();
    return {
      for (var jack = 1; jack <= 8; jack++)
        routing.busForJack(profile, jack): jack,
    };
  }

  static double height(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: '8', style: Theme.of(context).textTheme.labelSmall),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final height = 14 + painter.height + 8;
    painter.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final port = (config ?? const Ntx8cvRouting.unresolved()).port(
      profile,
      jack,
    );
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height(context),
      child: Visibility(
        visible: config != null,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: ExcludeFocus(
          excluding: config == null,
          child: Semantics(
            label: port.description,
            child: Focus(
              onKeyEvent: (_, event) =>
                  event is KeyDownEvent &&
                      (event.logicalKey == LogicalKeyboardKey.delete ||
                          event.logicalKey == LogicalKeyboardKey.backspace)
                  ? KeyEventResult.handled
                  : KeyEventResult.ignored,
              onFocusChange: (focused) {
                if (focused) onFocus?.call();
              },
              child: GestureDetector(
                onTap: onFocus,
                child: Tooltip(
                  message: port.description!,
                  child: ExcludeSemantics(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.circle_outlined,
                          size: 14,
                          color: port.isActive
                              ? scheme.primary
                              : scheme.outlineVariant,
                        ),
                        Text(
                          port.name,
                          style: Theme.of(context).textTheme.labelSmall,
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
