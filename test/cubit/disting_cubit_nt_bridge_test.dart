import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_client.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyMidiCommand extends Fake implements MidiCommand {
  final _setup = StreamController<MidiSetupChange>.broadcast();
  final _packets = StreamController<MidiPacket>.broadcast();

  @override
  Future<List<MidiDevice>?> get devices async => const [];

  @override
  Stream<MidiSetupChange>? get onMidiSetupChanged => _setup.stream;

  @override
  Stream<MidiPacket>? get onMidiPacketReceived => _packets.stream;

  @override
  void teardown() {}

  @override
  void dispose() {
    _setup.close();
    _packets.close();
  }
}

class _FakeBridgeTransport implements DistingTransport {
  _FakeBridgeTransport({
    required this.config,
    required this.ntInfo,
    required this.scope,
    required this.onSendPacket,
  });

  final BridgeConnectionConfig config;
  final BridgeNtInfo ntInfo;
  final Object scope;
  final void Function(Uint8List packet, void Function(Uint8List reply) emit)
  onSendPacket;

  final _incoming = StreamController<Uint8List>.broadcast();
  final _stateController = StreamController<DistingTransportState>.broadcast();
  DistingTransportState _state = DistingTransportState.disconnected;
  int connectCalls = 0;
  int disconnectCalls = 0;
  bool disposed = false;

  void simulateDisconnect() {
    _state = DistingTransportState.disconnected;
    if (!_stateController.isClosed) {
      _stateController.add(_state);
    }
  }

  @override
  Object get attributionScope => scope;

  @override
  String get endpointId => 'nt-bridge:${config.baseUrl}/${ntInfo.name}';

  @override
  String get displayName => '${ntInfo.name} (${config.baseUri.host})';

  @override
  bool get supportsFirmwareUpdate => false;

  @override
  Duration get requestTimeoutHeadroom => Duration.zero;

  @override
  Duration get minimumDefaultTimeout => const Duration(milliseconds: 200);

  @override
  DistingTransportState get connectionState => _state;

  @override
  bool get isConnected => _state == DistingTransportState.connected;

  @override
  Stream<DistingTransportState> get onConnectionStateChanged =>
      _stateController.stream;

  @override
  Stream<Uint8List> get incomingPackets => _incoming.stream;

  @override
  set onWrongDevicePacket(void Function()? callback) {}

  @override
  Future<void> connect() async {
    connectCalls++;
    _state = DistingTransportState.connected;
    _stateController.add(_state);
  }

  @override
  void send(Uint8List data) {
    if (!isConnected) {
      throw StateError('Fake bridge transport disconnected');
    }
    onSendPacket(data, (reply) {
      if (!_incoming.isClosed) {
        scheduleMicrotask(() {
          if (!_incoming.isClosed) _incoming.add(reply);
        });
      }
    });
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _state = DistingTransportState.disconnected;
    if (!_stateController.isClosed) {
      _stateController.add(_state);
    }
  }

  @override
  void dispose() {
    disposed = true;
    _incoming.close();
    _stateController.close();
  }
}

Uint8List _ntReply(int sysExId, int cmd, List<int> payload) =>
    Uint8List.fromList([
      0xF0,
      0x00,
      0x21,
      0x27,
      0x6D,
      sysExId,
      cmd,
      ...payload,
      0xF7,
    ]);

