import 'dart:async';

import 'package:http/http.dart' as http;

import 'api_http_client.dart';
import 'auth_session.dart';

/// 普通 JSON API：正文读完才算完成，避免只给响应头设置超时。
class HttpRequests {
  HttpRequests() : _sessionRevision = AuthSession.revision;

  static final _sessionClient = _SessionClient();
  final int _sessionRevision;

  Future<http.Response> _request(
    String method,
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    AuthSession.ensureRevision(_sessionRevision);
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      method,
      url,
      abortTrigger: abort.future,
    );
    if (headers != null) request.headers.addAll(headers);
    if (body != null) {
      if (body is String) {
        request.body = body;
      } else if (body is List) {
        request.bodyBytes = body.cast<int>();
      } else if (body is Map) {
        request.bodyFields = body.cast<String, String>();
      } else {
        throw ArgumentError('Invalid request body "$body".');
      }
    }

    try {
      final response = await _sessionClient.client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(
            timeout,
            onTimeout: () {
              abort.complete();
              throw TimeoutException('网络请求超时', timeout);
            },
          );
      AuthSession.ensureRevision(_sessionRevision);
      return response;
    } catch (_) {
      AuthSession.ensureRevision(_sessionRevision);
      rethrow;
    }
  }

  Future<http.Response> get(
    Uri url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 25),
  }) => _request('GET', url, headers: headers, timeout: timeout);

  Future<http.Response> head(Uri url, {Map<String, String>? headers}) =>
      _request('HEAD', url, headers: headers);

  Future<http.Response> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Duration timeout = const Duration(seconds: 25),
  }) => _request('POST', url, headers: headers, body: body, timeout: timeout);

  Future<http.Response> put(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
  }) => _request('PUT', url, headers: headers, body: body);

  Future<http.Response> delete(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
  }) => _request('DELETE', url, headers: headers, body: body);
}

/// 共享客户端随登录会话释放。单次请求的取消由 AbortableRequest 处理。
class _SessionClient {
  _SessionClient() {
    AuthSession.changes.listen((_) {
      final client = _client;
      _client = null;
      client?.close();
    });
  }

  http.Client? _client;

  http.Client get client => _client ??= ApiHttpClient.create();
}

/// 每次请求持有独立连接，截止时间覆盖请求发送和完整响应正文。
/// Future.timeout 本身不会取消网络请求，因此超时也必须关闭 client。
Future<T> runHttpRequest<T>(
  Future<T> Function(http.Client client) request, {
  Duration timeout = const Duration(seconds: 25),
  http.Client Function() clientFactory = ApiHttpClient.create,
  int? sessionRevision,
}) async {
  if (sessionRevision != null) AuthSession.ensureRevision(sessionRevision);
  final client = clientFactory();
  try {
    final response = await request(client).timeout(
      timeout,
      onTimeout: () {
        client.close();
        throw TimeoutException('网络请求超时', timeout);
      },
    );
    if (sessionRevision != null) AuthSession.ensureRevision(sessionRevision);
    return response;
  } finally {
    client.close();
  }
}
