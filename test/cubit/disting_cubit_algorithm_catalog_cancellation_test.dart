import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/domain/disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(Uint8List(0)));
  late MockMidiCommand midi;
  late StreamController<MidiPacket> input;
  late MidiDevice device;
  late DistingMidiManager manager;
  late DistingCubit cubit;
  late List<Uint8List> sent;
  late void Function(Uint8List) onSend;
  late bool answerCounts;

  void reply(int type, List<int> bytes) => input.add(
    MidiPacket(
      Uint8List.fromList([0xf0, 0, 0x21, 0x27, 0x6d, 0, type, ...bytes, 0xf7]),
      0,
      device,
    ),
  );
  int getScans() => sent.where((p) => p[6] == 0x7a && p[7] == 8).length;
  DistingStateSynchronized state() => DistingStateSynchronized(
    disting: manager,
    distingVersion: '1.13.0',
    firmwareVersion: FirmwareVersion('1.13.0'),
    presetName: 'Keep',
    algorithms: const [],
    slots: const [],
    unitStrings: const [],
  );
  Future<void> barrier() async {
    final count = await manager.requestNumberOfAlgorithms();
    expect(count, 0);
  }

  setUp(() async {
    // Exercise the catalog deadline before the transport's own timeout.
    SharedPreferences.setMockInitialValues({'request_timeout_ms': 20000});
    await SettingsService().init();
  });

  void createTransport() {
    midi = MockMidiCommand();
    input = StreamController<MidiPacket>.broadcast();
    device = MidiDevice('fake', 'fake', MidiDeviceType.serial, true);
    sent = [];
    onSend = (_) {};
    answerCounts = true;
    when(() => midi.onMidiPacketReceived).thenAnswer((_) => input.stream);
    when(() => midi.sendData(any(), deviceId: any(named: 'deviceId')))
        .thenAnswer((call) {
          final packet = call.positionalArguments.single as Uint8List;
          sent.add(packet);
          if (answerCounts && packet[6] == 0x30) reply(0x30, [0, 0, 0]);
          onSend(packet);
        });
    manager = DistingMidiManager(
      midiCommand: midi,
      inputDevice: device,
      outputDevice: device,
      sysExId: 0,
    );
    final db = _Database();
    when(() => db.metadataDao).thenReturn(_Metadata());
    cubit = DistingCubit(db, midiCommand: midi, pacingDelay: (_) async {});
    cubit.emit(state());
  }

  tearDown(() async {
    manager.dispose();
    await cubit.close();
    await input.close();
  });

  test('cancel before capability reply never sends a later 7A 08', () {
    fakeAsync((async) {
      createTransport();
      Object? error;
      cubit.refreshAlgorithms().catchError((Object e) {
        error = e;
      });
      async.flushMicrotasks();
      expect(sent.where((p) => p[6] == 0x22), hasLength(1));
      cubit.emit(DistingState.connected(disting: manager, loading: true));
      async.flushMicrotasks();
      expect(error, isA<StateError>());
      expect(getScans(), 0);
      final replacement = state();
      cubit.emit(replacement);
      reply(0x32, [...'1.13.0'.codeUnits, 0]);
      var complete = false;
      barrier().then((_) => complete = true);
      async.elapse(const Duration(seconds: 1));
      expect(complete, isTrue);
      expect(getScans(), 0);
      expect(cubit.state, same(replacement));
      expect(cubit.isAlgorithmLibraryLoading, isFalse);
    });
  });

  test(
    'cancel removes unsent rescan behind unrelated blocked queue work',
    () async {
      createTransport();
      // Prime only the manager capability; acknowledge that earlier owned scan.
      onSend = (p) {
        if (p[6] == 0x22) reply(0x32, [...'1.13.0'.codeUnits, 0]);
        if (p[6] == 0x7a && p[7] == 8) reply(0x7a, [0, 8]);
      };
      await manager.requestRescanPlugins();
      expect(getScans(), 1);
      sent.clear();
      final blocked = Completer<void>();
      onSend = (p) {
        if (p[6] == 0x41) blocked.complete();
      };
      final unrelated = manager.requestPresetName();
      await blocked.future;
      final refreshing = expectLater(
        cubit.refreshAlgorithms(),
        throwsStateError,
      );
      expect(getScans(), 0);
      cubit.emit(DistingState.connected(disting: manager));
      await refreshing;
      reply(0x41, [...'Unrelated'.codeUnits, 0]);
      expect(await unrelated, 'Unrelated');
      await barrier();
      expect(getScans(), 0);
      expect(cubit.state, isA<DistingStateConnected>());
    },
  );

  test(
    'already sent scan is fenced without replay or late catalog publication',
    () {
      fakeAsync((async) {
        createTransport();
        onSend = (p) {
          if (p[6] == 0x22) reply(0x32, [...'1.13.0'.codeUnits, 0]);
        };
        Object? error;
        cubit.refreshAlgorithms().catchError((Object e) {
          error = e;
        });
        async.elapse(const Duration(seconds: 1));
        expect(getScans(), 1);
        cubit.emit(DistingState.connected(disting: manager));
        async.flushMicrotasks();
        expect(error, isA<StateError>());
        final replacement = state();
        cubit.emit(replacement);
        reply(0x7a, [0, 8]);
        var complete = false;
        barrier().then((_) => complete = true);
        async.elapse(const Duration(seconds: 1));
        expect(complete, isTrue);
        expect(getScans(), 1);
        expect(
          sent.where((p) => p[6] == 0x30),
          hasLength(1),
          reason: 'Only the unrelated barrier may read the catalog',
        );
        expect(cubit.state, same(replacement));
        expect(cubit.isAlgorithmLibraryLoading, isFalse);
      });
    },
  );

  for (final pending in ['count', 'info']) {
    test('session cancellation stops retries of pending catalog $pending', () {
      fakeAsync((async) {
        createTransport();
        answerCounts = false;
        onSend = (p) {
          if (p[6] == 0x22) reply(0x32, [...'1.13.0'.codeUnits, 0]);
          if (p[6] == 0x7a && p[7] == 8) reply(0x7a, [0, 8]);
          if (p[6] == 0x30 && pending == 'info') reply(0x30, [0, 0, 1]);
          if (p[6] == 0x41) reply(0x41, [...'Barrier'.codeUnits, 0]);
        };
        Object? error;
        cubit.refreshAlgorithms().catchError((Object e) {
          error = e;
        });
        async.elapse(const Duration(seconds: 1));
        final type = pending == 'count' ? 0x30 : 0x31;
        expect(sent.where((p) => p[6] == type), hasLength(1));
        cubit.emit(DistingState.connected(disting: manager));
        async.flushMicrotasks();
        expect(error, isA<StateError>());
        async.elapse(const Duration(minutes: 2));
        expect(sent.where((p) => p[6] == type), hasLength(1));
        reply(
          type,
          pending == 'count'
              ? [0, 0, 1]
              : [0, 0, 0, ...'newx'.codeUnits, 0, ...'New'.codeUnits, 0],
        );
        String? preset;
        manager.requestPresetName().then((value) => preset = value);
        async.elapse(const Duration(seconds: 1));
        expect(preset, 'Barrier');
        expect(getScans(), 1);
        expect(
          sent.where((p) => p[6] == 0x31),
          hasLength(pending == 'info' ? 1 : 0),
        );
        expect(cubit.state, isA<DistingStateConnected>());
      });
    });
  }

  test('cancelled sent rescan is never blindly replayed after its timeout', () {
    fakeAsync((async) {
      createTransport();
      onSend = (p) {
        if (p[6] == 0x22) reply(0x32, [...'1.13.0'.codeUnits, 0]);
      };
      Object? error;
      cubit.refreshAlgorithms().catchError((Object e) {
        error = e;
      });
      async.elapse(const Duration(seconds: 1));
      expect(getScans(), 1);
      cubit.emit(DistingState.connected(disting: manager));
      async.flushMicrotasks();
      expect(error, isA<StateError>());
      async.elapse(const Duration(minutes: 1));
      reply(0x7a, [0, 8]);
      var complete = false;
      barrier().then((_) => complete = true);
      async.elapse(const Duration(seconds: 1));
      expect(complete, isTrue);
      expect(getScans(), 1);
      expect(sent.where((p) => p[6] == 0x30), hasLength(1));
      expect(cubit.state, isA<DistingStateConnected>());
    });
  });

  test(
    'catalog deadline cancels pending capability request before later reply',
    () {
      fakeAsync((async) {
        createTransport();
        Object? error;
        cubit.refreshAlgorithms().catchError((Object e) {
          error = e;
        });
        async.flushMicrotasks();
        expect(sent.where((p) => p[6] == 0x22), hasLength(1));
        async.elapse(const Duration(seconds: 12));
        expect(error, isA<TimeoutException>());
        expect(sent.where((p) => p[6] == 0x22), hasLength(1));
        expect(cubit.isAlgorithmLibraryLoading, isFalse);
        reply(0x32, [...'1.13.0'.codeUnits, 0]);
        var barrierComplete = false;
        barrier().then((_) => barrierComplete = true);
        async.elapse(const Duration(seconds: 1));
        expect(barrierComplete, isTrue);
        expect(getScans(), 0);
        expect(
          (cubit.state as DistingStateSynchronized).algorithmLibraryError,
          contains('Could not refresh'),
        );
      });
    },
  );
}
