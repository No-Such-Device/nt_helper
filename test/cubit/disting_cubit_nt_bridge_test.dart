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
    this.disconnectImmediatelyOnConnect = false,
    this.onDisconnectCalled,
    this.onDisposeCalled,
  });

  final BridgeConnectionConfig config;
  final BridgeNtInfo ntInfo;
  final Object scope;
  final void Function(Uint8List packet, void Function(Uint8List reply) emit)
  onSendPacket;
  final bool disconnectImmediatelyOnConnect;
  final VoidCallback? onDisconnectCalled;
  final VoidCallback? onDisposeCalled;

  final _incoming = StreamController<Uint8List>.broadcast();
  final _stateController = StreamController<DistingTransportState>.broadcast();
  DistingTransportState _state = DistingTransportState.disconnected;
  int connectCalls = 0;
  int disconnectCalls = 0;
  int disposeCalls = 0;
  bool get disposed => disposeCalls > 0;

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
  Duration get minimumDefaultTimeout => const Duration(milliseconds: 50);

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
    if (disconnectImmediatelyOnConnect) {
      _state = DistingTransportState.disconnected;
      return;
    }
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
    onDisconnectCalled?.call();
  }

  @override
  void dispose() {
    disposeCalls++;
    _incoming.close();
    _stateController.close();
    onDisposeCalled?.call();
  }
}

