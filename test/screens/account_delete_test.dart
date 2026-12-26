import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/favorite_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  testWidgets('계정을 지우면 이 기기의 즐겨찾기와 차단 목록도 지워진다', (tester) async {
    tester.view.physicalSize = const Size(400 * 3, 1000 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final backend = (await tester.runAsync(() => FakeBackend.start(
          signedIn: true,
          prefs: {
            'favorite_car_washes': [jsonEncode(carWashRow('a'))],
            'blocked_users': ['someone'],
          },
        )))!;
    backend.json('/functions/v1/delete-account', {'ok': true});
    backend.on('/auth/v1/token',
        (_) => jsonResponse(FakeBackend.sessionJson()));
    // 로컬 로그아웃 뒤 서버 로그아웃 응답이 늦어 화면이 먼저 사라지는 상황
    backend.on('/auth/v1/logout', (_) async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return jsonResponse({});
    });
    final c = await pumpApp(tester, location: '/account/delete');
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.widgetWithText(ElevatedButton, '계정 삭제'));
    await settle(tester);
    await tester.tap(find.text('삭제'));
    await settle(tester, 40);
    expect(tester.takeException(), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('blocked_users'), isNull);
    expect(prefs.getStringList('favorite_car_washes') ?? [], isEmpty);
    expect(c.read(favoriteProvider).valueOrNull ?? [], isEmpty);
    expect(find.text('계정이 삭제되었습니다.'), findsOneWidget);
  });
}
