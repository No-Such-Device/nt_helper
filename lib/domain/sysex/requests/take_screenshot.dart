import 'dart:typed_data';

import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/sysex/sysex_message.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';

class TakeScreenshotMessage extends SysexMessage {
  TakeScreenshotMessage({
    required super.sysExId,
    this.runLengthEncoded = false,
  });

  final bool runLengthEncoded;

  @override
  Uint8List encode() {
    final bytes = <int>[
      ...buildHeader(sysExId),
      DistingNTRequestMessageType.takeScreenshot.value,
      if (runLengthEncoded) 0x01,
      ...buildFooter(),
    ];
    return Uint8List.fromList(bytes);
  }
}
