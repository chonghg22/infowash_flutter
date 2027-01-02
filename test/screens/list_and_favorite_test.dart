import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/data_release_provider.dart';
import 'package:infowash/providers/list_provider.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  testWidgets('탭을 옮겼다 돌아와도 검색어가 검색창에 남아 있다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.on('/car_wash', (req) => jsonResponse(
        (req.url.queryParameters['offset'] ?? '0') == '0'
            ? [carWashRow('a', name: '워시존')]
            : []));
    await pumpApp(tester, location: '/list');
    await tester.enterText(find.byType(TextField), '워시');
    await settle(tester);
    await tester.tap(find.text('즐겨찾기'));
    await settle(tester);
    await tester.tap(find.text('목록'));
    await settle(tester);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '워시',
    );
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('새로고침에 실패해도 보던 목록이 남는다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.on('/car_wash', (req) => jsonResponse(
        (req.url.queryParameters['offset'] ?? '0') == '0'
            ? [carWashRow('a', name: '워시존')]
            : []));
    await pumpApp(tester, location: '/list');
    expect(find.text('워시존'), findsOneWidget);
    backend.offline('/car_wash');
    await tester.fling(find.text('워시존'), const Offset(0, 400), 1000);
    await settle(tester, 20);
    expect(find.text('워시존'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('목록 카드는 버튼으로 읽히고 큰 글자에서도 넘치지 않는다', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 740 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final handle = tester.ensureSemantics();
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.on('/car_wash', (req) => jsonResponse(
        (req.url.queryParameters['offset'] ?? '0') == '0'
            ? [carWashRow('a', name: '워시존')]
            : []));
    final c = await pumpApp(tester, location: '/list', textScale: 2);
    c.read(listFilterStateProvider.notifier).state =
        const ListFilterState(selectedCity: '서울');
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSemantics(find.text('워시존')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(
      tester.getSemantics(find.text('서울')),
      isSemantics(isButton: true, isSelected: true),
    );
    handle.dispose();
  });

  testWidgets('글자 200%에서도 목록 이름이 읽힐 만큼 보인다', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 740 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.on('/car_wash', (req) => jsonResponse(
        (req.url.queryParameters['offset'] ?? '0') == '0'
            ? [carWashRow('a', name: '반짝이셀프세차')]
            : []));
    await pumpApp(tester, location: '/list', textScale: 2, overrides: [
      dataReleaseDateProvider.overrideWith((_) async => DateTime(2026, 12)),
    ]);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('정보 기준일'), findsOneWidget);
    final name = tester.renderObject<RenderParagraph>(find.text('반짝이셀프세차'));
    expect(name.didExceedMaxLines, isFalse);
  });

  testWidgets('통신이 끊겨도 서버 주소를 로그에 남기지 않는다', (tester) async {
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    try {
      final backend = (await tester.runAsync(() => FakeBackend.start(prefs: {
            'favorite_car_washes': [jsonEncode(carWashRow('a', name: '워시존'))],
          })))!;
      backend.offline('/car_wash');
      backend.offline('/data_release');
      await pumpApp(tester, location: '/favorite', base: '/favorite');
      await tester.tap(find.text('목록'));
      await settle(tester);
    } finally {
      debugPrint = original;
    }
    expect(logs.where((l) => l.contains('[favorite]')), isNotEmpty);
    expect(logs.where((l) => l.contains('fake.invalid')), isEmpty);
  });

  testWidgets('즐겨찾기를 밀어서 지워도 오류가 나지 않는다', (tester) async {
    await tester.runAsync(() => FakeBackend.start(prefs: {
          'favorite_car_washes': [
            jsonEncode(carWashRow('a', name: '워시존')),
            jsonEncode(carWashRow('b', name: '반짝')),
          ],
        }));
    await pumpApp(tester, location: '/favorite', base: '/favorite');
    await tester.drag(find.text('워시존'), const Offset(-600, 0));
    // 저장이 끝나기 전에 화면이 다시 그려지는 상황
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      tester.element(find.byType(Dismissible).last).markNeedsBuild();
    }
    expect(tester.takeException(), isNull);
    await settle(tester);
    expect(find.text('워시존'), findsNothing);
    expect(find.text('반짝'), findsOneWidget);
  });

  testWidgets('즐겨찾기도 폐업한 곳과 그냥 목록에서 뺀 곳을 나눠 알린다', (tester) async {
    await tester.runAsync(() => FakeBackend.start(prefs: {
          'favorite_car_washes': [
            jsonEncode(carWashRow('a', address: '서울 1', status: 'CLOSED')),
            jsonEncode(carWashRow('b', address: '서울 2', status: 'HIDDEN')),
            jsonEncode(carWashRow('c', address: '서울 3')),
          ],
        }));
    await pumpApp(tester, location: '/favorite', base: '/favorite');
    expect(find.text('목록에서 제외된 곳 · 서울 1'), findsOneWidget);
    expect(find.text('지금은 목록에 없는 곳 · 서울 2'), findsOneWidget);
    expect(find.text('서울 3'), findsOneWidget);
  });
}
