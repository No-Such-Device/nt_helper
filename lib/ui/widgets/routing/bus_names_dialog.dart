import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/ui/widgets/digit_shortcut_blocker.dart';

/// Whether [state] is a connected module that reported its bus names.
bool busNamesEditable(DistingState state) =>
    state is DistingStateSynchronized &&
    !state.offline &&
    !state.demo &&
    state.deviceIoProfile.busNamesRead;

/// The routing toolbar entry for [BusNamesDialog]. It stays in place, disabled,
/// when the module cannot name buses.
class BusNamesButton extends StatelessWidget {
  final ButtonStyle? style;

  const BusNamesButton({super.key, this.style});

  static const enabledTooltip = 'Bus names';
  static const disabledTooltip = 'Bus names need firmware 1.21 or later';

  @override
  Widget build(BuildContext context) {
    final available = context.select<DistingCubit, bool>(
      (cubit) => busNamesEditable(cubit.state),
    );
    return IconButton(
      icon: const Icon(Icons.label_outline),
      tooltip: available ? enabledTooltip : disabledTooltip,
      style: style,
      onPressed: available
          ? () => BusNamesDialog.show(context, context.read<DistingCubit>())
          : null,
    );
  }
}

/// Edits the current preset's custom bus names (firmware 1.21+).
///
/// A name is sent when its field is submitted or loses focus, and the field
/// then shows what the module stored. Status, pending and error indicators
/// sit in slots reserved in every state, so rows never move.
class BusNamesDialog extends StatefulWidget {
  final DistingCubit cubit;

  const BusNamesDialog({super.key, required this.cubit});

  static Future<void> show(BuildContext context, DistingCubit cubit) =>
      showDialog<void>(
        context: context,
        builder: (_) => BusNamesDialog(cubit: cubit),
      );

  @override
  State<BusNamesDialog> createState() => _BusNamesDialogState();
}

class _BusNamesDialogState extends State<BusNamesDialog> {
  static const double _rowHeight = 56;
  static const double _statusHeight = 20;

  late DeviceIoProfile _profile;
  late bool _available;
  late StreamSubscription<DistingState> _subscription;
  FlutterView? _view;

  final _controllers = <int, TextEditingController>{};
  final _focusNodes = <int, FocusNode>{};

  /// The text each field last received from the module.
  final _shown = <int, String>{};
  final _pending = <int, int>{};

