import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/mcp/tools/disting_tools.dart';
import 'package:nt_helper/mcp/tools/algorithm_tools.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/services/algorithm_metadata_service.dart';
import 'package:nt_helper/services/disting_controller_impl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/mock_midi_command.dart';

class MockDistingMidiManager extends Mock implements IDistingMidiManager {}

const _stringParameterNumber = 2;
const _channelName = 'Bass';

/// A mixer-like slot with a numeric control, enum and editable name (unit 18).
void _emitSlotWithStringParameter(DistingCubit cubit) {
  cubit.emit(
    DistingState.synchronized(
      disting: MockDistingMidiManager(),
      distingVersion: '1.17.0-beta',
      firmwareVersion: FirmwareVersion('1.17.0-beta'),
      deviceIoProfile: DeviceIoProfile.distingExtended,
      presetName: 'Test',
      algorithms: [
        AlgorithmInfo(
          algorithmIndex: 0,
          guid: 'mix2',
          name: 'Mixer Stereo',
          specifications: const [],
        ),
      ],
      slots: [
        Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: 'mix2',
            name: 'Mixer Stereo',
          ),
          routing: RoutingInfo(algorithmIndex: 0, routingInfo: const []),
          pages: ParameterPages(algorithmIndex: 0, pages: const []),
          parameters: [
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 0,
              min: 0,
              max: 127,
              defaultValue: 0,
              unit: 0,
              name: '1:Gain',
              powerOfTen: 0,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 1,
              min: 0,
              max: 1,
              defaultValue: 0,
              unit: 1,
              name: '1:Mute',
              powerOfTen: 0,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: _stringParameterNumber,
              min: 0,
              max: 0,
              defaultValue: 0,
              // Factory text input, which is what a mixer channel name uses.
              unit: 18,
              name: '1:Name',
              powerOfTen: 0,
            ),
          ],
          values: [
            ParameterValue(algorithmIndex: 0, parameterNumber: 0, value: 0),
            ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 0),
            ParameterValue(
              algorithmIndex: 0,
              parameterNumber: _stringParameterNumber,
              value: 0,
            ),
          ],
          enums: [],
          mappings: [],
          valueStrings: [
            ParameterValueString(
              algorithmIndex: 0,
              parameterNumber: 0,
              value: '',
            ),
            ParameterValueString(
              algorithmIndex: 0,
              parameterNumber: 1,
              value: '',
            ),
            ParameterValueString(
              algorithmIndex: 0,
              parameterNumber: _stringParameterNumber,
              value: _channelName,
            ),
          ],
        ),
      ],
      unitStrings: const [],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late DistingCubit cubit;
  late MockDistingMidiManager manager;
  late DistingTools tools;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    database = AppDatabase.forTesting(NativeDatabase.memory());
    await AlgorithmMetadataService().initialize(database);
  });

  tearDownAll(() async {
    await database.close();
  });

  setUp(() {
    cubit = DistingCubit(database, midiCommand: MockMidiCommand());
    final controller = DistingControllerImpl(cubit);
    tools = DistingTools(controller, cubit);

    ParameterEditorRegistry.setFirmwareVersion(FirmwareVersion('1.17.0'));
    _emitSlotWithStringParameter(cubit);
    final state = cubit.state as DistingStateSynchronized;
    manager = state.disting as MockDistingMidiManager;
    when(() => manager.setParameterString(any(), any(), any()))
        .thenAnswer((_) async {});
    when(() => manager.requestParameterValue(any(), any())).thenAnswer(
      (invocation) async => ParameterValue(
        algorithmIndex: invocation.positionalArguments[0] as int,
        parameterNumber: invocation.positionalArguments[1] as int,
        value: 0,
      ),
    );
    var hardwareText = _channelName;
    when(() => manager.setParameterString(any(), any(), any())).thenAnswer(
      (call) async => hardwareText = call.positionalArguments[2] as String,
    );
    when(() => manager.requestParameterValueString(any(), any())).thenAnswer(
      (_) async => ParameterValueString(
        algorithmIndex: 0,
        parameterNumber: _stringParameterNumber,
        value: hardwareText,
      ),
    );
    when(() => manager.requestNumberOfParameters(any())).thenAnswer(
      (_) async => NumParameters(algorithmIndex: 0, numParameters: 3),
    );
    when(() => manager.requestAlgorithmGuid(any())).thenAnswer(
      (_) async =>
          (cubit.state as DistingStateSynchronized).slots.single.algorithm,
    );
    when(() => manager.requestParameterPages(any())).thenAnswer(
      (_) async => ParameterPages(
        algorithmIndex: 0,
        pages: [
          ParameterPage(name: 'Text', parameters: [2]),
        ],
      ),
    );
    when(() => manager.requestAllParameterValues(any())).thenAnswer(
      (_) async => AllParameterValues(
        algorithmIndex: 0,
        values: (cubit.state as DistingStateSynchronized).slots.single.values,
      ),
    );
    when(() => manager.requestParameterInfo(any(), any())).thenAnswer(
      (call) async => (cubit.state as DistingStateSynchronized)
          .slots
          .single
          .parameters[call.positionalArguments[1] as int],
    );
    when(() => manager.requestMappings(any(), any()))
        .thenAnswer((_) async => Mapping.filler());
    when(() => manager.setParameterValue(any(), any(), any()))
        .thenAnswer((_) async {});
    when(() => manager.requestSavePreset(option: any(named: 'option')))
        .thenAnswer((_) async {});
  });

  tearDown(() async {
    await cubit.close();
  });

  void configureParameter(
    ParameterInfo parameter, {
    ParameterValueString? cached,
    String firmware = '1.17.0',
  }) {
    final state = cubit.state as DistingStateSynchronized;
    final slot = state.slots.single;
    cubit.emit(
      state.copyWith(
        firmwareVersion: FirmwareVersion(firmware),
        slots: [
          slot.copyWith(
            parameters: [
              for (final p in slot.parameters)
                if (p.parameterNumber == parameter.parameterNumber)
                  parameter
                else
                  p,
            ],
            valueStrings: [
              ...slot.valueStrings.take(2),
              cached ?? slot.valueStrings[2],
            ],
            mappings: List.generate(3, (_) => Mapping.filler()),
          ),
        ],
      ),
    );
  }

  ParameterInfo textParameter({int unit = 18}) => ParameterInfo(
    algorithmIndex: 0,
    parameterNumber: 2,
    min: 0,
    max: 0,
    defaultValue: 0,
    unit: unit,
    name: 'Line 1',
    powerOfTen: 0,
  );

  Future<ParameterInfo> bundledParameter(String guid, int number) async {
    final metadata = jsonDecode(
      await rootBundle.loadString('assets/metadata/full_metadata.json'),
    ) as Map;
    final p = (metadata['tables']['parameters'] as List)
        .cast<Map>()
        .singleWhere(
          (p) => p['algorithmGuid'] == guid && p['parameterNumber'] == number,
        );
    return ParameterInfo(
      algorithmIndex: 0,
      parameterNumber: number,
      min: p['minValue'],
      max: p['maxValue'],
      defaultValue: p['defaultValue'],
      unit: p['rawUnitIndex'],
      name: p['name'],
      powerOfTen: p['powerOfTen'] ?? 0,
    );
  }

  Future<Map<String, dynamic>> showParameter([int number = 2]) async =>
      jsonDecode(
        await MCPAlgorithmTools(
          DistingControllerImpl(cubit),
          cubit,
        ).showParameter('0:$number'),
      ) as Map<String, dynamic>;

  group('text parameters', () {
    test(
      'edit_parameter writes a string value instead of rejecting it',
      () async {
        final result = await tools.editParameter({
          'slot_index': 0,
          'parameter_number': _stringParameterNumber,
          'value': _channelName,
        });

        final decoded = jsonDecode(result) as Map<String, dynamic>;
        expect(decoded['success'], isNot(false), reason: result);
        expect(decoded['value'], _channelName);
        expect(decoded['is_string'], isTrue);
        verify(() => manager.requestNumberOfParameters(0)).called(1);
        verify(
          () => manager.setParameterString(
            0,
            _stringParameterNumber,
            _channelName,
          ),
        ).called(1);
      },
    );

    test(
      'edit_parameter rejects a numeric value for a text parameter',
      () async {
        final result = await tools.editParameter({
          'slot_index': 0,
          'parameter_number': _stringParameterNumber,
          'value': 42,
        });

        final decoded = jsonDecode(result) as Map<String, dynamic>;
        expect(decoded['success'], isFalse);
        expect(decoded['error'], contains('requires a string value'));
        verifyNever(() => manager.setParameterString(any(), any(), any()));
      },
    );

    test(
      'edit_parameter rejects text longer than the hardware limit',
      () async {
        final result = await tools.editParameter({
          'slot_index': 0,
          'parameter_number': _stringParameterNumber,
          'value': 'x' * 32,
        });

        final decoded = jsonDecode(result) as Map<String, dynamic>;
        expect(decoded['success'], isFalse);
        expect(decoded['error'], contains('31'));
        verifyNever(() => manager.setParameterString(any(), any(), any()));
      },
    );

    test('get_parameter_value reports the text value', () async {
      final result = await tools.getParameterValue({
        'slot_index': 0,
        'parameter_number': _stringParameterNumber,
      });

      final decoded = jsonDecode(result) as Map<String, dynamic>;
      expect(decoded['is_string'], isTrue);
      expect(decoded['value'], _channelName);
    });

    test('set_parameter writes a string value', () async {
      final result = await tools.setParameterValue({
        'slot_index': 0,
        'parameter_number': _stringParameterNumber,
        'value': 'Lead',
      });

      final decoded = jsonDecode(result) as Map<String, dynamic>;
      expect(decoded['success'], isTrue, reason: result);
      verify(
        () => manager.setParameterString(0, _stringParameterNumber, 'Lead'),
      ).called(1);
    });
  });

  group('editable text is distinct from display strings', () {
    for (final entry in [('btcr', 2, 16, 1, 8), ('drea', 1, 17, 0, 999)]) {
      test(
        'bundled ${entry.$1} keeps numeric writes, bounds and schema',
        () async {
          final parameter = await bundledParameter(entry.$1, entry.$2);
          expect(parameter.unit, entry.$3);
          expect(parameter.min, entry.$4);
          expect(parameter.max, entry.$5);
          configureParameter(parameter);
          // Deliberately disagree with the global UI scheme: MCP uses the connection.
          ParameterEditorRegistry.setFirmwareVersion(FirmwareVersion('1.12.0'));
          final shown = await showParameter(entry.$2);
          expect(shown['is_string'], isNot(true));
          expect(shown['min'], entry.$4);
          expect(shown['max'], entry.$5);
          expect(shown.containsKey('max_length'), false);
          final read = jsonDecode(
            await tools.getParameterValue({
              'slot_index': 0,
              'parameter_number': entry.$2,
            }),
          );
          expect(read['is_string'], isNot(true));
          expect(read['value'], isA<num>());
          for (final write in [tools.editParameter, tools.setParameterValue]) {
            final accepted = jsonDecode(
              await write({
                'slot_index': 0,
                'parameter_number': entry.$2,
                'value': 2,
              }),
            );
            expect(accepted['success'], isNot(false), reason: '$accepted');
            final rejected = jsonDecode(
              await write({
                'slot_index': 0,
                'parameter_number': entry.$2,
                'value': 'not a width',
              }),
            );
            expect(rejected['success'], false);
            expect(rejected['error'], contains('numeric'));
          }
          final rejected = jsonDecode(
            await tools.editSlot({
              'slot_index': 0,
              'data': {
                'parameters': [
                  {'parameter_number': entry.$2, 'value': 'arbitrary text'},
                ],
              },
            }),
          );
          expect(rejected['success'], false);
          final accepted = jsonDecode(
            await tools.editSlot({
              'slot_index': 0,
              'data': {
                'parameters': [
                  {'parameter_number': entry.$2, 'value': 2},
                ],
              },
            }),
          );
          expect(accepted['success'], true, reason: '$accepted');
          verifyNever(() => manager.setParameterString(any(), any(), any()));
          final slot = (cubit.state as DistingStateSynchronized).slots.single;
          expect(slot.values[entry.$2].value, 2);
        },
      );
    }
    for (final entry in [('1.17.0', 18), ('1.12.0', 17)]) {
      test(
        '${entry.$1} text input reads and writes despite global UI scheme',
        () async {
          final parameter = entry.$2 == 18
              ? await bundledParameter('note', 2)
              : textParameter(unit: entry.$2);
          expect(parameter.unit, entry.$2);
          configureParameter(parameter, firmware: entry.$1);
          ParameterEditorRegistry.setFirmwareVersion(FirmwareVersion('1.17.0'));
          final shown = await showParameter();
          expect(shown['is_string'], true);
          expect(shown['value'], 'Bass');
          expect(shown['max_length'], 31);
          final updated = jsonDecode(
            await tools.editParameter({
              'slot_index': 0,
              'parameter_number': 2,
              'value': 'Lead',
            }),
          );
          expect(updated['success'], isNot(false), reason: '$updated');
          expect(updated['value'], 'Lead');
          verify(() => manager.setParameterString(0, 2, 'Lead')).called(1);
        },
      );
    }
    test('legacy file display units remain numeric', () async {
      for (final unit in [13, 14]) {
        configureParameter(
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 2,
            min: 0,
            max: 99,
            defaultValue: 0,
            unit: unit,
            name: 'File',
            powerOfTen: 0,
          ),
          firmware: '1.12.0',
        );
        final result = jsonDecode(
          await tools.editParameter({
            'slot_index': 0,
            'parameter_number': 2,
            'value': 2,
          }),
        );
        expect(result['success'], isNot(false));
        expect((await showParameter())['is_string'], isNot(true));
      }
      verifyNever(() => manager.setParameterString(any(), any(), any()));
    });
  });

  group('unknown text is never replayed as empty', () {
    for (final entry in <String, ParameterValueString?>{
      'filler after timeout or invisible parameter':
          ParameterValueString.filler(),
      'wrong slot': ParameterValueString(
        algorithmIndex: 1,
        parameterNumber: 2,
        value: '',
      ),
      'wrong parameter': ParameterValueString(
        algorithmIndex: 0,
        parameterNumber: 1,
        value: '',
      ),
      'missing cache entry': null,
    }.entries) {
      test('${entry.key} roundtrip preserves unread hardware text', () async {
        configureParameter(textParameter(), cached: entry.value);
        if (entry.value == null) {
          final state = cubit.state as DistingStateSynchronized;
          cubit.emit(
            state.copyWith(
              slots: [state.slots.single.copyWith(valueStrings: [])],
            ),
          );
        }
        var hardwareText = 'Unread original';
        when(() => manager.setParameterString(any(), any(), any()))
            .thenAnswer((call) async {
              hardwareText = call.positionalArguments[2] as String;
            });
        when(() => manager.requestParameterValueString(any(), any()))
            .thenAnswer((_) async => null);
        final exported = jsonDecode(await tools.getCurrentPreset({}));
        expect(exported['restore_ready'], false);
        expect(exported['text_restore_limitation'], contains('unknown'));
        final parameters =
            exported['edit_slot_arguments']['data']['parameters'] as List;
        expect(
          parameters.singleWhere((p) => p['parameter_number'] == 2)['value'],
          null,
        );
        final read = jsonDecode(
          await tools.getParameterValue({
            'slot_index': 0,
            'parameter_number': 2,
          }),
        );
        expect(read['value'], null);
        expect((await showParameter())['value'], null);
        final replayed = jsonDecode(
          await tools.editSlot(
            Map<String, dynamic>.from(exported['edit_slot_arguments']),
          ),
        );
        expect(replayed['success'], true, reason: '$replayed');
        expect(hardwareText, 'Unread original');
        verifyNever(() => manager.setParameterString(any(), any(), any()));
        verifyNever(() => manager.requestParameterValueString(any(), any()));
      });
    }
    for (final text in ['', 'x' * 31]) {
      test(
        'confirmed ${text.length}-character text roundtrip writes exact value',
        () async {
          configureParameter(
            textParameter(),
            cached: ParameterValueString(
              algorithmIndex: 0,
              parameterNumber: 2,
              value: text,
            ),
          );
          final exported = jsonDecode(await tools.getCurrentPreset({}));
          expect(exported['restore_ready'], true);
          final replayed = jsonDecode(
            await tools.editSlot(
              Map<String, dynamic>.from(exported['edit_slot_arguments']),
            ),
          );
          expect(replayed['success'], true, reason: '$replayed');
          verify(() => manager.setParameterString(0, 2, text)).called(1);
          verify(() => manager.requestSavePreset(option: any(named: 'option')))
              .called(1);
        },
      );
    }
    test('unwritable cached text is null, not falsely restore ready', () async {
      configureParameter(
        textParameter(),
        cached: ParameterValueString(
          algorithmIndex: 0,
          parameterNumber: 2,
          value: 'é',
        ),
      );
      final exported = jsonDecode(await tools.getCurrentPreset({}));
      expect(exported['restore_ready'], false);
      expect(
        (exported['edit_slot_arguments']['data']['parameters'] as List)
            .last['value'],
        null,
      );
    });
  });

  group('text validation and confirmation', () {
    test('invalid text variants reject atomically in all writers', () async {
      configureParameter(textParameter());
      for (final value in <Object>[
        'é',
        '🙂',
        '\x00',
        '\n',
        '\x7f',
        'x' * 32,
        1.2,
        [],
        {},
      ]) {
        for (final write in [tools.editParameter, tools.setParameterValue]) {
          final result = jsonDecode(
            await write({
              'slot_index': 0,
              'parameter_number': 2,
              'value': value,
            }),
          );
          expect(result['success'], false, reason: '$value');
        }
        final result = jsonDecode(
          await tools.editSlot({
            'slot_index': 0,
            'data': {
              'parameters': [
                {'parameter_number': 0, 'value': 1},
                {'parameter_number': 2, 'value': value},
              ],
            },
          }),
        );
        expect(result['success'], false, reason: '$value');
      }
      verifyNever(() => manager.setParameterString(any(), any(), any()));
      verifyNever(() => manager.setParameterValue(any(), any(), any()));
      verifyNever(
        () => manager.requestSavePreset(option: any(named: 'option')),
      );
    });
    for (final reply in <String, ParameterValueString?>{
      'timeout': null,
      'old value': ParameterValueString(
        algorithmIndex: 0,
        parameterNumber: 2,
        value: 'Bass',
      ),
      'wrong identity': ParameterValueString(
        algorithmIndex: 1,
        parameterNumber: 2,
        value: 'Lead',
      ),
    }.entries) {
      test(
        '${reply.key} readback cannot claim success or save new text',
        () async {
          configureParameter(textParameter());
          when(() => manager.requestParameterValueString(any(), any()))
              .thenAnswer((_) async => reply.value);
          for (final write in [tools.editParameter, tools.setParameterValue]) {
            final result = jsonDecode(
              await write({
                'slot_index': 0,
                'parameter_number': 2,
                'value': 'Lead',
                'save': true,
              }),
            );
            expect(result['success'], false, reason: '$result');
            expect(result['error'], contains('did not confirm'));
          }
          final result = jsonDecode(
            await tools.editSlot({
              'slot_index': 0,
              'data': {
                'parameters': [
                  {'parameter_number': 2, 'value': 'Lead'},
                ],
              },
            }),
          );
          expect(result['success'], false, reason: '$result');
          verifyNever(
            () => manager.requestSavePreset(option: any(named: 'option')),
          );
        },
      );
    }
  });
}
