import 'dart:typed_data';

import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/sysex_message.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';

/// Requests one kind of preset data (SysEx 0x59, firmware 1.21+).
///
/// F0 00 21 27 6D [sysExId] 59 [kind] F7
class RequestPresetDataMessage extends SysexMessage {
  final int kind;

  RequestPresetDataMessage({required super.sysExId, required this.kind}) {
    if (kind < 0 || kind > 0x7F) {
      throw RangeError.range(kind, 0, 0x7F, 'kind');
    }
  }

  RequestPresetDataMessage.directory({required int sysExId})
    : this(sysExId: sysExId, kind: PresetDataKind.directory);

  RequestPresetDataMessage.busNames({required int sysExId})
    : this(sysExId: sysExId, kind: PresetDataKind.busNames);

  @override
  Uint8List encode() => Uint8List.fromList([
    ...buildHeader(sysExId),
    DistingNTRequestMessageType.requestPresetData.value,
    kind,
    ...buildFooter(),
  ]);
}
