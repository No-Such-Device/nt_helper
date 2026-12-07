import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/requests/enter_bootloader.dart';
import 'package:nt_helper/domain/sysex/requests/enter_usb_mass_storage.dart';
import 'package:nt_helper/domain/sysex/requests/request_reboot.dart';

void main() {
  test('encodes the reboot command with payload byte 01', () {
    expect(EnterUsbMassStorageMessage(sysExId: 0).encode(), [
      0xF0,
      0x00,
      0x21,
      0x27,
      0x6D,
      0x00,
      0x7F,
      0x01,
      0xF7,
    ]);
    expect(EnterUsbMassStorageMessage(sysExId: 0x2A).encode(), [
      0xF0,
      0x00,
      0x21,
      0x27,
      0x6D,
      0x2A,
      0x7F,
      0x01,
      0xF7,
    ]);
  });

  test('differs from reboot and enter bootloader only in its payload', () {
    final reboot = RebootMessage(sysExId: 3).encode();
    final bootloader = EnterBootloaderMessage(sysExId: 3).encode();
    final massStorage = EnterUsbMassStorageMessage(sysExId: 3).encode();

    expect(massStorage.sublist(0, 7), reboot.sublist(0, 7));
    expect(reboot.sublist(7), [0xF7]);
    expect(bootloader.sublist(7), [0x7F, 0xF7]);
    expect(massStorage.sublist(7), [0x01, 0xF7]);
  });
}
