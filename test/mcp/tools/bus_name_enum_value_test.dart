import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart'
    show DistingCubit, DistingState;
import 'package:nt_helper/domain/disting_nt_sysex.dart'
    show
        Algorithm,
        Mapping,
        ParameterEnumStrings,
        ParameterInfo,
        ParameterValue;
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/mcp/tools/disting_tools.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/services/disting_controller.dart';

class _Controller extends Mock implements DistingController {}

class _Cubit extends Mock implements DistingCubit {}

class _Manager extends Mock implements IDistingMidiManager {}

const int _routeParameter = 0;

/// Bus enum strings as the device reports them once Input 2 is named
/// "Aux 1" and Aux 1 is named "Input 2", and two Aux buses share "Snare".
final List<String> _deviceBusNames = [
  'Input 1',
  'Aux 1',
  for (var i = 3; i <= 12; i++) 'Input $i',
  for (var i = 1; i <= 8; i++) 'Output $i',
  'Input 2',
  'Kick',
  'Snare',
  'Snare',
  for (var i = 5; i <= 44; i++) 'Aux $i',
];

void main() {
  late _Controller controller;
  late DistingTools tools;

  setUp(() {
    controller = _Controller();
    final cubit = _Cubit();
    tools = DistingTools(controller, cubit);
    final algorithm = Algorithm(algorithmIndex: 0, guid: 'test', name: 'Test');

    when(() => cubit.state).thenReturn(
      DistingState.synchronized(
        disting: _Manager(),
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        deviceIoProfile: DeviceIoProfile.distingExtended.withBusNames(
          _deviceBusNames,
        ),
        presetName: 'Test',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      ),
    );
    when(() => controller.isSynchronized).thenReturn(true);
    when(() => controller.getAlgorithmInSlot(0))
        .thenAnswer((_) async => algorithm);
    when(() => controller.getParametersForSlot(0)).thenAnswer(
      (_) async => [
        ParameterInfo(
          algorithmIndex: 0,
          parameterNumber: _routeParameter,
          min: 0,
          max: 64,
          defaultValue: 1,
          unit: 1,
          name: 'Input',
          powerOfTen: 0,
          ioFlags: 1,
        ),
      ],
    );
    when(() => controller.getValuesForSlot(0)).thenAnswer(
      (_) async => [
        ParameterValue(
          algorithmIndex: 0,
          parameterNumber: _routeParameter,
          value: 1,
        ),
      ],
    );
    when(() => controller.getMappingsForSlot(0)).thenAnswer(
      (_) async => [
        Mapping(
          algorithmIndex: 0,
          parameterNumber: _routeParameter,
          packedMappingData: PackedMappingData.filler(),
        ),
      ],
    );
    when(() => controller.getParameterEnumStrings(0, _routeParameter))
        .thenAnswer(
          (_) async => ParameterEnumStrings(
            algorithmIndex: 0,
            parameterNumber: _routeParameter,
            values: ['None', ..._deviceBusNames],
          ),
        );
    when(() => controller.updateParameterValue(0, _routeParameter, any()))
        .thenAnswer((_) async {});
  });

  Future<Map<String, dynamic>> set(String value) async => jsonDecode(
    await tools.setParameterValue({
      'slot_index': 0,
      'parameter_number': _routeParameter,
      'value': value,
    }),
  ) as Map<String, dynamic>;

  for (final (value, bus) in [
    ('Input 2', 2),
    ('Aux 1', 21),
    ('aux 1', 21),
    ('Kick', 22),
    ('Kick, Aux 2', 22),
    ('Snare, Aux 4', 24),
    ('Input 5', 5),
    ('None', 0),
  ]) {
    test('"$value" routes to bus $bus', () async {
      final json = await set(value);

      expect(json['success'], isTrue, reason: '$json');
      verify(() => controller.updateParameterValue(0, _routeParameter, bus))
          .called(1);
    });
  }

  test('a shared custom name selects no bus', () async {
    final json = await set('Snare');

    expect(json['success'], isFalse, reason: '$json');
    verifyNever(
      () => controller.updateParameterValue(0, _routeParameter, any()),
    );
  });

  test('an unknown name is still rejected', () async {
    final json = await set('Hat');

    expect(json['success'], isFalse);
    verifyNever(
      () => controller.updateParameterValue(0, _routeParameter, any()),
    );
  });
}
