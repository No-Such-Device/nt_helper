import 'dart:async';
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

Matcher _refusedFor(UsbMassStorageRefusalReason reason) => throwsA(
  isA<UsbMassStorageRefused>().having((e) => e.reason, 'reason', reason),
);

void _learnVersionNow(MemoryWireHarness harness, FakeAsync time) {
  final future = harness.manager.requestVersionString();
  time.flushMicrotasks();
  _injectVersion(harness, 'v1.21.0beta');
  time.flushMicrotasks();
  expect(future, completes);
}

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

  test('a send that fails after the bytes went out is not repeated', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    harness.throwAfterSendCommands.add(_reboot);

    await expectLater(
      harness.manager.requestUsbMassStorage(),
      throwsA(isA<StateError>()),
    );

    expect(harness.packetsForCommand(_reboot), [_massStorageRequest]);
  });

  test('a held SD-card path refuses and sends nothing', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    final release = Completer<void>();
    final hold = harness.manager.fileActivity.hold({
      '/programs/plug-ins/a.o',
    }, () => release.future);

    await expectLater(
      harness.manager.requestUsbMassStorage(),
      _refusedFor(UsbMassStorageRefusalReason.sdCardBusy),
    );
    expect(harness.packetsForCommand(_reboot), isEmpty);

    release.complete();
    await hold;
  });

  test('a hold taken while the command waits in the queue stops it', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');
    final ahead = harness.manager.requestVersionString();
    await harness.waitForCommandRequests(_versionRequest, 2);

    final request = expectLater(
      harness.manager.requestUsbMassStorage(),
      _refusedFor(UsbMassStorageRefusalReason.sdCardBusy),
    );
    final release = Completer<void>();
    final hold = harness.manager.fileActivity.hold({
      '/presets/a.json',
    }, () => release.future);
    _injectVersion(harness, 'v1.21.0beta');
    await ahead;
    await request;

    expect(harness.packetsForCommand(_reboot), isEmpty);
    release.complete();
    await hold;
  });

  test('the card counts as in use until a quiet period after SD traffic', () {
    fakeAsync((time) {
      final harness = MemoryWireHarness();
      _learnVersionNow(harness, time);

      Object? remountError;
      harness.manager.requestRemountSd().catchError((Object e) {
        remountError = e;
      });
      time.flushMicrotasks();
      expect(harness.packetsForCommand(0x7A), hasLength(1));

      Object? whilePending;
      harness.manager.requestUsbMassStorage().catchError((Object e) {
        whilePending = e;
      });
      time.flushMicrotasks();
      expect(whilePending, isA<UsbMassStorageRefused>());

      time.elapse(const Duration(seconds: 11));
      expect(remountError, isNull);
      Object? justAfter;
      harness.manager.requestUsbMassStorage().catchError((Object e) {
        justAfter = e;
      });
      time.flushMicrotasks();
      expect(
        justAfter,
        isA<UsbMassStorageRefused>().having(
          (e) => e.reason,
          'reason',
          UsbMassStorageRefusalReason.sdCardBusy,
        ),
      );
      expect(harness.packetsForCommand(_reboot), isEmpty);

      time.elapse(const Duration(seconds: 2));
      var sent = false;
      harness.manager.requestUsbMassStorage().then((_) => sent = true);
      time.flushMicrotasks();
      expect(sent, isTrue);
      expect(harness.packetsForCommand(_reboot), [_massStorageRequest]);
      harness.close();
      time.flushMicrotasks();
    });
  });

  test('a preset save keeps the card busy for the quiet period', () {
    fakeAsync((time) {
      final harness = MemoryWireHarness();
      _learnVersionNow(harness, time);
      harness.manager.requestSavePreset();
      time.flushMicrotasks();

      Object? error;
      harness.manager.requestUsbMassStorage().catchError((Object e) {
        error = e;
      });
      time.flushMicrotasks();
      expect(error, isA<UsbMassStorageRefused>());

      time.elapse(const Duration(seconds: 2));
      var sent = false;
      harness.manager.requestUsbMassStorage().then((_) => sent = true);
      time.flushMicrotasks();
      expect(sent, isTrue);
      harness.close();
      time.flushMicrotasks();
    });
  });

  test('a second request while the first is under way is refused', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    final first = harness.manager.requestUsbMassStorage();
    await harness.waitForCommandRequests(_versionRequest, 1);
    await expectLater(
      harness.manager.requestUsbMassStorage(),
      _refusedFor(UsbMassStorageRefusalReason.inProgress),
    );
    _injectVersion(harness, 'v1.21.0beta');
    await first;

    expect(harness.packetsForCommand(_versionRequest), hasLength(1));
    expect(harness.packetsForCommand(_reboot), [_massStorageRequest]);

    await harness.manager.requestUsbMassStorage();
    expect(harness.packetsForCommand(_reboot), hasLength(2));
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
