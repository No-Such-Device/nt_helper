import 'package:flutter/foundation.dart';

/// Connection and firmware support status reported by NT Bridge (`NtStatus`).
enum BridgeNtStatus {
  /// Connected on USB and answering SysEx requests.
  connected,

  /// Disconnected (unplugged or rebooting); its name is retained by the Bridge.
  absent,

  /// Connected on USB but not answering SysEx requests.
  unresponsive,

  /// Firmware older than 1.21: no Bridge model/MCP, but raw MIDI tunnel works.
  unsupported,

  /// Unrecognized status value from a newer Bridge version.
  unknown;

  /// Whether a tunnel WebSocket connection can be attempted to this NT.
  ///
  /// Both `connected` and `unsupported` (pre-1.21 pass-through) are usable;
  /// `unresponsive` keeps the socket open while the NT may still answer.
  bool get canConnect => this != BridgeNtStatus.absent;

  String get displayLabel => switch (this) {
    BridgeNtStatus.connected => 'Connected',
    BridgeNtStatus.absent => 'Absent',
    BridgeNtStatus.unresponsive => 'Unresponsive',
    BridgeNtStatus.unsupported => 'Tunnel only',
    BridgeNtStatus.unknown => 'Unknown',
  };

  static BridgeNtStatus fromWire(String? value) => switch (value) {
    'connected' => BridgeNtStatus.connected,
    'absent' => BridgeNtStatus.absent,
    'unresponsive' => BridgeNtStatus.unresponsive,
    'unsupported' => BridgeNtStatus.unsupported,
    _ => BridgeNtStatus.unknown,
  };
}

/// Metadata for one disting NT exposed by an NT Bridge (`/nts` and `/nts/{name}`).
@immutable
class BridgeNtInfo {
  const BridgeNtInfo({
    required this.name,
    required this.identity,
    required this.firmware,
    required this.status,
    this.port,
    this.sysexId,
    this.revision,
    this.preset,
  });

  final String name;
  final String identity;
  final String firmware;
  final BridgeNtStatus status;
  final String? port;
  final int? sysexId;
  final int? revision;
  final String? preset;

  factory BridgeNtInfo.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    final identity = json['identity'];
    final firmware = json['firmware'];
    final status = json['status'];
    if (name is! String || name.isEmpty) {
      throw const FormatException('Missing NT name in bridge response');
    }
    return BridgeNtInfo(
      name: name,
      identity: identity is String ? identity : '',
      firmware: firmware is String ? firmware : '',
      status: BridgeNtStatus.fromWire(status is String ? status : null),
      port: json['port'] is String ? json['port'] as String : null,
      sysexId: json['sysex_id'] is int ? json['sysex_id'] as int : null,
      revision: json['revision'] is int ? json['revision'] as int : null,
      preset: json['preset'] is String ? json['preset'] as String : null,
    );
  }

  /// Concise dropdown label including firmware and status when notable.
  String get dropdownLabel {
    final fwSuffix = firmware.isNotEmpty ? 'fw $firmware' : '';
    if (status == BridgeNtStatus.connected) {
      return fwSuffix.isNotEmpty ? '$name ($fwSuffix)' : name;
    }
    final statusLabel = status.displayLabel.toLowerCase();
    if (fwSuffix.isNotEmpty) {
      return '$name ($fwSuffix — $statusLabel)';
    }
    return '$name ($statusLabel)';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BridgeNtInfo &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          identity == other.identity &&
          firmware == other.firmware &&
          status == other.status &&
          port == other.port &&
          sysexId == other.sysexId &&
          revision == other.revision &&
          preset == other.preset;

  @override
  int get hashCode => Object.hash(
    name,
    identity,
    firmware,
    status,
    port,
    sysexId,
    revision,
    preset,
  );
}

/// Validated connection configuration for an NT Bridge server.
@immutable
class BridgeConnectionConfig {
  const BridgeConnectionConfig._({required this.baseUri, this.token});

  /// Normalized HTTP(S) base URI without trailing slash.
  final Uri baseUri;

  /// Optional bearer token (trimmed; null when absent/blank).
  final String? token;

  String get baseUrl => baseUri.toString();

  /// Parses and normalizes a user-provided bridge URL and optional token.
  ///
  /// Accepts `http://`, `https://`, `ws://`, `wss://`, or a bare `host:port`
  /// (which defaults to `http://`). Throws [NtBridgeException] with code
  /// `invalid_url` if the URL cannot be parsed or has no host.
  factory BridgeConnectionConfig.parse(String rawUrl, {String? token}) {
    var trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      throw const NtBridgeException(
        code: 'invalid_url',
        message: 'Enter an NT Bridge URL (for example http://127.0.0.1:3848).',
      );
    }
    if (!trimmed.contains('://')) {
      trimmed = 'http://$trimmed';
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || parsed.host.isEmpty) {
      throw NtBridgeException(
        code: 'invalid_url',
        message: 'Invalid NT Bridge URL: "$rawUrl".',
      );
    }

    final normalizedScheme = switch (parsed.scheme.toLowerCase()) {
      'http' || 'ws' => 'http',
      'https' || 'wss' => 'https',
      _ => throw NtBridgeException(
        code: 'invalid_url',
        message:
            'Unsupported URL scheme "${parsed.scheme}". Use http:// or https://.',
      ),
    };

    var cleanPath = parsed.path;
    while (cleanPath.endsWith('/')) {
      cleanPath = cleanPath.substring(0, cleanPath.length - 1);
    }

    final baseUri = Uri(
      scheme: normalizedScheme,
      userInfo: parsed.userInfo,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: cleanPath,
    );

    final trimmedToken = token?.trim();
    return BridgeConnectionConfig._(
      baseUri: baseUri,
      token: (trimmedToken == null || trimmedToken.isEmpty)
          ? null
          : trimmedToken,
    );
  }

  /// `GET /nts` URI.
  Uri listNtsUri() => baseUri.replace(path: '${baseUri.path}/nts');

  /// `GET /nts/{name}` URI.
  Uri ntDetailUri(String ntName) => baseUri.replace(
    path: '${baseUri.path}/nts/${Uri.encodeComponent(ntName)}',
  );

  /// `ws(s)://.../nts/{name}/midi` WebSocket tunnel URI.
  Uri midiTunnelUri(String ntName) => baseUri.replace(
    scheme: baseUri.scheme == 'https' ? 'wss' : 'ws',
    path: '${baseUri.path}/nts/${Uri.encodeComponent(ntName)}/midi',
  );

  /// Authorization headers for REST and WebSocket upgrade requests.
  ///
  /// Deliberately omits `Origin` so loopback NT Bridge instances accept requests.
  Map<String, String> authHeaders() {
    if (token == null) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BridgeConnectionConfig &&
          baseUri == other.baseUri &&
          token == other.token;

  @override
  int get hashCode => Object.hash(baseUri, token);
}

/// Structured error from NT Bridge REST discovery or WebSocket tunnel calls.
class NtBridgeException implements Exception {
  const NtBridgeException({
    required this.code,
    required this.message,
    this.statusCode,
  });

  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}
