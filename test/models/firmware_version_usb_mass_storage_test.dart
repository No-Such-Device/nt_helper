import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/models/firmware_version.dart';

void main() {
  test('USB mass storage gate admits 1.21, its betas and later firmware', () {
    for (final version in [
      '1.21',
      'v1.21.0',
      '1.21beta',
      'v1.21.0beta',
      '1.21.0-beta.2',
      '1.21.1',
      '2.0',
      'v1.21.0beta\nDec  5 2026 15:50:43',
    ]) {
      expect(
        FirmwareVersion(version).hasUsbMassStorage,
        isTrue,
        reason: version,
      );
    }
  });

  test('USB mass storage gate rejects old, unknown and malformed versions', () {
    for (final version in [
      '',
      'unknown',
      'Offline Mode',
      '1.20.0',
      'v1.20.99beta',
      'v1.20.0\nDec  5 2026 15:50:43',
      '1.20\nDec  5 2026',
      'unknown 1.21',
      '1.21rc1',
    ]) {
      expect(
        FirmwareVersion(version).hasUsbMassStorage,
        isFalse,
        reason: version,
      );
    }
  });
}
