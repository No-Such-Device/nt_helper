import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:nt_helper/core/routing/models/port.dart';
import 'package:nt_helper/core/routing/ntx8cv_routing.dart';
import 'package:nt_helper/models/device_io_profile.dart';

class Ntx8cvRoutingOutputs extends StatelessWidget {
  const Ntx8cvRoutingOutputs({
    super.key,
    required this.config,
    required this.profile,
  });

  final Ntx8cvRouting config;
  final DeviceIoProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ports = config.ports(profile);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              liveRegion: true,
              value: !config.available
                  ? 'Unavailable'
                  : ports.length == 1
                  ? '1 channel'
                  : '${ports.length} channels',
              child: Tooltip(
                message: config.description,
                child: Text(
                  config.scopeLabel,
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
            const SizedBox(height: 4),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (ports.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Text(
                        config.available
                            ? 'No enabled channels'
                            : 'Unavailable',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  for (final port in ports)
                    Semantics(
                      container: true,
                      label: port.description,
                      child: Focus(
                        child: Tooltip(
                          message: port.description!,
                          child: Container(
                            key: ValueKey(
                              'ntx8cv_summary_${port.channelNumber! + 1}',
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 116,
                              maxWidth: 232,
                            ),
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
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      '${port.name} · ${profile.labelForBus(port.busValue!)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ),
                                  Visibility.maintain(
                                    visible: !config.available,
                                    child: Text(
                                      ' ?',
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A read-only physical output aligned beneath its bus label.
class Ntx8cvBusAssignment extends StatelessWidget {
  Ntx8cvBusAssignment({required this.port, this.onFocus})
    : super(key: ValueKey('ntx8cv_bus_${port.channelNumber! + 1}'));

  final Port port;
  final VoidCallback? onFocus;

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
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height(context),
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
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          port.name,
                          style: Theme.of(context).textTheme.labelSmall,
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
    );
  }
}
