import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _MetadataDao extends Mock implements MetadataDao {}

class _Cubit extends DistingCubit {
  _Cubit(super.database, MidiCommand midi) : super(midiCommand: midi);

  Future<void>? _closing;

  @override
  Future<void> close() => _closing ??= super.close();

  @override
  Future<void> checkForFirmwareUpdate() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(Uint8List(0)));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('reads 32 slots in order on a paced, responsive MIDI wire', () {
    _runRead((time, wire, cubit, states) {
      time.elapse(const Duration(minutes: 3));
      expect(
        states.whereType<DistingStateConnected>().last.syncStatus,
        isNot(contains('timed out')),
        reason:
            'Completed ${wire.valueSlots.length} slot value reads; '
            '${wire.pending} is the exchange in flight at three minutes',
      );
      time.elapse(const Duration(minutes: 2));

      final state = cubit.state;
      expect(state, isA<DistingStateSynchronized>());
      _expectPreset(state as DistingStateSynchronized, wire);
      expect(
        states
            .whereType<DistingStateConnected>()
            .map((state) => state.syncStatus)
            .where((status) => status?.startsWith('Loading slot ') ?? false),
        [for (var i = 1; i <= 32; i++) 'Loading slot $i of 32...'],
      );
      expect(wire.valueSlots, List.generate(32, (index) => index));
      expect(wire.packetCount(0x7A), 0);
    });
  });

  test('an explicit zero slot count completes an empty preset', () {
    _runRead(
      (time, wire, cubit, _) {
        time.elapse(const Duration(seconds: 2));
        _expectPreset(cubit.state as DistingStateSynchronized, wire);
        expect(wire.valueSlots, isEmpty);
      },
      slotCount: 0,
      parametersPerSlot: 0,
    );
  });

  test('reads an ordinary preset and refreshes it on older firmware', () {
    _runRead(
      (time, wire, cubit, _) {
        time.elapse(const Duration(seconds: 2));
        _expectPreset(cubit.state as DistingStateSynchronized, wire);
        wire.valueOffset = 7;
        unawaited(cubit.refresh());
        time.elapse(const Duration(seconds: 2));
        final state = cubit.state as DistingStateSynchronized;
        _expectPreset(state, wire);
        expect(wire.packetCount(0x57), 0);
        expect(wire.packetCount(0x59), 0);
      },
      slotCount: 3,
      parametersPerSlot: 6,
      firmware: '1.15.0',
    );
  });

  test('1.15 reads three slots with an ordinary Add/Replace enum', () {
    _runRead(
      (time, wire, cubit, _) {
        time.elapse(const Duration(seconds: 5));
        expect(cubit.state, isA<DistingStateSynchronized>());
        final state = cubit.state as DistingStateSynchronized;
        _expectPreset(state, wire);
        expect(wire.valueSlots, [0, 1, 2]);
        expect(wire.packetCount(0x55), 0);
        expect(wire.packetCount(0x45), 0);
        for (final slot in state.slots) {
          expect(slot.parameters.first.isOutputMode, isFalse);
          expect(slot.outputModeMap, isEmpty);
        }
        verifyNever(() => wire.midi.disconnectDevice(wire.device));
      },
      slotCount: 3,
      parametersPerSlot: 6,
      firmware: '1.15.0',
      enumLabels: ['Add', 'Replace'],
    );
  });

  test('flagged output modes retain their device routing metadata', () {
    _runRead(
      (time, wire, cubit, _) {
        time.elapse(const Duration(seconds: 5));
        final state = cubit.state as DistingStateSynchronized;
        _expectPreset(state, wire);
        expect(wire.packetCount(0x55), 3);
        expect(wire.packetCount(0x45), 3);
        for (final slot in state.slots) {
          expect(slot.parameters.first.isOutputMode, isTrue);
          expect(slot.outputModeMap, {
            0: [2],
          });
          expect(cubit.getOutputModeUsage(slot.algorithm.algorithmIndex, 0), [
            2,
          ]);
        }
      },
      slotCount: 3,
      parametersPerSlot: 6,
      enumLabels: ['Add', 'Replace'],
      outputMode: true,
    );
  });

  test('watchdog expiry stops the active slot and allows reconnect', () async {
    final settings = SettingsService();
    await settings.init();
    await settings.setRequestTimeout(1000);
    addTearDown(
      () => settings.setRequestTimeout(SettingsService.defaultRequestTimeout),
    );

    _runRead(
      (time, wire, cubit, states) {
        wire.dropAlternatingInfo = true;
        const tick = Duration(milliseconds: 10);
        for (
          var i = 0;
          i < 2000 &&
              !(cubit.state is DistingStateConnected &&
                  (cubit.state as DistingStateConnected).syncStatus ==
                      'Loading slot 1 of 3...');
          i++
        ) {
          time.elapse(tick);
        }
        expect(
          (cubit.state as DistingStateConnected).syncStatus,
          'Loading slot 1 of 3...',
        );
        time.elapse(const Duration(minutes: 3) - tick);
        expect(
          (cubit.state as DistingStateConnected).syncStatus,
          'Loading slot 1 of 3...',
        );
        time.elapse(tick);
        expect(
          (cubit.state as DistingStateConnected).syncStatus,
          contains('Synchronization timed out'),
        );
        expect(wire.valueSlots, [0, 1]);
        final sentAtExpiry = wire.requests.length;
        final last = wire.requests.last;
        expect((last.command, last.slot), (0x43, 1));
        expect(last.param, inInclusiveRange(1, 183));
        expect(last.param.isOdd, isTrue);
        expect(
          wire.requests.where((request) => request == last).length,
          greaterThan(1),
        );
        final cachedAtExpiry = cubit.getSlotOutputModeUsage(0);
        wire.resumeParameterInfo();
        time.elapse(const Duration(seconds: 30));
        final afterExpiry = wire.requests.skip(sentAtExpiry).toList();
        final batchEnd = last.param - last.param % 4 + 4;
        final alreadySubmitted = [
          for (var p = last.param + 1; p < batchEnd; p++)
            (id: last.id, command: 0x43, slot: 1, param: p),
        ];
        expect(
          afterExpiry.take(alreadySubmitted.length),
          alreadySubmitted,
          reason: 'Only the queued remainder of the active batch may drain',
        );
        expect(
          afterExpiry.length,
          alreadySubmitted.length,
          reason:
              'Unexpected new traffic beginning ${afterExpiry.skip(alreadySubmitted.length).take(4).toList()}',
        );
        expect(states.whereType<DistingStateSynchronized>(), isEmpty);
        expect(cachedAtExpiry, isNull);
        expect(cubit.pendingParameterRetryCount, 0);
        expect(cubit.getSlotOutputModeUsage(0), isNull);
        expect(cubit.getSlotOutputModeUsage(1), isNull);

        String? livePresetName;
        unawaited(
          cubit.requireDisting().requestPresetName().then(
            (name) => livePresetName = name,
          ),
        );
        time.elapse(const Duration(seconds: 1));
        expect(livePresetName, 'Wire test preset');

        wire.valueOffset = 7;
        wire.relatedOutput = 3;
        final reconnectStart = wire.requests.length;
        unawaited(cubit.connectToDevices(wire.device, wire.device, 4));
        time.elapse(const Duration(seconds: 40));
        _expectPreset(cubit.state as DistingStateSynchronized, wire);
        expect(cubit.getOutputModeUsage(1, 0), [3]);
        expect(wire.valueSlots, [0, 1, 0, 1, 2]);
        expect(
          wire.requests
              .skip(reconnectStart)
              .map((request) => request.id)
              .toSet(),
          {4},
        );
        final reconnectInfo = wire.requests
            .skip(reconnectStart)
            .where((request) => request.command == 0x43);
        expect(
          reconnectInfo.length,
          3 * 184,
          reason: 'No abandoned retry ran after reconnect',
        );
      },
      slotCount: 3,
      outputMode: true,
    );
  });

  for (final close in [false, true]) {
    test('${close ? 'close' : 'cancel'} stops active preset reads', () {
      _runRead(
        (time, wire, cubit, states) {
          wire.dropAlternatingInfo = true;
          time.elapse(const Duration(seconds: 15));
          expect(
            (cubit.state as DistingStateConnected).syncStatus,
            'Loading slot 1 of 3...',
          );
          expect(wire.valueSlots, [0, 1]);
          final last = wire.requests.last;
          expect((last.command, last.slot), (0x43, 1));
          final stopped = wire.requests.length;
          if (close) {
            unawaited(cubit.close());
          } else {
            unawaited(cubit.cancelSync());
          }
          time.flushMicrotasks();
          wire.resumeParameterInfo();
          time.elapse(const Duration(minutes: 4));
          final afterStop = wire.requests.skip(stopped).toList();
          final batchEnd = last.param - last.param % 4 + 4;
          final admitted = [
            if (close)
              for (var p = last.param + 1; p < batchEnd; p++)
                (id: last.id, command: 0x43, slot: 1, param: p),
          ];
          expect(afterStop, admitted.take(afterStop.length));
          expect(states.whereType<DistingStateSynchronized>(), isEmpty);
          expect(cubit.getSlotOutputModeUsage(0), isNull);
          expect(cubit.getSlotOutputModeUsage(1), isNull);
          if (!close) {
            unawaited(cubit.connectToDevices(wire.device, wire.device, 3));
            time.elapse(const Duration(seconds: 40));
            _expectPreset(cubit.state as DistingStateSynchronized, wire);
            expect(wire.valueSlots, [0, 1, 0, 1, 2]);
          }
        },
        slotCount: 3,
        outputMode: true,
      );
    });
  }

  test('missing optional mapping is retried after the preset commits', () {
    _runRead(
      (time, wire, cubit, _) {
        wire.dropMapping = true;
        time.elapse(const Duration(seconds: 1));
        final initial = cubit.state as DistingStateSynchronized;
        expect(initial.slots.single.mappings[1].parameterNumber, -1);
        expect(
          wire.requests.where((r) => r.command == 0x4B && r.param == 1).length,
          2,
        );

        wire.dropMapping = false;
        time.elapse(const Duration(seconds: 4));
        final updated = cubit.state as DistingStateSynchronized;
        expect(updated.slots.single.mappings[1].parameterNumber, 1);
        expect(
          wire.requests.where((r) => r.command == 0x4B && r.param == 1).length,
          3,
        );
        _expectPreset(updated, wire);
      },
      slotCount: 1,
      parametersPerSlot: 6,
    );
  });

  test('32 light slots complete even when an optional reply is absent', () {
    _runRead(
      (time, wire, cubit, _) {
        time.elapse(const Duration(seconds: 15));
        _expectPreset(cubit.state as DistingStateSynchronized, wire);
        expect(wire.packetCount(0x50), 1);
        expect(wire.valueSlots, List.generate(32, (index) => index));
      },
      parametersPerSlot: 6,
      fault: _Fault.missingString,
    );
  });

  for (final fault in [
    _Fault.missingCount,
    _Fault.missingIdentity,
    _Fault.shortValues,
  ]) {
    test('${fault.name} cannot complete the 32-slot sync', () {
      _runRead(
        (time, wire, cubit, states) {
          time.elapse(const Duration(seconds: 30));
          expect(cubit.state is DistingStateSynchronized, isFalse);
          expect(states.whereType<DistingStateSynchronized>().length, 0);
          final expectedReads = switch (fault) {
            _Fault.missingCount => 0,
            _Fault.missingIdentity => 23,
            _Fault.shortValues => 24,
            _Fault.missingString => throw StateError('Not a required reply'),
          };
          expect(
            wire.valueSlots,
            List.generate(expectedReads, (index) => index),
          );
        },
        parametersPerSlot: 6,
        fault: fault,
      );
    });
  }
}

