import 'dart:async';
import 'dart:convert';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent, Tristate;

import 'package:flutter/services.dart';
import 'package:nt_helper/models/device_io_profile.dart';

import 'dart:io';

import 'package:drift/native.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/services/algorithm_metadata_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nt_helper/ui/widgets/routing/algorithm_node_widget.dart';
import 'package:nt_helper/ui/widgets/routing/routing_editor_widget.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nt_helper/core/routing/algorithm_routing.dart';
import 'package:nt_helper/core/routing/clock_algorithm_routing.dart';
import 'package:nt_helper/core/routing/saturator_algorithm_routing.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/cubit/routing_editor_cubit.dart';
import 'package:nt_helper/cubit/routing_editor_state.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';

import 'test_helpers/cv_routing_fixture.dart';
import 'test_helpers/grouped_audio_routing_fixture.dart';

class _Disting extends Mock implements DistingCubit {}

class _Manager extends Mock implements IDistingMidiManager {}

Slot metadataSlot(String guid, List<String> labels) {
  final tables =
      (jsonDecode(File('assets/metadata/full_metadata.json').readAsStringSync())
              as Map)['tables']
          as Map;
  final parameters = <ParameterInfo>[];
  for (final raw in tables['parameters'] as List) {
    final p = raw as Map;
    if (p['algorithmGuid'] != guid) continue;
    var name = p['name'] as String;
    final match = RegExp(r'^(\d+):').firstMatch(name);
    if (match != null) {
      final channel = int.parse(match.group(1)!);
      name = '${labels[channel - 1]}:${name.substring(match.end)}';
    }
    parameters.add(
      ParameterInfo(
        algorithmIndex: 0,
        parameterNumber: p['parameterNumber'] as int,
        name: name,
        min: p['minValue'] as int,
        max: p['maxValue'] as int,
        defaultValue: p['defaultValue'] as int,
        unit: p['rawUnitIndex'] as int,
        powerOfTen: p['powerOfTen'] as int,
        ioFlags: p['ioFlags'] as int,
      ),
    );
  }
  return Slot(
    algorithm: Algorithm(algorithmIndex: 0, guid: guid, name: guid),
    routing: RoutingInfo(algorithmIndex: 0, routingInfo: const []),
    pages: ParameterPages(
      algorithmIndex: 0,
      pages: [
        for (final raw in tables['parameterPages'] as List)
          if (raw['algorithmGuid'] == guid)
            ParameterPage(
              name: raw['name'] as String,
              parameters: [
                for (final item in tables['parameterPageItems'] as List)
                  if (item['algorithmGuid'] == guid &&
                      item['pageIndex'] == raw['pageIndex'])
                    item['parameterNumber'] as int,
              ],
            ),
      ],
    ),
    parameters: parameters,
    values: [
      for (final p in parameters)
        ParameterValue(
          algorithmIndex: 0,
          parameterNumber: p.parameterNumber,
          value: p.name.endsWith(':ES-5 Expander') ? 1 : p.defaultValue,
        ),
    ],
    enums: const [],
    mappings: const [],
    valueStrings: const [],
  );
}

Slot withValues(Slot slot, Map<int, int> values) => slot.copyWith(
  values: [
    for (final value in slot.values)
      ParameterValue(
        algorithmIndex: value.algorithmIndex,
        parameterNumber: value.parameterNumber,
        value: values[value.parameterNumber] ?? value.value,
      ),
  ],
);

