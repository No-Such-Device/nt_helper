import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/requests/set_cv_mapping.dart';
import 'package:nt_helper/domain/sysex/requests/set_performance_page_message.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';

import '../../test_helpers/mapping_v8.dart';

void main() {
  group('structured mapping version contract', () {
    final versions = jsonDecode(
      File('test/fixtures/protocol/mapping_versions.json').readAsStringSync(),
    ) as Map<String, dynamic>;

    test('fixture preserves the two independently versioned protocols', () {
      expect(versions['schema_version'], 1);
      expect(versions['parameter_mapping_version'], 8);
      expect(versions['performance_page_mapping_version'], 5);
    });

    test('parameter mapping version agrees with the encoded wire', () {
      final data = PackedMappingData.fromBytes(
        versions['parameter_mapping_version'] as int,
        mappingV8Fixture(),
      );
      expect(data.toBytes(), mappingV8Fixture());
      final frame = SetCVMappingMessage(
        sysExId: 0,
        algorithmIndex: 0,
        parameterNumber: 5,
        data: data,
      ).encode();
      expect(frame[11], versions['parameter_mapping_version']);
    });

    test('performance page version agrees with the encoded wire', () {
      final frame = SetPerformancePageMessage(
        sysExId: 0,
        slotIndex: 0,
        parameterNumber: 5,
        perfPageIndex: 3,
      ).encode();
      expect(frame[11], versions['performance_page_mapping_version']);
      expect(frame[12], 3);
    });
  });
}