void _expectPreset(DistingStateSynchronized state, _PresetWire wire) {
  expect(state.loading, isFalse);
  expect(state.presetName, 'Wire test preset');
  expect(
    state.slots.map((slot) => slot.algorithm.algorithmIndex),
    List.generate(wire.slotCount, (index) => index),
  );
  for (final slot in state.slots) {
    final index = slot.algorithm.algorithmIndex;
    expect(slot.algorithm.guid, wire.guid(index));
    expect(slot.algorithm.name, 'Voice ${index + 1}');
    expect(slot.values.map((value) => value.value), [
      for (var param = 0; param < wire.parametersPerSlot; param++)
        wire.value(index, param),
    ]);
    expect(
      slot.parameters.map((info) => info.parameterNumber),
      List.generate(wire.parametersPerSlot, (index) => index),
    );
    expect(slot.mappings.last.algorithmIndex, index);
    expect(slot.mappings.last.packedMappingData.midiCC, index);
    expect(slot.enums.first.values, wire.enumLabels);
  }
}

void _runRead(
  void Function(FakeAsync, _PresetWire, _Cubit, List<DistingState>) check, {
  int slotCount = 32,
  int parametersPerSlot = 184,
  String firmware = '1.21.0beta',
  _Fault? fault,
  List<String> enumLabels = const ['Off', 'On'],
  bool outputMode = false,
}) {
  fakeAsync((time) {
    final wire = _PresetWire(
      slotCount: slotCount,
      parametersPerSlot: parametersPerSlot,
      firmware: firmware,
      fault: fault,
      enumLabels: enumLabels,
      outputMode: outputMode,
    );
    final database = _Database();
    final metadata = _MetadataDao();
    when(() => database.metadataDao).thenReturn(metadata);
    when(() => metadata.hasCachedAlgorithms()).thenAnswer((_) async => false);
    final cubit = _Cubit(database, wire.midi);
    final states = <DistingState>[];
    final subscription = cubit.stream.listen(states.add);
    try {
      unawaited(cubit.connectToDevices(wire.device, wire.device, 3));
      check(time, wire, cubit, states);
    } finally {
      unawaited(subscription.cancel());
      unawaited(cubit.close());
      time.flushMicrotasks();
      unawaited(wire.incoming.close());
      time.flushMicrotasks();
    }
  });
}

