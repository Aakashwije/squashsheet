/// The HTTP boundary to the cloud API.
///
/// Transport is behind an interface so the sync rules can be tested without a
/// network, and so a future build can swap in a different client without
/// touching anything above this layer.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'cloud_config.dart';
import 'cloud_event.dart';

/// One HTTP response, reduced to what this layer acts on.
class CloudResponse {
  const CloudResponse({required this.statusCode, required this.body});

  final int statusCode;
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  /// A competing write, or an archived match. Never merged silently.
  bool get isConflict => statusCode == 409;

  /// The server rejected the request itself. Retrying unchanged will not help.
  bool get isClientError => statusCode >= 400 && statusCode < 500 && !isConflict;

  /// The error message the API returned, if it used the standard envelope.
  String get errorMessage {
    final error = body['error'];
    if (error is Map<String, Object?>) {
      final message = error['message'];
      if (message is String && message.isNotEmpty) return message;
    }
    return 'HTTP $statusCode';
  }

  int? get serverVersion {
    final version = body['serverVersion'];
    return version is int ? version : null;
  }
}

/// Raised when the request never reached the server: no signal, DNS failure,
/// timeout. This is the normal courtside case, not an error condition — the
/// caller keeps the queue and tries again later.
class CloudUnreachable implements Exception {
  const CloudUnreachable(this.cause);

  final Object cause;

  @override
  String toString() => 'CloudUnreachable: $cause';
}

abstract class CloudTransport {
  Future<CloudResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers,
    Map<String, Object?>? body,
  });
}

/// The real transport, over `package:http`.
class HttpCloudTransport implements CloudTransport {
  HttpCloudTransport({http.Client? client, Duration? timeout})
      : _client = client ?? http.Client(),
        _timeout = timeout ?? const Duration(seconds: 20);

  final http.Client _client;
  final Duration _timeout;

  @override
  Future<CloudResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, Object?>? body,
  }) async {
    final request = http.Request(method, url);
    request.headers.addAll(headers);
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }

    try {
      final streamed = await _client.send(request).timeout(_timeout);
      final response = await http.Response.fromStream(streamed);

      Map<String, Object?> decoded = const {};
      if (response.body.isNotEmpty) {
        final parsed = jsonDecode(response.body);
        if (parsed is Map<String, Object?>) decoded = parsed;
      }
      return CloudResponse(statusCode: response.statusCode, body: decoded);
    } on FormatException catch (error) {
      // A 200 that is not JSON is a broken deployment, not an unreachable one.
      return CloudResponse(
        statusCode: 502,
        body: {
          'error': {'message': 'malformed response: $error'}
        },
      );
    } catch (error) {
      throw CloudUnreachable(error);
    }
  }
}

/// Typed calls against the API. Knows the endpoints and the envelope shapes;
/// knows nothing about queueing or retries.
class CloudClient {
  CloudClient({required this.config, CloudTransport? transport})
      : _transport = transport ?? HttpCloudTransport();

  final CloudConfig config;
  final CloudTransport _transport;

  Future<Map<String, String>> _headers() async {
    final token = await config.tokenProvider?.call();
    return {
      'Accept': 'application/json',
      'X-Club-Id': config.clubId,
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// Creates the match server-side. Idempotent on [matchId]: a retry after a
  /// dropped response returns the match that already exists.
  Future<CloudResponse> createMatch({
    required String matchId,
    required Map<String, Object?> setup,
  }) async {
    return _transport.send(
      'POST',
      config.endpoint('/api/v1/matches'),
      headers: await _headers(),
      body: {'id': matchId, ...setup},
    );
  }

  /// Pushes a batch of queued events.
  Future<CloudResponse> sync({
    required String matchId,
    required int baseVersion,
    required String clientId,
    required List<CloudEvent> events,
  }) async {
    return _transport.send(
      'POST',
      config.endpoint('/api/v1/matches/$matchId/sync'),
      headers: await _headers(),
      body: {
        'baseVersion': baseVersion,
        'clientId': clientId,
        'events': [for (final event in events) event.toJson()],
      },
    );
  }

  /// Reads the events this device has not seen, for reconciling a conflict.
  Future<CloudResponse> events({
    required String matchId,
    required int afterVersion,
  }) async {
    return _transport.send(
      'GET',
      config.endpoint(
        '/api/v1/matches/$matchId/events',
        {'afterVersion': '$afterVersion'},
      ),
      headers: await _headers(),
    );
  }
}
