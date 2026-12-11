import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/services/linux_udev_rules.dart';

void main() {
  group('LinuxUdevRules', () {
    test('rules from older releases, which match only usb, need replacing', () {
      const older = '''
# udev rules for Disting NT firmware update
SUBSYSTEM=="usb", ATTR{idVendor}=="1fc9", ATTR{idProduct}=="0135", MODE="0666"
SUBSYSTEM=="usb", ATTR{idVendor}=="15a2", ATTR{idProduct}=="0073", MODE="0666"
''';
      expect(LinuxUdevRules.covers(older), isFalse);
    });

    test('the installed rules reach both bootloader stages', () {
      expect(LinuxUdevRules.covers(LinuxUdevRules.content), isTrue);
    });

    test('rules for only one stage are not enough', () {
      const romOnly =
          'KERNEL=="hidraw*", ATTRS{idVendor}=="1fc9", '
          'ATTRS{idProduct}=="0135", MODE="0666"\n';
      expect(LinuxUdevRules.covers(romOnly), isFalse);
    });

    test('a commented-out rule does not count', () {
      final commented = LinuxUdevRules.content.replaceAll(
        'KERNEL==',
        '# KERNEL==',
      );
      expect(LinuxUdevRules.covers(commented), isFalse);
    });

    test('the rules file shipped for manual installation matches', () {
      final shipped = File('assets/linux/99-disting-nt.rules')
          .readAsStringSync();
      expect(LinuxUdevRules.covers(shipped), isTrue);
    });
  });
}