enum _Fault { missingCount, missingIdentity, shortValues, missingString }

class _PresetWire {
  _PresetWire({
    required this.slotCount,
    required this.parametersPerSlot,
    required this.firmware,
    required this.fault,
    required this.enumLabels,
    required this.outputMode,
  }) {
    when(() => midi.devices).thenAnswer((_) async => [device]);
    when(() => midi.connectToDevice(device)).thenAnswer((_) async {});
    when(() => midi.onMidiPacketReceived).thenAnswer((_) => incoming.stream);
    when(() => midi.sendData(any(), deviceId: any(named: 'deviceId')))
        .thenAnswer(
          (invocation) =>
              _reply(invocation.positionalArguments.single as Uint8List),
        );
  }

  final int slotCount;
  final int parametersPerSlot;
  final String firmware;
  final _Fault? fault;
  final List<String> enumLabels;
  final bool outputMode;
  static const faultSlot = 23;
  final midi = MockMidiCommand();
  final device = MidiDevice('fake-nt', 'Test NT', MidiDeviceType.serial, true);
  final incoming = StreamController<MidiPacket>.broadcast();
  final valueSlots = <int>[];
  final requests = <({int id, int command, int slot, int param})>[];
  bool dropAlternatingInfo = false;
  bool dropMapping = false;
  Uint8List? _heldInfo;
  int relatedOutput = 2;
  final _packetCounts = <int, int>{};
  String? pending;
  int valueOffset = 0;

