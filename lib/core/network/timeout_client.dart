import 'dart:async';

import 'package:http/http.dart' as http;

/// 응답이 없는 요청을 끝내는 HTTP 클라이언트.
///
/// Supabase 기본 클라이언트에는 시간 제한이 없어, 연결만 되고 응답이 오지 않으면
/// 화면이 끝없이 로딩에 머문다. 사진 업로드와 Edge Function은 더 오래 기다린다.
class TimeoutClient extends http.BaseClient {
  TimeoutClient({
    http.Client? inner,
    this.timeout = const Duration(seconds: 15),
    this.longTimeout = const Duration(seconds: 60),
  }) : _inner = inner ?? http.Client();

  final http.Client _inner;
  final Duration timeout;
  final Duration longTimeout;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final limit = path.startsWith('/storage/') || path.startsWith('/functions/')
        ? longTimeout
        : timeout;
    final res = await _inner.send(request).timeout(limit);
    return http.StreamedResponse(
      // 본문이 오다가 멈춘 경우도 끝낸다.
      res.stream.timeout(limit),
      res.statusCode,
      contentLength: res.contentLength,
      request: res.request,
      headers: res.headers,
      isRedirect: res.isRedirect,
      persistentConnection: res.persistentConnection,
      reasonPhrase: res.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
