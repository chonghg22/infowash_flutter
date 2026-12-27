import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/utils/map_apps.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/providers/location_provider.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

Map<String, Object> _at(double lat, {Duration age = Duration.zero}) => {
      'latitude': lat,
      'longitude': 127.1,
      'timestamp': DateTime.now().subtract(age).millisecondsSinceEpoch,
      'accuracy': 1.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

void main() {
  /// 즐겨찾기 한 곳이 있는 화면을 연다.
  /// [here]는 휴대폰이 아는 마지막 위치(없으면 권한도 없음), [current]는 새로 받는 위치.
  final gpsCalls = <String>[];
  Future<ProviderContainer> openFavorites(
    WidgetTester tester, {
    Map<String, Object>? here,
    Future<Object?> Function()? current,
    String? phone = '02-1234-5678',
    double textScale = 1,
    Map<String, Object> prefs = const {},
  }) async {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      channel,
      (call) async {
        gpsCalls.add(call.method);
        return switch (call.method) {
          'checkPermission' => here == null ? 0 : 2,
          'isLocationServiceEnabled' => true,
          'getLastKnownPosition' => here,
          'getCurrentPosition' => await current?.call(),
          _ => null,
        };
      },
    );
    gpsCalls.clear();
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() => FakeBackend.start(prefs: {
          ...prefs,
          'favorite_car_washes': [
            jsonEncode(carWashRow('a', name: '워시존, 강남/본점', phone: phone)),
          ],
        }));
    return pumpApp(
      tester,
      location: '/favorite',
      base: '/favorite',
      textScale: textScale,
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
    await openFavorites(tester, here: _at(37.4));
    await tapDirections(tester);
    expect(launcher.launched.single,
        'kakaomap://route?sp=37.4,127.1&ep=37.5,127.0&by=car');
  });

  group('카카오맵 출발지', () {
    const old = Duration(minutes: 10);

    testWidgets('휴대폰이 아는 위치가 오래됐으면 새로 찾아 보낸다', (tester) async {
      final launcher = FakeLauncher(schemes: {'kakaomap'});
      final fix = Completer<Object?>();
      await openFavorites(tester,
          here: _at(35.1, age: old), current: () => fix.future);
      await tapDirections(tester);
      expect(find.text('출발 위치를 확인하고 있어요'), findsOneWidget);
      await tapDirections(tester); // 기다리는 사이 또 눌러도 한 번만 연다
      fix.complete(_at(37.4));
      await settle(tester);
      expect(launcher.launched.single, startsWith('kakaomap://route?sp=37.4,'));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('새로 찾지 못하면 오래된 위치 대신 도착지만 보낸다', (tester) async {
      final launcher = FakeLauncher(schemes: {'kakaomap'});
      await openFavorites(tester,
          here: _at(35.1, age: old),
          current: () => Completer<Object?>().future);
      await tapDirections(tester);
      expect(launcher.launched, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(launcher.launched.single, startsWith('kakaomap://look?p='));
      // 저장된 위치가 있어 뒤에서 하던 갱신도 시간 제한으로 끝난다.
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('앱이 방금 받은 위치가 더 최근이면 그것을 보낸다', (tester) async {
      final launcher = FakeLauncher(schemes: {'kakaomap'});
      final c = await openFavorites(tester,
          here: _at(35.1, age: const Duration(minutes: 1)),
          current: () async => _at(37.4));
      await c.read(locationNotifierProvider.future);
      await settle(tester);
      await tapDirections(tester);
      expect(launcher.launched.single, startsWith('kakaomap://route?sp=37.4,'));
    });

    testWidgets('네이버지도를 열 때는 위치를 읽지 않는다', (tester) async {
      FakeLauncher(schemes: {'nmap'});
      final c = await openFavorites(tester, here: _at(35.1, age: old));
      await c.read(locationNotifierProvider.future);
      await settle(tester);
      gpsCalls.clear();
      await tapDirections(tester);
      expect(gpsCalls, isEmpty);
    });
  });

  testWidgets('둘 다 있으면 고르게 하고, 다음에는 고른 앱이 맨 위에 온다', (tester) async {
    final launcher = FakeLauncher(schemes: {'nmap', 'kakaomap'});
    await openFavorites(tester, here: _at(37.4));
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
