import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/requests/take_screenshot.dart';

void main() {
  group('TakeScreenshotMessage', () {
    test('encodes the plain request by default', () {
      final encoded = TakeScreenshotMessage(sysExId: 1).encode();

      expect(encoded, [0xF0, 0x00, 0x21, 0x27, 0x6D, 0x01, 0x01, 0xF7]);
    });

    test('appends 0x01 to ask for a run-length-encoded frame', () {
      final encoded = TakeScreenshotMessage(
        sysExId: 1,
        runLengthEncoded: true,
      ).encode();

      expect(encoded, [0xF0, 0x00, 0x21, 0x27, 0x6D, 0x01, 0x01, 0x01, 0xF7]);
    });
  });
}
