import 'dart:typed_data';

import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/sysex/sysex_message.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';

/// Asks the Disting NT to become a USB mass storage device, so its SD card
/// mounts on the host. Firmware 1.21+; there is no reply, and the module's
/// MIDI port disappears until the user leaves the mode on the module.
///
/// SysEx format: F0 00 21 27 6D [sysExId] 7F 01 F7
class EnterUsbMassStorageMessage extends SysexMessage {
  EnterUsbMassStorageMessage({required super.sysExId});

  @override
  Uint8List encode() {
    final bytes = <int>[
      ...buildHeader(sysExId),
      DistingNTRequestMessageType.reboot.value,
      0x01,
      ...buildFooter(),
    ];
    return Uint8List.fromList(bytes);
  }
}
