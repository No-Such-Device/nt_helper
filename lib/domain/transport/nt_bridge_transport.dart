import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';

/// WebSocket close codes defined by NT Bridge (`src/tunnel.rs`).
abstract final class NtBridgeCloseCode {
  static const int goingAway = 1001;
  static const int unsupportedData = 1003;
  static const int ntAbsent = 4001;
  static const int tooSlow = 4002;
}

/// Thin wrapper over a binary WebSocket connection for testability.
abstract interface class NtBridgeSocket {
  Stream<dynamic> get stream;
  int? get closeCode;
  String? get closeReason;
  void add(Uint8List data);
  Future<void> close([int? code, String? reason]);
}

class _IoNtBridgeSocket implements NtBridgeSocket {
  _IoNtBridgeSocket(this._socket);

  final WebSocket _socket;

  @override
  Stream<dynamic> get stream => _socket;

  @override
  int? get closeCode => _socket.closeCode;

  @override
  String? get closeReason => _socket.closeReason;

  @override
  void add(Uint8List data) => _socket.add(data);

  @override
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason);
}

typedef NtBridgeSocketConnector = Future<NtBridgeSocket> Function(
  Uri uri, {
  Map<String, String> headers,
  Duration timeout,
});

const _kWebSocketGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

Future<NtBridgeSocket> defaultNtBridgeSocketConnector(
  Uri uri, {
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 5),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  final httpUri = uri.replace(
    scheme: uri.scheme.toLowerCase() == 'wss' ? 'https' : 'http',
  );
  final random = Random.secure();
  final nonceBytes = List<int>.generate(16, (_) => random.nextInt(256));
  final key = base64.encode(nonceBytes);
  final expectedAccept = base64.encode(
    sha1.convert(utf8.encode('$key$_kWebSocketGuid')).bytes,
  );

  try {
    final request = await client.getUrl(httpUri).timeout(timeout);
    request.headers
      ..set(HttpHeaders.connectionHeader, 'Upgrade')
      ..set(HttpHeaders.upgradeHeader, 'websocket')
      ..set('Sec-WebSocket-Key', key)
      ..set('Sec-WebSocket-Version', '13');
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }

    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.switchingProtocols) {
      final body = await utf8
          .decodeStream(response)
          .timeout(const Duration(seconds: 1))
          .catchError((_) => '');
      throw _upgradeFailureException(response.statusCode, body);
    }

    final accept = response.headers.value('sec-websocket-accept');
    if (accept != expectedAccept) {
      throw const NtBridgeException(
        code: 'tunnel_error',
        message:
            'NT Bridge WebSocket handshake returned an invalid accept key.',
      );
    }

    final detached = await response.detachSocket();
    final socket = WebSocket.fromUpgradedSocket(detached, serverSide: false);
    socket.pingInterval = const Duration(seconds: 15);
    return _IoNtBridgeSocket(socket);
  } finally {
    client.close();
  }
}

NtBridgeException _upgradeFailureException(int statusCode, String body) {
  String? serverCode;
  String? serverMessage;
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      if (decoded['code'] is String) serverCode = decoded['code'] as String;
      if (decoded['message'] is String) {
        serverMessage = decoded['message'] as String;
      }
    }
  } catch (_) {}

  if (statusCode == HttpStatus.unauthorized) {
    return NtBridgeException(
      code: serverCode ?? 'unauthorized',
      statusCode: statusCode,
      message: 'Authentication failed (401) opening tunnel. Check your NT Bridge bearer token.',
    );
  }
  if (statusCode == HttpStatus.forbidden) {
    return NtBridgeException(
      code: serverCode ?? 'forbidden',
      statusCode: statusCode,
      message:
          serverMessage ?? 'NT Bridge refused the tunnel connection (403).',
    );
  }
  if (statusCode == HttpStatus.notFound) {
    return NtBridgeException(
      code: serverCode ?? 'not_found',
      statusCode: statusCode,
      message: serverMessage ?? 'NT was not found on the Bridge (404).',
    );
  }
  if (statusCode == HttpStatus.serviceUnavailable) {
    return NtBridgeException(
      code: serverCode ?? 'busy',
      statusCode: statusCode,
      message:
          serverMessage ??
          'NT Bridge has too many tunnel clients connected (503).',
    );
  }
  return NtBridgeException(
    code: serverCode ?? 'tunnel_error',
    statusCode: statusCode,
    message:
        serverMessage ??
        'NT Bridge rejected the WebSocket upgrade (HTTP $statusCode).',
  );
}

