import 'dart:convert';

import 'package:http/http.dart' as http;

/// A closed GoTrue session is final. A normal 401 (expired access token)
/// still belongs to the transport's one-refresh retry path.
class SessionRpcClient extends http.BaseClient {
  SessionRpcClient(
    this._inner, {
    required this.currentToken,
    required this.onClosed,
  });

  final http.Client _inner;
  final Future<String?> Function() currentToken;
  final void Function() onClosed;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bearer = request.headers['Authorization'];
    final response = await _inner.send(request);
    if (response.statusCode != 401 ||
        bearer == null ||
        !bearer.startsWith('Bearer ') ||
        bearer.length <= 7) {
      return response;
    }
    final bytes = await response.stream.toBytes();
    Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      // A proxy may have returned a non-JSON 401.
    }
    if (body is Map &&
        body['code'] == 'PT401' &&
        body['message'] == 'session_expired') {
      // Do not replay a request (especially a write) with another session.
      if (await currentToken() == bearer.substring(7)) onClosed();
      throw http.ClientException('session_expired');
    }
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