typedef VoidCallback = void Function();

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
  List<String> slotGuids = const [],
  bool failVersion = false,
}) {
  if (packet.length < 8) return;
  final id = packet[5];
  final cmd = packet[6];
  if (cmd == DistingNTRequestMessageType.requestNumAlgorithmsInPreset.value) {
    emit(
      _ntReply(id, DistingNTRespMessageType.respNumAlgorithmsInPreset.value, [
        slotGuids.length,
        12,
        8,
        44,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestVersionString.value) {
    if (failVersion) return;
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
  } else if (cmd == DistingNTRequestMessageType.requestAlgorithm.value) {
    final slotIndex = packet[7];
    final guid = slotIndex < slotGuids.length ? slotGuids[slotIndex] : 'clck';
    emit(
      _ntReply(id, DistingNTRespMessageType.respAlgorithm.value, [
        slotIndex,
        ...utf8.encode(guid),
        ...utf8.encode('Slot $slotIndex'),
        0,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestNumParameters.value) {
    final slotIndex = packet[7];
    emit(
      _ntReply(id, DistingNTRespMessageType.respNumParameters.value, [
        slotIndex,
        0,
        0,
        0,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestParameterPages.value) {
    final slotIndex = packet[7];
    emit(
      _ntReply(id, DistingNTRespMessageType.respParameterPages.value, [
        slotIndex,
        0,
      ]),
    );
  } else if (cmd ==
      DistingNTRequestMessageType.requestAllParameterValues.value) {
    final slotIndex = packet[7];
    emit(
      _ntReply(id, DistingNTRespMessageType.respAllParameterValues.value, [
        slotIndex,
      ]),
    );
  } else if (cmd == DistingNTRequestMessageType.requestRouting.value) {
    final slotIndex = packet[7];
    emit(
      _ntReply(id, DistingNTRespMessageType.respRouting.value, [
        slotIndex,
        ...List<int>.filled(60, 0),
      ]),
    );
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
  late String currentIdentity;
  late String currentPresetName;
  late List<String> currentSlotGuids;
  late int? failVersionOnTransportNumber;
  late bool disconnectImmediatelyOnConnect;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'request_timeout_ms': 40});
    await SettingsService().init();
    database = AppDatabase.forTesting(NativeDatabase.memory());
    midi = _EmptyMidiCommand();
    transportScope = Object();
    createdTransports = [];
    currentStatus = 'connected';
    currentFirmware = '1.21.0';
    currentIdentity = '11112-0077';
    currentPresetName = 'Bridge Init';
    currentSlotGuids = const [];
    failVersionOnTransportNumber = null;
    disconnectImmediatelyOnConnect = false;
  });

  tearDown(() async {
    await database.close();
  });

  NtBridgeClient createClient({
    Future<http.Response> Function(http.Request request)? handler,
  }) => NtBridgeClient(
    httpClient: MockClient((request) async {
      if (handler != null) {
        return handler(request);
      }
      if (request.url.path == '/nts') {
        return http.Response(
          jsonEncode([
            {
              'name': 'nt-0077',
              'identity': currentIdentity,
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
            'identity': currentIdentity,
            'port': 'disting NT',
            'sysex_id': 2,
            'firmware': currentFirmware,
            'status': currentStatus,
            'preset': currentPresetName,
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

  DistingCubit createCubit({
    NtBridgeClient? client,
    VoidCallback? onTransportDisconnect,
    VoidCallback? onTransportDispose,
    Duration moveVerificationDelay = const Duration(seconds: 2),
  }) => DistingCubit(
    database,
    midiCommand: midi,
    bridgeClient: client ?? createClient(),
    bridgeReconnectPollInterval: const Duration(milliseconds: 25),
    moveVerificationDelay: moveVerificationDelay,
    bridgeTransportFactory: ({required config, required ntInfo}) {
      final transportNumber = createdTransports.length + 1;
      final transport = _FakeBridgeTransport(
        config: config,
        ntInfo: ntInfo,
        scope: transportScope,
        disconnectImmediatelyOnConnect: disconnectImmediatelyOnConnect,
        onDisconnectCalled: onTransportDisconnect,
        onDisposeCalled: onTransportDispose,
        onSendPacket: (packet, emit) {
          final shouldFailVersion =
              failVersionOnTransportNumber == transportNumber &&
              packet.length >= 7 &&
              packet[6] ==
                  DistingNTRequestMessageType.requestVersionString.value;
          _respondToSyncPacket(
            packet,
            emit,
            version: currentFirmware,
            presetName: currentPresetName,
            slotGuids: currentSlotGuids,
            failVersion: shouldFailVersion,
          );
        },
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

  test('closing a connected cubit releases the active tunnel once', () async {
    final disposed = Completer<void>();
    final cubit = createCubit(
      onTransportDispose: () {
        if (!disposed.isCompleted) disposed.complete();
      },
    );
    await cubit.initialize();
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    final transport = createdTransports.single;
    expect(transport.isConnected, isTrue);

    await cubit.close();
    await disposed.future;

    expect(transport.disconnectCalls, 1);
    expect(transport.disposeCalls, 1);
    expect(transport.isConnected, isFalse);
  });

  test('entering demo mode releases the active bridge tunnel once', () async {
    final disposed = Completer<void>();
    final cubit = createCubit(
      onTransportDispose: () {
        if (!disposed.isCompleted) disposed.complete();
      },
    );
    addTearDown(cubit.close);
    await cubit.initialize();
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    final transport = createdTransports.single;

    await cubit.onDemo();
    await disposed.future;

    expect(transport.disconnectCalls, 1);
    expect(transport.disposeCalls, 1);
    expect((cubit.state as DistingStateSynchronized).demo, isTrue);
  });

  test('socket closing before listener installation cleans up transport once without entering connected state', () async {
    disconnectImmediatelyOnConnect = true;
    final disposed = Completer<void>();
    final cubit = createCubit(
      onTransportDispose: () {
        if (!disposed.isCompleted) disposed.complete();
      },
    );
    addTearDown(cubit.close);
    await cubit.initialize();

    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    await disposed.future;

    final transport = createdTransports.single;
    expect(transport.disconnectCalls, 1);
    expect(transport.disposeCalls, 1);
    expect(cubit.state, isA<DistingStateSelectDevice>());
    expect(
      (cubit.state as DistingStateSelectDevice).bridgeError,
      contains('closed'),
    );
  });

  test('editing URL or token clears stale NTs and ignores delayed discovery responses', () async {
    final slowOldList = Completer<http.Response>();
    var holdNextDiscovery = false;
    final client = createClient(
      handler: (request) async {
        if (request.url.path == '/nts') {
          if (!holdNextDiscovery) {
            return http.Response(
              jsonEncode([
                {
                  'name': 'nt-old',
                  'identity': '11112-0001',
                  'firmware': '1.21.0',
                  'status': 'connected',
                },
              ]),
              200,
            );
          }
          return slowOldList.future;
        }
        return http.Response('{}', 404);
      },
    );

    final cubit = createCubit(client: client);
    addTearDown(cubit.close);
    await cubit.initialize();
    cubit.setConnectionMode(DistingConnectionMode.ntBridge);
    await cubit.discoverBridgeNts(url: 'http://127.0.0.1:3848');

    var state = cubit.state as DistingStateSelectDevice;
    expect(state.bridgeNts.map((e) => e.name), ['nt-old']);
    expect(state.selectedBridgeNtName, 'nt-old');

    // Start a second discovery that stays pending, then edit URL.
    holdNextDiscovery = true;
    final pendingDiscovery = cubit.discoverBridgeNts(
      url: 'http://127.0.0.1:3848',
    );
    cubit.updateBridgeSelection(url: 'http://192.168.1.99:3848');

    state = cubit.state as DistingStateSelectDevice;
    expect(state.bridgeUrl, 'http://192.168.1.99:3848');
    expect(state.bridgeNts, isEmpty);
    expect(state.selectedBridgeNtName, isNull);
    expect(state.bridgeLoading, isFalse);

    // Late response from old URL must not repopulate the form.
    slowOldList.complete(
      http.Response(
        jsonEncode([
          {
            'name': 'nt-stale',
            'identity': '11112-0099',
            'firmware': '1.21.0',
            'status': 'connected',
          },
        ]),
        200,
      ),
    );
    await pendingDiscovery;

    state = cubit.state as DistingStateSelectDevice;
    expect(state.bridgeUrl, 'http://192.168.1.99:3848');
    expect(state.bridgeNts, isEmpty);
    expect(state.selectedBridgeNtName, isNull);
  });

  test('switching to MIDI or editing URL during pending detail cancels connect and preserves newer prefs', () async {
    final detailGate = Completer<http.Response>();
    final client = createClient(
      handler: (request) async {
        if (request.url.path == '/nts') {
          return http.Response(
            jsonEncode([
              {
                'name': 'nt-0077',
                'identity': '11112-0077',
                'firmware': '1.21.0',
                'status': 'connected',
              },
            ]),
            200,
          );
        }
        if (request.url.path == '/nts/nt-0077') {
          return detailGate.future;
        }
        return http.Response('{}', 404);
      },
    );

    final cubit = createCubit(client: client);
    addTearDown(cubit.close);
    await cubit.initialize();
    cubit.setConnectionMode(DistingConnectionMode.ntBridge);
    await cubit.discoverBridgeNts(url: 'http://127.0.0.1:3848');

    final pendingConnect = cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    await Future<void>.microtask(() {});

    expect((cubit.state as DistingStateSelectDevice).bridgeConnecting, isTrue);

    // User switches back to MIDI before detail finishes.
    cubit.setConnectionMode(DistingConnectionMode.midi);
    expect(
      (cubit.state as DistingStateSelectDevice).connectionMode,
      DistingConnectionMode.midi,
    );
    expect((cubit.state as DistingStateSelectDevice).bridgeConnecting, isFalse);

    detailGate.complete(
      http.Response(
        jsonEncode({
          'name': 'nt-0077',
          'identity': '11112-0077',
          'port': 'disting NT',
          'sysex_id': 2,
          'firmware': '1.21.0',
          'status': 'connected',
        }),
        200,
      ),
    );
    await pendingConnect;

    // Old bridge must NOT have opened or overwritten mode preference.
    expect(createdTransports, isEmpty);
    expect(cubit.state, isA<DistingStateSelectDevice>());
    expect(
      (cubit.state as DistingStateSelectDevice).connectionMode,
      DistingConnectionMode.midi,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('selectedConnectionMode'), 'midi');
  });

  test('setConnectionMode with auto-discovery persists complete snapshot including mode', () async {
    final listDone = Completer<void>();
    final client = createClient(
      handler: (request) async {
        if (request.url.path == '/nts') {
          if (!listDone.isCompleted) listDone.complete();
          return http.Response(
            jsonEncode([
              {
                'name': 'nt-0077',
                'identity': '11112-0077',
                'firmware': '1.21.0',
                'status': 'connected',
              },
            ]),
            200,
          );
        }
        return http.Response('{}', 404);
      },
    );
    final cubit = createCubit(client: client);
    addTearDown(cubit.close);
    await cubit.initialize();

    // Switch to Bridge mode (triggers immediate auto-discovery).
    final discovered = cubit.stream.firstWhere(
      (state) =>
          state is DistingStateSelectDevice &&
          state.connectionMode == DistingConnectionMode.ntBridge &&
          !state.bridgeLoading &&
          state.selectedBridgeNtName == 'nt-0077',
    );
    cubit.setConnectionMode(DistingConnectionMode.ntBridge);
    await listDone.future;
    await discovered;

    // Flush queued SharedPreferences snapshot chain deterministically.
    await cubit.flushBridgePreferences();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('selectedConnectionMode'), 'ntBridge');
    expect(prefs.getString('nt_bridge_url'), 'http://127.0.0.1:3848');
    expect(prefs.getString('selectedBridgeNtName'), 'nt-0077');

    // Rapid edits coalesce to the latest complete snapshot without losing mode.
    cubit.updateBridgeSelection(url: 'http://10.0.0.1:3848');
    cubit.updateBridgeSelection(url: 'http://10.0.0.2:3848', token: 'tok-1');
    cubit.updateBridgeSelection(token: 'tok-final');
    await cubit.flushBridgePreferences();

    expect(prefs.getString('selectedConnectionMode'), 'ntBridge');
    expect(prefs.getString('nt_bridge_url'), 'http://10.0.0.2:3848');
    expect(prefs.getString('nt_bridge_token'), 'tok-final');
    expect(prefs.getString('selectedBridgeNtName'), isNull);
  });

  test('refuses connection when detail identity disagrees with discovered identity', () async {
    final client = createClient(
      handler: (request) async {
        if (request.url.path == '/nts') {
          return http.Response(
            jsonEncode([
              {
                'name': 'nt-0077',
                'identity': '11112-0077',
                'firmware': '1.21.0',
                'status': 'connected',
              },
            ]),
            200,
          );
        }
        if (request.url.path == '/nts/nt-0077') {
          return http.Response(
            jsonEncode({
              'name': 'nt-0077',
              'identity': '99999-8888',
              'port': 'disting NT',
              'sysex_id': 2,
              'firmware': '1.21.0',
              'status': 'connected',
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      },
    );
    final cubit = createCubit(client: client);
    addTearDown(cubit.close);
    await cubit.initialize();
    cubit.setConnectionMode(DistingConnectionMode.ntBridge);
    await cubit.discoverBridgeNts(url: 'http://127.0.0.1:3848');

    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );

    expect(createdTransports, isEmpty);
    final state = cubit.state as DistingStateSelectDevice;
    expect(state.bridgeError, contains('different unit'));
    expect(state.bridgeNts, isEmpty);
  });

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

  test('reconnect retries after version failure and resynchronizes changed preset before permitting edits', () async {
    final disconnectedObserved = Completer<void>();
    final cubit = createCubit(
      onTransportDisconnect: () {
        if (!disconnectedObserved.isCompleted) {
          disconnectedObserved.complete();
        }
      },
    );
    addTearDown(cubit.close);
    await cubit.initialize();
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    final initialManager = (cubit.state as DistingStateSynchronized).disting;
    expect((cubit.state as DistingStateSynchronized).presetName, 'Bridge Init');

    // NT drops off bridge; preset changes on hardware during the outage.
    currentStatus = 'absent';
    createdTransports.first.simulateDisconnect();
    await disconnectedObserved.future;

    expect(cubit.state, isA<DistingStateSynchronized>());
    expect(cubit.isTransportDisconnected, isTrue);

    // First reconnect transport fails version check, second succeeds with new preset.
    failVersionOnTransportNumber = 2;
    currentPresetName = 'After Outage';
    currentStatus = 'connected';

    final observedStates = <DistingState>[];
    final sub = cubit.stream.listen(observedStates.add);
    addTearDown(sub.cancel);

    final resynced = await cubit.stream
        .firstWhere(
          (state) =>
              state is DistingStateSynchronized &&
              !identical(state.disting, initialManager) &&
              state.presetName == 'After Outage',
        )
        .timeout(const Duration(seconds: 3));

    final syncState = resynced as DistingStateSynchronized;
    expect(syncState.presetName, 'After Outage');
    expect(syncState.bridgeNt?.name, 'nt-0077');
    expect(syncState.bridgeUrl, 'http://127.0.0.1:3848');
    expect(cubit.isTransportDisconnected, isFalse);
    // Must pass through Connected while resyncing so edits are blocked until fresh state arrives.
    expect(observedStates.any((s) => s is DistingStateConnected), isTrue);
    expect(createdTransports.length, greaterThanOrEqualTo(3));
    expect(createdTransports.last.isConnected, isTrue);
  });

  test('refuses reconnect when returning NT name belongs to a different hardware identity', () async {
    final disconnectedObserved = Completer<void>();
    final cubit = createCubit(
      onTransportDisconnect: () {
        if (!disconnectedObserved.isCompleted) {
          disconnectedObserved.complete();
        }
      },
    );
    addTearDown(cubit.close);
    await cubit.initialize();
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    expect(createdTransports, hasLength(1));

    // NT disconnects and a different hardware unit takes over the same name.
    currentIdentity = '99999-8888';
    currentStatus = 'connected';
    final refusedState = cubit.stream.firstWhere(
      (state) => state is DistingStateSelectDevice,
    );
    createdTransports.first.simulateDisconnect();
    await disconnectedObserved.future;

    final nextState = await refusedState.timeout(
      const Duration(seconds: 2),
    ) as DistingStateSelectDevice;
    expect(nextState.connectionMode, DistingConnectionMode.ntBridge);
    expect(nextState.bridgeError, contains('replaced by a different unit'));
    // Must NOT have opened a second WebSocket tunnel to the swapped unit.
    expect(createdTransports, hasLength(1));
  });

  test(
    'algorithm move mismatch recovery preserves bridgeNt and bridgeUrl',
    () async {
      currentSlotGuids = ['clck', 'attv'];
      final cubit = createCubit(moveVerificationDelay: Duration.zero);
      addTearDown(cubit.close);
      await cubit.initialize();
      await cubit.connectToBridge(
        url: 'http://127.0.0.1:3848',
        ntName: 'nt-0077',
      );
      var before = cubit.state as DistingStateSynchronized;
      if (before.algorithmLibraryLoading) {
        before =
            await cubit.stream
                    .firstWhere(
                      (s) =>
                          s is DistingStateSynchronized &&
                          !s.algorithmLibraryLoading,
                    )
                    .timeout(const Duration(seconds: 2))
                as DistingStateSynchronized;
      }
      expect(before.slots.map((s) => s.algorithm.guid), ['clck', 'attv']);
      expect(before.bridgeNt?.name, 'nt-0077');

      // Hardware rejects/ignores the move so verification reads back original order -> mismatch recovery!
      final recovered = cubit.stream.firstWhere(
        (state) =>
            state is DistingStateSynchronized &&
            state.slots.length == 2 &&
            state.slots[0].algorithm.guid == 'clck' &&
            state.slots[1].algorithm.guid == 'attv',
      );
      await cubit.moveAlgorithmDown(0);
      final after = await recovered.timeout(
        const Duration(seconds: 2),
      ) as DistingStateSynchronized;

      expect(after.bridgeNt?.name, 'nt-0077');
      expect(after.bridgeUrl, 'http://127.0.0.1:3848');
      expect(cubit.isBridgeConnection, isTrue);
    },
  );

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
      expect(createdTransports.first.disconnectCalls, 1);

      await cubit.goOnline();
      final onlineState = cubit.state as DistingStateSynchronized;
      expect(onlineState.offline, isFalse);
      expect(onlineState.bridgeNt?.name, 'nt-0077');
      expect(createdTransports, hasLength(2));
    },
  );

  test('settings change while connected invalidates Go Online automatic return even across silent reconnect', () async {
    final disconnectedObserved = Completer<void>();
    final cubit = createCubit(
      onTransportDisconnect: () {
        if (!disconnectedObserved.isCompleted) {
          disconnectedObserved.complete();
        }
      },
    );
    addTearDown(cubit.close);
    await cubit.initialize();
    cubit.setConnectionMode(DistingConnectionMode.ntBridge);
    await cubit.discoverBridgeNts(url: 'http://127.0.0.1:3848');
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    final initialManager = (cubit.state as DistingStateSynchronized).disting;
    expect(createdTransports, hasLength(1));

    // Change Bridge URL in Settings while still connected to Bridge A.
    await SettingsService().setBridgeUrl('http://second.local:3848');
    await cubit.syncBridgeSettingsFromService();

    // Active Bridge A session drops and silently reconnects to the same unit.
    final reconnected = cubit.stream.firstWhere(
      (state) =>
          state is DistingStateSynchronized &&
          !identical(state.disting, initialManager),
    );
    createdTransports.first.simulateDisconnect();
    await disconnectedObserved.future;
    await reconnected.timeout(const Duration(seconds: 2));
    expect(createdTransports, hasLength(2));

    // Going offline and back online must NOT reopen obsolete Bridge A or
    // clobber the newer Settings URL.
    await cubit.goOffline();
    currentIdentity = '11112-9999';
    await cubit.goOnline();

    expect(cubit.state, isA<DistingStateSelectDevice>());
    final selectState = cubit.state as DistingStateSelectDevice;
    expect(selectState.bridgeUrl, 'http://second.local:3848');
    expect(createdTransports, hasLength(2));
    expect(SettingsService().bridgeUrl, 'http://second.local:3848');
  });

  test('goOnline refuses replacement hardware using saved identity even when discovery list is empty', () async {
    final cubit = createCubit();
    addTearDown(cubit.close);
    await cubit.initialize();

    // Connect directly without running discoverBridgeNts so discovery cache is empty.
    await cubit.connectToBridge(
      url: 'http://127.0.0.1:3848',
      ntName: 'nt-0077',
    );
    expect(createdTransports, hasLength(1));

    await cubit.goOffline();
    currentIdentity = '11112-9999';
    await cubit.goOnline();

    expect(cubit.state, isA<DistingStateSelectDevice>());
    final selectState = cubit.state as DistingStateSelectDevice;
    expect(selectState.bridgeError, contains('different unit'));
    expect(createdTransports, hasLength(1));
  });
}