void _respondToSyncPacket(
  Uint8List packet,
  void Function(Uint8List reply) emit, {
  String version = '1.21.0',
  String presetName = 'Bridge Init',
}) {
  if (packet.length < 8) return;
  final id = packet[5];
  final cmd = packet[6];
  if (cmd == DistingNTRequestMessageType.requestNumAlgorithmsInPreset.value) {
    // 0 slots, 12 inputs, 8 outputs, 44 aux
    emit(
      _ntReply(id, DistingNTRespMessageType.respNumAlgorithmsInPreset.value, [
        0,
        12,
        8,
        44,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestVersionString.value) {
    emit(
      _ntReply(id, DistingNTRespMessageType.respMessage.value, [
        ...utf8.encode(version),
        0,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestPresetName.value) {
    emit(
      _ntReply(id, DistingNTRespMessageType.respPresetName.value, [
        ...utf8.encode(presetName),
        0,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestUnitStrings.value) {
    emit(_ntReply(id, DistingNTRespMessageType.respUnitStrings.value, [0]));
  } else if (cmd == DistingNTRequestMessageType.requestPerfPageItem.value) {
    final index = packet[7];
    emit(
      _ntReply(id, DistingNTRespMessageType.respPerfPageItem.value, [
        1,
        index,
        0,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestPresetData.value) {
    emit(_ntReply(id, DistingNTRespMessageType.respPresetData.value, [0, 0]));
  } else if (cmd == DistingNTRequestMessageType.requestNumAlgorithms.value) {
    emit(
      _ntReply(id, DistingNTRespMessageType.respNumAlgorithms.value, [0, 0, 0]),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late _EmptyMidiCommand midi;
  late Object transportScope;
  late List<_FakeBridgeTransport> createdTransports;
  late String currentStatus;
  late String currentFirmware;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService().init();
    database = AppDatabase.forTesting(NativeDatabase.memory());
    midi = _EmptyMidiCommand();
    transportScope = Object();
    createdTransports = [];
    currentStatus = 'connected';
    currentFirmware = '1.21.0';
  });

  tearDown(() async {
    await database.close();
  });

  NtBridgeClient createClient() => NtBridgeClient(
    httpClient: MockClient((request) async {
      if (request.url.path == '/nts') {
        return http.Response(
          jsonEncode([
            {
              'name': 'nt-0077',
              'identity': '11112-0077',
              'firmware': currentFirmware,
              'status': currentStatus,
            },
          ]),
          200,
        );
      }
      if (request.url.path == '/nts/nt-0077') {
        return http.Response(
          jsonEncode({
            'name': 'nt-0077',
            'identity': '11112-0077',
            'port': 'disting NT',
            'sysex_id': 2,
            'firmware': currentFirmware,
            'status': currentStatus,
            'preset': 'Bridge Init',
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({'code': 'not_found', 'message': 'not found'}),
        404,
      );
    }),
  );

  DistingCubit createCubit({NtBridgeClient? client}) => DistingCubit(
    database,
    midiCommand: midi,
    bridgeClient: client ?? createClient(),
    bridgeReconnectPollInterval: const Duration(milliseconds: 50),
    bridgeTransportFactory: ({required config, required ntInfo}) {
      final transport = _FakeBridgeTransport(
        config: config,
        ntInfo: ntInfo,
        scope: transportScope,
        onSendPacket: (packet, emit) =>
            _respondToSyncPacket(packet, emit, version: currentFirmware),
      );
      createdTransports.add(transport);
      return transport;
    },
  );

  test(
    'discovers NTs, connects via NT Bridge, and syncs preset state',
    () async {
      final cubit = createCubit();
      addTearDown(cubit.close);

      await cubit.initialize();
      expect(cubit.state, isA<DistingStateSelectDevice>());
      expect(
        (cubit.state as DistingStateSelectDevice).connectionMode,
        DistingConnectionMode.midi,
      );

      cubit.setConnectionMode(DistingConnectionMode.ntBridge);
      await cubit.discoverBridgeNts(url: 'http://127.0.0.1:3848');

      final selectState = cubit.state as DistingStateSelectDevice;
      expect(selectState.connectionMode, DistingConnectionMode.ntBridge);
      expect(selectState.bridgeNts, hasLength(1));
      expect(selectState.selectedBridgeNtName, 'nt-0077');
      expect(selectState.bridgeError, isNull);

      await cubit.connectToBridge(
        url: 'http://127.0.0.1:3848',
        ntName: 'nt-0077',
      );

      expect(cubit.state, isA<DistingStateSynchronized>());
      final syncState = cubit.state as DistingStateSynchronized;
      expect(syncState.presetName, 'Bridge Init');
      expect(syncState.distingVersion, '1.21.0');
      expect(syncState.bridgeNt?.name, 'nt-0077');
      expect(syncState.bridgeUrl, 'http://127.0.0.1:3848');
      expect(syncState.inputDevice, isNull);
      expect(syncState.outputDevice, isNull);
      expect(cubit.isBridgeConnection, isTrue);
      expect(createdTransports, hasLength(1));
      expect(createdTransports.single.connectCalls, 1);
    },
  );

  test(
    'connects to unsupported (pre-1.21) NT via raw tunnel pass-through',
    () async {
      currentStatus = 'unsupported';
      currentFirmware = '1.19.0';

      final cubit = createCubit();
      addTearDown(cubit.close);
      await cubit.initialize();

      await cubit.connectToBridge(
        url: 'http://127.0.0.1:3848',
        ntName: 'nt-0077',
      );

      final syncState = cubit.state as DistingStateSynchronized;
      expect(syncState.distingVersion, '1.19.0');
      expect(syncState.bridgeNt?.status, BridgeNtStatus.unsupported);
    },
  );

  test(
    'refuses absent NT with clear error on device selection screen',
    () async {
      currentStatus = 'absent';

      final cubit = createCubit();
      addTearDown(cubit.close);
      await cubit.initialize();

      await cubit.connectToBridge(
        url: 'http://127.0.0.1:3848',
        ntName: 'nt-0077',
      );

      final selectState = cubit.state as DistingStateSelectDevice;
      expect(selectState.connectionMode, DistingConnectionMode.ntBridge);
      expect(selectState.bridgeError, contains('absent'));
      expect(createdTransports, isEmpty);
    },
  );

  test('silently reconnects when bridge tunnel drops and NT returns', () async {
    final cubit = createCubit();
    addTearDown(cubit.close);
    await cubit.initialize();
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    final initialManager = (cubit.state as DistingStateSynchronized).disting;

    // NT reboots: Bridge closes tunnel and marks NT absent.
    currentStatus = 'absent';
    createdTransports.first.simulateDisconnect();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(cubit.state, isA<DistingStateSynchronized>());
    expect(cubit.isTransportDisconnected, isTrue);

    // NT finishes rebooting and returns on Bridge.
    currentStatus = 'connected';
    final reconnected = cubit.stream.firstWhere(
      (state) =>
          state is DistingStateSynchronized &&
          !identical(state.disting, initialManager),
    );
    final nextState = await reconnected.timeout(const Duration(seconds: 2));

    expect(nextState, isA<DistingStateSynchronized>());
    expect(cubit.isTransportDisconnected, isFalse);
    expect(createdTransports, hasLength(2));
    expect(createdTransports.last.isConnected, isTrue);
  });

  test(
    'goOffline and goOnline round-trip restores Bridge connection',
    () async {
      final cubit = createCubit();
      addTearDown(cubit.close);
      await cubit.initialize();
      await cubit.connectToBridge(
        url: 'http://127.0.0.1:3848',
        ntName: 'nt-0077',
      );

      await cubit.goOffline();
      final offlineState = cubit.state as DistingStateSynchronized;
      expect(offlineState.offline, isTrue);
      expect(createdTransports.first.disconnectCalls, greaterThanOrEqualTo(1));

      await cubit.goOnline();
      final onlineState = cubit.state as DistingStateSynchronized;
      expect(onlineState.offline, isFalse);
      expect(onlineState.bridgeNt?.name, 'nt-0077');
      expect(createdTransports, hasLength(2));
    },
  );
}
