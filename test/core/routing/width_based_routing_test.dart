import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/core/routing/multi_channel_algorithm_routing.dart';
import 'package:nt_helper/core/routing/algorithm_routing.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';

void main() {
  // DJ Filter (guid: 'djfi') parameters from firmware:
  //   paramNumber 1: "Input"  ioFlags=5 (isInput|isAudio)
  //   paramNumber 2: "Width"  ioFlags=0
  //   paramNumber 3: "Output" ioFlags=6 (isOutput|isAudio)

  group('Width-based routing — DJ Filter (Width=1)', () {
    test('produces 1 input and 1 output port', () {
      final slot = _createDjFilterSlot(input: 7, width: 1, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts.length, equals(1));
      expect(routing.outputPorts.length, equals(1));
    });

    test('input port has correct bus value and name', () {
      final slot = _createDjFilterSlot(input: 7, width: 1, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts[0].name, equals('Input'));
      expect(routing.inputPorts[0].busValue, equals(7));
    });

    test('output port has correct bus value and name', () {
      final slot = _createDjFilterSlot(input: 7, width: 1, output: 13);
      final routing = _createRouting(slot);

      expect(routing.outputPorts[0].name, equals('Output'));
      expect(routing.outputPorts[0].busValue, equals(13));
    });
  });

  group('Width-based routing — DJ Filter (Width=2)', () {
    test('produces 2 input ports and 2 output ports', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts.length, equals(2));
      expect(routing.outputPorts.length, equals(2));
    });

    test('input ports have sequential bus values starting from Input', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts[0].busValue, equals(7));
      expect(routing.inputPorts[1].busValue, equals(8));
    });

    test('output ports have sequential bus values starting from Output', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.outputPorts[0].busValue, equals(13));
      expect(routing.outputPorts[1].busValue, equals(14));
    });

    test('virtual input port has correct name suffix', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts[0].name, equals('Input'));
      expect(routing.inputPorts[1].name, equals('Input 2'));
    });

    test('virtual output port has correct name suffix', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.outputPorts[0].name, equals('Output'));
      expect(routing.outputPorts[1].name, equals('Output 2'));
    });

    test('virtual ports have negative parameterNumber', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts[1].parameterNumber, lessThan(0));
      expect(routing.outputPorts[1].parameterNumber, lessThan(0));
    });

    test('original ports have non-negative parameterNumber', () {
      final slot = _createDjFilterSlot(input: 7, width: 2, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts[0].parameterNumber, greaterThanOrEqualTo(0));
      expect(routing.outputPorts[0].parameterNumber, greaterThanOrEqualTo(0));
    });
  });

  group('Width-based routing — DJ Filter (Width=4)', () {
    test('produces 4 input ports and 4 output ports', () {
      final slot = _createDjFilterSlot(input: 1, width: 4, output: 13);
      final routing = _createRouting(slot);

      expect(routing.inputPorts.length, equals(4));
      expect(routing.outputPorts.length, equals(4));
    });

    test('input buses are consecutive from base', () {
      final slot = _createDjFilterSlot(input: 1, width: 4, output: 13);
      final routing = _createRouting(slot);

      for (int i = 0; i < 4; i++) {
        expect(routing.inputPorts[i].busValue, equals(1 + i));
      }
    });

    test('output buses are consecutive from base', () {
      final slot = _createDjFilterSlot(input: 1, width: 4, output: 13);
      final routing = _createRouting(slot);

      for (int i = 0; i < 4; i++) {
        expect(routing.outputPorts[i].busValue, equals(13 + i));
      }
    });
  });

  group(
    'Width-based routing — regression: Filter Bank uses "Audio input" name',
    () {
      test(
        'Filter Bank with Width=2 still produces 2 inputs and 2 outputs',
        () {
          final slot = _createFilterBankSlot(
            audioInput: 3,
            width: 2,
            output: 13,
          );
          final routing = _createRouting(slot);

          expect(routing.inputPorts.length, equals(2));
          expect(routing.outputPorts.length, equals(2));
        },
      );

      test('Filter Bank virtual input port name includes original name', () {
        final slot = _createFilterBankSlot(audioInput: 3, width: 2, output: 13);
        final routing = _createRouting(slot);

        expect(routing.inputPorts[0].name, equals('Audio input'));
        expect(routing.inputPorts[1].name, equals('Audio input 2'));
      });

      test('Filter Bank virtual input bus values are sequential', () {
        final slot = _createFilterBankSlot(audioInput: 3, width: 2, output: 13);
        final routing = _createRouting(slot);

        expect(routing.inputPorts[0].busValue, equals(3));
        expect(routing.inputPorts[1].busValue, equals(4));
      });
    },
  );

  group('Width-based routing — false-positive guards', () {
    test(
      'custom stereo synth with Voices=8 does not multiply Output L/Output R',
      () {
        final slot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: 'Hlcn',
            name: 'Halcyon',
          ),
          routing: RoutingInfo(
            algorithmIndex: 0,
            routingInfo: List.filled(6, 0),
          ),
          pages: ParameterPages(
            algorithmIndex: 0,
            pages: [
              ParameterPage(name: 'Play', parameters: [1]),
              ParameterPage(name: 'Routing', parameters: [2, 3, 4, 5, 6, 7]),
            ],
          ),
          parameters: [
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 1,
              name: 'Voices',
              min: 1,
              max: 8,
              defaultValue: 8,
              unit: 0,
              powerOfTen: 0,
              ioFlags: 0,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 2,
              name: 'Pitch input',
              min: 0,
              max: 64,
              defaultValue: 0,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 1,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 3,
              name: 'Gate input',
              min: 0,
              max: 64,
              defaultValue: 0,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 1,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 4,
              name: 'Output L',
              min: 1,
              max: 64,
              defaultValue: 29,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 6,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 5,
              name: 'Output L mode',
              min: 0,
              max: 1,
              defaultValue: 1,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 8,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 6,
              name: 'Output R',
              min: 1,
              max: 64,
              defaultValue: 30,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 6,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 7,
              name: 'Output R mode',
              min: 0,
              max: 1,
              defaultValue: 1,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 8,
            ),
          ],
          values: [
            ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 8),
            ParameterValue(algorithmIndex: 0, parameterNumber: 2, value: 0),
            ParameterValue(algorithmIndex: 0, parameterNumber: 3, value: 0),
            ParameterValue(algorithmIndex: 0, parameterNumber: 4, value: 29),
            ParameterValue(algorithmIndex: 0, parameterNumber: 5, value: 1),
            ParameterValue(algorithmIndex: 0, parameterNumber: 6, value: 30),
            ParameterValue(algorithmIndex: 0, parameterNumber: 7, value: 1),
          ],
          enums: const [],
          mappings: const [],
          valueStrings: const [],
        );

        final routing = _createRouting(slot);
        expect(MultiChannelAlgorithmRouting.getWidthFromSlot(slot), equals(1));
        expect(routing.inputPorts.map((p) => p.name), [
          'Pitch input',
          'Gate input',
        ]);
        expect(routing.outputPorts.map((p) => p.name), [
          'Output L',
          'Output R',
        ]);
      },
      tags: ['regression'],
    );

    test(
      'custom stereo reverb with Width=100% does not fan out to 64 buses',
      () {
        for (final widthUnit in [3, 0]) {
          final slot = Slot(
            algorithm: Algorithm(
              algorithmIndex: 0,
              guid: 'LxVb',
              name: 'LexiVerb',
            ),
            routing: RoutingInfo(
              algorithmIndex: 0,
              routingInfo: List.filled(6, 0),
            ),
            pages: ParameterPages(
              algorithmIndex: 0,
              pages: [
                ParameterPage(name: 'Routing', parameters: [1, 2, 3, 4]),
                ParameterPage(name: 'Reverb', parameters: [5]),
              ],
            ),
            parameters: [
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: 1,
                name: 'Left input',
                min: 1,
                max: 64,
                defaultValue: 1,
                unit: 1,
                powerOfTen: 0,
                ioFlags: 5,
              ),
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: 2,
                name: 'Right input',
                min: 1,
                max: 64,
                defaultValue: 2,
                unit: 1,
                powerOfTen: 0,
                ioFlags: 5,
              ),
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: 3,
                name: 'Left output',
                min: 1,
                max: 64,
                defaultValue: 13,
                unit: 1,
                powerOfTen: 0,
                ioFlags: 6,
              ),
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: 4,
                name: 'Right output',
                min: 1,
                max: 64,
                defaultValue: 14,
                unit: 1,
                powerOfTen: 0,
                ioFlags: 6,
              ),
              ParameterInfo(
                algorithmIndex: 0,
                parameterNumber: 5,
                name: 'Width',
                min: 0,
                max: 100,
                defaultValue: 100,
                unit: widthUnit,
                powerOfTen: 0,
                ioFlags: 0,
              ),
            ],
            values: [
              ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 1),
              ParameterValue(algorithmIndex: 0, parameterNumber: 2, value: 2),
              ParameterValue(algorithmIndex: 0, parameterNumber: 3, value: 13),
              ParameterValue(algorithmIndex: 0, parameterNumber: 4, value: 14),
              ParameterValue(algorithmIndex: 0, parameterNumber: 5, value: 100),
            ],
            enums: const [],
            mappings: const [],
            valueStrings: const [],
          );

          final routing = _createRouting(slot);
          expect(
            MultiChannelAlgorithmRouting.getWidthFromSlot(slot),
            equals(1),
          );
          expect(routing.inputPorts.map((p) => p.name), [
            'Left input',
            'Right input',
          ]);
          expect(routing.outputPorts.map((p) => p.name), [
            'Left output',
            'Right output',
          ]);
        }
      },
      tags: ['regression'],
    );

    test('Width 1..8 on a non-routing page or alongside L/R stereo pair does not expand', () {
      final nonRoutingPageSlot = Slot(
        algorithm: Algorithm(algorithmIndex: 0, guid: 'Cust', name: 'Custom'),
        routing: RoutingInfo(algorithmIndex: 0, routingInfo: List.filled(6, 0)),
        pages: ParameterPages(
          algorithmIndex: 0,
          pages: [
            ParameterPage(name: 'Routing', parameters: [1, 2]),
            ParameterPage(name: 'Tone', parameters: [3]),
          ],
        ),
        parameters: [
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 1,
            name: 'Input',
            min: 1,
            max: 64,
            defaultValue: 1,
            unit: 1,
            powerOfTen: 0,
            ioFlags: 5,
          ),
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 2,
            name: 'Output',
            min: 1,
            max: 64,
            defaultValue: 13,
            unit: 1,
            powerOfTen: 0,
            ioFlags: 6,
          ),
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 3,
            name: 'Width',
            min: 1,
            max: 8,
            defaultValue: 4,
            unit: 0,
            powerOfTen: 0,
            ioFlags: 0,
          ),
        ],
        values: [
          ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 1),
          ParameterValue(algorithmIndex: 0, parameterNumber: 2, value: 13),
          ParameterValue(algorithmIndex: 0, parameterNumber: 3, value: 4),
        ],
        enums: const [],
        mappings: const [],
        valueStrings: const [],
      );
      expect(_createRouting(nonRoutingPageSlot).inputPorts, hasLength(1));
      expect(_createRouting(nonRoutingPageSlot).outputPorts, hasLength(1));

      final stereoWithWidthOnRouting = Slot(
        algorithm: Algorithm(
          algorithmIndex: 0,
          guid: 'Cus2',
          name: 'Custom Stereo',
        ),
        routing: RoutingInfo(algorithmIndex: 0, routingInfo: List.filled(6, 0)),
        pages: ParameterPages(
          algorithmIndex: 0,
          pages: [
            ParameterPage(name: 'Routing', parameters: [1, 2, 3]),
          ],
        ),
        parameters: [
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 1,
            name: 'Output L',
            min: 1,
            max: 64,
            defaultValue: 13,
            unit: 1,
            powerOfTen: 0,
            ioFlags: 6,
          ),
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 2,
            name: 'Output R',
            min: 1,
            max: 64,
            defaultValue: 14,
            unit: 1,
            powerOfTen: 0,
            ioFlags: 6,
          ),
          ParameterInfo(
            algorithmIndex: 0,
            parameterNumber: 3,
            name: 'Width',
            min: 1,
            max: 8,
            defaultValue: 4,
            unit: 0,
            powerOfTen: 0,
            ioFlags: 0,
          ),
        ],
        values: [
          ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 13),
          ParameterValue(algorithmIndex: 0, parameterNumber: 2, value: 14),
          ParameterValue(algorithmIndex: 0, parameterNumber: 3, value: 4),
        ],
        enums: const [],
        mappings: const [],
        valueStrings: const [],
      );
      expect(
        _createRouting(stereoWithWidthOnRouting).outputPorts.map((p) => p.name),
        ['Output L', 'Output R'],
      );
    });

    test('supports firmware hasStrings units 14 (<=1.12) and 16 (>=1.13), and '
        'does not duplicate CV modulation inputs or other pages', () {
      for (final widthUnit in [14, 16]) {
        final vcfSlot = Slot(
          algorithm: Algorithm(
            algorithmIndex: 0,
            guid: 'fmoo',
            name: 'VCF (24dB/oct LP)',
          ),
          routing: RoutingInfo(
            algorithmIndex: 0,
            routingInfo: List.filled(6, 0),
          ),
          pages: ParameterPages(
            algorithmIndex: 0,
            pages: [
              ParameterPage(name: 'Routing', parameters: [1, 2, 3, 4, 5]),
              ParameterPage(name: 'Channel 1', parameters: [6]),
            ],
          ),
          parameters: [
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 1,
              name: 'Audio input',
              min: 1,
              max: 64,
              defaultValue: 1,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 5,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 2,
              name: 'Width',
              min: 1,
              max: 8,
              defaultValue: 1,
              unit: widthUnit,
              powerOfTen: 0,
              ioFlags: 0,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 3,
              name: 'Frequency input',
              min: 0,
              max: 64,
              defaultValue: 3,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 1, // CV modulation input
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 4,
              name: 'Output',
              min: 1,
              max: 64,
              defaultValue: 13,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 2, // firmware omits isAudio on fmoo Output
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 5,
              name: 'Output mode',
              min: 0,
              max: 1,
              defaultValue: 1,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 8,
            ),
            ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 6,
              name: '1:Output',
              min: 1,
              max: 64,
              defaultValue: 15,
              unit: 1,
              powerOfTen: 0,
              ioFlags: 6,
            ),
          ],
          values: [
            ParameterValue(algorithmIndex: 0, parameterNumber: 1, value: 1),
            ParameterValue(algorithmIndex: 0, parameterNumber: 2, value: 2),
            ParameterValue(algorithmIndex: 0, parameterNumber: 3, value: 3),
            ParameterValue(algorithmIndex: 0, parameterNumber: 4, value: 13),
            ParameterValue(algorithmIndex: 0, parameterNumber: 5, value: 1),
            ParameterValue(algorithmIndex: 0, parameterNumber: 6, value: 15),
          ],
          enums: const [],
          mappings: const [],
          valueStrings: const [],
        );

        final routing = _createRouting(vcfSlot);
        expect(routing.inputPorts.map((p) => (p.name, p.busValue)), [
          ('Audio input', 1),
          ('Audio input 2', 2),
          ('Frequency input', 3),
        ]);
        expect(routing.outputPorts.map((p) => (p.name, p.busValue)), [
          ('Output', 13),
          ('Output 2', 14),
          ('1:Output', 15),
        ]);
      }
    });

    test(
      'full bundled factory catalog: exactly the 15 Width algorithms expand '
      'when Width=2 and no other factory algorithm expands by default',
      () async {
        final raw = await File('assets/metadata/full_metadata.json')
            .readAsString();
        final tables =
            (jsonDecode(raw) as Map<String, dynamic>)['tables']
                as Map<String, dynamic>;
        final algorithms = (tables['algorithms'] as List)
            .cast<Map<String, dynamic>>();
        final parameters = (tables['parameters'] as List)
            .cast<Map<String, dynamic>>();
        final pages = (tables['parameterPages'] as List)
            .cast<Map<String, dynamic>>();
        final pageItems = (tables['parameterPageItems'] as List)
            .cast<Map<String, dynamic>>();

        const expectedWidthGuids = {
          'btcr',
          'djfi',
          'fbnk',
          'fmoo',
          'fsvf',
          'fqsh',
          'phas',
          'phsd',
          'phsh',
          'ssbm',
          'vowl',
          'wavs',
          'wfan',
          'wtws',
          'xfad',
        };

        Slot buildCatalogSlot(
          Map<String, dynamic> algo, {
          int? overrideWidthValue,
        }) {
          final guid = algo['guid'] as String;
          final algoParams = parameters
              .where((p) => p['algorithmGuid'] == guid)
              .map(
                (p) => ParameterInfo(
                  algorithmIndex: 0,
                  parameterNumber: p['parameterNumber'] as int,
                  name: p['name'] as String,
                  min: (p['minValue'] as int?) ?? 0,
                  max: (p['maxValue'] as int?) ?? 0,
                  defaultValue: (p['defaultValue'] as int?) ?? 0,
                  unit: (p['rawUnitIndex'] as int?) ?? 0,
                  powerOfTen: (p['powerOfTen'] as int?) ?? 0,
                  ioFlags: (p['ioFlags'] as int?) ?? 0,
                ),
              )
              .toList();
          final algoPages = pages.where((p) => p['algorithmGuid'] == guid).map((
            p,
          ) {
            final pageIndex = p['pageIndex'] as int;
            final items = pageItems
                .where(
                  (i) =>
                      i['algorithmGuid'] == guid && i['pageIndex'] == pageIndex,
                )
                .map((i) => i['parameterNumber'] as int)
                .toList();
            return ParameterPage(name: p['name'] as String, parameters: items);
          }).toList();
          final algoValues = algoParams.map((p) {
            final value =
                (overrideWidthValue != null &&
                    p.name.trim().toLowerCase() == 'width')
                ? overrideWidthValue
                : p.defaultValue;
            return ParameterValue(
              algorithmIndex: 0,
              parameterNumber: p.parameterNumber,
              value: value,
            );
          }).toList();

          return Slot(
            algorithm: Algorithm(
              algorithmIndex: 0,
              guid: guid,
              name: algo['name'] as String,
            ),
            routing: RoutingInfo(
              algorithmIndex: 0,
              routingInfo: List.filled(6, 0),
            ),
            pages: ParameterPages(algorithmIndex: 0, pages: algoPages),
            parameters: algoParams,
            values: algoValues,
            enums: const [],
            mappings: const [],
            valueStrings: const [],
          );
        }

        final detectedWidthGuids = <String>{};
        for (final algo in algorithms) {
          final guid = algo['guid'] as String;
          final defaultSlot = buildCatalogSlot(algo);
          // No factory algorithm should expand (>1) at its default values
          // (regression guard for mols Voices=2).
          expect(
            MultiChannelAlgorithmRouting.getWidthFromSlot(defaultSlot),
            equals(1),
            reason: '$guid expanded at defaults',
          );

          final widthTwoSlot = buildCatalogSlot(algo, overrideWidthValue: 2);
          if (MultiChannelAlgorithmRouting.getWidthFromSlot(widthTwoSlot) ==
              2) {
            detectedWidthGuids.add(guid);
          }
        }

        expect(detectedWidthGuids, equals(expectedWidthGuids));
      },
      tags: ['regression'],
    );
  });
}

