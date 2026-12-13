import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/core/routing/algorithm_routing.dart';
import 'package:nt_helper/core/routing/connection_discovery_service.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/widgets/step_sequencer/step_column_widget.dart';
import 'package:nt_helper/ui/widgets/step_sequencer/step_grid_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoMidi extends Fake implements MidiCommand {
  @override
  Stream<MidiSetupChange>? get onMidiSetupChanged => const Stream.empty();
  @override
  Stream<MidiPacket>? get onMidiPacketReceived => const Stream.empty();
  @override
  void teardown() {}
  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late DistingCubit cubit;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService().init();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final source = await File('assets/metadata/full_metadata.json')
        .readAsString();
    expect(await MetadataImportService(db).importFromJson(source), isTrue);
  });
  tearDownAll(() => db.close());
  setUp(() {
    cubit = DistingCubit(db, midiCommand: _NoMidi());
  });
  tearDown(() => cubit.close());

  test(
    'Demo opens a routable Berlin School Pluck with real sequencer lanes',
    () async {
      await cubit.onDemo();
      final state = cubit.state as DistingStateSynchronized;
      expect(state.demo, isTrue);
      expect(state.presetName, 'Berlin School Pluck');
      final sequence = state.slots.singleWhere(
        (s) => s.algorithm.guid == 'spsq',
      );
      expect(
        sequence.parameters.map((p) => p.name),
        containsAll([
          '1:Pitch',
          '16:Pitch',
          'Clock input',
          'Pitch output',
          'Gate output',
        ]),
      );
      final slots = state.slots
          .map(
            (slot) => AlgorithmRouting.fromSlot(
              slot,
              deviceIoProfile: state.deviceIoProfile,
              algorithmUuid: slot.algorithm.guid,
            ),
          )
          .toList();
      for (final slot in slots) {
        expect(slot.inputPorts, isNotEmpty);
        expect(slot.outputPorts, isNotEmpty);
      }
      final paths = ConnectionDiscoveryService.discoverConnections(
        slots,
        deviceIoProfile: state.deviceIoProfile,
      );
      expect(
        paths.where((c) => !c.isPartial).map((c) => c.busNumber),
        unorderedEquals([1, 21, 22, 23, 24, 25, 26, 26, 13, 14]),
      );
    },
  );

  testWidgets('Demo lets a step play only on divisions two and four', (
    tester,
  ) async {
    await tester.runAsync(cubit.onDemo);
    final state = cubit.state as DistingStateSynchronized;
    final index = state.slots.indexWhere((s) => s.algorithm.guid == 'spsq');
    final slot = state.slots[index];
    final division = slot.parameters.singleWhere((p) => p.name == '1:Division');
    Future<void> setDivision(int value) => cubit.updateParameterValue(
      algorithmIndex: index,
      parameterNumber: division.parameterNumber,
      value: value,
      userIsChangingTheValue: true,
    );
    await setDivision(4);
    Future<void> showGrid(StepParameter lane) => tester.pumpWidget(
      BlocProvider.value(
        value: cubit,
        child: MaterialApp(
          home: Scaffold(
            body: StepGridView(
              slot: (cubit.state as DistingStateSynchronized).slots[index],
              slotIndex: index,
              snapEnabled: false,
              selectedScale: 'Major',
              rootNote: 0,
              activeParameter: lane,
            ),
          ),
        ),
      ),
    );
    await showGrid(StepParameter.pattern);
    final first = find.byType(StepColumnWidget).first;
    final warning = find.descendant(
      of: first,
      matching: find.byTooltip('Pattern has no steps'),
    );
    Finder block(int number) => find.descendant(
      of: first,
      matching: find.bySemanticsLabel('Substep $number'),
    );
    Future<void> toggle(int number, Set<int> active) async {
      await tester.tap(block(number));
      await tester.pump();
      for (var i = 1; i <= 4; i++) {
        expect(
          tester.getSemantics(block(i)),
          isSemantics(isToggled: active.contains(i)),
          reason: 'Block $i',
        );
      }
    }

    expect(warning, findsOneWidget);
    await toggle(2, {2});
    expect(warning, findsNothing);
    await toggle(4, {2, 4});
    await toggle(2, {4});
    await setDivision(7);
    await tester.pump();
    expect(warning, findsOneWidget);
    await setDivision(4);
    await tester.pump();
    expect(warning, findsNothing);
    await toggle(4, {});
    expect(warning, findsOneWidget);
    await showGrid(StepParameter.ties);
    await toggle(2, {2});
    await toggle(4, {2, 4});
    expect(warning, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
  });

  test(
    'Demo edits stay in the session and reopen at the tutorial mix',
    () async {
      await cubit.onDemo();
      final state = cubit.state as DistingStateSynchronized;
      final delay = state.slots.singleWhere((s) => s.algorithm.guid == 'dels');
      final mix = delay.parameters.singleWhere((p) => p.name == 'Mix');
      expect(delay.values[mix.parameterNumber].value, 25);
      expect([mix.min, mix.max], [0, 100]);
      await state.disting.setParameterValue(
        delay.algorithm.algorithmIndex,
        mix.parameterNumber,
        40,
      );
      final edited = await cubit.fetchSlot(
        state.disting,
        delay.algorithm.algorithmIndex,
      );
      expect(edited.values[mix.parameterNumber].value, 40);
      await cubit.savePreset();
      expect(await db.presetsDao.getAllPresets(), isEmpty);
      await cubit.onDemo();
      final fresh = cubit.state as DistingStateSynchronized;
      expect(
        fresh
            .slots[delay.algorithm.algorithmIndex]
            .values[mix.parameterNumber]
            .value,
        25,
      );
    },
  );

  test('Demo can add a factory algorithm outside the starting patch', () async {
    await cubit.onDemo();
    final state = cubit.state as DistingStateSynchronized;
    final mono = state.algorithms.singleWhere((a) => a.guid == 'delm');
    final added = cubit.stream
        .where((s) => s is DistingStateSynchronized)
        .cast<DistingStateSynchronized>()
        .firstWhere(
          (s) =>
              s.slots.last.algorithm.guid == 'delm' &&
              s.slots.last.parameters.any((p) => p.name == 'Feedback'),
        );
    await cubit.onAlgorithmSelected(mono, [
      for (final spec in mono.specifications) spec.defaultValue,
    ]);
    expect((await added).slots.length, state.slots.length + 1);
  });
}
