import 'dart:typed_data';

import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/sysex_message.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';

/// Sets one bus name (SysEx 0x5A, firmware 1.21+). The module does not reply.
///
/// F0 00 21 27 6D [sysExId] 5A 01 01 [bus, 1-based] [name ASCII] 00 F7
///
/// A blank [name] restores the bus's default name.
class SetBusNameMessage extends SysexMessage {
  final int bus;
  final String name;

  SetBusNameMessage({
    required super.sysExId,
    required this.bus,
    required this.name,
  }) {
    if (bus < 1 || bus > 0x7F) {
      throw RangeError.range(bus, 1, 0x7F, 'bus');
    }
    final problem = PresetDataCodec.busNameProblem(name);
    if (problem != null) {
      throw ArgumentError.value(name, 'name', problem);
    }
  }

  @override
  Uint8List encode() => Uint8List.fromList([
    ...buildHeader(sysExId),
    DistingNTRequestMessageType.setPresetData.value,
    PresetDataKind.busNames,
    PresetDataCodec.busNamesVersion,
    bus,
    ...name.codeUnits,
    0,
    ...buildFooter(),
  ]);
}
