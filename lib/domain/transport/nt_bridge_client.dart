import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:nt_helper/domain/transport/nt_bridge_models.dart';

/// REST discovery client for an NT Bridge server (`/nts`, `/nts/{name}`).
class NtBridgeClient {
  NtBridgeClient({http.Client? httpClient})
    : _httpClient = httpClient ?? http.Client(),
      _ownsClient = httpClient == null;

  final http.Client _httpClient;
  final bool _ownsClient;

  /// Lists all disting NT modules served by the Bridge (`GET /nts`).
  Future<List<BridgeNtInfo>> listNts(
    BridgeConnectionConfig config, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final uri = config.listNtsUri();
    final response = await _get(uri, config, timeout: timeout);
    final decoded = _decodeJson(response.body, uri);
    if (decoded is! List) {
      throw const NtBridgeException(
        code: 'invalid_response',
        message: 'Unexpected response from NT Bridge: expected a list of NTs.',
      );
    }
    try {
      return decoded
          .map((item) {
            if (item is! Map) {
              throw const FormatException('Expected JSON object for NT item');
            }
            return BridgeNtInfo.fromJson(Map<String, dynamic>.from(item));
          })
          .toList(growable: false);
    } on FormatException catch (e) {
      throw NtBridgeException(
        code: 'invalid_response',
        message: 'Could not parse NT Bridge response: ${e.message}',
      );
    }
  }

  /// Queries detailed status for one NT (`GET /nts/{name}`).
  Future<BridgeNtInfo> getNtDetail(
    BridgeConnectionConfig config,
    String ntName, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final uri = config.ntDetailUri(ntName);
    final response = await _get(uri, config, timeout: timeout);
    final decoded = _decodeJson(response.body, uri);
    if (decoded is! Map) {
      throw const NtBridgeException(
        code: 'invalid_response',
        message: 'Unexpected response from NT Bridge: expected an NT object.',
      );
    }
    try {
      return BridgeNtInfo.fromJson(Map<String, dynamic>.from(decoded));
    } on FormatException catch (e) {
      throw NtBridgeException(
        code: 'invalid_response',
        message: 'Could not parse NT Bridge detail response: ${e.message}',
      );
    }
  }

  Future<http.Response> _get(
    Uri uri,
    BridgeConnectionConfig config, {
    required Duration timeout,
  }) async {
    final http.Response response;
    try {
      response = await _httpClient
          .get(
            uri,
            headers: {'Accept': 'application/json', ...config.authHeaders()},
          )
          .timeout(timeout);
    } on TimeoutException {
      throw NtBridgeException(
        code: 'timeout',
        message: 'Timed out reaching NT Bridge at ${config.baseUrl}.',
      );
    } on SocketException catch (e) {
      throw NtBridgeException(
        code: 'network_error',
        message: 'Could not reach NT Bridge at ${config.baseUrl}: ${e.message}',
      );
    } on http.ClientException catch (e) {
      throw NtBridgeException(
        code: 'network_error',
        message: 'Could not reach NT Bridge at ${config.baseUrl}: ${e.message}',
      );
    }

    if (response.statusCode == 200) {
      return response;
    }

    throw _errorFromResponse(response, config);
  }

  dynamic _decodeJson(String body, Uri uri) {
    try {
      return jsonDecode(body);
    } on FormatException {
      throw NtBridgeException(
        code: 'invalid_response',
        message: 'NT Bridge at $uri returned non-JSON data.',
      );
    }
  }

  NtBridgeException _errorFromResponse(
    http.Response response,
    BridgeConnectionConfig config,
  ) {
    String? serverCode;
    String? serverMessage;
    try {
      final body = jsonDecode(response.body);
      if (body is Map) {
        if (body['code'] is String) serverCode = body['code'] as String;
        if (body['message'] is String) {
          serverMessage = body['message'] as String;
        }
      }
    } catch (_) {}

    final status = response.statusCode;
    if (status == 401) {
      return NtBridgeException(
        code: serverCode ?? 'unauthorized',
        statusCode: status,
        message: 'Authentication failed (401). Enter a valid NT Bridge bearer token.',
      );
    }
    if (status == 403) {
      return NtBridgeException(
        code: serverCode ?? 'forbidden',
        statusCode: status,
        message: serverMessage ?? 'NT Bridge refused the request (403).',
      );
    }
    if (status == 404) {
      return NtBridgeException(
        code: serverCode ?? 'not_found',
        statusCode: status,
        message:
            serverMessage ??
            'NT Bridge endpoint not found (404) at ${config.baseUrl}.',
      );
    }
    if (status == 503) {
      return NtBridgeException(
        code: serverCode ?? 'busy',
        statusCode: status,
        message: serverMessage ?? 'NT Bridge is busy (503).',
      );
    }
    return NtBridgeException(
      code: serverCode ?? 'http_error',
      statusCode: status,
      message: serverMessage ?? 'NT Bridge returned HTTP $status.',
    );
  }

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}
