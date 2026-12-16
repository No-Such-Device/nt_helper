import 'package:nt_helper/core/routing/models/port.dart';

import 'dart:async';

import 'package:fake_async/fake_async.dart';

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/cubit/routing_editor_cubit.dart';
import 'package:nt_helper/cubit/routing_editor_state.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/domain/disting_request_control.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/module_settings.dart';
import 'package:nt_helper/mcp/tools/algorithm_tools.dart';
import 'package:nt_helper/services/disting_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/cv_routing_fixture.dart';
import '../test_helpers/ntx8cv_routing_fixture.dart';
import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

class _Live extends Mock
    implements IDistingMidiManager, ModuleSettingsTransport {}

class _Controller extends Mock implements DistingController {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(Uint8List(0));
    registerFallbackValue(DistingRequestCancellation());
    registerFallbackValue(const ModuleSettingValue(0));
  });
  late DistingCubit disting;
  late RoutingEditorCubit routing;
  late _Live live;
  late ModuleSettingsState settings;
  late Map<int, ModuleSettingValue> values;
  final source = cvSlot(0, outputs: [21, 22, 29]);
  DistingState snapshot({
    bool offline = false,
    bool demo = false,
    String firmware = '1.20.0beta',
  }) => DistingState.synchronized(
    disting: live,
    distingVersion: firmware,
    firmwareVersion: FirmwareVersion(firmware),
    presetName: 'NTX fixture',
    algorithms: const [],
    slots: [source],
    unitStrings: const [],
    offline: offline,
    demo: demo,
  );
  Future<void> settled() async {
    if (routing.state is RoutingEditorStateLoaded &&
        (routing.state as RoutingEditorStateLoaded).ntx8cvRouting?.available ==
            true) {
      return;
    }
    await routing.stream.firstWhere(
      (s) =>
          s is RoutingEditorStateLoaded && s.ntx8cvRouting?.available == true,
    );
  }

  Future<RoutingEditorStateLoaded> showingFirstBus(int bus) => routing.stream
      .where((s) => s is RoutingEditorStateLoaded)
      .cast<RoutingEditorStateLoaded>()
      .firstWhere(
        (s) =>
            s.ntx8cvRouting?.available == true &&
            s.ntx8cvOutputs.firstOrNull?.busValue == bus,
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    live = _Live();
    settings = ntxSettings();
    values = {
      for (final entry in settings.settings.entries)
        entry.key: entry.value.observed,
    };
    when(() => live.discoverModuleSettings(any()))
        .thenAnswer((_) async => settings.tree!);
    when(() => live.requestModuleSettingInfo(any(), any())).thenAnswer(
      (i) async => settings.settings[i.positionalArguments[0]]!.info,
    );
    when(() => live.requestModuleSettingValue(any(), any()))
        .thenAnswer((i) async => values[i.positionalArguments[0]]!);
    when(() => live.writeModuleSetting(any(), any(), any()))
        .thenAnswer((i) async {
          values[i.positionalArguments[0] as int] =
              i.positionalArguments[1] as ModuleSettingValue;
          return i.positionalArguments[1] as ModuleSettingValue;
        });
    final db = _Database();
    final metadata = _Metadata();
    when(() => db.metadataDao).thenReturn(metadata);
    when(() => metadata.hasCachedAlgorithms()).thenAnswer((_) async => false);
    disting = DistingCubit(
      db,
      midiCommand: MockMidiCommand(),
      isWindowsOverride: true,
    );
    disting.emit(snapshot());
    routing = RoutingEditorCubit(disting);
    routing.ensureNtx8cvRoutingLoaded();
  });
  tearDown(() async {
    if (!routing.isClosed) await routing.close();
    if (!disting.isClosed) await disting.close();
  });

  test(
    'constructing a cached/hidden editor does not perform discovery',
    () async {
      await routing.close();
      routing = RoutingEditorCubit(disting);
      await Future<void>.value();
      verifyNever(() => live.discoverModuleSettings(any()));
      routing.ensureNtx8cvRoutingLoaded();
      await settled();
      verify(() => live.discoverModuleSettings(any())).called(1);
    },
  );

  test('single/Add-only NTX writers retain move capability; shared Replace blocks before writes', () async {
    await settled();
    for (final modes in [
      <OutputMode>[],
      [OutputMode.add],
    ]) {
      final state = disting.state as DistingStateSynchronized;
      disting.emit(
        state.copyWith(
          slots: [
            cvSlot(0, outputs: [21], modes: modes),
            cvSlot(1, outputs: [21], modes: modes),
          ],
        ),
      );
      expect(disting.ensureCvRoutingOrderChangeSafe, returnsNormally);
    }
    final state = disting.state as DistingStateSynchronized;
    disting.emit(
      state.copyWith(
        slots: [
          cvSlot(0, outputs: [21], modes: [OutputMode.replace]),
          cvSlot(1, outputs: [21], modes: [OutputMode.add]),
        ],
      ),
    );
    clearInteractions(live);
    expect(disting.ensureCvRoutingOrderChangeSafe, throwsStateError);
    await expectLater(disting.moveAlgorithmUp(1), throwsStateError);
    verifyZeroInteractions(live);
  });

  for (final up in [true, false]) {
    test(
      'unrelated ${up ? 'up' : 'down'} move preserves NTX writer order across no-I/O slots',
      () async {
        await settled();
        final state = disting.state as DistingStateSynchronized;
        final slots = [
          cvSlot(0, outputs: [21], modes: [OutputMode.replace]),
          cvSlot(1, outputs: [21], modes: [OutputMode.add]),
          cvSlot(2),
          cvSlot(3),
        ];
        disting.emit(state.copyWith(slots: slots));
        when(() => live.requestMoveAlgorithmUp(any())).thenAnswer((_) async {});
        when(() => live.requestMoveAlgorithmDown(any()))
            .thenAnswer((_) async {});
        clearInteractions(live);
        fakeAsync((clock) {
          int? result;
          final operation = up
              ? disting.moveAlgorithmUp(3)
              : disting.moveAlgorithmDown(2);
          unawaited(operation.then((value) => result = value));
          clock.flushMicrotasks();
          expect(result, up ? 2 : 3);
          final moved = (disting.state as DistingStateSynchronized).slots;
          expect(moved.map((s) => s.algorithm.guid), [
            slots[0].algorithm.guid,
            slots[1].algorithm.guid,
            slots[3].algorithm.guid,
            slots[2].algorithm.guid,
          ]);
          if (up) {
            verify(() => live.requestMoveAlgorithmUp(3)).called(1);
          } else {
            verify(() => live.requestMoveAlgorithmDown(2)).called(1);
          }
          disting.emit(const DistingState.initial());
          clock.elapse(const Duration(seconds: 2));
          clock.flushMicrotasks();
        });
      },
    );
  }

  test(
    'move guards compare the actual writer and reader permutation',
    () async {
      await settled();
      final state = disting.state as DistingStateSynchronized;
      disting.emit(
        state.copyWith(
          slots: [
            cvSlot(0, outputs: [21], modes: [OutputMode.replace]),
            cvSlot(1),
            cvSlot(2, outputs: [21], modes: [OutputMode.add]),
            cvSlot(3),
          ],
        ),
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 3, toSlot: 2),
        returnsNormally,
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 1, toSlot: 0),
        returnsNormally,
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 2, toSlot: 0),
        throwsStateError,
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 0, toSlot: 2),
        throwsStateError,
      );
      disting.emit(
        state.copyWith(
          slots: [
            cvSlot(0, outputs: [21], modes: [OutputMode.replace]),
            cvSlot(1, outputs: [21], modes: [OutputMode.add]),
            cvSlot(2, outputs: [21], modes: [OutputMode.add]),
          ],
        ),
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 2, toSlot: 1),
        returnsNormally,
      );
      disting.emit(
        state.copyWith(
          slots: [
            cvSlot(0, outputs: [21]),
            cvSlot(1),
            cvSlot(2, inputs: [21]),
            cvSlot(3),
          ],
        ),
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 3, toSlot: 2),
        returnsNormally,
      );
      expect(
        () => disting.ensureCvRoutingOrderChangeSafe(fromSlot: 0, toSlot: 2),
        throwsStateError,
      );
    },
  );

  test('reconnect discards known settings and marks initial or failed discovery unresolved', () async {
    await settled();
    final old = disting.moduleSettingsState.connectionId;
    disting.emit(const DistingState.initial());
    final pending = Completer<ModuleSettingsTree>();
    when(() => live.discoverModuleSettings(any()))
        .thenAnswer((_) => pending.future);
    disting.emit(snapshot());
    expect(disting.ntx8cvRouting!.mode, isNull);
    expect(disting.ntx8cvRouting!.available, isFalse);
    expect(disting.moduleSettingsState.connectionId, isNot(old));
    await disting.moduleSettingsStream.firstWhere((s) => s.busy);
    expect(
      disting.ntx8cvRouting!.protectedBuses(
        (disting.state as DistingStateSynchronized).deviceIoProfile,
      ),
      hasLength(8),
    );
    pending.completeError(StateError('This earlier beta did not reply'));
    await disting.moduleSettingsStream.firstWhere(
      (s) => !s.busy && s.actionUncertain,
    );
    expect(disting.ntx8cvRouting!.mode, isNull);
    expect(
      disting.ntx8cvRouting!
          .ports((disting.state as DistingStateSynchronized).deviceIoProfile)
          .any((p) => p.isActive),
      isFalse,
    );
  });

  test('routing demand loads once; cached API reuses settings without hardware I/O', () async {
    await settled();
    final loaded = routing.state as RoutingEditorStateLoaded;
    expect(loaded.ntx8cvOutputs, hasLength(8));
    expect(
      loaded.connections.where(
        (c) => c.destinationPortId.startsWith('ntx8cv_'),
      ),
      hasLength(2),
    );
    expect(loaded.auxBusUsage[21]!.destNames, contains('NTX-8CV 1'));
    verify(() => live.discoverModuleSettings(any())).called(1);
    clearInteractions(live);
    final controller = _Controller();
    final result = jsonDecode(
      await MCPAlgorithmTools(controller, disting).getCurrentRoutingState({}),
    ) as List;
    expect(result.single['ntx8cv_outputs'].map((v) => v['jack']), [1, 2]);
    expect(
      result.single['ntx8cv_outputs'].first['scope'],
      'first_channel_group',
    );
    verifyZeroInteractions(live);
    verifyZeroInteractions(controller);
    final reopened = RoutingEditorCubit(disting);
    reopened.ensureNtx8cvRoutingLoaded();
    await Future<void>.value();
    expect(
      (reopened.state as RoutingEditorStateLoaded).ntx8cvOutputs,
      hasLength(8),
    );
    verifyNever(() => live.discoverModuleSettings(any()));
    await reopened.close();
  });

  test(
    'mask-only readback updates routes without slot changes; drafts do not',
    () async {
      await settled();
      final before = routing.state as RoutingEditorStateLoaded;
      routing.updateNodePosition('ntx8cv_outputs', 3400, 2800);
      disting.editModuleSetting(130, ModuleSettingValue(BigInt.one));
      await Future<void>.value();
      expect(
        (routing.state as RoutingEditorStateLoaded).ntx8cvRouting,
        before.ntx8cvRouting,
      );
      await disting.applyModuleSettingsGroup(19);
      await Future<void>.value();
      final after = routing.state as RoutingEditorStateLoaded;
      expect(
        after.ntx8cvOutputs
            .where((p) => p.isActive)
            .map((p) => p.hardwareIndex),
        [1],
      );
      expect(
        after.connections.where(
          (c) => c.destinationPortId.startsWith('ntx8cv_'),
        ),
        hasLength(1),
      );
      expect(after.nodePositions['ntx8cv_outputs']!.x, 3400);
    },
  );

  test('a sparse 17–24 readback updates cables, AUX usage and cached routing without writes', () async {
    await settled();
    final state = disting.state as DistingStateSynchronized;
    disting.emit(
      state.copyWith(
        slots: [
          cvSlot(0, outputs: [21, 37, 38, 44]),
        ],
      ),
    );
    values[130] = ModuleSettingValue(BigInt.from(0x81) << 16);
    final updated = showingFirstBus(37);
    await disting.loadModuleSettings(force: true);
    final loaded = await updated;
    expect(
      loaded.connections
          .where((edge) => edge.destinationPortId.startsWith('ntx8cv_'))
          .map((edge) => (edge.destinationPortId, edge.busNumber)),
      [('ntx8cv_out_17', 37), ('ntx8cv_out_24', 44)],
    );
    expect(loaded.auxBusUsage[21]!.destNames, isEmpty);
    expect(loaded.auxBusUsage[37]!.destNames, contains('NTX-8CV 17'));
    expect(loaded.auxBusUsage[38]!.destNames, isEmpty);
    expect(loaded.auxBusUsage[44]!.destNames, contains('NTX-8CV 24'));
    verifyNever(() => live.writeModuleSetting(any(), any(), any()));
    clearInteractions(live);
    expect(await routing.moveAuxBus(37, 29), -1);
    expect(await routing.moveAuxBus(21, 44), -1);
    final result = jsonDecode(
      await MCPAlgorithmTools(
        _Controller(),
        disting,
      ).getCurrentRoutingState({}),
    ) as List;
    final taps = result.single['ntx8cv_outputs'] as List;
    expect(taps.map((tap) => tap['jack']), [1, 8]);
    expect(taps.map((tap) => tap['bus_name']), ['Aux 17', 'Aux 24']);
    expect(taps.map((tap) => tap['channel']), [17, 24]);
    expect(taps.first['scope'], 'enabled_channels');
    expect(taps.first['channel_group'], '17–24');
    expect(taps.first['hardware_presence'], 'not_detected');
    verifyZeroInteractions(live);
  });

  test('simultaneous NTX taps retain unique channels through refresh and reconnect', () async {
    await settled();
    final state = disting.state as DistingStateSynchronized;
    disting.emit(
      state.copyWith(
        slots: [
          cvSlot(0, outputs: [21, 22, 37, 44, 20]),
        ],
      ),
    );
    values[130] = ModuleSettingValue(
      BigInt.from(0x810001) | (BigInt.one << 63),
    );
    await disting.loadModuleSettings(force: true);
    await settled();
    final loaded = routing.state as RoutingEditorStateLoaded;
    expect(loaded.ntx8cvOutputs.map((p) => p.busValue), [21, 37, 44, 20]);
    final edges = loaded.connections.where(
      (c) => c.destinationPortId.startsWith('ntx8cv_'),
    );
    expect(edges.map((c) => c.destinationPortId), [
      'ntx8cv_out_1',
      'ntx8cv_out_17',
      'ntx8cv_out_24',
      'ntx8cv_out_64',
    ]);
    expect(edges.map((c) => c.id).toSet(), hasLength(4));
    expect(loaded.auxBusUsage.containsKey(20), isFalse);
    expect(loaded.auxBusUsage[21]!.destNames, contains('NTX-8CV 1'));
    expect(loaded.auxBusUsage[37]!.destNames, contains('NTX-8CV 17'));
    verifyNever(() => live.writeModuleSetting(any(), any(), any()));
    clearInteractions(live);
    final result = jsonDecode(
      await MCPAlgorithmTools(
        _Controller(),
        disting,
      ).getCurrentRoutingState({}),
    ) as List;
    final taps = result.single['ntx8cv_outputs'] as List;
    expect(taps.map((tap) => tap['channel']), [1, 17, 24, 64]);
    expect(taps.map((tap) => tap['channel_group']), [
      '1–8',
      '17–24',
      '17–24',
      '57–64',
    ]);
    expect(taps.map((tap) => tap['jack']), [1, 1, 8, 8]);
    for (final bus in [21, 37, 44]) {
      expect(await routing.moveAuxBus(bus, 29), -1);
    }
    expect(disting.moduleSettingsState.changedOnModule, isFalse);
    final reopened = RoutingEditorCubit(disting);
    expect(
      (reopened.state as RoutingEditorStateLoaded).ntx8cvOutputs,
      loaded.ntx8cvOutputs,
    );
    await reopened.close();
    verifyZeroInteractions(live);
    values[130] = ModuleSettingValue(BigInt.one << 16);
    final refreshed = showingFirstBus(37);
    await disting.loadModuleSettings(force: true);
    expect((await refreshed).ntx8cvOutputs.single.id, 'ntx8cv_out_17');
    disting.emit(const DistingState.initial());
    values[130] = ModuleSettingValue(BigInt.one);
    final reconnected = showingFirstBus(21);
    disting.emit(snapshot());
    expect((await reconnected).ntx8cvOutputs.single.id, 'ntx8cv_out_1');
    verifyNever(() => live.writeModuleSetting(any(), any(), any()));
  });

  test('read-only taps reject deletion and allocation/move cannot reuse external buses', () async {
    await settled();
    final loaded = routing.state as RoutingEditorStateLoaded;
    final edge = loaded.connections.firstWhere(
      (c) => c.destinationPortId.startsWith('ntx8cv_'),
    );
    expect(
      routing.deletionBlockReasonForConnection(edge),
      contains('read only'),
    );
    clearInteractions(live);
    await routing.deleteConnection(edge.id);
    expect(await routing.moveAuxBus(21, 30), -1);
    expect(await routing.moveAuxBus(29, 22), -1);
    verifyZeroInteractions(live);
  });

  test(
    'offline/demo and older firmware do not fetch or retain authoritative taps',
    () async {
      await settled();
      for (final state in [
        snapshot(offline: true),
        snapshot(demo: true),
        snapshot(firmware: '1.19'),
      ]) {
        clearInteractions(live);
        disting.emit(state);
        await Future<void>.value();
        await Future<void>.value();
        expect(
          (routing.state as RoutingEditorStateLoaded).ntx8cvOutputs,
          isEmpty,
        );
        verifyNever(() => live.discoverModuleSettings(any()));
      }
    },
  );

  test(
    'failed discovery is bounded and retried only by explicit refresh',
    () async {
      await settled();
      await routing.close();
      disting.emit(const DistingState.initial());
      final completion = Completer<ModuleSettingsTree>();
      when(() => live.discoverModuleSettings(any()))
          .thenAnswer((_) => completion.future);
      clearInteractions(live);
      disting.emit(snapshot());
      routing = RoutingEditorCubit(disting);
      routing.ensureNtx8cvRoutingLoaded();
      await Future<void>.value();
      completion.completeError(StateError('not supported in this beta'));
      await disting.moduleSettingsStream.firstWhere(
        (s) => s.actionUncertain && !s.busy,
      );
      await Future<void>.value();
      expect(
        (routing.state as RoutingEditorStateLoaded).ntx8cvOutputs,
        isEmpty,
      );
      verify(() => live.discoverModuleSettings(any())).called(1);
      final reopened = RoutingEditorCubit(disting);
      reopened.ensureNtx8cvRoutingLoaded();
      await Future<void>.value();
      verifyNever(() => live.discoverModuleSettings(any()));
      await reopened.close();
    },
  );
}
