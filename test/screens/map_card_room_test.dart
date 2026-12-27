import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/home/home_screen.dart';
import 'package:infowash/presentation/widgets/guide_card.dart';
import 'package:infowash/providers/car_wash_provider.dart';

import '../support/fake_backend.dart';
import '../support/fake_map.dart';
import '../support/pump_app.dart';

/// 지도 위 카드와 검색창이 겹치지 않는지. 상태 표시줄 24, 아래 제스처 줄 24를 둔다.
void main() {
  Future<void> open(
    WidgetTester tester, {
    required Size size,
    required double scale,
    required bool select,
    EdgeInsets safe = const EdgeInsets.symmetric(vertical: 24),
    bool firstRun = false,
  }) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    final padding = FakeViewPadding(
      left: safe.left * 2,
      top: safe.top * 2,
      right: safe.right * 2,
      bottom: safe.bottom * 2,
    );
    tester.view.padding = padding;
    tester.view.viewPadding = padding; // 하단 탭은 이 값으로 아래를 띄운다
    addTearDown(tester.view.reset);
    const gps = MethodChannel('flutter.baseflow.com/geolocator');
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      gps,
      (call) async => switch (call.method) {
        'isLocationServiceEnabled' => true,
        'checkPermission' => firstRun ? 0 : 2,
        'getCurrentPosition' => {
            'latitude': 37.5,
            'longitude': 127.0,
            'timestamp': 0,
            'accuracy': 1.0,
            'altitude': 0.0,
            'heading': 0.0,
            'speed': 0.0,
            'speed_accuracy': 0.0,
          },
        _ => null,
      },
    );
    addTearDown(() => m.setMockMethodCallHandler(gps, null));

    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.json('/rpc/get_nearby_car_washes', [
      if (select) carWashRow('a', name: '아주아주 긴 이름의 셀프세차장 강남본점'),
    ]);
    final map = FakeMap();
    final c = await pumpApp(
      tester,
      location: AppRoutes.home,
      base: AppRoutes.home,
      map: map,
      textScale: scale,
    );
    map.ready();
    await settle(tester);
    if (select) {
      tester
          .state<HomeScreenState>(find.byType(HomeScreen))
          .selectCarWash(c.read(mapNearbyCarWashesProvider).value!.single);
      await settle(tester);
    }
  }

  Rect searchBar(WidgetTester tester) => tester.getRect(find
      .ancestor(of: find.text('세차장 검색'), matching: find.byType(Container))
      .first);

  final fab = find.byTooltip('현재 위치로 이동');

  /// 손가락으로 올려 [target]이 카드 안에서 잘리지 않고 다 보이는지.
  Future<void> scrollTo(WidgetTester tester, Finder target, Rect card) async {
    final scroll = find.ancestor(
        of: target, matching: find.byType(SingleChildScrollView));
    final view =
        scroll.evaluate().isEmpty ? card : tester.getRect(scroll.first);
    for (var i = 0; i < 6; i++) {
      final r = tester.getRect(target);
      if (r.top >= view.top && r.bottom <= view.bottom) return;
      await tester.dragFrom(card.center, const Offset(0, -60));
      await settle(tester, 4);
    }
    fail('스크롤해도 $target 이 다 보이지 않는다');
  }

  for (final (size, scale) in [
    (const Size(640, 360), 2.0),
    (const Size(640, 360), 1.0),
    (const Size(740, 360), 1.3),
  ]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}·글자 $scale배';

    testWidgets('$name: 0곳 카드가 검색창을 덮지 않고 버튼까지 스크롤된다', (tester) async {
      await open(tester, size: size, scale: scale, select: false);
      final card = tester.getRect(find.byType(GuideCard));
      expect(card.top, greaterThanOrEqualTo(searchBar(tester).bottom));
      // 카드가 다 들어가지 않는 화면이므로 위 줄은 숨는다.
      expect(fab, findsNothing);
      expect(tester.takeException(), isNull);

      await scrollTo(tester, find.textContaining('조금 더 넓은 범위'), card);
      await scrollTo(
          tester, find.widgetWithText(ElevatedButton, '10km까지 넓히기'), card);
      final region = find.widgetWithText(TextButton, '지역 고르기');
      await scrollTo(tester, region, card);
      await tester.tap(region);
      await settle(tester);
      expect(find.text('제주'), findsOneWidget);
    });

    testWidgets('$name: 선택한 세차장 카드가 검색창을 덮지 않고 상세 보기까지 스크롤된다', (tester) async {
      await open(tester, size: size, scale: scale, select: true);
      final sheet = find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byType(SingleChildScrollView),
      );
      final bar = searchBar(tester);
      expect(tester.getRect(sheet).top, greaterThanOrEqualTo(bar.bottom));
      if (fab.evaluate().isNotEmpty) {
        expect(tester.getRect(fab).top, greaterThanOrEqualTo(bar.bottom));
      }
      await scrollTo(tester, find.widgetWithText(ElevatedButton, '상세 보기'),
          tester.getRect(sheet));
      // 끝까지 끌어 올린 뒤에도 덮지 않는다.
      expect(tester.getRect(sheet).top, greaterThanOrEqualTo(bar.bottom));
      expect(tester.takeException(), isNull);

      // 검색창은 카드가 떠 있어도 눌린다.
      expect(find.text('세차장 검색').hitTestable(), findsOneWidget);
    });
  }

  for (final (size, scale) in [
    (const Size(411, 860), 1.0),
    (const Size(360, 640), 2.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets(
        '${size.width.toInt()}x${size.height.toInt()}·글자 $scale배: '
        '자리가 넉넉하면 버튼이 늘 보이고 현재 위치 버튼도 있다', (tester) async {
      await open(tester, size: size, scale: scale, select: false);
      final card = tester.getRect(find.byType(GuideCard));
      for (final label in ['10km까지 넓히기', '지역 고르기']) {
        expect(tester.getRect(find.text(label)).bottom, lessThan(card.bottom));
      }
      expect(fab, findsOneWidget);
      expect(tester.getRect(fab).bottom, lessThanOrEqualTo(card.top));
    });
  }

  // 보통 크기 휴대폰을 옆으로 돌린 화면. 카메라 구멍은 왼쪽에 온다.
  for (final (nav, safe) in [
    ('3버튼', const EdgeInsets.fromLTRB(50, 24, 48, 0)),
    ('제스처', const EdgeInsets.fromLTRB(50, 24, 0, 24)),
  ]) {
    const size = Size(914, 411);

    /// 카드와 그 안의 것이 카메라 구멍과 내비게이션 막대에 가리지 않는지.
    void expectClear(Rect r) {
      expect(r.left, greaterThanOrEqualTo(safe.left));
      expect(r.right, lessThanOrEqualTo(size.width - safe.right));
    }

    for (final (name, firstRun) in [('0곳', false), ('첫 실행', true)]) {
      testWidgets('$nav 가로: $name 카드의 지역 고르기가 스크롤하지 않아도 보인다', (tester) async {
        await open(tester,
            size: size,
            scale: 1,
            select: false,
            safe: safe,
            firstRun: firstRun);
        expect(
          find.text(firstRun ? '어디에서 세차장을 찾을까요?' : '3km 안에 세차장이 없어요'),
          findsOneWidget,
        );
        final card = tester.getRect(find.byType(GuideCard));
        expect(card.top, greaterThanOrEqualTo(searchBar(tester).bottom));
        expectClear(card);
        // 카드 자체의 여백(4)을 뺀, 실제로 보이는 바닥까지
        expect(tester.getRect(find.text('지역 고르기')).bottom,
            lessThanOrEqualTo(card.bottom - 4));
        await tester.tap(find.text('지역 고르기'));
        await settle(tester);
        expect(find.text('제주'), findsOneWidget);
      });
    }

    testWidgets('$nav 가로: 선택한 세차장 카드의 닫기와 상세 보기가 가리지 않는다', (tester) async {
      await open(tester, size: size, scale: 1, select: true, safe: safe);
      expectClear(tester.getRect(find.byTooltip('닫기')));
      expectClear(
          tester.getRect(find.widgetWithText(ElevatedButton, '상세 보기')));
      if (fab.evaluate().isNotEmpty) expectClear(tester.getRect(fab));
    });

    testWidgets('$nav 가로: 카드를 닫으면 현재 위치 버튼이 가리지 않고 나온다', (tester) async {
      await open(tester, size: size, scale: 1, select: false, safe: safe);
      expect(fab, findsNothing);
      await tester.tap(find.byTooltip('안내 닫기'));
      await settle(tester);
      expect(fab, findsOneWidget);
      expectClear(tester.getRect(fab));
    });
  }

  testWidgets('키보드가 화면을 거의 다 가려 카드 자리가 없어도 오류가 나지 않는다', (tester) async {
    await open(tester, size: const Size(411, 860), scale: 1, select: false);
    final before = tester.getRect(find.byType(GuideCard));
    for (final keyboard in [300.0, 780.0, 860.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 2);
      await settle(tester, 2);
      expect(tester.takeException(), isNull, reason: '키보드 $keyboard');
    }
    tester.view.resetViewInsets();
    await settle(tester, 2);
    expect(tester.getRect(find.byType(GuideCard)), before);
  });
}
