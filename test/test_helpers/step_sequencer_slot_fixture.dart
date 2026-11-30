import 'dart:convert';
import 'dart:io';

import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';

final _spsqTemplate = _loadSpsqTemplate();

({
  List<Map<String, dynamic>> rows,
  Map<int, List<String>> enumsByParam,
  List<({String name, List<int> parameters})> pages,
})
_loadSpsqTemplate() {
  final metadata =
      (jsonDecode(File('assets/metadata/full_metadata.json').readAsStringSync())
              as Map<String, dynamic>)['tables']
          as Map<String, dynamic>;
  final rows =
      (metadata['parameters'] as List)
          .cast<Map<String, dynamic>>()
          .where((p) => p['algorithmGuid'] == 'spsq')
          .toList()
        ..sort(
          (a, b) => (a['parameterNumber'] as int).compareTo(
            b['parameterNumber'] as int,
          ),
        );

  final rawEnumsByParam = <int, List<Map<String, dynamic>>>{};
  for (final row in (metadata['parameterEnums'] as List)) {
    final map = row as Map<String, dynamic>;
    if (map['algorithmGuid'] == 'spsq') {
      (rawEnumsByParam[map['parameterNumber'] as int] ??= []).add(map);
    }
  }
  final enumsByParam = <int, List<String>>{};
  for (final entry in rawEnumsByParam.entries) {
    entry.value.sort(
      (a, b) => (a['enumIndex'] as int).compareTo(b['enumIndex'] as int),
    );
    enumsByParam[entry.key] = [
      for (final e in entry.value) (e['enumString'] as String).trim(),
    ];
  }

  final rawPages =
      (metadata['parameterPages'] as List)
          .cast<Map<String, dynamic>>()
          .where((p) => p['algorithmGuid'] == 'spsq')
          .toList()
        ..sort(
          (a, b) => (a['pageIndex'] as int).compareTo(b['pageIndex'] as int),
        );
  final itemsByPage = <int, List<int>>{};
  for (final row in (metadata['parameterPageItems'] as List)) {
    final map = row as Map<String, dynamic>;
    if (map['algorithmGuid'] == 'spsq') {
      (itemsByPage[map['pageIndex'] as int] ??= []).add(
        map['parameterNumber'] as int,
      );
    }
  }
  final pages = [
    for (final page in rawPages)
      (
        name: page['name'] as String,
        parameters: List<int>.unmodifiable(
          itemsByPage[page['pageIndex'] as int] ?? const [],
        ),
      ),
  ];

  return (rows: rows, enumsByParam: enumsByParam, pages: pages);
}

/// Dense, real spsq metadata rather than the unrelated seven-parameter demo slot.
Slot stepSequencerSlot({
  int index = 0,
  int sequence = 1,
  int sequenceMin = 1,
  int sequenceMax = 32,
}) {
  final template = _spsqTemplate;
  final parameters = [
    for (final row in template.rows)
      ParameterInfo(
        algorithmIndex: index,
        parameterNumber: row['parameterNumber'] as int,
        name: row['name'] as String,
        min: row['name'] == 'Sequence' ? sequenceMin : row['minValue'] as int,
        max: row['name'] == 'Sequence' ? sequenceMax : row['maxValue'] as int,
        defaultValue: row['name'] == 'Sequence'
            ? sequenceMin
            : row['defaultValue'] as int,
        unit: row['rawUnitIndex'] as int,
        powerOfTen: row['powerOfTen'] as int,
        ioFlags: row['ioFlags'] as int? ?? 0,
      ),
  ];
  return Slot(
    algorithm: Algorithm(
      algorithmIndex: index,
      guid: 'spsq',
      name: 'Step Sequencer',
    ),
    routing: RoutingInfo(algorithmIndex: index, routingInfo: const []),
    parameters: parameters,
    values: [
      for (final p in parameters)
        ParameterValue(
          algorithmIndex: index,
          parameterNumber: p.parameterNumber,
          value: p.name == 'Sequence' ? sequence : p.defaultValue,
        ),
    ],
    enums: [
      for (final p in parameters)
        ParameterEnumStrings(
          algorithmIndex: index,
          parameterNumber: p.parameterNumber,
          values: template.enumsByParam[p.parameterNumber] ?? const [],
        ),
    ],
    pages: ParameterPages(
      algorithmIndex: index,
      pages: [
        for (final page in template.pages)
          ParameterPage(name: page.name, parameters: page.parameters),
      ],
    ),
    mappings: [for (final _ in parameters) Mapping.filler()],
    valueStrings: [
      for (final p in parameters)
        ParameterValueString(
          algorithmIndex: index,
          parameterNumber: p.parameterNumber,
          value: '',
        ),
    ],
  );
}