  int packetCount(int command) => _packetCounts[command] ?? 0;
  int value(int slot, int parameter) =>
      parameter == 0 ? slot % 2 : 200 * slot + parameter + valueOffset;
  String guid(int slot) => 'p${slot.toString().padLeft(3, '0')}';

  void resumeParameterInfo() {
    dropAlternatingInfo = false;
    final reply = _heldInfo!;
    _heldInfo = null;
    incoming.add(MidiPacket(reply, 0, device));
  }

  void _reply(Uint8List request) {
    final command = request[6];
    final slot = request[7];
    final param = request.length >= 12 ? decode16(request, 8) : 0;
    requests.add((id: request[5], command: command, slot: slot, param: param));
    _packetCounts.update(command, (count) => count + 1, ifAbsent: () => 1);
    pending = '0x${command.toRadixString(16)} slot index $slot param $param';
    final modern = firmware != '1.15.0';
    final valueCount = fault == _Fault.shortValues && slot == faultSlot
        ? parametersPerSlot - 1
        : parametersPerSlot;
    final payload = switch (command) {
      0x04 => null,
      0x22 => [...firmware.codeUnits, 0],
      0x30 => [0, 0, 0],
      0x40 when fault == _Fault.missingIdentity && slot == faultSlot => null,
      0x40 => [
        slot,
        ...guid(slot).codeUnits,
        ...'Voice ${slot + 1}'.codeUnits,
        0,
        if (modern) ...[1, 0, 0, 0, 0, 0],
      ],
      0x41 => [...'Wire test preset'.codeUnits, 0],
      0x42 => [slot, ...encode16(parametersPerSlot)],
      0x43 => [
        slot,
        ...encode16(param),
        ...encode16(0),
        ...encode16(param == 0 ? 1 : 8191),
        ...encode16(0),
        if (param == 1 && fault == _Fault.missingString && slot == faultSlot)
          18
        else
          param == 0 ? 1 : 0,
        ...'Voice parameter $param'.codeUnits,
        0,
        if (modern) outputMode && param == 0 ? 0x20 : 0,
      ],
      0x44 => [
        slot,
        for (var p = 0; p < valueCount; p++) ...encode16(value(slot, p)),
      ],
      0x45 => [slot, ...encode16(param), ...encode16(value(slot, param))],
      0x48 => [2, 0, ...'enum'.codeUnits, 0],
      0x49 => [
        slot,
        ...encode16(param),
        enumLabels.length,
        for (final label in enumLabels) ...[...label.codeUnits, 0],
      ],
      0x4B when dropMapping && slot == 0 && param == 1 => null,
      0x4B => [
        slot,
        ...encode16(param),
        modern ? 8 : 4,
        ...List<int>.filled(7, 0),
        slot,
        1,
        ...List<int>.filled(16, 0),
      ],
      0x50 => null,
      0x52 => [
        slot,
        (parametersPerSlot + 31) ~/ 32,
        for (var start = 0; start < parametersPerSlot; start += 32) ...[
          ...'Voice page ${start ~/ 32 + 1}'.codeUnits,
          0,
          (parametersPerSlot - start).clamp(0, 32),
          for (var p = start; p < start + 32 && p < parametersPerSlot; p++) ...[
            p >> 7,
            p & 0x7F,
          ],
        ],
      ],
      0x55 => [slot, ...encode16(param), 1, ...encode16(relatedOutput)],
      0x57 => [1, slot, 0],
      0x59 => [0, 1, 0],
      0x60 when fault == _Fault.missingCount => null,
      0x60 => [
        slotCount,
        if (modern) ...[12, 8, 28],
      ],
      _ => throw StateError('Unexpected wire command $pending'),
    };
    if (payload == null) return;
    final reply = Uint8List.fromList([
      ...request.take(6),
      command == 0x22 ? 0x32 : command,
      ...payload,
      0xF7,
    ]);
    if (dropAlternatingInfo && command == 0x43 && slot == 1 && param.isOdd) {
      _heldInfo = reply;
      return;
    }
    // A MIDI serial byte occupies 10 bits at 31.25 kbit/s.
    final roundTrip = Duration(
      microseconds: (request.length + reply.length) * 320,
      milliseconds: dropAlternatingInfo && command == 0x43 && slot == 1
          ? 200
          : 0,
    );
    Timer(roundTrip, () {
      if (command == 0x44) valueSlots.add(slot);
      pending = null;
      incoming.add(MidiPacket(reply, 0, device));
    });
  }
}
