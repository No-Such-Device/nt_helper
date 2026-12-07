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
const int _reboot = 0x7F;

const List<int> _header = [0xF0, 0x00, 0x21, 0x27, 0x6D, _sysExId];
const List<int> _massStorageRequest = [..._header, 0x7F, 0x01, 0xF7];

void _injectVersion(MemoryWireHarness harness, String version) {
  harness.incoming.add(
    MidiPacket(
      Uint8List.fromList([
        ..._header,
        0x32,
        ...ascii.encode(version),
        0x00,
        ...ascii.encode('Dec  5 2026 15:50:43'),
        0x00,
        0xF7,
      ]),
      0,
      harness.device,
    ),
  );
}

Future<void> _learnVersion(MemoryWireHarness harness, String version) async {
  final requested = harness.packetsForCommand(_versionRequest).length;
  final future = harness.manager.requestVersionString();
  await harness.waitForCommandRequests(_versionRequest, requested + 1);
  _injectVersion(harness, version);
  await future;
}

final Matcher _refused = throwsA(isA<UsbMassStorageRefused>());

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

  test('firmware 1.21 beta sends exactly 7F 01 and nothing else', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    final before = harness.sentPackets.length;

    await harness.manager.requestUsbMassStorage();

    expect(harness.sentPackets.sublist(before), [_massStorageRequest]);
  });

  test('firmware 1.20 is refused and nothing is sent', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.20.0');
    final before = harness.sentPackets.length;

    await expectLater(harness.manager.requestUsbMassStorage(), _refused);

    expect(harness.sentPackets.sublist(before), isEmpty);
    expect(harness.packetsForCommand(_reboot), isEmpty);
  });

  test('an unknown version is asked for once before sending', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    final request = harness.manager.requestUsbMassStorage();
    await harness.waitForCommandRequests(_versionRequest, 1);
    expect(harness.packetsForCommand(_reboot), isEmpty);
    _injectVersion(harness, 'v1.21.0beta');
    await request;

    expect(harness.packetsForCommand(_versionRequest), hasLength(1));
    expect(harness.packetsForCommand(_reboot), [_massStorageRequest]);
  });

  test('an unknown version that turns out to be 1.20 sends nothing', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    final request = expectLater(
      harness.manager.requestUsbMassStorage(),
      _refused,
    );
    await harness.waitForCommandRequests(_versionRequest, 1);
    _injectVersion(harness, 'v1.20.0');
    await request;

    expect(harness.packetsForCommand(_reboot), isEmpty);
  });

  test('a version that never arrives is refused and nothing is sent', () {
    fakeAsync((time) {
      final harness = MemoryWireHarness();
      Object? error;
      harness.manager.requestUsbMassStorage().catchError((Object e) {
        error = e;
      });
      time.flushMicrotasks();
      expect(harness.packetsForCommand(_versionRequest), hasLength(1));

      time.elapse(const Duration(seconds: 31));

      expect(error, isA<UsbMassStorageRefused>());
      expect(harness.packetsForCommand(_reboot), isEmpty);
      harness.close();
      time.flushMicrotasks();
    });
  });

  test('managers without live MIDI refuse', () async {
    final IDistingMidiManager demo = MockDistingMidiManager();
    expect(demo, isNot(isA<UsbMassStorageSwitch>()));
    await expectLater(demo.requestUsbMassStorage(), _refused);

    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final IDistingMidiManager offline = OfflineDistingMidiManager(database);
    expect(offline, isNot(isA<UsbMassStorageSwitch>()));
    await expectLater(offline.requestUsbMassStorage(), _refused);
  });
}
