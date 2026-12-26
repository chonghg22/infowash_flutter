import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:infowash/core/utils/map_apps.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/providers/location_provider.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

final _here = Position(
  latitude: 37.4,
  longitude: 127.1,
  timestamp: DateTime(2026),
  accuracy: 1,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

class _Location extends LocationNotifier {
  _Location(this.position);
  final Position? position;
  @override
  Future<Position?> build() async => position;
}

void main() {
  /// 즐겨찾기 한 곳이 있는 화면을 연다.
  Future<void> openFavorites(
    WidgetTester tester, {
    Position? here,
    String? phone = '02-1234-5678',
    double textScale = 1,
    Map<String, Object> prefs = const {},
  }) async {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() => FakeBackend.start(prefs: {
          ...prefs,
          'favorite_car_washes': [
            jsonEncode(carWashRow('a', name: '워시존, 강남/본점', phone: phone)),
          ],
        }));
    await pumpApp(
      tester,
      location: '/favorite',
      base: '/favorite',
      textScale: textScale,
      overrides: [
        locationNotifierProvider.overrideWith(() => _Location(here)),
      ],
    );
  }

  Future<void> tapDirections(WidgetTester tester) async {
    await tester.tap(find.text('길찾기'));
    await settle(tester);
  }

  testWidgets('지도 앱이 하나면 묻지 않고 바로 연다', (tester) async {
    final launcher = FakeLauncher(schemes: {'nmap'});
    await openFavorites(tester);
    await tapDirections(tester);
    final uri = Uri.parse(launcher.launched.single);
    expect(uri.scheme, 'nmap');
    expect(uri.queryParameters, {
      'dlat': '37.5',
      'dlng': '127.0',
      'dname': '워시존, 강남/본점',
      'appname': 'com.infowash.app',
    });
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('카카오맵만 있으면 내 위치에서 출발하는 자동차 길찾기를 연다', (tester) async {
    final launcher = FakeLauncher(schemes: {'kakaomap'});
    await openFavorites(tester, here: _here);
    await tapDirections(tester);
    expect(launcher.launched.single,
        'kakaomap://route?sp=37.4,127.1&ep=37.5,127.0&by=car');
  });

  testWidgets('둘 다 있으면 고르게 하고, 다음에는 고른 앱이 맨 위에 온다', (tester) async {
    final launcher = FakeLauncher(schemes: {'nmap', 'kakaomap'});
    await openFavorites(tester, here: _here);
    await tapDirections(tester);
    double y(String t) => tester.getTopLeft(find.text(t)).dy;
    expect(launcher.launched, isEmpty);
    expect(find.text('지난번에 사용'), findsNothing);
    expect(y('네이버지도'), lessThan(y('카카오맵')));
    await tester.tap(find.text('카카오맵'));
    await settle(tester);
    expect(launcher.launched.single, startsWith('kakaomap://route'));

    await tapDirections(tester);
    expect(find.text('지난번에 사용'), findsOneWidget);
    expect(y('카카오맵'), lessThan(y('네이버지도')));
  });

  testWidgets('고르지 않고 닫으면 아무것도 열지 않는다', (tester) async {
    final launcher = FakeLauncher(schemes: {'nmap', 'kakaomap'});
    await openFavorites(tester);
    await tapDirections(tester);
    await tester.tapAt(const Offset(200, 20));
    await settle(tester);
    expect(launcher.launched, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('지도 앱이 없으면 카카오맵 웹 길찾기를 연다', (tester) async {
    final launcher = FakeLauncher(schemes: {});
    await openFavorites(tester);
    await tapDirections(tester);
    final uri = Uri.parse(launcher.launched.single);
    expect(uri.host, 'map.kakao.com');
    expect(uri.pathSegments, ['link', 'to', '워시존  강남 본점,37.5,127.0']);
  });

  testWidgets('즐겨찾기에서 바로 전화하고, 번호가 없으면 버튼이 없다', (tester) async {
    final launcher = FakeLauncher();
    await openFavorites(tester);
    await tester.tap(find.text('전화'));
    await settle(tester);
    expect(launcher.launched.single, 'tel:02-1234-5678');
  });

  testWidgets('번호가 비어 있으면 전화 버튼이 없다', (tester) async {
    FakeLauncher();
    await openFavorites(tester, phone: ' ');
    expect(find.text('전화'), findsNothing);
    expect(find.text('길찾기'), findsOneWidget);
  });

  for (final (size, scale) in [
    (const Size(320, 568), 1.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('즐겨찾기와 앱 고르기를 작은 화면·글자 $scale배에서도 쓸 수 있다', (tester) async {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      final launcher = FakeLauncher(schemes: {'nmap', 'kakaomap'});
      await openFavorites(tester, textScale: scale);
      Future<void> check() async {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        expect(tester.takeException(), isNull);
      }

      await check();
      expect(find.bySemanticsLabel('워시존, 강남/본점 전화 걸기'), findsOneWidget);
      expect(find.bySemanticsLabel('워시존, 강남/본점 길찾기'), findsOneWidget);
      await tapDirections(tester);
      await check();
      await tester.ensureVisible(find.text('카카오맵'));
      await tester.tap(find.text('카카오맵'));
      await settle(tester);
      expect(launcher.launched, hasLength(1));
      handle.dispose();
    });
  }

  test('위치를 모르면 카카오맵에는 도착지만 표시한다', () {
    final to = CarWash.fromJson(carWashRow('a'));
    expect(MapApp.kakao.uri(to).toString(), 'kakaomap://look?p=37.5,127.0');
  });
}
