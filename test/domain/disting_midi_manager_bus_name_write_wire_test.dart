import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/mock_disting_midi_manager.dart';
import 'package:nt_helper/domain/offline_disting_midi_manager.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/memory_wire_harness.dart';

const int _sysExId = memoryWireSysExId;
const int _versionRequest = 0x22;
const int _presetData = 0x59;
const int _setPresetData = 0x5A;

const List<int> _header = [0xF0, 0x00, 0x21, 0x27, 0x6D, _sysExId];
const List<int> _directoryRequest = [..._header, 0x59, 0x00, 0xF7];
const List<int> _busNamesRequest = [..._header, 0x59, 0x01, 0xF7];

final List<String> _names = [
  for (var i = 1; i <= 12; i++) 'Input $i',
  for (var i = 1; i <= 8; i++) 'Output $i',
  for (var i = 1; i <= 44; i++) 'Aux $i',
];

void _inject(MemoryWireHarness harness, int command, List<int> payload) {
  harness.incoming.add(
    MidiPacket(
      Uint8List.fromList([..._header, command, ...payload, 0xF7]),
      0,
      harness.device,
    ),
  );
}

List<int> _busNamesPayload(List<String> names) => [
  1,
  1,
  names.length,
  for (final name in names) ...[...ascii.encode(name), 0],
];

Future<void> _learnVersion(MemoryWireHarness harness, String version) async {
  final future = harness.manager.requestVersionString();
  await harness.waitForCommandRequests(_versionRequest, 1);
  _inject(harness, 0x32, [...ascii.encode(version), 0x00]);
  await future;
}

/// Answers the directory and bus names reads that [start] begins.
Future<void> _readNames(
  MemoryWireHarness harness,
  Future<void> Function() start,
) async {
  final sent = harness.packetsForCommand(_presetData).length;
  final action = start();
  await harness.waitForCommandRequests(_presetData, sent + 1);
  if (harness.packetsForCommand(_presetData).last[7] == _directoryRequest[7]) {
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, sent + 2);
  }
  _inject(harness, _presetData, _busNamesPayload(_names));
  await action;
}

Matcher _refused(BusNameRefusalReason reason) =>
    throwsA(isA<BusNameRefused>().having((e) => e.reason, 'reason', reason));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => registerFallbackValue(Uint8List(0)));

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'request_timeout_ms': 30000,
      'inter_message_delay_ms': 0,
    });
    await SettingsService().init();
  });

  test('firmware 1.21 sends exactly the 5A bytes after a names read', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    await _readNames(harness, harness.manager.requestBusNames);
    final reads = harness.packetsForCommand(_presetData).length;

    await harness.manager.setBusName(21, 'Kick');

    expect(harness.packetsForCommand(_setPresetData), [
      [..._header, 0x5A, 0x01, 0x01, 21, ...ascii.encode('Kick'), 0x00, 0xF7],
    ]);
    expect(harness.packetsForCommand(_presetData), hasLength(reads));
  });

  test('a blank name is sent as the reset', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0');
    await _readNames(harness, harness.manager.requestBusNames);

    await harness.manager.setBusName(1, '');

    expect(harness.packetsForCommand(_setPresetData), [
      [..._header, 0x5A, 0x01, 0x01, 1, 0x00, 0xF7],
    ]);
  });

  test('without an earlier read, the directory and names come first', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    await _readNames(harness, () => harness.manager.setBusName(64, 'Last'));

    expect(harness.packetsForCommand(_presetData), [
      _directoryRequest,
      _busNamesRequest,
    ]);
    expect(harness.packetsForCommand(_setPresetData).single[9], 64);
  });

  test('a bus past the module\'s count is refused unsent', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    await _readNames(harness, harness.manager.requestBusNames);

    await expectLater(
      harness.manager.setBusName(65, 'Kick'),
      _refused(BusNameRefusalReason.busOutOfRange),
    );
    await expectLater(
      harness.manager.setBusName(0, 'Kick'),
      _refused(BusNameRefusalReason.busOutOfRange),
    );
    expect(harness.packetsForCommand(_setPresetData), isEmpty);
  });

  test('an invalid name is refused before anything is sent', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    await expectLater(
      harness.manager.setBusName(21, 'Twelve chars'),
      _refused(BusNameRefusalReason.invalidName),
    );
    await expectLater(
      harness.manager.setBusName(21, 'Kické'),
      _refused(BusNameRefusalReason.invalidName),
    );
    expect(harness.sentPackets, isEmpty);
  });

  test('firmware 1.20 sends nothing', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.20.0');

    await expectLater(
      harness.manager.setBusName(21, 'Kick'),
      _refused(BusNameRefusalReason.unsupported),
    );
    expect(harness.packetsForCommand(_presetData), isEmpty);
    expect(harness.packetsForCommand(_setPresetData), isEmpty);
  });

  test('a directory without bus names sends no name', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final write = expectLater(
      harness.manager.setBusName(21, 'Kick'),
      _refused(BusNameRefusalReason.unsupported),
    );
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 2]);
    await write;

    expect(harness.packetsForCommand(_presetData), [_directoryRequest]);
    expect(harness.packetsForCommand(_setPresetData), isEmpty);
  });

  test('an unknown firmware that never answers sends no name', () {
    fakeAsync((time) {
      final harness = MemoryWireHarness();
      Object? error;
      harness.manager.setBusName(21, 'Kick').catchError((Object e) {
        error = e;
      });
      time.flushMicrotasks();
      expect(harness.packetsForCommand(_versionRequest), hasLength(1));

      time.elapse(const Duration(seconds: 31));

      expect(
        error,
        isA<BusNameRefused>().having(
          (e) => e.reason,
          'reason',
          BusNameRefusalReason.unsupported,
        ),
      );
      expect(harness.packetsForCommand(_presetData), isEmpty);
      expect(harness.packetsForCommand(_setPresetData), isEmpty);
      harness.close();
      time.flushMicrotasks();
    });
  });

  test('managers without live MIDI refuse to rename', () async {
    final IDistingMidiManager demo = MockDistingMidiManager();
    expect(demo, isNot(isA<BusNamesWriter>()));
    await expectLater(
      demo.setBusName(21, 'Kick'),
      _refused(BusNameRefusalReason.unsupported),
    );

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final IDistingMidiManager offline = OfflineDistingMidiManager(database);
    expect(offline, isNot(isA<BusNamesWriter>()));
    await expectLater(
      offline.setBusName(21, 'Kick'),
      _refused(BusNameRefusalReason.unsupported),
    );
  });
}