/// [DistingTransport] backed by an NT Bridge WebSocket tunnel
/// (`ws(s)://<bridge>/nts/{name}/midi`).
///
/// Each binary WebSocket frame carries exactly one complete MIDI/SysEx message.
class NtBridgeTransport implements DistingTransport {
  NtBridgeTransport({
    required this.config,
    required this.ntInfo,
    Object? attributionScope,
    NtBridgeSocketConnector? connector,
    this.connectTimeout = const Duration(seconds: 5),
  }) : _attributionScope = attributionScope ?? _scopeFor(config, ntInfo.name),
       _connector = connector ?? defaultNtBridgeSocketConnector;

  /// Largest incoming client message accepted by NT Bridge (`MAX_CLIENT_MESSAGE`).
  static const int maxClientMessageBytes = 1 << 20;

  static final Map<String, Object> _sharedScopes = {};

  static Object _scopeFor(BridgeConnectionConfig config, String ntName) =>
      _sharedScopes.putIfAbsent('${config.baseUrl}/$ntName', Object.new);

  final BridgeConnectionConfig config;
  final BridgeNtInfo ntInfo;
  final Object _attributionScope;
  final NtBridgeSocketConnector _connector;
  final Duration connectTimeout;

  final StreamController<Uint8List> _incomingController =
      StreamController<Uint8List>.broadcast();
  final StreamController<DistingTransportState> _stateController =
      StreamController<DistingTransportState>.broadcast();

  NtBridgeSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  DistingTransportState _state = DistingTransportState.disconnected;
  int? _lastCloseCode;
  String? _lastCloseReason;
  bool _disposed = false;

  int? get lastCloseCode => _lastCloseCode;
  String? get lastCloseReason => _lastCloseReason;

  @override
  set onWrongDevicePacket(void Function()? callback) {}

  @override
  Object get attributionScope => _attributionScope;

  @override
  String get endpointId => 'nt-bridge:${config.baseUrl}/${ntInfo.name}';

  @override
  String get displayName => '${ntInfo.name} (${config.baseUri.host})';

  @override
  bool get supportsFirmwareUpdate => false;

  @override
  Duration get requestTimeoutHeadroom => const Duration(milliseconds: 100);

  @override
  Duration get minimumDefaultTimeout => const Duration(seconds: 1);

  @override
  DistingTransportState get connectionState => _state;

  @override
  bool get isConnected => _state == DistingTransportState.connected;

  @override
  Stream<DistingTransportState> get onConnectionStateChanged =>
      _stateController.stream;

  @override
  Stream<Uint8List> get incomingPackets => _incomingController.stream;

