import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SYSEX_REFERENCE mapping versions', () {
    test('documents current mapping data and performance page versions', () {
      final reference = File('docs/SYSEX_REFERENCE.md').readAsStringSync();

      expect(reference, contains('**Mapping version** is currently `8`.'));
      expect(
        reference,
        contains(
          '`mappingVersion` | Performance page mapping protocol version (`5`)',
        ),
      );
    });
  });

  test('documents USB mass storage mode under reboot with its gate', () {
    final reference = File('docs/SYSEX_REFERENCE.md').readAsStringSync();

    expect(reference, contains('F0 00 21 27 6D <id> 7F 01 F7'));
    expect(reference, contains('0d5b611adab6ca6bbbd57c26a3eb3e926e5ef3fe'));
    expect(reference, contains('Observed on `v1.21.0beta`'));
    expect(reference, contains('what firmware before 1.21 does with the `01`'));
  });

  test('documents the 1.21 preset data messages and their gate', () {
    final reference = File('docs/SYSEX_REFERENCE.md').readAsStringSync();

    expect(reference, contains('### `0x59` — Get Preset Data'));
    expect(reference, contains('### `0x5A` — Set Preset Data'));
    expect(reference, contains('F0 00 21 27 6D <id> 59 <kind> F7'));
    expect(reference, contains('e72aad88eb88c3c00bcde7480cb9f987334f13c1'));
    expect(reference, contains('whether firmware before 1.21 answers `59`'));
    expect(reference, isNot(contains('Not sent by `nt_helper` yet')));
    expect(
      reference,
      contains(
        'F0 00 21 27 6D <id> 5A 01 01 <bus, 1-based> <name ASCII...> 00 F7',
      ),
    );
  });
}
