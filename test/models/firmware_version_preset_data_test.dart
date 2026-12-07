import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/models/firmware_version.dart';

void main() {
  test('preset data gate accepts 1.21 releases and betas', () {
    for (final version in [
      '1.21',
      '1.21.0',
      'v1.21.0beta',
      'v1.21.0-beta.2',
      '1.22.1',
      '2.0',
      'v1.21.0beta\nDec  5 2026 15:50:43',
    ]) {
      expect(FirmwareVersion(version).hasPresetData, isTrue, reason: version);
    }
  });

  test('preset data gate rejects old, unknown and malformed versions', () {
    for (final version in [
      '',
      'unknown',
      'Offline Mode',
      '1.20.0',
      'v1.20.99beta',
      '1.20\nDec  5 2026',
      'unknown 1.21',
      '1.21rc1',
    ]) {
      expect(FirmwareVersion(version).hasPresetData, isFalse, reason: version);
    }
  });
}