DistingState synchronizedSlot(Slot slot) => DistingState.synchronized(
  disting: _Manager(),
  distingVersion: '1.0.0',
  firmwareVersion: FirmwareVersion('1.0.0'),
  presetName: 'Routing identity',
  algorithms: const [],
  slots: [slot],
  unitStrings: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;
  setUpAll(() async {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    await AlgorithmMetadataService().initialize(database);
  });
  tearDownAll(() => database.close());
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'real metadata: repeated display names retain both Saturator channels',
    () {
      final slot = metadataSlot('satu', ['Grov', 'Grov']);
      final routing = SaturatorAlgorithmRouting.createFromSlot(
        slot,
        ioParameters: const {},
        algorithmUuid: 'satu_test',
      );
      expect(routing.inputPorts.map((p) => p.parameterNumber).toList(), [4, 7]);
      expect(routing.inputPorts.map((p) => p.busValue).toList(), [13, 14]);
    },
  );
  test(
    'real metadata: colons in channel names retain both Saturator channels',
    () {
      final slot = metadataSlot('satu', ['Kit:Kick', 'Kit:Snare']);
      final routing = SaturatorAlgorithmRouting.createFromSlot(
        slot,
        ioParameters: const {},
        algorithmUuid: 'satu_test',
      );
      expect(routing.inputPorts.map((p) => p.parameterNumber).toList(), [4, 7]);
    },
  );
  test('real metadata: swapped numeric display names write the dragged Clock channel', () async {
    final slot = metadataSlot('clck', ['2', '1']);
    final generated = ClockAlgorithmRouting.createFromSlot(
      slot,
      ioParameters: const {},
      algorithmUuid: 'clock_test',
    );
    expect(
      AlgorithmRouting.channelParameter(
        slot,
        1,
        'ES-5 Output',
      )?.parameterNumber,
      28,
    );
    expect(generated.outputPorts.first.id, 'clock_test_channel_1_es5_output');
    final disting = _Disting();
    when(() => disting.stream).thenAnswer((_) => const Stream.empty());
    when(() => disting.state).thenReturn(
      DistingState.synchronized(
        disting: _Manager(),
        distingVersion: '1.0.0',
        firmwareVersion: FirmwareVersion('1.0.0'),
        presetName: 'Review probe',
        algorithms: const [],
        slots: [slot],
        unitStrings: const [],
      ),
    );
    final writes = <int>[];
    when(
      () => disting.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      writes.add(invocation.namedArguments[#parameterNumber] as int);
    });
    final cubit = RoutingEditorCubit(disting);
    try {
      final loaded = cubit.state as RoutingEditorStateLoaded;
      final dragged = loaded.algorithms.single.outputPorts.first;
      await cubit.createConnection(
        sourcePortId: dragged.id,
        targetPortId: 'es5_3',
      );
      expect(
        writes,
        [28],
        reason: 'real channel 1 ES-5 Output is parameter 28; parameter 40 belongs to real channel 2',
      );
    } finally {
      await cubit.close();
    }
  });
  testWidgets(
    'renamed Clock ES-5 toggle writes the visible channel parameter',
    (tester) async {
      final slot = metadataSlot('clck', ['Grov', 'CH2']);
      final disting = _Disting();
      final states = StreamController<DistingState>.broadcast(sync: true);
      var currentState = synchronizedSlot(slot);
      when(() => disting.stream).thenAnswer((_) => states.stream);
      when(() => disting.state).thenAnswer((_) => currentState);
      final writes = <int>[];
      when(
        () => disting.updateParameterValue(
          algorithmIndex: any(named: 'algorithmIndex'),
          parameterNumber: any(named: 'parameterNumber'),
          value: any(named: 'value'),
          userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
        ),
      ).thenAnswer((invocation) async {
        writes.add(invocation.namedArguments[#parameterNumber] as int);
      });
      final cubit = RoutingEditorCubit(disting);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: MultiBlocProvider(
              providers: [
                BlocProvider<DistingCubit>.value(value: disting),
                BlocProvider<RoutingEditorCubit>.value(value: cubit),
              ],
              child: Scaffold(
                body: RoutingEditorWidget(loadNtxSettings: false),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final node = tester.widget<AlgorithmNodeWidget>(
          find.byType(AlgorithmNodeWidget),
        );
        expect(node.es5ExpanderParameterNumbers, {1: 27, 2: 39});
        final semantics = tester.ensureSemantics();
        final toggle = find.byTooltip('ES-5 Mode: On').first;
        final semanticNode = tester.getSemantics(toggle);
        expect(
          semanticNode.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        // Exercise the actual screen-reader action, not just a generated port.
        tester.binding.performSemanticsAction(
          SemanticsActionEvent(
            viewId: tester.view.viewId,
            nodeId: semanticNode.id,
            type: SemanticsAction.tap,
          ),
        );
        await tester.pump();
        expect(writes, [27]);
        // Focus the button through keyboard traversal and activate it.
        for (var i = 0; i < 40; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          if (tester
                  .getSemantics(toggle)
                  .getSemanticsData()
                  .flagsCollection
                  .isFocused ==
              Tristate.isTrue) {
            break;
          }
        }
        expect(
          tester
                  .getSemantics(toggle)
                  .getSemanticsData()
                  .flagsCollection
                  .isFocused ==
              Tristate.isTrue,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(writes, [27, 27]);
        final before = tester.getRect(find.byType(AlgorithmNodeWidget));
        currentState = synchronizedSlot(
          metadataSlot('clck', [
            '2',
            '1',
          ]).copyWith(algorithm: slot.algorithm.copyWith()),
        );
        states.add(currentState);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byType(AlgorithmNodeWidget)), before);
        final renamedNode = tester.widget<AlgorithmNodeWidget>(
          find.byType(AlgorithmNodeWidget),
        );
        expect(renamedNode.es5ExpanderParameterNumbers, {1: 27, 2: 39});
        renamedNode.onEs5ToggleChanged!(1, false);
        await tester.pump();
        expect(writes, [27, 27, 27]);
        // A same-GUID replacement is still a different live instance.
        currentState = synchronizedSlot(metadataSlot('clck', ['2', '1']));
        node.onEs5ToggleChanged!(1, false);
        await tester.pump();
        expect(writes, [27, 27, 27]);
        currentState = const DistingState.initial();
        renamedNode.onEs5ToggleChanged!(1, false);
        await tester.pump();
        expect(writes, [27, 27, 27]);
        semantics.dispose();
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await cubit.close();
        await states.close();
      }
    },
  );

  for (final guid in ['clck', 'clkd', 'eucp']) {
    for (final labels in [
      ['Grov', 'Grov'],
      ['2', '1'],
      ['Kit:Kick', 'Kit:Snare'],
    ]) {
      test('$guid real page shape retains routing members for $labels', () {
        final slot = metadataSlot(guid, labels);
        final original = metadataSlot(guid, ['1', '2']);
        for (var channel = 1; channel <= 2; channel++) {
          for (final role in ['Output', 'ES-5 Expander', 'ES-5 Output']) {
            expect(
              AlgorithmRouting.channelParameter(
                slot,
                channel,
                role,
              )?.parameterNumber,
              AlgorithmRouting.channelParameter(
                original,
                channel,
                role,
              )?.parameterNumber,
            );
          }
        }
        final routing = AlgorithmRouting.fromSlot(
          deviceIoProfile: DeviceIoProfile.distingExtended,
          slot,
          algorithmUuid: 'test',
        );
        final numeric = AlgorithmRouting.fromSlot(
          deviceIoProfile: DeviceIoProfile.distingExtended,
          original,
          algorithmUuid: 'test',
        );
        expect(
          routing.outputPorts.map((p) => p.id),
          numeric.outputPorts.map((p) => p.id),
        );
        expect(
          routing.outputPorts.map((p) => p.channelNumber),
          numeric.outputPorts.map((p) => p.channelNumber),
        );
        expect(
          routing.outputPorts.every(
            (p) => p.parameterNumber == null && p.busValue == null,
          ),
          isTrue,
          reason: 'ES-5 destinations must not become ordinary bus parameters',
        );
        final normal = withValues(slot, {
          for (var channel = 1; channel <= 2; channel++)
            AlgorithmRouting.channelParameter(
              slot,
              channel,
              'Enable',
            )!.parameterNumber: 1,
          for (var channel = 1; channel <= 2; channel++)
            AlgorithmRouting.channelParameter(
              slot,
              channel,
              'Output',
            )!.parameterNumber: 12 + channel,
          for (var channel = 1; channel <= 2; channel++)
            AlgorithmRouting.channelParameter(
              slot,
              channel,
              'ES-5 Expander',
            )!.parameterNumber: 0,
        });
        final normalRouting = AlgorithmRouting.fromSlot(
          deviceIoProfile: DeviceIoProfile.distingExtended,
          normal,
          algorithmUuid: 'test',
        );
        expect(normalRouting.outputPorts.map((p) => p.parameterNumber), [
          for (var channel = 1; channel <= 2; channel++)
            AlgorithmRouting.channelParameter(
              slot,
              channel,
              'Output',
            )!.parameterNumber,
        ]);
      });
    }
  }

  for (final (guid, parameter, overrides, portSuffix, expectedValue) in [
    ('clkd', 12, <int, int>{6: 1, 17: 1}, '_channel_1_es5_output', 3),
    ('eucp', 21, <int, int>{}, '_channel_1_es5_output', 3),
    ('clkm', 8, <int, int>{7: 1}, '_channel_1_es5_output', 3),
    ('es5e', 4, <int, int>{1: 1, 5: 1}, '_channel_1_output', 3),
    ('pycv', 54, <int, int>{8: 1, 23: 3, 53: 1, 54: 1}, '_gate_output_3', 3),
  ]) {
    test('$guid public ES-5 drag writes the owning real slot/member', () async {
      final slot = withValues(metadataSlot(guid, ['2', '1']), overrides);
      final disting = _Disting();
      when(() => disting.stream).thenAnswer((_) => const Stream.empty());
      // Include a no-I/O slot: routing display order is not the real slot index.
      when(() => disting.state).thenReturn(
        (synchronizedSlot(slot) as DistingStateSynchronized).copyWith(
          slots: [metadataSlot('note', const []), slot],
        ),
      );
      final writes = <(int, int, int)>[];
      when(
        () => disting.updateParameterValue(
          algorithmIndex: any(named: 'algorithmIndex'),
          parameterNumber: any(named: 'parameterNumber'),
          value: any(named: 'value'),
          userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
        ),
      ).thenAnswer((invocation) async {
        writes.add((
          invocation.namedArguments[#algorithmIndex] as int,
          invocation.namedArguments[#parameterNumber] as int,
          invocation.namedArguments[#value] as int,
        ));
      });
      final cubit = RoutingEditorCubit(disting);
      try {
        final loaded = cubit.state as RoutingEditorStateLoaded;
        final port = loaded.algorithms
            .expand((a) => a.outputPorts)
            .singleWhere((p) => p.id.endsWith(portSuffix));
        await cubit.createConnection(
          sourcePortId: port.id,
          targetPortId: guid == 'pycv' ? 'es5_5' : 'es5_3',
        );
        expect(writes, [(1, parameter, expectedValue)]);
      } finally {
        await cubit.close();
      }
    });
  }
  test('incomplete offline blocks never borrow a neighboring channel role', () {
    final slot = metadataSlot('clck', ['Grov', 'Grov']);
    final incomplete = slot.copyWith(
      pages: ParameterPages(algorithmIndex: 0, pages: const []),
      parameters: slot.parameters
          .where((p) => p.parameterNumber != 28)
          .toList(),
    );
    expect(
      AlgorithmRouting.channelParameter(incomplete, 1, 'ES-5 Output'),
      isNull,
    );
    expect(
      AlgorithmRouting.channelParameter(
        incomplete,
        2,
        'ES-5 Output',
      )?.parameterNumber,
      40,
    );
  });
  test('missing ordinary output never treats ES-5 Output or a hidden bus as the fallback bus', () {
    final slot = withValues(metadataSlot('clck', ['Grov', 'Grov']), {27: 0});
    final incomplete = slot.copyWith(
      pages: ParameterPages(
        algorithmIndex: 0,
        pages: [
          ParameterPage(name: 'Output 1', parameters: [17, 27, 28]),
        ],
      ),
    );
    final routing = AlgorithmRouting.fromSlot(
      incomplete,
      deviceIoProfile: DeviceIoProfile.distingExtended,
    );
    expect(routing.outputPorts, isEmpty);
  });
  test('ambiguous page ownership is not a writable channel member', () {
    final slot = metadataSlot('clck', ['Grov', 'Grov']);
    final overlapping = slot.copyWith(
      pages: ParameterPages(
        algorithmIndex: 0,
        pages: [
          ParameterPage(name: 'Output 1', parameters: [28]),
          ParameterPage(name: 'Output 2', parameters: [28]),
        ],
      ),
    );
    expect(
      AlgorithmRouting.channelParameter(overlapping, 1, 'ES-5 Output'),
      isNull,
    );
  });
  test('page ownership wins over parameter and page list order, including split Euclidean pages', () {
    final slot = metadataSlot('eucp', ['Grov', 'Grov']);
    final reordered = slot.copyWith(
      parameters: slot.parameters.reversed.toList(),
      pages: ParameterPages(
        algorithmIndex: 0,
        pages: slot.pages.pages.reversed.toList(),
      ),
    );
    expect(
      AlgorithmRouting.channelParameter(
        reordered,
        1,
        'ES-5 Output',
      )?.parameterNumber,
      21,
    );
    expect(
      AlgorithmRouting.channelParameter(
        reordered,
        2,
        'Output',
      )?.parameterNumber,
      24,
    );
  });
  test('no-page offline fallback keeps repeated labels and numeric-looking names independent', () {
    for (final labels in [
      ['Grov', 'Grov'],
      ['2', '1'],
      ['Kit:Kick', 'Kit:Snare'],
    ]) {
      final slot = metadataSlot(
        'clck',
        labels,
      ).copyWith(pages: ParameterPages(algorithmIndex: 0, pages: const []));
      expect(AlgorithmRouting.channelCount(slot), 2);
      expect(
        AlgorithmRouting.channelParameter(
          slot,
          1,
          'ES-5 Output',
        )?.parameterNumber,
        28,
      );
      expect(
        AlgorithmRouting.channelParameter(
          slot,
          2,
          'ES-5 Output',
        )?.parameterNumber,
        40,
      );
      expect(AlgorithmRouting.channelParameter(slot, 3, 'ES-5 Output'), isNull);
    }
  });
  test(
    'named multiwidth Saturator preserves owning bus parameter on every port',
    () {
      final slot = withValues(metadataSlot('satu', ['Grov', 'Grov']), {
        6: 2,
        9: 3,
      });
      final routing = AlgorithmRouting.fromSlot(
        deviceIoProfile: DeviceIoProfile.distingExtended,
        slot,
        algorithmUuid: 'satu',
      );
      expect(routing.inputPorts.map((p) => p.parameterNumber), [4, 4, 7, 7, 7]);
      expect(routing.inputPorts.map((p) => p.busValue), [13, 14, 14, 15, 16]);
      expect(
        routing.inputPorts.every((p) => p.busParam == 'Grov:Input'),
        isTrue,
      );
      expect(routing.outputPorts.every((p) => p.parameterNumber! < 0), isTrue);
      expect(routing.outputPorts.map((p) => p.id).toSet(), hasLength(5));
    },
  );
  test('unprefixed Multiplier and Poly CV retain global ES-5 members', () {
    for (final (guid, expander, output) in [('clkm', 7, 8), ('pycv', 53, 54)]) {
      final slot = metadataSlot(guid, const []);
      expect(
        AlgorithmRouting.channelParameter(
          slot,
          1,
          'ES-5 Expander',
        )?.parameterNumber,
        expander,
      );
      expect(
        AlgorithmRouting.channelParameter(
          slot,
          1,
          'ES-5 Output',
        )?.parameterNumber,
        output,
      );
      expect(AlgorithmRouting.channelParameter(slot, 2, 'ES-5 Output'), isNull);
    }
  });
  test('renamed encoder channels retain real Input and Output identity', () {
    final slot = withValues(metadataSlot('es5e', ['2', '1']), {1: 1, 5: 1});
    final routing = AlgorithmRouting.fromSlot(
      deviceIoProfile: DeviceIoProfile.distingExtended,
      slot,
      algorithmUuid: 'encoder',
    );
    expect(routing.inputPorts.map((p) => p.parameterNumber), [2, 6]);
    expect(
      AlgorithmRouting.channelParameter(slot, 1, 'Output')?.parameterNumber,
      4,
    );
    expect(
      AlgorithmRouting.channelParameter(slot, 2, 'Output')?.parameterNumber,
      8,
    );
  });
  test(
    'named explicit routing is not expanded from a construction specification',
    () {
      final slot = groupedAudioSlot(
        inputName: 'Kit:Kick:Input',
        outputName: 'Kit:Kick:Output',
      );
      final routing = AlgorithmRouting.fromSlot(
        deviceIoProfile: DeviceIoProfile.distingExtended,
        slot,
        algorithmInfo: groupedAudioInfo(),
      );
      expect(routing.inputPorts, hasLength(1));
      expect(routing.outputPorts, hasLength(1));
    },
  );
  test('hardcoded routing roles support named and colon-bearing labels', () {
    expect(
      AlgorithmRouting.isHardcodedInput('logi', 'Kit:Kick:Input X'),
      isTrue,
    );
    expect(
      AlgorithmRouting.isHardcodedInput('musw', '2:In control source'),
      isTrue,
    );
    expect(AlgorithmRouting.isHardcodedInput('logi', 'Kit:Kick:Gain'), isFalse);
  });
  test(
    'CV strips only a verified channel prefix and preserves unrelated names',
    () {
      final shared = cvProjection([
        cvSlot(
          0,
          pageName: 'Channel 1',
          cvNames: ['Kit:Kick:Gain', 'Kit:Kick:Level'],
          cvBuses: [5, 6],
        ),
      ]);
      expect(shared.map((m) => m.parameterName), [
        'Channel 1: Gain',
        'Channel 1: Level',
      ]);
      for (final name in ['2:Gain', 'Filter A:Cutoff']) {
        expect(
          cvProjection([
            cvSlot(0, pageName: 'Channel 1', cvNames: [name], cvBuses: [5]),
          ]).single.parameterName,
          'Channel 1: $name',
        );
      }
      final noPages = cvSlot(
        0,
        cvNames: ['Filter A:Cutoff'],
        cvBuses: [5],
      ).copyWith(pages: ParameterPages(algorithmIndex: 0, pages: const []));
      expect(cvProjection([noPages]).single.parameterName, 'Filter A:Cutoff');
    },
  );
  test('nonchannel CV label preserves meaningful plugin parameter prefix', () {
    final names = cvProjection([
      cvSlot(
        0,
        pageName: 'Main',
        cvNames: const ['Filter A:Cutoff', 'Filter B:Cutoff'],
        cvBuses: const [5, 6],
      ),
    ]);
    expect(names.map((m) => m.parameterName).toList(), [
      'Main: Filter A:Cutoff',
      'Main: Filter B:Cutoff',
    ]);
  });
}
