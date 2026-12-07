import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/responses/sysex_response.dart';

/// Reply to a preset data request (SysEx 0x59).
class PresetDataResponse extends SysexResponse {
  PresetDataResponse(super.data);

  @override
  PresetDataReply parse() => PresetDataCodec.decode(data);
}