MultiChannelAlgorithmRouting _createRouting(Slot slot) {
  final ioParameters = AlgorithmRouting.extractIOParameters(slot);
  return MultiChannelAlgorithmRouting.createFromSlot(
    slot,
    ioParameters: ioParameters,
    algorithmUuid: 'test_uuid',
  );
}

Slot _createDjFilterSlot({
  required int input,
  required int width,
  required int output,
  int algorithmIndex = 0,
}) {
  const guid = 'djfi';
  final algorithm = Algorithm(
    algorithmIndex: algorithmIndex,
    guid: guid,
    name: 'DJ Filter',
  );

  final parameters = [
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 1,
      name: 'Input',
      min: 1,
      max: 64,
      defaultValue: 1,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 5, // isInput | isAudio
    ),
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 2,
      name: 'Width',
      min: 1,
      max: 8,
      defaultValue: 1,
      unit: 0,
      powerOfTen: 0,
      ioFlags: 0,
    ),
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 3,
      name: 'Output',
      min: 1,
      max: 64,
      defaultValue: 13,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 6, // isOutput | isAudio
    ),
  ];

  final values = [
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 1,
      value: input,
    ),
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 2,
      value: width,
    ),
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 3,
      value: output,
    ),
  ];

  return Slot(
    algorithm: algorithm,
    routing: RoutingInfo(
      algorithmIndex: algorithmIndex,
      routingInfo: List.filled(6, 0),
    ),
    pages: ParameterPages(algorithmIndex: algorithmIndex, pages: []),
    parameters: parameters,
    values: values,
    enums: const [],
    mappings: const [],
    valueStrings: const [],
  );
}

