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

const List<int> _directoryRequest = [
  0xF0,
  0x00,
  0x21,
  0x27,
  0x6D,
  _sysExId,
  0x59,
  0x00,
  0xF7,
];

const List<int> _busNamesRequest = [
  0xF0,
  0x00,
  0x21,
  0x27,
  0x6D,
  _sysExId,
  0x59,
  0x01,
  0xF7,
];

final List<String> _names = [
  for (var i = 1; i <= 12; i++) 'Input $i',
  for (var i = 1; i <= 8; i++) 'Output $i',
  'PROBE',
  for (var i = 2; i <= 44; i++) 'Aux $i',
];

void _inject(MemoryWireHarness harness, int command, List<int> payload) {
  harness.incoming.add(
    MidiPacket(
      Uint8List.fromList([
        0xF0,
        0x00,
        0x21,
        0x27,
        0x6D,
        _sysExId,
        command,
        ...payload,
        0xF7,
      ]),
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
  final requested = harness.packetsForCommand(_versionRequest).length;
  final future = harness.manager.requestVersionString();
  await harness.waitForCommandRequests(_versionRequest, requested + 1);
  _inject(harness, 0x32, [
    ...ascii.encode(version),
    0x00,
    ...ascii.encode('Dec  5 2026 15:50:43'),
    0x00,
  ]);
  await future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(Uint8List(0));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'request_timeout_ms': 30000,
      'inter_message_delay_ms': 0,
    });
    await SettingsService().init();
  });

  test('firmware 1.21 reads the directory, then the bus names', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 1);
    expect(harness.packetsForCommand(_presetData), [_directoryRequest]);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, 2);
    expect(harness.packetsForCommand(_presetData).last, _busNamesRequest);
    _inject(harness, _presetData, _busNamesPayload(_names));

    expect(await future, _names);
    expect(harness.packetsForCommand(_versionRequest), hasLength(1));
  });

  test('a later read reuses the directory for the same firmware', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    var future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, 2);
    _inject(harness, _presetData, _busNamesPayload(_names));
    await future;

    future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 3);
    expect(harness.packetsForCommand(_presetData).last, _busNamesRequest);
    _inject(harness, _presetData, _busNamesPayload(['Kick']));

    expect(await future, ['Kick']);
  });

  test('a directory reply does not answer the bus names request', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, 2);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    _inject(harness, _presetData, _busNamesPayload(['Kick']));

    expect(await future, ['Kick']);
  });

  test('firmware 1.20 sends no preset data request', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.20.0');

    expect(await harness.manager.requestBusNames(), isNull);
    expect(harness.packetsForCommand(_presetData), isEmpty);
  });

  test('a directory without bus names sends no bus names request', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 2]);

    expect(await future, isNull);
    expect(harness.packetsForCommand(_presetData), [_directoryRequest]);
  });

  test('an invalid bus names reply gives no names', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, 2);
    _inject(harness, _presetData, [1, 1, 3, ...ascii.encode('Kick'), 0]);

    expect(await future, isNull);
    expect(harness.packetsForCommand(_presetData), hasLength(2));
  });

  test('an unknown firmware version is asked for once first', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    final future = harness.manager.requestBusNames();
    await harness.waitForCommandRequests(_versionRequest, 1);
    expect(harness.packetsForCommand(_presetData), isEmpty);
    _inject(harness, 0x32, [...ascii.encode('v1.21.0'), 0x00]);
    await harness.waitForCommandRequests(_presetData, 1);
    _inject(harness, _presetData, [0, 1, 1, 1, 1]);
    await harness.waitForCommandRequests(_presetData, 2);
    _inject(harness, _presetData, _busNamesPayload(_names));

    expect(await future, _names);
    expect(harness.packetsForCommand(_versionRequest), hasLength(1));
  });

  group('without a reply', () {
    // The single-attempt timeout is the scheduler default, 30s here.
    const timeout = Duration(seconds: 30);

    void expectNoNamesAfterOneTimeout(
      FakeAsync time,
      MemoryWireHarness harness,
      int command,
    ) {
      var done = false;
      List<String>? names = const ['unset'];
      Object? error;
      harness.manager.requestBusNames().then(
        (value) {
          names = value;
          done = true;
        },
        onError: (Object e) {
          error = e;
        },
      );
      time.flushMicrotasks();
      final sent = harness.packetsForCommand(command).length;
      expect(sent, greaterThan(0));
      time.elapse(timeout - const Duration(milliseconds: 1));
      expect(done, isFalse);
      time.elapse(const Duration(seconds: 1));
      expect(done, isTrue);
      expect(error, isNull);
      expect(names, isNull);
      time.elapse(const Duration(minutes: 5));
      expect(harness.packetsForCommand(command), hasLength(sent));
    }

    void learnVersion(FakeAsync time, MemoryWireHarness harness) {
      harness.manager.requestVersionString();
      time.flushMicrotasks();
      _inject(harness, 0x32, [...ascii.encode('v1.21.0'), 0x00]);
      time.flushMicrotasks();
    }

    test('to the version request gives no names and no preset data', () {
      fakeAsync((time) {
        final harness = MemoryWireHarness();
        expectNoNamesAfterOneTimeout(time, harness, _versionRequest);
        expect(harness.packetsForCommand(_versionRequest), hasLength(1));
        expect(harness.packetsForCommand(_presetData), isEmpty);
        harness.close();
        time.flushMicrotasks();
      });
    });

    test('to the directory gives no names after one request', () {
      fakeAsync((time) {
        final harness = MemoryWireHarness();
        learnVersion(time, harness);
        expectNoNamesAfterOneTimeout(time, harness, _presetData);
        expect(harness.packetsForCommand(_presetData), [_directoryRequest]);
        harness.close();
        time.flushMicrotasks();
      });
    });

    test('to the bus names gives no names after one request', () {
      fakeAsync((time) {
        final harness = MemoryWireHarness();
        learnVersion(time, harness);
        harness.manager.requestBusNames();
        time.flushMicrotasks();
        _inject(harness, _presetData, [0, 1, 1, 1, 1]);
        time.flushMicrotasks();
        time.elapse(timeout * 2);
        expect(harness.packetsForCommand(_presetData), [
          _directoryRequest,
          _busNamesRequest,
        ]);

        // The directory is cached, so the next read asks for names only.
        expectNoNamesAfterOneTimeout(time, harness, _presetData);
        expect(harness.packetsForCommand(_presetData), [
          _directoryRequest,
          _busNamesRequest,
          _busNamesRequest,
        ]);
        harness.close();
        time.flushMicrotasks();
      });
    });
  });

  test('managers without live MIDI report no bus names', () async {
    final IDistingMidiManager demo = MockDistingMidiManager();

    expect(demo, isNot(isA<BusNamesReader>()));
    expect(await demo.requestBusNames(), isNull);
    expect(await _NoBusNames().requestBusNames(), isNull);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final IDistingMidiManager offline = OfflineDistingMidiManager(database);
    expect(offline, isNot(isA<BusNamesReader>()));
    expect(await offline.requestBusNames(), isNull);
  });
}

class _NoBusNames extends Mock implements IDistingMidiManager {}