  void _setState(DistingTransportState next) {
    if (_disposed || _state == next) return;
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  @override
  Future<void> connect() async {
    if (_disposed) {
      throw StateError('NtBridgeTransport has been disposed');
    }
    if (_state == DistingTransportState.connected && _socket != null) {
      return;
    }

    _lastCloseCode = null;
    _lastCloseReason = null;
    _setState(DistingTransportState.connecting);

    final uri = config.midiTunnelUri(ntInfo.name);
    final NtBridgeSocket socket;
    try {
      socket = await _connector(
        uri,
        headers: config.authHeaders(),
        timeout: connectTimeout,
      );
    } on TimeoutException {
      _setState(DistingTransportState.disconnected);
      throw NtBridgeException(
        code: 'timeout',
        message: 'Timed out opening NT Bridge tunnel for "${ntInfo.name}".',
      );
    } on WebSocketException catch (e) {
      _setState(DistingTransportState.disconnected);
      throw _mapWebSocketException(e);
    } on SocketException catch (e) {
      _setState(DistingTransportState.disconnected);
      throw NtBridgeException(
        code: 'network_error',
        message: 'Could not open NT Bridge tunnel: ${e.message}',
      );
    } catch (e) {
      _setState(DistingTransportState.disconnected);
      if (e is NtBridgeException) rethrow;
      throw NtBridgeException(
        code: 'tunnel_error',
        message: 'Could not open NT Bridge tunnel: $e',
      );
    }

    if (_disposed) {
      unawaited(socket.close(WebSocketStatus.normalClosure).catchError((_) {}));
      throw StateError('NtBridgeTransport disposed during connect');
    }

    _socket = socket;
    _socketSub = socket.stream.listen(
      _handleFrame,
      onError: _handleSocketError,
      onDone: () => _handleSocketDone(socket),
      cancelOnError: false,
    );
    _setState(DistingTransportState.connected);
  }

  NtBridgeException _mapWebSocketException(WebSocketException error) {
    final msg = error.message;
    if (msg.contains('401')) {
      return const NtBridgeException(
        code: 'unauthorized',
        statusCode: 401,
        message: 'Authentication failed (401) opening tunnel. Check your NT Bridge bearer token.',
      );
    }
    if (msg.contains('403')) {
      return const NtBridgeException(
        code: 'forbidden',
        statusCode: 403,
        message: 'NT Bridge refused the tunnel connection (403).',
      );
    }
    if (msg.contains('404')) {
      return NtBridgeException(
        code: 'not_found',
        statusCode: 404,
        message: 'NT "${ntInfo.name}" was not found on the Bridge.',
      );
    }
    if (msg.contains('503')) {
      return const NtBridgeException(
        code: 'busy',
        statusCode: 503,
        message: 'NT Bridge has too many tunnel clients connected (503).',
      );
    }
    return NtBridgeException(
      code: 'tunnel_error',
      message: 'NT Bridge tunnel rejected: $msg',
    );
  }

  void _handleFrame(dynamic frame) {
    if (_disposed) return;
    if (frame is Uint8List) {
      if (!_incomingController.isClosed) {
        _incomingController.add(Uint8List.fromList(frame));
      }
    } else if (frame is List<int>) {
      if (!_incomingController.isClosed) {
        _incomingController.add(Uint8List.fromList(frame));
      }
    }
  }

  void _handleSocketError(Object error, StackTrace stackTrace) {
    if (_disposed) return;
    if (!_incomingController.isClosed) {
      _incomingController.addError(error, stackTrace);
    }
  }

  void _handleSocketDone(NtBridgeSocket closedSocket) {
    if (!identical(_socket, closedSocket)) return;
    _lastCloseCode = closedSocket.closeCode;
    _lastCloseReason = closedSocket.closeReason;
    _socket = null;
    _socketSub = null;
    _setState(DistingTransportState.disconnected);
  }

  @override
  void send(Uint8List data) {
    final socket = _socket;
    if (_disposed ||
        socket == null ||
        _state != DistingTransportState.connected) {
      throw StateError('NT Bridge transport is not connected');
    }
    if (data.length > maxClientMessageBytes) {
      throw ArgumentError(
        'NT Bridge frame exceeds $maxClientMessageBytes bytes (${data.length})',
      );
    }
    socket.add(data);
  }

  @override
  Future<void> disconnect() async {
    final socket = _socket;
    final sub = _socketSub;
    _socket = null;
    _socketSub = null;

    if (_state != DistingTransportState.disconnected) {
      _setState(DistingTransportState.disconnecting);
    }

    await sub?.cancel();
    if (socket != null) {
      try {
        await socket
            .close(WebSocketStatus.normalClosure)
            .timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
    _setState(DistingTransportState.disconnected);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final socket = _socket;
    final sub = _socketSub;
    _socket = null;
    _socketSub = null;
    _state = DistingTransportState.disconnected;
    unawaited(sub?.cancel().catchError((_) {}));
    if (socket != null) {
      unawaited(
        socket
            .close(WebSocketStatus.normalClosure)
            .timeout(const Duration(seconds: 1))
            .catchError((_) {}),
      );
    }
    _incomingController.close();
    _stateController.close();
  }
}
