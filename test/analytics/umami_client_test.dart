import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:infowash/core/analytics/umami_client.dart';

class _Call {
  _Call(this.url, this.body, this.headers);
  final Uri url;
  final Map<String, dynamic> body;
  final Map<String, String> headers;
}

void main() {
  const config = UmamiConfig(
    host: 'https://analytics.example.com/',
    websiteId: 'site-123',
  );

  late List<_Call> calls;
  late bool online;

  UmamiClient makeClient({UmamiConfig cfg = config, int maxQueue = 20}) {
    return UmamiClient(
      config: cfg,
      sessionId: 'install-abc',
      userAgent: 'Mozilla/5.0 (Linux; Android) InfowashApp',
      maxQueue: maxQueue,
      sender: (url, body, headers) async {
        if (!online) throw Exception('offline');
        calls.add(
          _Call(url, jsonDecode(body) as Map<String, dynamic>, headers),
        );
        return true;
      },
    );
  }

  setUp(() {
    calls = [];
    online = true;
  });

  test('config disabled when host or website id is empty', () {
    expect(const UmamiConfig(host: '', websiteId: 'x').isEnabled, isFalse);
    expect(
      const UmamiConfig(host: 'https://a', websiteId: ' ').isEnabled,
      isFalse,
    );
    expect(config.isEnabled, isTrue);
    expect(config.sendUri.toString(), 'https://analytics.example.com/api/send');
  });

  test('disabled client sends nothing', () async {
    final client = makeClient(
      cfg: const UmamiConfig(host: '', websiteId: ''),
    );
    client.track('app_open');
    await client.flush();
    expect(calls, isEmpty);
    expect(client.queueLength, 0);
  });

  test('sends Umami event payload with only fixed fields + data', () async {
    final client = makeClient();
    client.track('directions', {'app': 'naver'});
    await client.flush();

    expect(calls, hasLength(1));
    final c = calls.single;
    expect(c.url.toString(), 'https://analytics.example.com/api/send');
    expect(c.headers['Content-Type'], 'application/json');
    expect(c.headers['User-Agent'], contains('InfowashApp'));
    expect(c.body['type'], 'event');
    final payload = c.body['payload'] as Map<String, dynamic>;
    expect(payload.keys.toSet(), {
      'website',
      'hostname',
      'url',
      'name',
      'id',
      'data',
    });
    expect(payload['website'], 'site-123');
    expect(payload['hostname'], UmamiConfig.defaultHostname);
    expect(payload['url'], UmamiConfig.defaultUrl);
    expect(payload['name'], 'directions');
    expect(payload['id'], 'install-abc');
    expect(payload['data'], {'app': 'naver'});
  });

  test('omits data when empty', () async {
    final client = makeClient();
    client.track('marker_tap');
    await client.flush();
    final payload = calls.single.body['payload'] as Map<String, dynamic>;
    expect(payload.containsKey('data'), isFalse);
  });

  test('track never throws when sender fails', () async {
    final client = UmamiClient(
      config: config,
      sessionId: 's',
      userAgent: 'ua',
      sender: (_, _, _) => Future.error(StateError('boom')),
    );
    expect(() => client.track('app_open'), returnsNormally);
    await client.flush();
  });

  test('offline events are kept in a small queue and retried later', () async {
    final client = makeClient();
    online = false;
    client.track('a');
    await client.flush();
    expect(client.queueLength, 1);

    online = true;
    client.track('b');
    await client.flush();
    expect(calls.map((c) => c.body['payload']['name']), ['a', 'b']);
    expect(client.queueLength, 0);
  });

  test('queue is bounded; oldest dropped', () async {
    final gate = Completer<void>();
    // 첫 전송이 끝나기 전에 5개를 넣는다.
    final blocking = UmamiClient(
      config: config,
      sessionId: 's',
      userAgent: 'ua',
      maxQueue: 3,
      sender: (_, body, _) async {
        await gate.future;
        calls.add(_Call(Uri(), jsonDecode(body) as Map<String, dynamic>, {}));
        return true;
      },
    );
    for (final n in ['1', '2', '3', '4', '5']) {
      blocking.track(n);
    }
    expect(blocking.queueLength, 3);
    gate.complete();
    await blocking.flush();
    // 1 은 이미 전송 중이었으므로 보내지고, 2 는 버려진다.
    expect(calls.map((c) => c.body['payload']['name']), ['1', '3', '4', '5']);
    expect(blocking.queueLength, 0);
  });

  test('event dropped after max attempts', () async {
    var attempts = 0;
    final client = UmamiClient(
      config: config,
      sessionId: 's',
      userAgent: 'ua',
      maxAttempts: 2,
      sender: (_, _, _) async {
        attempts++;
        return false;
      },
    );
    client.track('x');
    await client.flush();
    await client.flush();
    expect(client.queueLength, 0);
    expect(attempts, 2);
  });

  test('concurrent tracks are sent in order without duplicates', () async {
    final gate = Completer<void>();
    final names = <String>[];
    final client = UmamiClient(
      config: config,
      sessionId: 's',
      userAgent: 'ua',
      sender: (_, body, _) async {
        await gate.future;
        names.add((jsonDecode(body) as Map)['payload']['name'] as String);
        return true;
      },
    );
    client.track('1');
    client.track('2');
    client.track('3');
    gate.complete();
    await client.flush();
    expect(names, ['1', '2', '3']);
  });
}
