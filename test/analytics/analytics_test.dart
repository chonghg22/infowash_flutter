import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/analytics/analytics.dart';
import 'package:infowash/core/analytics/umami_client.dart';

void main() {
  late List<Map<String, dynamic>> sent;
  late Analytics analytics;

  setUp(() {
    sent = [];
    analytics = Analytics(
      client: UmamiClient(
        config: const UmamiConfig(host: 'https://a.example', websiteId: 'w'),
        sessionId: 's',
        userAgent: 'ua',
        sender: (_, body, _) async {
          sent.add(
            (jsonDecode(body) as Map)['payload'] as Map<String, dynamic>,
          );
          return true;
        },
      ),
    );
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('map_results only on first result and zero/some transitions', () async {
    analytics.mapResults(5);
    analytics.mapResults(20);
    analytics.mapResults(0);
    analytics.mapResults(0);
    analytics.mapResults(3);
    await settle();
    expect(sent.map((p) => p['data']), [
      {'result': 'some', 'first': true},
      {'result': 'zero', 'first': false},
      {'result': 'some', 'first': false},
    ]);
  });

  test('location_permission deduped within session', () async {
    analytics.locationPermission('granted', step: 'requested');
    analytics.locationPermission('granted', step: 'requested');
    analytics.locationPermission('granted', step: 'already');
    await settle();
    expect(sent, hasLength(2));
  });

  test('event names and payloads carry no free text', () async {
    analytics.appOpen(firstOpen: true);
    analytics.listSearch(kind: 'text', count: 0);
    analytics.listSearch(kind: 'city', count: null);
    analytics.detailView();
    analytics.directionsClick('naver_app');
    analytics.callClick();
    await settle();
    expect(sent.map((p) => p['name']), [
      'app_open',
      'list_search',
      'list_search',
      'detail_view',
      'directions_click',
      'call_click',
    ]);
    expect(sent[0]['data'], {'first': true});
    expect(sent[1]['data'], {'kind': 'text', 'result': 'zero'});
    expect(sent[2]['data'], {'kind': 'city', 'result': 'pending'});
    expect(sent[4]['data'], {'target': 'naver_app'});
  });

  test('disabled analytics sends nothing and never throws', () {
    final a = Analytics();
    expect(a.isEnabled, isFalse);
    expect(() => a.mapResults(0), returnsNormally);
  });

  test('randomId is a v4 uuid', () {
    expect(
      Analytics.randomId(),
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
  });
}
