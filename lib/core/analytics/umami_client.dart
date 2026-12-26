import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Umami 이벤트 전송 함수. 성공(2xx)이면 true.
///
/// 테스트에서 실제 네트워크 대신 끼워 넣기 위해 분리했다.
typedef UmamiSender =
    Future<bool> Function(Uri url, String body, Map<String, String> headers);

/// Umami 연결 설정. [host]·[websiteId] 중 하나라도 비면 전송하지 않는다.
class UmamiConfig {
  const UmamiConfig({
    required this.host,
    required this.websiteId,
    this.hostname = defaultHostname,
    this.url = defaultUrl,
  });

  /// Umami 에 넘기는 hostname/url 은 고정 문자열(기기·화면 정보 아님).
  static const defaultHostname = 'app.infowash';
  static const defaultUrl = '/app';

  final String host;
  final String websiteId;
  final String hostname;
  final String url;

  bool get isEnabled => host.trim().isNotEmpty && websiteId.trim().isNotEmpty;

  Uri get sendUri {
    final base = host.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base/api/send');
  }
}

/// Umami `POST /api/send` (type "event") 로 이벤트를 보내는 가벼운 클라이언트.
///
/// - 호출부는 [track] 만 부르고 기다리지 않는다(UI 스레드를 막지 않음).
/// - 실패는 조용히 무시한다. 보내지 못한 이벤트는 메모리의 작은 큐에
///   [maxQueue] 개까지만 두고 다음 전송 때 다시 시도한다(디스크 저장 안 함,
///   넘치면 오래된 것부터 버림).
/// - 세션 식별자 [sessionId] 는 설치마다 만든 무작위 값이다. 기기 ID·광고 ID 아님.
class UmamiClient {
  UmamiClient({
    required this.config,
    required this.sessionId,
    required this.userAgent,
    UmamiSender? sender,
    this.maxQueue = 20,
    this.maxAttempts = 3,
  }) : _sender = sender ?? httpSend;

  final UmamiConfig config;
  final String sessionId;
  final String userAgent;
  final int maxQueue;

  /// 한 이벤트를 최대 몇 번까지 보내 볼지(넘으면 버림).
  final int maxAttempts;

  final UmamiSender _sender;
  final List<_Pending> _queue = [];
  Future<void>? _flushing;

  bool get isEnabled => config.isEnabled;

  @visibleForTesting
  int get queueLength => _queue.length;

  /// 이벤트를 큐에 넣고 백그라운드로 전송한다. 절대 throw 하지 않는다.
  void track(String name, [Map<String, Object>? data]) {
    if (!isEnabled) return;
    try {
      _queue.add(_Pending(buildBody(name, data)));
      while (_queue.length > maxQueue) {
        _queue.removeAt(0);
      }
      unawaited(flush());
    } catch (e) {
      debugPrint('[Umami] track 실패(무시): ${e.runtimeType}');
    }
  }

  /// 큐를 비운다. 이미 비우는 중이면 그 작업을 기다린다. throw 하지 않는다.
  Future<void> flush() {
    return _flushing ??= _drain().whenComplete(() => _flushing = null);
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final item = _queue.first;
      var ok = false;
      try {
        ok = await _sender(config.sendUri, item.body, {
          'Content-Type': 'application/json',
          'User-Agent': userAgent,
        });
      } catch (e) {
        ok = false;
      }
      if (ok) {
        _queue.remove(item);
        continue;
      }
      item.attempts += 1;
      if (item.attempts >= maxAttempts) _queue.remove(item);
      // 실패하면(대개 오프라인) 이번엔 멈추고 다음 track 때 다시 시도.
      return;
    }
  }

  /// Umami 요청 본문. 이 밖의 값은 보내지 않는다.
  @visibleForTesting
  String buildBody(String name, Map<String, Object>? data) {
    final payload = <String, Object>{
      'website': config.websiteId.trim(),
      'hostname': config.hostname,
      'url': config.url,
      'name': name,
      'id': sessionId,
    };
    if (data != null && data.isNotEmpty) payload['data'] = data;
    return jsonEncode({'type': 'event', 'payload': payload});
  }

  /// 기본 전송: dart:io HttpClient, 짧은 시간 제한.
  static Future<bool> httpSend(
    Uri url,
    String body,
    Map<String, String> headers,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..userAgent = headers['User-Agent'];
    try {
      final req = await client.postUrl(url);
      headers.forEach((k, v) {
        if (k != 'User-Agent') req.headers.set(k, v);
      });
      final bytes = utf8.encode(body);
      // chunked 대신 길이를 명시(프록시·일부 서버 호환).
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 8));
      await res.drain<void>();
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

class _Pending {
  _Pending(this.body);

  final String body;
  int attempts = 0;
}
