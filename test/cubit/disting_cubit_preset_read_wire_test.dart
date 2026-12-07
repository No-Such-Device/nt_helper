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
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _MetadataDao extends Mock implements MetadataDao {}

class _Cubit extends DistingCubit {
  _Cubit(super.database, MidiCommand midi) : super(midiCommand: midi);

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
    expect(slot.enums.first.values, ['Off', 'On']);
  }
}

void _runRead(
  void Function(FakeAsync, _PresetWire, _Cubit, List<DistingState>) check, {
  int slotCount = 32,
  int parametersPerSlot = 184,
  String firmware = '1.21.0beta',
  _Fault? fault,
}) {
  fakeAsync((time) {
    final wire = _PresetWire(
      slotCount: slotCount,
      parametersPerSlot: parametersPerSlot,
      firmware: firmware,
      fault: fault,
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
  static const faultSlot = 23;
  final midi = MockMidiCommand();
  final device = MidiDevice('fake-nt', 'Test NT', MidiDeviceType.serial, true);
  final incoming = StreamController<MidiPacket>.broadcast();
  final valueSlots = <int>[];
  final _packetCounts = <int, int>{};
  String? pending;
  int valueOffset = 0;

  int packetCount(int command) => _packetCounts[command] ?? 0;
  int value(int slot, int parameter) =>
      parameter == 0 ? slot % 2 : 200 * slot + parameter + valueOffset;
  String guid(int slot) => 'p${slot.toString().padLeft(3, '0')}';

  void _reply(Uint8List request) {
    final command = request[6];
    final slot = request[7];
    final param = request.length >= 12 ? decode16(request, 8) : 0;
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
        0,
      ],
      0x44 => [
        slot,
        for (var p = 0; p < valueCount; p++) ...encode16(value(slot, p)),
      ],
      0x48 => [2, 0, ...'enum'.codeUnits, 0],
      0x49 => [
        slot,
        ...encode16(param),
        2,
        ...'Off'.codeUnits,
        0,
        ...'On'.codeUnits,
        0,
      ],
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
    // A MIDI serial byte occupies 10 bits at 31.25 kbit/s.
    final roundTrip = Duration(
      microseconds: (request.length + reply.length) * 320,
    );
    Timer(roundTrip, () {
      if (command == 0x44) valueSlots.add(slot);
      pending = null;
      incoming.add(MidiPacket(reply, 0, device));
    });
  }
}