// Filter Bank (fbnk) uses "Audio input" as its input parameter name.
// This is a regression guard: the old code only worked for this name.
Slot _createFilterBankSlot({
  required int audioInput,
  required int width,
  required int output,
  int algorithmIndex = 0,
}) {
  const guid = 'fbnk';
  final algorithm = Algorithm(
    algorithmIndex: algorithmIndex,
    guid: guid,
    name: 'Filter Bank',
  );

  final parameters = [
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 1,
      name: 'Audio input',
      min: 1,
      max: 64,
      defaultValue: 1,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 5, // isInput | isAudio
    ),
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 2,
      name: 'Width',
      min: 1,
      max: 8,
      defaultValue: 1,
      unit: 0,
      powerOfTen: 0,
      ioFlags: 0,
    ),
    ParameterInfo(
      algorithmIndex: algorithmIndex,
      parameterNumber: 3,
      name: 'Output',
      min: 0,
      max: 64,
      defaultValue: 13,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 6, // isOutput | isAudio
    ),
  ];

  final values = [
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 1,
      value: audioInput,
    ),
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 2,
      value: width,
    ),
    ParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: 3,
      value: output,
    ),
  ];

  return Slot(
    algorithm: algorithm,
    routing: RoutingInfo(
      algorithmIndex: algorithmIndex,
      routingInfo: List.filled(6, 0),
    ),
    pages: ParameterPages(algorithmIndex: algorithmIndex, pages: []),
    parameters: parameters,
    values: values,
    enums: const [],
    mappings: const [],
    valueStrings: const [],
  );
}