  /// The text being sent for each bus, so a submit followed by focus loss
  /// sends it once.
  final _sending = <int, String>{};
  final _errors = <int, String>{};
  String? _status;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _apply(widget.cubit.state);
    _subscription = widget.cubit.stream.listen((state) {
      if (!mounted) return;
      setState(() => _apply(state));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.maybeOf(context);
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription.cancel();
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _apply(DistingState state) {
    _available = busNamesEditable(state);
    if (state is! DistingStateSynchronized) return;
    _profile = state.deviceIoProfile;
    for (final MapEntry(key: bus, value: controller) in _controllers.entries) {
      final stored = _profile.customBusName(bus) ?? '';
      if (controller.text == _shown[bus] && stored != _shown[bus]) {
        controller.text = stored;
        _shown[bus] = stored;
      }
    }
  }

  TextEditingController _controllerFor(int bus) =>
      _controllers.putIfAbsent(bus, () {
        final text = _profile.customBusName(bus) ?? '';
        _shown[bus] = text;
        return TextEditingController(text: text);
      });

  FocusNode _focusNodeFor(int bus) => _focusNodes.putIfAbsent(bus, () {
    final node = FocusNode(debugLabel: 'Bus name $bus');
    node.addListener(() {
      if (!_disposed && !node.hasFocus) _commit(bus);
    });
    return node;
  });

  String _defaultLabel(int bus) =>
      _profile.defaultLabelForBus(bus) ?? 'Bus $bus';

  void _announce(String message) {
    final view = _view;
    if (view == null) return;
    SemanticsService.sendAnnouncement(view, message, TextDirection.ltr);
  }

  void _setText(int bus, String text) {
    final controller = _controllers[bus];
    if (controller == null || _disposed) return;
    controller.text = text;
    _shown[bus] = text;
  }

  Future<void> _commit(int bus) async {
    final controller = _controllers[bus];
    if (controller == null || !_available) return;
    final text = controller.text;
    final current = _profile.customBusName(bus) ?? '';
    if (text.trimRight() == current ||
        (text.trim().isEmpty && current.isEmpty)) {
      if (text != current) _setText(bus, current);
      return;
    }
    if (_sending[bus] == text) return;
    _sending[bus] = text;
    try {
      await _run(
        [bus],
        () => widget.cubit.renameBus(bus, text),
        typed: {bus: text},
      );
    } finally {
      if (_sending[bus] == text) _sending.remove(bus);
    }
  }

  Future<void> _reset(int bus) async {
    _setText(bus, '');
    await _run([bus], () => widget.cubit.resetBusName(bus), typed: {bus: ''});
    if (!_disposed && _profile.customBusName(bus) == null) {
      _focusNodes[bus]?.requestFocus();
    }
  }

  Future<void> _resetAll() async {
    final buses = _profile.customBusNames.keys.toList()..sort();
    final count = buses.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset all bus names?'),
        content: Text(
          count == 1
              ? 'One bus will show its default name again.'
              : '$count buses will show their default names again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Reset all'),
          ),
        ],
      ),
    );
    if (confirmed != true || _disposed) return;
    for (final bus in buses) {
      _setText(bus, '');
    }
    await _run(
      buses,
      widget.cubit.resetAllBusNames,
      typed: {for (final bus in buses) bus: ''},
      all: true,
    );
  }

  Future<void> _run(
    List<int> buses,
    Future<BusNameEditResult> Function() edit, {
    required Map<int, String> typed,
    bool all = false,
  }) async {
    setState(() {
      for (final bus in buses) {
        _pending.update(bus, (n) => n + 1, ifAbsent: () => 1);
        _errors.remove(bus);
      }
      _status = null;
    });
    final result = await edit();
    for (final bus in buses) {
      final left = (_pending[bus] ?? 1) - 1;
      if (left > 0) {
        _pending[bus] = left;
      } else {
        _pending.remove(bus);
      }
    }
    switch (result) {
      case BusNameEditApplied(:final profile):
        if (!_disposed) _profile = profile;
        for (final bus in buses) {
          if (_controllers[bus]?.text == typed[bus]) {
            _setText(bus, profile.customBusName(bus) ?? '');
          }
        }
        _announce(
          all ? 'All bus names reset' : _describeApplied(buses.single, profile),
        );
      case BusNameEditFailed(:final message):
        final subject = all
            ? 'Could not reset all bus names'
            : 'Could not change ${_defaultLabel(buses.single)} name';
        for (final bus in buses) {
          _errors[bus] = message;
        }
        _status = '$subject: $message';
        _announce('$subject. $message');
    }
    if (mounted) setState(() {});
  }

  String _describeApplied(int bus, DeviceIoProfile profile) {
    final label = _defaultLabel(bus);
    final custom = profile.customBusName(bus);
    return custom == null ? '$label name reset' : '$label renamed $custom';
  }

  /// Closes the dialog, first sending any edited name, as focus loss would.
  void _close() {
    final edited = [
      for (final MapEntry(key: bus, value: controller) in _controllers.entries)
        if (controller.text != _shown[bus]) bus,
    ];
    for (final bus in edited) {
      unawaited(_commit(bus));
    }
    Navigator.of(context).pop();
  }

  /// Buses whose custom name is also another bus's name, by [busForLabel]'s
  /// rule: trimmed and case-insensitive.
  Map<int, List<int>> _sharedNames() {
    String key(int bus) => _profile.labelForBus(bus)!.trim().toLowerCase();
    final byName = <String, List<int>>{};
    for (final bus in _profile.buses) {
      byName.putIfAbsent(key(bus), () => []).add(bus);
    }
    return {
      for (final bus in _profile.customBusNames.keys)
        if (byName[key(bus)]!.length > 1)
          bus: [
            for (final other in byName[key(bus)]!)
              if (other != bus) other,
          ],
    };
  }

  List<_Item> _items() => [
    for (final (title, buses) in [
      ('Inputs', _profile.inputBuses),
      ('Outputs', _profile.outputBuses),
      ('Aux', _profile.auxBuses),
    ])
      if (buses.isNotEmpty) ...[
        _Item.header(title),
        for (final bus in buses) _Item.bus(bus),
      ],
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 480;
    final items = _items();
    final shared = _sharedNames();
    final anyCustom = _profile.hasCustomBusNames;
    final busy = _pending.isNotEmpty;
    final status =
        _status ??
        (_available
            ? null
            : 'Bus names cannot be changed: the module is not connected.');

    return Actions(
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) {
            _close();
            return null;
          },
        ),
      },
      child: Dialog(
        insetPadding: narrow
            ? const EdgeInsets.symmetric(horizontal: 8, vertical: 16)
            : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'Bus names',
                          style: theme.textTheme.titleLarge,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey('bus-names-reset-all'),
                      onPressed: anyCustom && !busy && _available
                          ? _resetAll
                          : null,
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Reset all'),
                    ),
                    IconButton(
                      key: const ValueKey('bus-names-close'),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: _close,
                    ),
                  ],
                ),
                SizedBox(
                  key: const ValueKey('bus-names-status'),
                  height: _statusHeight,
                  child: status == null
                      ? const SizedBox.shrink()
                      : Tooltip(
                          message: status,
                          excludeFromSemantics: true,
                          child: Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    key: const ValueKey('bus-names-list'),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final bus = item.bus;
                      if (bus == null) {
                        return _GroupHeader(title: item.title!);
                      }
                      return _BusNameRow(
                        key: ValueKey('bus-name-row-$bus'),
                        height: _rowHeight,
                        defaultLabel: _defaultLabel(bus),
                        defaultLabelWidth: narrow ? 64 : 96,
                        controller: _controllerFor(bus),
                        focusNode: _focusNodeFor(bus),
                        enabled: _available,
                        customised: _profile.customBusName(bus) != null,
                        pending: _pending.containsKey(bus),
                        error: _errors[bus],
                        sharedWith: [
                          for (final other in shared[bus] ?? const <int>[])
                            _profile.qualifiedLabelForBus(other)!,
                        ],
                        onSubmitted: () => _commit(bus),
                        onReset: () => _reset(bus),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Item {
  final String? title;
  final int? bus;

  const _Item.header(String this.title) : bus = null;
  const _Item.bus(int this.bus) : title = null;
}

class _GroupHeader extends StatelessWidget {
  final String title;

  const _GroupHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

class _BusNameRow extends StatelessWidget {
  final double height;
  final String defaultLabel;
  final double defaultLabelWidth;
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final bool customised;
  final bool pending;
  final String? error;
  final List<String> sharedWith;
  final VoidCallback onSubmitted;
  final VoidCallback onReset;

  const _BusNameRow({
    super.key,
    required this.height,
    required this.defaultLabel,
    required this.defaultLabelWidth,
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.customised,
    required this.pending,
    required this.error,
    required this.sharedWith,
    required this.onSubmitted,
    required this.onReset,
  });

  static const double _slotSize = 24;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sharedHint = sharedWith.isEmpty
        ? null
        : 'Same name as ${sharedWith.join(' and ')}. Chat and MCP cannot '
              'tell these buses apart by name.';
    return SizedBox(
      height: height,
      child: Row(
        children: [
          SizedBox(
            width: defaultLabelWidth,
            child: ExcludeSemantics(
              child: Text(
                defaultLabel,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              container: true,
              label: 'Name for $defaultLabel',
              hint: sharedHint,
              child: DigitShortcutBlocker(
                child: TextField(
                  key: ValueKey('bus-name-field-$defaultLabel'),
                  controller: controller,
                  focusNode: focusNode,
                  enabled: enabled,
                  maxLength: PresetDataCodec.busNameMaxLength,
                  maxLengthEnforcement: MaxLengthEnforcement.enforced,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[\x20-\x7E]')),
                  ],
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => onSubmitted(),
                  // Keep focus on the field after Enter.
                  onEditingComplete: () {},
                  decoration: InputDecoration(
                    isDense: true,
                    hint: ExcludeSemantics(child: Text(defaultLabel)),
                    counterText: '',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: _slotSize,
            height: _slotSize,
            child: sharedHint == null
                ? null
                : Tooltip(
                    message: sharedHint,
                    excludeFromSemantics: true,
                    child: Icon(
                      Icons.info_outline,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
          SizedBox(
            width: _slotSize,
            height: _slotSize,
            child: pending
                ? Semantics(
                    container: true,
                    label: 'Saving $defaultLabel name',
                    child: const ExcludeSemantics(
                      child: Padding(
                        padding: EdgeInsets.all(4),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : error == null
                ? null
                : Tooltip(
                    message: error!,
                    excludeFromSemantics: true,
                    child: Semantics(
                      container: true,
                      label: 'Error for $defaultLabel: $error',
                      child: ExcludeSemantics(
                        child: Icon(
                          Icons.error_outline,
                          size: 18,
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ),
          ),
          IconButton(
            key: ValueKey('bus-name-reset-$defaultLabel'),
            tooltip: 'Reset $defaultLabel name',
            icon: const Icon(Icons.settings_backup_restore),
            onPressed: enabled && customised && !pending ? onReset : null,
          ),
        ],
      ),
    );
  }
}
