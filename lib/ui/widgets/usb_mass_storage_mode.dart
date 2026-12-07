import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/sd_card_file_activity.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';

const usbMassStorageTitle = 'USB Mass Storage Mode';

const usbMassStorageConfirmationText =
    'The Disting NT will disconnect from nt_helper, and its SD card will '
    'appear on this computer as a drive.\n\n'
    'To return, eject the drive on this computer, then press both encoders '
    'on the module at the same time. nt_helper cannot end this mode for you.'
    '\n\n'
    'Unsaved preset changes may be lost. Save the preset first to keep them.';

const usbMassStorageActiveText =
    'The Disting NT has disconnected from nt_helper so that its SD card can '
    'appear on this computer as a drive.\n\n'
    'To return, eject the drive on this computer, then press both encoders '
    'on the module at the same time.\n\n'
    'nt_helper reconnects when the module comes back, and this message '
    'then closes.';

const usbMassStorageSentAnnouncement =
    'USB mass storage mode requested. To return, eject the drive, then press '
    'both encoders on the module at the same time.';

const usbMassStorageReturnedAnnouncement = 'Disting NT reconnected';

/// Why USB mass storage mode cannot be entered, or null when it can.
String? usbMassStorageUnavailableReason(
  DistingState state,
  FirmwareVersion firmwareVersion, {
  bool sdCardBusy = false,
}) {
  if (state is! DistingStateSynchronized || state.offline) {
    return 'Needs a connected module';
  }
  if (state.demo) return 'Not available in demo mode';
  if (!firmwareVersion.hasUsbMassStorage) {
    return 'Requires firmware 1.21 or later';
  }
  if (sdCardBusy) return 'SD card in use';
  return null;
}

void _popOnce<T>(BuildContext context, [T? result]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isCurrent) return;
  Navigator.of(context).pop(result);
}

/// The System dialog entry. It is disabled, with the reason as its subtitle,
/// while the mode is unavailable, including while the SD card is being
/// changed, and it reacts to the first activation only.
class UsbMassStorageSystemOption extends StatefulWidget {
  const UsbMassStorageSystemOption({
    super.key,
    required this.cubit,
    required this.firmwareVersion,
    required this.onSelected,
  });

  final DistingCubit cubit;
  final FirmwareVersion firmwareVersion;
  final VoidCallback onSelected;

  @override
  State<UsbMassStorageSystemOption> createState() =>
      _UsbMassStorageSystemOptionState();
}

class _UsbMassStorageSystemOptionState
    extends State<UsbMassStorageSystemOption> {
  bool _selected = false;

  Widget _option(bool sdCardBusy) {
    final unavailable = usbMassStorageUnavailableReason(
      widget.cubit.state,
      widget.firmwareVersion,
      sdCardBusy: sdCardBusy,
    );
    return SimpleDialogOption(
      key: const ValueKey('system-usb-mass-storage'),
      onPressed: unavailable == null
          ? () {
              if (_selected) return;
              _selected = true;
              widget.onSelected();
            }
          : null,
      child: ExcludeFocus(
        child: ListTile(
          enabled: unavailable == null,
          leading: const Icon(Icons.usb),
          title: const Text(usbMassStorageTitle),
          subtitle: Text(unavailable ?? 'Show the SD card as a drive'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.cubit.state;
    if (state is! DistingStateSynchronized) return _option(false);
    return ValueListenableBuilder<Set<String>>(
      valueListenable: SdCardFileActivity.forManager(state.disting),
      builder: (_, busyPaths, _) => _option(busyPaths.isNotEmpty),
    );
  }
}

final _flowInProgress = Expando<bool>('usbMassStorageFlow');

/// Confirms, sends the command and then explains how to get back until the
/// module reconnects. While one flow runs for [cubit], another does nothing.
Future<void> showUsbMassStorageModeFlow(
  BuildContext context,
  DistingCubit cubit,
) async {
  if (_flowInProgress[cubit] ?? false) return;
  _flowInProgress[cubit] = true;
  try {
    await _runFlow(context, cubit);
  } finally {
    _flowInProgress[cubit] = null;
  }
}

Future<void> _runFlow(BuildContext context, DistingCubit cubit) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => const UsbMassStorageConfirmationDialog(),
  );
  if (confirmed != true || !context.mounted) return;

  final IDistingMidiManager sentThrough;
  try {
    sentThrough = await cubit.enterUsbMassStorageMode();
  } catch (error) {
    if (!context.mounted) return;
    final message = error is UsbMassStorageRefused
        ? error.message
        : 'Could not enter USB mass storage mode: $error';
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
    SemanticsService.sendAnnouncement(
      View.of(context),
      message,
      TextDirection.ltr,
    );
    return;
  }
  if (!context.mounted) return;

  SemanticsService.sendAnnouncement(
    View.of(context),
    usbMassStorageSentAnnouncement,
    TextDirection.ltr,
  );
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        UsbMassStorageActiveDialog(cubit: cubit, manager: sentThrough),
  );
}

class UsbMassStorageConfirmationDialog extends StatelessWidget {
  const UsbMassStorageConfirmationDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Semantics(
        header: true,
        child: Row(
          children: [
            Icon(Icons.usb, color: context.appColors.warning.color),
            const SizedBox(width: 8),
            const Expanded(child: Text(usbMassStorageTitle)),
          ],
        ),
      ),
      content: const SingleChildScrollView(
        child: Text(usbMassStorageConfirmationText),
      ),
      actions: [
        TextButton(
          onPressed: () => _popOnce(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: colorScheme.error,
            foregroundColor: colorScheme.onError,
          ),
          onPressed: () => _popOnce(context, true),
          child: const Text('Enter USB Mode'),
        ),
      ],
    );
  }
}

/// Stays open while the module is away and closes itself once the normal
/// reconnect has replaced [manager], the connection the command went out on.
class UsbMassStorageActiveDialog extends StatefulWidget {
  const UsbMassStorageActiveDialog({
    super.key,
    required this.cubit,
    required this.manager,
  });

  final DistingCubit cubit;
  final IDistingMidiManager manager;

  @override
  State<UsbMassStorageActiveDialog> createState() =>
      _UsbMassStorageActiveDialogState();
}

class _UsbMassStorageActiveDialogState
    extends State<UsbMassStorageActiveDialog> {
  StreamSubscription<DistingState>? _subscription;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.cubit.stream.listen(_onState);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _onState(widget.cubit.state),
    );
  }

  void _onState(DistingState state) {
    if (_closed || !mounted) return;
    if (state is DistingStateSynchronized &&
        identical(state.disting, widget.manager)) {
      return;
    }
    _closed = true;
    if (state is DistingStateSynchronized && !state.offline && !state.demo) {
      SemanticsService.sendAnnouncement(
        View.of(context),
        usbMassStorageReturnedAnnouncement,
        TextDirection.ltr,
      );
    }
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Semantics(
        header: true,
        child: const Row(
          children: [
            Icon(Icons.usb),
            SizedBox(width: 8),
            Expanded(child: Text(usbMassStorageTitle)),
          ],
        ),
      ),
      content: const SingleChildScrollView(
        child: Text(usbMassStorageActiveText),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _closed = true;
            _popOnce(context);
          },
          child: const Text('Close'),
        ),
      ],
    );
  }
}
