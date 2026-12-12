import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nt_helper/domain/disting_midi_manager.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_client.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';
import 'package:nt_helper/domain/transport/nt_bridge_transport.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _ntSysEx(int sysExId, int cmd, List<int> payload) =>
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService().init();
  });

  group('BridgeConnectionConfig', () {
    test('normalizes bare host:port, trailing slashes, and ws schemes', () {
      final bare = BridgeConnectionConfig.parse('127.0.0.1:3848/');
      expect(bare.baseUrl, 'http://127.0.0.1:3848');
      expect(bare.listNtsUri(), Uri.parse('http://127.0.0.1:3848/nts'));
      expect(
        bare.ntDetailUri('nt-0077'),
        Uri.parse('http://127.0.0.1:3848/nts/nt-0077'),
      );
      expect(
        bare.midiTunnelUri('nt-0077'),
        Uri.parse('ws://127.0.0.1:3848/nts/nt-0077/midi'),
      );
      expect(bare.authHeaders(), isEmpty);

      final secure = BridgeConnectionConfig.parse(
        'wss://bridge.example.com:8443/prefix///',
        token: '  my-token  ',
      );
      expect(secure.baseUrl, 'https://bridge.example.com:8443/prefix');
      expect(
        secure.midiTunnelUri('left rack'),
        Uri.parse('wss://bridge.example.com:8443/prefix/nts/left%20rack/midi'),
      );
      expect(secure.authHeaders(), {'Authorization': 'Bearer my-token'});
    });

    test('rejects empty or invalid URLs', () {
      expect(
        () => BridgeConnectionConfig.parse('   '),
        throwsA(
          isA<NtBridgeException>().having((e) => e.code, 'code', 'invalid_url'),
        ),
      );
      expect(
        () => BridgeConnectionConfig.parse('ftp://127.0.0.1:3848'),
        throwsA(
          isA<NtBridgeException>().having((e) => e.code, 'code', 'invalid_url'),
        ),
      );
    });
  });

  group('NtBridgeClient', () {
    test('lists NTs and sends bearer token without Origin header', () async {
      late http.Request captured;
      final mockHttp = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode([
            {
              'name': 'nt-0077',
              'identity': '11112-0077',
              'firmware': '1.21.0',
              'status': 'connected',
            },
            {
              'name': 'nt-old',
              'identity': '11112-0001',
              'firmware': '1.19.0',
              'status': 'unsupported',
            },
            {
              'name': 'nt-gone',
              'identity': '11112-0099',
              'firmware': '1.21.0',
              'status': 'absent',
            },
          ]),
          200,
        );
      });
      final client = NtBridgeClient(httpClient: mockHttp);
      final config = BridgeConnectionConfig.parse(
        'http://127.0.0.1:3848',
        token: 'secret-token',
      );

      final nts = await client.listNts(config);

      expect(captured.url, Uri.parse('http://127.0.0.1:3848/nts'));
      expect(captured.headers['Authorization'], 'Bearer secret-token');
      expect(captured.headers.containsKey('Origin'), isFalse);
      expect(nts, hasLength(3));
      expect(nts[0].name, 'nt-0077');
      expect(nts[0].status, BridgeNtStatus.connected);
      expect(nts[0].status.canConnect, isTrue);
      expect(nts[1].status, BridgeNtStatus.unsupported);
      expect(nts[1].status.canConnect, isTrue);
      expect(nts[2].status, BridgeNtStatus.absent);
      expect(nts[2].status.canConnect, isFalse);
    });

    test('fetches NT detail including sysex_id and preset', () async {
      final mockHttp = MockClient((request) async {
        expect(request.url.path, '/nts/nt-0077');
        return http.Response(
          jsonEncode({
            'name': 'nt-0077',
            'identity': '11112-0077',
            'port': 'disting NT',
            'sysex_id': 7,
            'firmware': '1.21.0',
            'status': 'connected',
            'revision': 42,
            'preset': 'Ambient Pad',
          }),
          200,
        );
      });
      final client = NtBridgeClient(httpClient: mockHttp);
      final config = BridgeConnectionConfig.parse('http://127.0.0.1:3848');

      final detail = await client.getNtDetail(config, 'nt-0077');

      expect(detail.sysexId, 7);
      expect(detail.preset, 'Ambient Pad');
      expect(detail.revision, 42);
      expect(detail.port, 'disting NT');
    });

    test('maps 401, 404, and 503 API errors cleanly', () async {
      final client = NtBridgeClient(
        httpClient: MockClient((request) async {
          return switch (request.url.path) {
            '/nts' => http.Response(
              jsonEncode({'code': 'unauthorized', 'message': 'bad token'}),
              401,
            ),
            '/nts/missing' => http.Response(
              jsonEncode({
                'code': 'not_found',
                'message': 'no NT named missing',
              }),
              404,
            ),
            _ => http.Response(
              jsonEncode({'code': 'busy', 'message': 'too many clients'}),
              503,
            ),
          };
        }),
      );
      final config = BridgeConnectionConfig.parse('http://127.0.0.1:3848');

      await expectLater(
        client.listNts(config),
        throwsA(
          isA<NtBridgeException>()
              .having((e) => e.code, 'code', 'unauthorized')
              .having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      await expectLater(
        client.getNtDetail(config, 'missing'),
        throwsA(
          isA<NtBridgeException>()
              .having((e) => e.code, 'code', 'not_found')
              .having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
      await expectLater(
        client.getNtDetail(config, 'busy-nt'),
        throwsA(
          isA<NtBridgeException>()
              .having((e) => e.code, 'code', 'busy')
              .having((e) => e.statusCode, 'statusCode', 503),
        ),
      );
    });
  });

  group('NtBridgeTransport (loopback WebSocket)', () {
    late HttpServer server;
    HttpOverrides? previousHttpOverrides;
    WebSocket? serverSocket;
    String? seenAuthHeader;
    String? seenOriginHeader;
    bool requireToken = false;
    final receivedByServer = <Uint8List>[];

    setUp(() async {
      previousHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      serverSocket = null;
      seenAuthHeader = null;
      seenOriginHeader = null;
      requireToken = false;
      receivedByServer.clear();

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) async {
        seenAuthHeader = request.headers.value(HttpHeaders.authorizationHeader);
        seenOriginHeader = request.headers.value('origin');
        if (requireToken && seenAuthHeader != 'Bearer expected-secret') {
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..write(jsonEncode({'code': 'unauthorized', 'message': 'denied'}));
          await request.response.close();
          return;
        }
        if (request.uri.path == '/nts/nt-0077/midi') {
          final ws = await WebSocketTransformer.upgrade(request);
          serverSocket = ws;
          ws.listen((dynamic frame) {
            if (frame is List<int>) {
              final bytes = Uint8List.fromList(frame);
              receivedByServer.add(bytes);
              // Echo Disting NT version (0x22 -> 0x32) and preset name (0x41 -> 0x41)
              if (bytes.length >= 8 &&
                  bytes[0] == 0xF0 &&
                  bytes[1] == 0x00 &&
                  bytes[2] == 0x21 &&
                  bytes[3] == 0x27 &&
                  bytes[4] == 0x6D) {
                final id = bytes[5];
                final cmd = bytes[6];
                if (cmd ==
                    DistingNTRequestMessageType.requestVersionString.value) {
                  ws.add(
                    _ntSysEx(id, DistingNTRespMessageType.respMessage.value, [
                      ...utf8.encode('1.21.0\n2026-12-01'),
                      0,
                    ]),
                  );
                } else if (cmd ==
                    DistingNTRequestMessageType.requestPresetName.value) {
                  ws.add(
                    _ntSysEx(
                      id,
                      DistingNTRespMessageType.respPresetName.value,
                      [...utf8.encode('Bridge Preset'), 0],
                    ),
                  );
                }
              }
            }
          });
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
    });

    tearDown(() async {
      await serverSocket?.close();
      await server.close(force: true);
      HttpOverrides.global = previousHttpOverrides;
    });

    test('round-trips DistingMidiManager SysEx requests and CC notifications over WebSocket', () async {
      requireToken = true;
      final config = BridgeConnectionConfig.parse(
        'http://127.0.0.1:${server.port}',
        token: 'expected-secret',
      );
      const ntInfo = BridgeNtInfo(
        name: 'nt-0077',
        identity: '11112-0077',
        firmware: '1.21.0',
        status: BridgeNtStatus.connected,
        sysexId: 3,
      );
      final transport = NtBridgeTransport(config: config, ntInfo: ntInfo);
      addTearDown(() async {
        await transport.disconnect();
        transport.dispose();
      });

      await transport.connect();
      expect(transport.isConnected, isTrue);
      expect(transport.supportsFirmwareUpdate, isFalse);
      expect(seenAuthHeader, 'Bearer expected-secret');
      expect(seenOriginHeader, isNull);

      final manager = DistingMidiManager.fromTransport(
        transport: transport,
        sysExId: 3,
      );
      addTearDown(manager.dispose);

      final version = await manager.requestVersionString();
      expect(version, '1.21.0\n2026-12-01');

      final presetName = await manager.requestPresetName();
      expect(presetName, 'Bridge Preset');

      // Verify non-SysEx CC notifications broadcast by Bridge arrive intact.
      final ccCompleter = Completer<(int, int, int)>();
      manager.setCcCallback((channel, cc, value) {
        if (!ccCompleter.isCompleted) {
          ccCompleter.complete((channel, cc, value));
        }
      });
      serverSocket!.add(Uint8List.fromList([0xB2, 74, 99]));
      expect(await ccCompleter.future, (2, 74, 99));
    });

    test('emits disconnected state and captures close code 4001 when NT goes absent', () async {
      final config = BridgeConnectionConfig.parse(
        'http://127.0.0.1:${server.port}',
      );
      const ntInfo = BridgeNtInfo(
        name: 'nt-0077',
        identity: '11112-0077',
        firmware: '1.21.0',
        status: BridgeNtStatus.connected,
      );
      final transport = NtBridgeTransport(config: config, ntInfo: ntInfo);
      addTearDown(transport.dispose);

      await transport.connect();
      final disconnected = transport.onConnectionStateChanged.firstWhere(
        (state) => state == DistingTransportState.disconnected,
      );

      await serverSocket!.close(NtBridgeCloseCode.ntAbsent, 'NT absent');
      await disconnected;

      expect(transport.isConnected, isFalse);
      expect(transport.lastCloseCode, NtBridgeCloseCode.ntAbsent);
      expect(transport.lastCloseReason, 'NT absent');
      expect(
        () => transport.send(Uint8List.fromList([0xF0, 0xF7])),
        throwsStateError,
      );
    });

    test('surfaces 401 unauthorized WebSocket upgrade errors', () async {
      requireToken = true;
      final config = BridgeConnectionConfig.parse(
        'http://127.0.0.1:${server.port}',
        token: 'wrong-token',
      );
      const ntInfo = BridgeNtInfo(
        name: 'nt-0077',
        identity: '11112-0077',
        firmware: '1.21.0',
        status: BridgeNtStatus.connected,
      );
      final transport = NtBridgeTransport(config: config, ntInfo: ntInfo);
      addTearDown(transport.dispose);

      await expectLater(
        transport.connect(),
        throwsA(
          isA<NtBridgeException>()
              .having((e) => e.code, 'code', 'unauthorized')
              .having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      expect(transport.isConnected, isFalse);
    });
  });
}
