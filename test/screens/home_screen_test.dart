import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/home/home_map.dart';
import 'package:infowash/presentation/screens/home/home_screen.dart';
import 'package:infowash/presentation/screens/list/list_screen.dart';
import 'package:infowash/providers/car_wash_provider.dart';
import 'package:infowash/providers/data_release_provider.dart';
import 'package:infowash/providers/list_provider.dart';
import 'package:infowash/providers/location_guide_provider.dart';
import 'package:infowash/providers/location_provider.dart';

import '../support/fake_backend.dart';
import '../support/fake_map.dart';
import '../support/pump_app.dart';

Map<String, dynamic> _pos(double lat, double lng) => {
      'latitude': lat,
      'longitude': lng,
      'timestamp': 0,
      'accuracy': 1.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

/// 위치 권한·서비스·GPS 상태를 흉내 낸다.
class _Gps {
  _Gps() {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'isLocationServiceEnabled' => serviceOn,
        'checkPermission' => permission,
        'requestPermission' => permission = afterRequest ?? permission,
        'getLastKnownPosition' => lastKnown,
        'getCurrentPosition' => await current(),
        _ => true,
      };
    });
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
  }

  final calls = <String>[];
  bool serviceOn = true;
  int permission = 2; // 0 거부, 1 영구 거부, 2 사용 중 허용
  int? afterRequest; // 권한 창에서 고른 답. 없으면 그대로
  Map<String, dynamic>? lastKnown;
  Future<Object?> Function() current = () async => _pos(37.5, 127.0);
}

void phone(WidgetTester tester, [Size size = const Size(360, 740)]) {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// 휴대폰 설정 화면에 다녀온 상황.
Future<void> visitSettings(WidgetTester tester) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await settle(tester);
}

void main() {
  const home = AppRoutes.home;

  testWidgets('위치 서비스가 꺼져 있으면 권한이 아니라 위치 서비스를 안내한다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final gps = _Gps()..serviceOn = false;
    await pumpApp(tester, location: home, base: home);
    expect(find.textContaining('권한'), findsNothing);
    expect(find.text('휴대폰 위치가 꺼져 있어요'), findsOneWidget);
    await tester.tap(find.text('휴대폰 위치 켜기'));
    await settle(tester);
    expect(gps.calls, contains('openLocationSettings'));
  });

  testWidgets('설정에서 위치를 켜고 돌아오면 내 위치를 찾고, 안 켰으면 창을 또 띄우지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final gps = _Gps()..serviceOn = false;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await tester.tap(find.text('휴대폰 위치 켜기'));
    await settle(tester);
    await visitSettings(tester);
    expect(find.text('휴대폰 위치가 꺼져 있어요'), findsNothing);
    expect(map.controller.cameraUpdates, 0);

    // 현재 위치 버튼으로 다시 열어 이번에는 켜고 돌아온다.
    await tester.tap(find.byTooltip('현재 위치로 이동'));
    await settle(tester);
    await tester.tap(find.text('휴대폰 위치 켜기'));
    await settle(tester);
    gps.serviceOn = true;
    await visitSettings(tester);
    expect(map.controller.cameraUpdates, 1);
  });

  group('처음 쓰는 사람이 휴대폰 위치 설정에 다녀오면', () {
    Future<(_Gps, FakeMap)> openLocationSettings(WidgetTester tester) async {
      await tester.runAsync(FakeBackend.start);
      final gps = _Gps()
        ..permission = 0
        ..serviceOn = false;
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await tester.tap(find.text('내 위치로 찾기'));
      await settle(tester);
      await tester.tap(find.text('휴대폰 위치 켜기'));
      await settle(tester);
      expect(gps.calls, contains('openLocationSettings'));
      expect(gps.calls, isNot(contains('requestPermission')));
      return (gps, map);
    }

    testWidgets('켰을 때 권한을 묻고, 허용하면 내 위치로 간다', (tester) async {
      final (gps, map) = await openLocationSettings(tester);
      gps
        ..serviceOn = true
        ..afterRequest = 2;
      await visitSettings(tester);
      expect(gps.calls, contains('requestPermission'));
      expect(map.controller.cameraUpdates, 1);
    });

    testWidgets('켜고 권한을 거부하면 이유를 알린다', (tester) async {
      final (gps, _) = await openLocationSettings(tester);
      gps.serviceOn = true;
      await visitSettings(tester);
      expect(find.text('위치 없이도 찾을 수 있어요'), findsOneWidget);
    });

    testWidgets('켜지 않았으면 권한도 묻지 않고 창도 다시 띄우지 않는다', (tester) async {
      final (gps, _) = await openLocationSettings(tester);
      await visitSettings(tester);
      expect(gps.calls, isNot(contains('requestPermission')));
      expect(find.byType(BottomSheet), findsNothing);
    });
  });

  testWidgets('앱 권한 설정에서 허용하지 않고 돌아오면 다시 묻지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final gps = _Gps()..permission = 1;
    await pumpApp(tester, location: home, base: home);
    await tester.tap(find.text('내 위치로 찾기'));
    await settle(tester);
    await tester.tap(find.text('설정에서 위치 켜기'));
    await settle(tester);
    gps.permission = 0; // '매번 확인'으로 바꾼 경우
    await visitSettings(tester);
    expect(gps.calls, isNot(contains('requestPermission')));
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('다른 탭에 있는 동안 위치를 못 찾았으면 돌아왔을 때 한 번 알린다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final fix = Completer<Object?>();
    _Gps().current = () => fix.future;
    final c = await pumpApp(tester, location: home, base: home);
    Future<void> go(String path) async {
      c.read(appRouterProvider).go(path);
      await settle(tester);
    }

    await go('/favorite');
    fix.completeError(TimeoutException('slow gps'));
    await settle(tester);
    await go(home);
    expect(find.text('현재 위치를 찾지 못했어요'), findsOneWidget);
    await tester.tap(find.byTooltip('안내 닫기'));
    await go('/favorite');
    await go(home);
    expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
  });

  group('지도를 가리는 밝은 바탕', () {
    final cover = find.byKey(const ValueKey('map_cover'));
    Future<FakeMap> open(WidgetTester tester) async {
      await tester.runAsync(FakeBackend.start);
      _Gps();
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      expect(cover, findsOneWidget);
      return map;
    }

    testWidgets('준비만 된 지도는 아직 검으므로, 그림이 나온 뒤에 걷힌다', (tester) async {
      final map = await open(tester);
      map.ready();
      await tester.pump(const Duration(milliseconds: 1500));
      expect(cover, findsOneWidget);
      map.loaded();
      await tester.pump();
      expect(cover, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(cover, findsNothing);
    });

    testWidgets('오프라인이라 그림이 오지 않아도 준비되고 2초 뒤에는 걷힌다', (tester) async {
      final map = await open(tester);
      map.ready();
      await tester.pump(const Duration(seconds: 2));
      expect(cover, findsNothing);
    });

    testWidgets('지도가 끝내 준비되지 않아도 걷힌다', (tester) async {
      await open(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(cover, findsNothing);
    });

    testWidgets('덮여 있는 동안에도 안내 카드와 버튼을 누를 수 있다', (tester) async {
      await tester.runAsync(FakeBackend.start);
      final gps = _Gps()..permission = 0;
      await pumpApp(tester, location: home, base: home);
      expect(cover, findsOneWidget);
      await tester.tap(find.text('지역 고르기'));
      await settle(tester, 4);
      expect(find.text('어느 지역에서 찾을까요?'), findsOneWidget);
      await tester.tapAt(const Offset(200, 20));
      await settle(tester, 4);
      expect(cover, findsOneWidget);
      await tester.tap(find.byTooltip('현재 위치로 이동'));
      await settle(tester, 4);
      expect(gps.calls, contains('requestPermission'));
    });
  });

  testWidgets('GPS가 늦어 시간이 넘으면 창으로 막지 않고 카드로 알린다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final gps = _Gps()..current = () => throw TimeoutException('slow gps');
    await pumpApp(tester, location: home, base: home);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('현재 위치를 찾지 못했어요'), findsOneWidget);
    expect(find.text('지역 고르기'), findsOneWidget);
    gps.current = () async => _pos(37.5, 127.0);
    await tester.tap(find.text('다시 찾기'));
    await settle(tester);
    expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
  });

  testWidgets('카드를 띄운 뒤 늦게라도 위치를 받으면 카드를 닫고 그곳으로 간다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final late = Completer<Object?>();
    _Gps().current = () => late.future;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await tester.pump(const Duration(seconds: 16));
    expect(find.text('현재 위치를 찾지 못했어요'), findsOneWidget);
    late.complete(_pos(37.5, 127.0));
    await settle(tester);
    expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
    expect(map.controller.cameraUpdates, 1);
  });

  testWidgets('눌러서 위치를 찾은 뒤 먼저 시작한 자동 요청이 실패해도 카드를 띄우지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final gps = _Gps()..current = () => Completer<Object?>().future;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await tester.pump(const Duration(seconds: 4));
    gps.current = () async => _pos(37.5, 127.0);
    await tester.tap(find.byTooltip('현재 위치로 이동'));
    await settle(tester);
    expect(map.controller.cameraUpdates, 1);
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
    expect(map.controller.cameraUpdates, 1);
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('지도 화면이 뜨기 전에 난 위치 오류도 알린다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    _Gps().current = () => throw TimeoutException('slow gps');
    final container = ProviderContainer(overrides: [
      homeMapBuilderProvider.overrideWithValue(FakeMap().build),
    ]);
    addTearDown(container.dispose);
    container.read(locationNotifierProvider);
    await settle(tester);
    expect(container.read(locationNotifierProvider).hasError, isTrue);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child:
          MaterialApp.router(routerConfig: container.read(appRouterProvider)),
    ));
    await settle(tester);
    expect(find.text('현재 위치를 찾지 못했어요'), findsOneWidget);
  });

  group('첫 실행', () {
    testWidgets('버튼을 누르기 전에는 권한을 묻지 않고, 기본 자리의 수도 보이지 않는다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      backend.json('/rpc/get_nearby_car_washes', [carWashRow('a')]);
      final gps = _Gps()..permission = 0;
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsOneWidget);
      expect(gps.calls, isNot(contains('requestPermission')));
      expect(map.controller.markerDraws, greaterThan(0));
      expect(find.textContaining('1곳'), findsNothing);

      gps.afterRequest = 2;
      await tester.tap(find.text('내 위치로 찾기'));
      await settle(tester);
      expect(gps.calls, contains('requestPermission'));
      expect(find.text('어디에서 세차장을 찾을까요?'), findsNothing);
      expect(map.controller.cameraUpdates, 1);
    });

    testWidgets('이미 위치를 허용한 사람에게는 나오지 않는다', (tester) async {
      await tester.runAsync(FakeBackend.start);
      _Gps();
      await pumpApp(tester, location: home, base: home);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsNothing);
    });

    testWidgets('거부하면 지역을 고르게 하고, 다음에는 묻지 않는다', (tester) async {
      await tester.runAsync(FakeBackend.start);
      _Gps().permission = 0;
      final c = await pumpApp(tester, location: home, base: home);
      await tester.tap(find.text('내 위치로 찾기'));
      await settle(tester);
      expect(find.text('위치 없이도 찾을 수 있어요'), findsOneWidget);
      await tester.tapAt(const Offset(200, 20)); // 창 밖을 눌러 닫는다
      await settle(tester);
      expect(find.text('위치 없이도 찾을 수 있어요'), findsNothing);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsNothing);

      // 앱을 다시 켠 것과 같다: 저장된 값과 위치를 새로 읽는다.
      c.invalidate(locationGuideProvider);
      c.invalidate(locationNotifierProvider);
      await settle(tester);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsNothing);
      expect(find.text('위치 없이도 찾을 수 있어요'), findsNothing);
    });

    testWidgets('영구 거부면 앱 설정으로 보낸다', (tester) async {
      await tester.runAsync(FakeBackend.start);
      final gps = _Gps()..permission = 1;
      await pumpApp(tester, location: home, base: home);
      await tester.tap(find.text('내 위치로 찾기'));
      await settle(tester);
      await tester.tap(find.text('설정에서 위치 켜기'));
      await settle(tester);
      expect(gps.calls, contains('openAppSettings'));
    });

    testWidgets('지역을 고르면 그 지역 목록이 열리고 고른 버튼이 화면 안에 있다', (tester) async {
      phone(tester);
      final backend = (await tester.runAsync(FakeBackend.start))!;
      backend.on('/car_wash', (req) => jsonResponse(
          (req.url.queryParameters['offset'] ?? '0') == '0'
              ? [
                  carWashRow('s', name: '서울점'),
                  carWashRow('j', name: '제주점', address: '제주 제주시 1'),
                ]
              : []));
      final gps = _Gps()..permission = 0;
      final c = await pumpApp(tester, location: home, base: home);
      await tester.tap(find.text('지역 고르기'));
      await settle(tester);
      await tester.tap(find.text('제주'));
      await settle(tester);
      expect(find.text('제주점'), findsOneWidget);
      expect(find.text('서울점'), findsNothing);
      expect(find.textContaining('km'), findsNothing);
      final chip = tester.getRect(find.text('제주'));
      expect(chip.left, greaterThanOrEqualTo(0));
      expect(chip.right, lessThanOrEqualTo(360));
      expect(gps.calls, isNot(contains('requestPermission')));

      c.read(appRouterProvider).go(home);
      await settle(tester);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsNothing);
    });

    testWidgets('지역을 고르지 않고 닫으면 안내가 그대로 있다', (tester) async {
      await tester.runAsync(FakeBackend.start);
      _Gps().permission = 0;
      await pumpApp(tester, location: home, base: home);
      await tester.tap(find.text('지역 고르기'));
      await settle(tester);
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      expect(find.text('어디에서 세차장을 찾을까요?'), findsOneWidget);
    });
  });

  group('0곳', () {
    /// 반경 [from]km부터 세차장이 나오는 서버.
    void serve(FakeBackend backend, {required num from}) =>
        backend.on('/rpc/get_nearby_car_washes', (req) {
          final radius = (jsonDecode(req.body) as Map)['radius_km'] as num;
          return jsonResponse(radius >= from ? [carWashRow('a')] : []);
        });

    testWidgets('넓히면 10km로 다시 찾아 보여 준다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      serve(backend, from: 10);
      _Gps();
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      expect(find.text('3km 안에 세차장이 없어요'), findsOneWidget);
      await tester.tap(find.text('10km까지 넓히기'));
      await settle(tester);
      expect(find.textContaining('세차장이 없어요'), findsNothing);
      expect(find.text('반경 10km · 1곳'), findsOneWidget);
    });

    testWidgets('넓히는 동안에는 10km에 없다고 하지 않는다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      final slow = Completer<http.Response>();
      backend.on('/rpc/get_nearby_car_washes', (req) {
        final radius = (jsonDecode(req.body) as Map)['radius_km'] as num;
        return radius < 10 ? jsonResponse([]) : slow.future;
      });
      _Gps();
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      await tester.tap(find.text('10km까지 넓히기'));
      await settle(tester);
      expect(find.textContaining('세차장이 없어요'), findsNothing);
      slow.complete(jsonResponse([]));
      await settle(tester);
      expect(find.text('10km 안에 세차장이 없어요'), findsOneWidget);
    });

    testWidgets('넓혀도 없으면 필터 없는 가까운 순 목록으로 간다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      serve(backend, from: 99);
      _Gps();
      final map = FakeMap();
      final c = await pumpApp(tester, location: home, base: home, map: map);
      c.read(listFilterStateProvider.notifier).state =
          const ListFilterState(selectedCity: '부산', searchQuery: '워시');
      map.ready();
      await settle(tester);
      await tester.tap(find.text('10km까지 넓히기'));
      await settle(tester);
      await tester.tap(find.text('가까운 순으로 보기'));
      await settle(tester);
      expect(find.byType(ListScreen), findsOneWidget);
      expect(c.read(listFilterStateProvider).selectedCity, isNull);
      expect(c.read(listFilterStateProvider).searchQuery, isEmpty);
    });

    testWidgets('실패했으면 0곳이라고 하지 않는다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      backend.offline('/rpc/get_nearby_car_washes');
      _Gps();
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      expect(find.text('주변 세차장을 불러오지 못했어요'), findsOneWidget);
      expect(find.textContaining('세차장이 없어요'), findsNothing);
    });

    testWidgets('위치를 모르면 지도 중심 기준임을 밝히고 가까운 순을 권하지 않는다', (tester) async {
      final backend = (await tester.runAsync(
        () => FakeBackend.start(prefs: {'location_guide_done': true}),
      ))!;
      serve(backend, from: 99);
      _Gps().permission = 0;
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      expect(find.text('지도 중심 5km 안에 세차장이 없어요'), findsOneWidget);
      await tester.tap(find.text('10km까지 넓히기'));
      await settle(tester);
      expect(find.text('지도 중심 10km 안에 세차장이 없어요'), findsOneWidget);
      expect(find.text('가까운 순으로 보기'), findsNothing);
    });

    testWidgets('닫으면 사라지고, 넓힌 지도는 늦게 온 위치가 다시 확대하지 않는다', (tester) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      serve(backend, from: 99);
      final fix = Completer<Object?>();
      _Gps()
        ..lastKnown = _pos(37.5, 127.0)
        ..current = () => fix.future;
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      await tester.tap(find.text('10km까지 넓히기'));
      await settle(tester);
      final before = map.controller.cameraUpdates;
      await tester.tap(find.byTooltip('안내 닫기'));
      await settle(tester);
      expect(find.textContaining('세차장이 없어요'), findsNothing);
      fix.complete(_pos(37.502, 127.0));
      await settle(tester);
      expect(map.controller.cameraUpdates, before);
    });

    for (final (name, zoomedIn) in [
      ('넓힌 채 탭을 옮겼다 돌아오면 10km 그대로다', false),
      ('넓힌 뒤 손으로 확대했으면 돌아와도 확대한 그대로다', true),
    ]) {
      testWidgets(name, (tester) async {
        final backend = (await tester.runAsync(FakeBackend.start))!;
        serve(backend, from: 10);
        _Gps();
        final map = FakeMap();
        final c = await pumpApp(tester, location: home, base: home, map: map);
        map.ready();
        await settle(tester);
        await tester.tap(find.text('10km까지 넓히기'));
        await settle(tester);
        if (zoomedIn) {
          map.drag(37.5, 127.0);
          await settle(tester);
        }

        c.read(appRouterProvider).go('/list');
        await settle(tester);
        c.read(appRouterProvider).go(home);
        await settle(tester);
        final position = map.controller.position;
        expect(position.target.latitude, closeTo(37.5, 1e-6));
        expect(position.zoom, zoomedIn ? 14 : 10.2);
        expect(find.text(zoomedIn ? '3km 안에 세차장이 없어요' : '반경 10km · 1곳'),
            findsOneWidget);
      });
    }

    for (final (name, lat, moves) in [
      ('넓힌 범위 밖이면 그곳으로 다시 맞춘다', 37.5, 1),
      ('넓힌 범위 안이면 지도도 안내도 그대로 둔다', 35.15, 0),
    ]) {
      testWidgets('오래된 위치에서 넓힌 뒤 온 정확한 위치가 $name', (tester) async {
        final backend = (await tester.runAsync(FakeBackend.start))!;
        serve(backend, from: 99);
        final fix = Completer<Object?>();
        _Gps()
          ..lastKnown = _pos(35.1, 129.0)
          ..current = () => fix.future;
        final map = FakeMap();
        await pumpApp(tester, location: home, base: home, map: map);
        map.ready();
        await settle(tester);
        await tester.tap(find.text('10km까지 넓히기'));
        await settle(tester);
        final before = map.controller.cameraUpdates;
        fix.complete(_pos(lat, 129.0));
        await settle(tester);
        expect(map.controller.cameraUpdates, before + moves);
        expect(
          find.text(moves == 1 ? '3km 안에 세차장이 없어요' : '지도 중심 10km 안에 세차장이 없어요'),
          findsOneWidget,
        );
      });
    }
  });

  for (final (size, scale) in [
    (const Size(320, 568), 1.0),
    (const Size(360, 740), 2.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('안내 카드와 지역 고르기를 ${size.width.toInt()} 폭·글자 $scale배에서도 쓸 수 있다',
        (tester) async {
      final handle = tester.ensureSemantics();
      phone(tester, size);
      await tester.runAsync(FakeBackend.start);
      _Gps().permission = 0;
      await pumpApp(tester, location: home, base: home, textScale: scale);
      Future<void> check() async {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        expect(tester.takeException(), isNull);
      }

      await check();
      await tester.ensureVisible(find.text('지역 고르기'));
      await tester.tap(find.text('지역 고르기'));
      await settle(tester);
      await check();
      await tester.ensureVisible(find.text('제주'));
      await tester.pump();
      await tester.tap(find.text('제주'));
      await settle(tester);
      expect(find.byType(ListScreen), findsOneWidget);
      await tester.ensureVisible(find.text('필터 초기화'));
      await tester.pump();
      await check();
      handle.dispose();
    });
  }

  testWidgets('위치를 못 얻어도 지금 보이는 지도 주변을 검색한다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    _Gps().permission = 0;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    expect(backend.to('/rpc/get_nearby_car_washes'), isNotEmpty);
  });

  testWidgets('지도 좌표를 읽는 사이 화면을 떠나도 오류가 나지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    _Gps();
    final map = FakeMap();
    final c = await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    map.controller.hold = Completer<void>();
    map.drag(37.4, 127.1);
    await tester.pump(const Duration(milliseconds: 400));
    c.read(appRouterProvider).go('/list');
    await settle(tester);
    map.controller.hold!.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('오래된 위치로 시작했으면 정확한 위치가 온 뒤 다시 맞춘다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final fix = Completer<Object?>();
    _Gps()
      ..lastKnown = _pos(35.1, 129.0)
      ..current = () => fix.future;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    expect(map.controller.cameraUpdates, 1);
    fix.complete(_pos(37.5, 127.0));
    await settle(tester);
    expect(map.controller.cameraUpdates, 2);
  });

  testWidgets('손으로 지도를 옮긴 뒤에는 늦게 온 위치가 화면을 끌고 가지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final fix = Completer<Object?>();
    _Gps().current = () => fix.future;
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    map.drag(35.1, 129.0);
    await settle(tester);
    fix.complete(_pos(37.5, 127.0));
    await settle(tester);
    expect(map.controller.cameraUpdates, 0);
  });

  testWidgets('지도를 옮긴 뒤 현재 위치 버튼을 누르면 내 위치로 돌아온다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    _Gps();
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    final before = map.controller.cameraUpdates;
    map.drag(35.1, 129.0);
    await settle(tester);
    await tester.tap(find.byTooltip('현재 위치로 이동'));
    await settle(tester);
    expect(map.controller.cameraUpdates, before + 1);
  });

  testWidgets('다시 시도도 실패하면 다시 알린다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    _Gps();
    backend.offline('/rpc/get_nearby_car_washes');
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    expect(find.text('주변 세차장을 불러오지 못했어요'), findsOneWidget);
    await tester.tap(find.text('재시도'));
    await settle(tester, 20);
    expect(find.text('주변 세차장을 불러오지 못했어요'), findsOneWidget);
  });

  group('검색 실패 안내 띠', () {
    Future<(FakeBackend, FakeMap, ProviderContainer)> fail(
      WidgetTester tester, {
      double textScale = 1,
    }) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      _Gps();
      backend.offline('/rpc/get_nearby_car_washes');
      final map = FakeMap();
      final c = await pumpApp(
        tester,
        location: home,
        base: home,
        map: map,
        textScale: textScale,
      );
      map.ready();
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      return (backend, map, c);
    }

    testWidgets('시간이 지나면 저절로 닫히고 쌓이지 않는다', (tester) async {
      final (_, map, _) = await fail(tester);
      for (final lat in [36.0, 35.0]) {
        map.drag(lat, 128);
        await settle(tester);
      }
      await tester.tap(find.text('재시도'));
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byType(SnackBar), findsNothing);
      // 뒤에 줄 서 있던 것이 다시 나오지 않는다.
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('닫힌 뒤에는 다시 시도 표시가 남고, 찾으면 사라진다', (tester) async {
      final (backend, _, _) = await fail(tester);
      final retry = find.textContaining('다시 시도', findRichText: true);
      expect(retry, findsNothing); // 띠와 겹쳐 보이지 않는다
      Future<void> waitClosed() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(find.byType(SnackBar), findsNothing);
      }

      await waitClosed();
      expect(retry, findsOneWidget);

      // 또 실패하면 다시 알린다.
      await tester.tap(retry);
      await settle(tester);
      expect(find.byType(SnackBar), findsOneWidget);
      await waitClosed();

      backend.json('/rpc/get_nearby_car_washes', [carWashRow('a')]);
      await tester.tap(retry);
      await settle(tester);
      expect(retry, findsNothing);
      expect(find.text('반경 3km · 1곳'), findsOneWidget);
    });

    testWidgets('다시 시도 표시는 작은 화면·글자 200%에서도 누를 수 있다', (tester) async {
      final handle = tester.ensureSemantics();
      phone(tester, const Size(320, 568));
      await fail(tester, textScale: 2);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('다시 시도', findRichText: true), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('세차장을 찾으면 닫힌다', (tester) async {
      final (backend, map, _) = await fail(tester);
      backend.json('/rpc/get_nearby_car_washes', [carWashRow('a')]);
      map.drag(36, 128);
      await settle(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('상세 화면이나 다른 탭으로 따라가지 않는다', (tester) async {
      final (backend, _, c) = await fail(tester);
      backend.json('/car_wash', [carWashRow('x')]);
      c.read(appRouterProvider).push('/detail/x');
      await settle(tester);
      expect(find.text('길찾기'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      c.read(appRouterProvider).go('/favorite');
      await settle(tester);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  testWidgets('위치를 찾는 동안 진행 표시를 보이고, 찾으면 사라진다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    final fix = Completer<Object?>();
    _Gps()
      ..permission = 0
      ..afterRequest = 2
      ..current = () => fix.future;
    await pumpApp(tester, location: home, base: home);
    await tester.tap(find.text('내 위치로 찾기'));
    await settle(tester);
    expect(find.text('내 위치를 찾고 있어요'), findsOneWidget);
    expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
    fix.complete(_pos(37.5, 127.0));
    await settle(tester);
    expect(find.text('내 위치를 찾고 있어요'), findsNothing);
  });

  testWidgets('다른 탭을 다녀와도 지도 위 상태 표시줄 글자가 어둡다', (tester) async {
    phone(tester);
    await tester.runAsync(FakeBackend.start);
    _Gps();
    final c = await pumpApp(tester, location: home, base: home);
    for (final (path, brightness) in [
      ('/list', Brightness.light),
      (home, Brightness.dark),
    ]) {
      c.read(appRouterProvider).go(path);
      await settle(tester);
      expect(SystemChrome.latestStyle?.statusBarIconBrightness, brightness);
    }
  });

  for (final (size, scale) in [
    (const Size(411, 740), 1.0),
    (const Size(360, 740), 2.0),
    (const Size(320, 568), 2.0),
  ]) {
    testWidgets('지도 카드의 상세 보기가 ${size.width.toInt()} 폭·글자 $scale배에서 다 보인다',
        (tester) async {
      phone(tester, size);
      final backend = (await tester.runAsync(FakeBackend.start))!;
      _Gps();
      backend.json('/rpc/get_nearby_car_washes',
          [carWashRow('a', name: '아주아주 긴 이름의 셀프세차장 강남본점')]);
      final map = FakeMap();
      final c = await pumpApp(
        tester,
        location: home,
        base: home,
        map: map,
        textScale: scale,
        overrides: [
          dataReleaseDateProvider.overrideWith((_) async => DateTime(2026, 12)),
        ],
      );
      map.ready();
      await settle(tester);
      tester
          .state<HomeScreenState>(find.byType(HomeScreen))
          .selectCarWash(c.read(mapNearbyCarWashesProvider).value!.single);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('정보 기준일'), findsOneWidget);
      final button = tester.getRect(
          find.widgetWithText(ElevatedButton, '상세 보기'));
      final nav = tester.getRect(find.byType(BottomNavigationBar));
      expect(button.bottom, lessThanOrEqualTo(nav.top));
      expect(
        tester.getRect(find.byTooltip('현재 위치로 이동')).bottom,
        lessThanOrEqualTo(
            tester.getRect(find.byType(DraggableScrollableSheet)).bottom),
      );
    });
  }

  testWidgets('로그인 단추로 연 창은 리뷰를 말하지 않는다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    _Gps();
    await pumpApp(tester, location: home, base: home);
    await tester.tap(find.byTooltip('로그인'));
    await settle(tester);
    expect(find.text('카카오 계정으로 로그인해 주세요'), findsOneWidget);
    expect(find.textContaining('리뷰'), findsNothing);
  });

  group('가장 가까운 곳이 화면 밖이면', () {
    // 1.2km, 3km 동쪽. 360 폭의 줌 14 화면에는 들어오지 않는다.
    final far = [
      carWashRow('b', lat: 35.1, lng: 129.033),
      carWashRow('a', lat: 35.1, lng: 129.0132),
    ];
    Map<String, dynamic> me() => _pos(35.1, 129.0);

    Future<(FakeBackend, _Gps, FakeMap)> open(
      WidgetTester tester, {
      List<Map<String, dynamic>>? rows,
      void Function(_Gps gps)? gps,
      FutureOr<http.Response> Function()? respond,
      Size size = const Size(360, 740),
    }) async {
      phone(tester, size);
      final backend = (await tester.runAsync(FakeBackend.start))!;
      backend.on('/rpc/get_nearby_car_washes',
          (_) => respond?.call() ?? jsonResponse(rows ?? far));
      final fake = _Gps()..current = () async => me();
      gps?.call(fake);
      final map = FakeMap();
      await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      await settle(tester);
      return (backend, fake, map);
    }

    /// 화면 가운데에서 가로로 떨어진 거리(dp)
    double offset(FakeMap map, double lng) {
      final camera = map.controller.position;
      return (lng - camera.target.longitude) *
          111320 *
          math.cos(camera.target.latitude * math.pi / 180) /
          map.controller.getMeterPerDpAtLatitude(
              latitude: camera.target.latitude, zoom: camera.zoom);
    }

    testWidgets('앱을 켜면 가장 가까운 곳이 보일 만큼만 줄인다', (tester) async {
      final (_, _, map) = await open(tester);
      expect(map.controller.position.target.longitude, 129.0);
      expect(map.controller.position.zoom, lessThan(14));
      // 화면 끝(180)에서 마커 여백(40)만큼 안쪽에 온다. 더 줄이지 않는다.
      expect(offset(map, 129.0132), closeTo(140, 2));
      expect(offset(map, 129.033), greaterThan(180));
      expect(map.controller.cameraUpdates, 2);
    });

    testWidgets('하나라도 보이면 확대 정도를 그대로 둔다', (tester) async {
      final (_, _, map) =
          await open(tester, rows: [carWashRow('a', lat: 35.101, lng: 129.0)]);
      expect(map.controller.position.zoom, 14);
      expect(map.controller.cameraUpdates, 1);
    });

    testWidgets('세차장이 없으면 줄이지 않는다', (tester) async {
      final (_, _, map) = await open(tester, rows: []);
      expect(map.controller.position.zoom, 14);
    });

    testWidgets('검색 창 뒤에 가린 곳은 보이는 것으로 치지 않는다', (tester) async {
      // 화면 위쪽 끝에서 40dp 안. 좌표는 화면 안이지만 검색창 뒤다.
      final (_, _, map) =
          await open(tester, rows: [carWashRow('a', lat: 35.111, lng: 129.0)]);
      expect(map.controller.position.zoom, lessThan(14));
    });

    testWidgets('결과가 오기 전에 손으로 옮겼으면 바꾸지 않는다', (tester) async {
      final slow = Completer<http.Response>();
      final (_, _, map) = await open(tester, respond: () => slow.future);
      map.drag(35.1, 129.0, zoom: 14);
      await settle(tester);
      slow.complete(jsonResponse(far));
      await settle(tester);
      expect(map.controller.position.zoom, 14);
      expect(map.controller.cameraUpdates, 1);
    });

    testWidgets('손으로 지도를 움직이는 동안에는 바꾸지 않는다', (tester) async {
      final (_, _, map) = await open(tester);
      for (final lng in [129.2, 129.0]) {
        map.drag(35.1, lng, zoom: 15);
        await settle(tester);
        expect(map.controller.position.zoom, 15);
      }
      expect(map.controller.cameraUpdates, 2);
    });

    testWidgets('위치 버튼을 누르면 다시 맞춘다', (tester) async {
      final (_, _, map) = await open(tester);
      final fitted = map.controller.position.zoom;
      expect(fitted, lessThan(14));
      // 결과와 검색 조건이 그대로인 경우와, 다른 곳을 보다 온 경우
      for (final drag in [false, true]) {
        if (drag) {
          map.drag(37.5, 127.0, zoom: 16);
          await settle(tester);
        }
        await tester.tap(find.byTooltip('현재 위치로 이동'));
        await settle(tester);
        expect(map.controller.position.target.longitude, 129.0);
        expect(map.controller.position.zoom, closeTo(fitted, 0.001));
      }
    });

    testWidgets('늦게 온 정확한 위치에서도 맞춘다', (tester) async {
      final fix = Completer<Object?>();
      final (_, _, map) = await open(tester, gps: (g) {
        g
          ..lastKnown = _pos(37.5, 127.0)
          ..current = () => fix.future;
      });
      fix.complete(me());
      await settle(tester);
      expect(map.controller.position.target.longitude, 129.0);
      expect(offset(map, 129.0132), closeTo(140, 2));
    });

    testWidgets('옆으로 돌린 낮은 화면에서는 세로로 가까운 곳도 화면 밖일 수 있다', (tester) async {
      // 북쪽 890m. 세로 화면에는 보이지만 옆으로 돌리면 검색창 뒤로 넘어간다.
      final (_, _, map) = await open(tester,
          rows: [carWashRow('a', lat: 35.108, lng: 129.0)],
          size: const Size(740, 360));
      expect(map.controller.position.zoom, lessThan(14));
    });
  });

  testWidgets('결과가 같으면 마커를 다시 그리지 않는다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    _Gps();
    backend.json('/rpc/get_nearby_car_washes', [carWashRow('a')]);
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    final before = map.controller.markerDraws;
    expect(before, greaterThan(0));
    map.drag(37.501, 127.0);
    await settle(tester);
    expect(map.controller.markerDraws, before);
  });

  testWidgets('카드의 거리는 지도 중심이 아니라 내 위치 기준이다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    _Gps();
    // 서버는 지도 중심에서 잰 거리(120m)를 준다.
    backend.json('/rpc/get_nearby_car_washes', [
      {...carWashRow('a', name: '워시존', lat: 37.6), 'distance_m': 120.0},
    ]);
    final map = FakeMap();
    final c = await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    tester
        .state<HomeScreenState>(find.byType(HomeScreen))
        .selectCarWash(c.read(mapNearbyCarWashesProvider).value!.single);
    await settle(tester);
    expect(find.text('워시존'), findsOneWidget);
    expect(find.text('120m'), findsNothing);
    expect(find.text('11.1km'), findsOneWidget);
  });

  testWidgets('서버 상한만큼 오면 더 있을 수 있음을 알린다', (tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    _Gps();
    backend.on('/rpc/get_nearby_car_washes', (http.Request req) {
      final n = (jsonDecode(req.body) as Map)['max_limit'] as int;
      return jsonResponse([for (var i = 0; i < n; i++) carWashRow('c$i')]);
    });
    final map = FakeMap();
    await pumpApp(tester, location: home, base: home, map: map);
    map.ready();
    await settle(tester);
    expect(find.text('반경 3km · 20곳 이상'), findsOneWidget);
  });

  testWidgets('프로필 창은 처음 눌러도 닉네임을 보여 준다', (tester) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
    _Gps();
    backend.json('/user_profile', [
      {'id': FakeBackend.userId, 'nickname': '세차왕'},
    ]);
    await pumpApp(tester, location: home, base: home);
    await tester.tap(find.byIcon(Icons.person));
    await settle(tester);
    expect(find.text('세차왕님 안녕하세요!'), findsOneWidget);
  });

  testWidgets('지도 위 버튼은 화면 읽기 이름이 있다', (tester) async {
    await tester.runAsync(FakeBackend.start);
    _Gps();
    await pumpApp(tester, location: home, base: home);
    final handle = tester.ensureSemantics();
    await tester.pump();
    expect(find.byTooltip('현재 위치로 이동'), findsOneWidget);
    expect(find.byTooltip('로그인'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('세차장 검색')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    handle.dispose();
  });

  group('다른 탭에 다녀오기', () {
    final cover = find.byKey(const ValueKey('map_cover'));

    /// 지도까지 다 나온 상태로 연다.
    Future<(FakeBackend, _Gps, FakeMap, Future<void> Function(String))> open(
      WidgetTester tester, {
      void Function(_Gps gps)? gps,
      bool drawn = true,
    }) async {
      final backend = (await tester.runAsync(FakeBackend.start))!;
      backend.json('/rpc/get_nearby_car_washes', [carWashRow('a')]);
      final phone = _Gps();
      gps?.call(phone);
      final map = FakeMap();
      final c = await pumpApp(tester, location: home, base: home, map: map);
      map.ready();
      if (drawn) map.loaded();
      await settle(tester);
      return (
        backend,
        phone,
        map,
        (String path) async {
          c.read(appRouterProvider).go(path);
          await settle(tester);
        }
      );
    }

    testWidgets('지도를 새로 만들지 않아 바탕이 다시 덮이지 않고 보던 자리 그대로다', (tester) async {
      final (backend, _, map, go) = await open(tester);
      map.drag(35.1, 129.0);
      await settle(tester);
      final state = tester.state(find.byType(HomeScreen));
      final moves = map.controller.cameraUpdates;
      final searches = backend.to('/rpc/get_nearby_car_washes').length;
      for (final tab in ['목록', '즐겨찾기', '목록']) {
        await tester.tap(find.text(tab));
        await settle(tester);
        expect(find.byType(HomeScreen), findsNothing);
        await tester.tap(find.text('지도'));
        await tester.pump();
        expect(cover, findsNothing);
        await settle(tester);
        expect(tester.state(find.byType(HomeScreen)), same(state));
      }
      expect(map.controller.position.target.latitude, 35.1);
      expect(map.controller.cameraUpdates, moves);
      expect(backend.to('/rpc/get_nearby_car_washes'), hasLength(searches));
      expect(find.text('지도 중심 3km · 1곳'), findsOneWidget);
    });

    testWidgets('목록은 올 때마다 새로 만들어 지도에서 고른 조건을 보여 준다', (tester) async {
      final (_, _, _, go) = await open(tester);
      final c = ProviderScope.containerOf(tester.element(find.byType(HomeScreen)));
      await go('/list');
      await tester.enterText(find.byType(TextField), '워시');
      await settle(tester, 20);
      await go(home);
      c.read(listFilterStateProvider.notifier).state =
          const ListFilterState(selectedCity: '제주');
      await go('/list');
      expect(find.byType(ListScreen, skipOffstage: false), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testWidgets('숨은 지도는 누를 수도 화면 읽기로 읽을 수도 없다', (tester) async {
      final handle = tester.ensureSemantics();
      final (_, _, _, go) = await open(tester);
      expect(find.semantics.byLabel('세차장 검색'), findsOne);
      await go('/favorite');
      expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
      expect(find.semantics.byLabel('세차장 검색'), findsNothing);
      expect(
        find.byTooltip('현재 위치로 이동', skipOffstage: false).hitTestable(),
        findsNothing,
      );
      handle.dispose();
    });

    testWidgets('숨은 동안 온 위치는 돌아온 뒤에 따라간다', (tester) async {
      final fix = Completer<Object?>();
      final (backend, _, map, go) = await open(
        tester,
        gps: (g) => g
          ..lastKnown = _pos(35.1, 129.0)
          ..current = () => fix.future,
      );
      await go('/list');
      final moves = map.controller.cameraUpdates;
      final searches = backend.to('/rpc/get_nearby_car_washes').length;
      fix.complete(_pos(37.5, 127.0));
      await settle(tester);
      expect(map.controller.cameraUpdates, moves);
      expect(backend.to('/rpc/get_nearby_car_washes'), hasLength(searches));
      await go(home);
      expect(map.controller.cameraUpdates, moves + 1);
      expect(map.controller.position.target.latitude, 37.5);
      expect(find.text('반경 3km · 1곳'), findsOneWidget);
    });

    testWidgets('현재 위치를 찾는 중에 떠나면 돌아온 뒤에 옮긴다', (tester) async {
      final fix = Completer<Object?>();
      final (_, gps, map, go) = await open(tester);
      gps.current = () => fix.future;
      await tester.tap(find.byTooltip('현재 위치로 이동'));
      await settle(tester);
      await go('/list');
      final moves = map.controller.cameraUpdates;
      fix.complete(_pos(35.1, 129.0));
      await settle(tester);
      expect(map.controller.cameraUpdates, moves);
      await go(home);
      expect(map.controller.position.target.latitude, 35.1);
    });

    testWidgets('숨은 동안 위치가 거부돼도 다른 탭 위에 창을 띄우지 않는다', (tester) async {
      final answer = Completer<Object?>();
      final (_, gps, _, go) = await open(tester);
      gps
        ..lastKnown = null
        ..current = () => answer.future;
      await tester.tap(find.byTooltip('현재 위치로 이동'));
      await settle(tester);
      await go('/list');
      answer.completeError(PlatformException(code: 'PERMISSION_DENIED'));
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      gps.permission = 1;
      final c = ProviderScope.containerOf(tester.element(find.byType(ListScreen)));
      await c.read(locationNotifierProvider.notifier).refresh();
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('이미 본 위치 실패 카드와 검색 실패 띠는 되풀이하지 않는다', (tester) async {
      final (backend, gps, map, go) = await open(tester);
      gps
        ..lastKnown = null
        ..current = () => throw TimeoutException('slow gps');
      backend.offline('/rpc/get_nearby_car_washes');
      await tester.tap(find.byTooltip('현재 위치로 이동'));
      map.drag(35.1, 129.0);
      await settle(tester);
      expect(find.text('현재 위치를 찾지 못했어요'), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
      await go('/favorite');
      await go(home);
      expect(find.text('현재 위치를 찾지 못했어요'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.textContaining('다시 시도', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('검색에 실패한 채 다녀오면 다시 찾는다', (tester) async {
      final (backend, _, map, go) = await open(tester);
      backend.offline('/rpc/get_nearby_car_washes');
      map.drag(35.1, 129.0);
      await settle(tester);
      await go('/list');
      backend.json('/rpc/get_nearby_car_washes', [carWashRow('b')]);
      await go(home);
      expect(find.text('지도 중심 3km · 1곳'), findsOneWidget);
    });

    testWidgets('그림이 나오기 전에 떠났으면 돌아와서 2초를 다시 기다린다', (tester) async {
      final (_, _, map, go) = await open(tester, drawn: false);
      await go('/list');
      await tester.pump(const Duration(seconds: 10));
      await go(home);
      expect(cover, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(cover, findsNothing);
      expect(map.controller.cameraUpdates, 1);
    });

    testWidgets('다른 탭에서 뒤로 가면 지도로 가지 않고 앱을 나간다', (tester) async {
      final (_, _, _, go) = await open(tester);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call.method);
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await go('/list');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(calls, contains('SystemNavigator.pop'));
      expect(find.byType(ListScreen), findsOneWidget);
    });

    testWidgets('검색창으로 연 목록에서 뒤로 가면 지도로 돌아온다', (tester) async {
      await open(tester);
      final state = tester.state(find.byType(HomeScreen));
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      expect(find.byType(ListScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(ListScreen), findsNothing);
      expect(tester.state(find.byType(HomeScreen)), same(state));
      expect(cover, findsNothing);

      // 검색창으로 연 목록에서 탭을 옮겨 다녀도 지도로 돌아온다.
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      await tester.tap(find.text('즐겨찾기'));
      await settle(tester);
      await tester.tap(find.text('지도'));
      await settle(tester);
      expect(find.byType(ListScreen), findsNothing);
      expect(tester.state(find.byType(HomeScreen)), same(state));
      expect(tester.takeException(), isNull);
    });

    testWidgets('검색창으로 연 목록에서는 목록 탭이 켜지고, 지도 탭을 누르면 돌아온다', (tester) async {
      await open(tester);
      final state = tester.state(find.byType(HomeScreen));
      int lit() => tester
          .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
          .currentIndex;
      expect(lit(), 0);
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      expect(lit(), 1);
      await tester.tap(find.text('지도'));
      await settle(tester);
      expect(lit(), 0);
      expect(find.byType(ListScreen), findsNothing);
      expect(tester.state(find.byType(HomeScreen)), same(state));

      // 이미 목록이므로 목록 탭은 아무 일도 하지 않고, 뒤로 가면 지도다.
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      await tester.tap(find.text('목록'));
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(lit(), 0);
      expect(find.byType(ListScreen), findsNothing);
      expect(tester.state(find.byType(HomeScreen)), same(state));
    });

    for (final (name, opener, type) in [
      ('검색창으로 연 목록', find.text('세차장 검색'), ListScreen),
      ('로그인 창', find.byTooltip('로그인'), LoginScreen),
    ]) {
      testWidgets('$name을 둔 채 탭을 옮겼다 돌아오면 처음부터 지도만 보인다', (tester) async {
        await open(tester);
        await tester.tap(opener);
        await settle(tester);
        expect(find.byType(type), findsOneWidget);
        await tester.tap(find.text('즐겨찾기'));
        await settle(tester);
        await tester.tap(find.text('지도'));
        await tester.pump();
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(type), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('숨은 지도에는 키보드 포커스가 가지 않고, 돌아오면 다시 간다', (tester) async {
      final (_, _, _, go) = await open(tester);
      Future<int> visits() async {
        var n = 0;
        for (var i = 0; i < 30; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final at = FocusManager.instance.primaryFocus?.context;
          if (at?.findAncestorWidgetOfExactType<HomeScreen>() != null) n++;
        }
        return n;
      }

      await go('/list');
      expect(await visits(), 0);
      await go(home);
      expect(await visits(), greaterThan(0));
    });

    testWidgets('숨은 동안 검색이 실패하면 띠 없이 다시 시도 표시만 남긴다', (tester) async {
      final (backend, _, map, go) = await open(tester);
      final answer = Completer<http.Response>();
      backend.on('/rpc/get_nearby_car_washes', (_) => answer.future);
      map.drag(35.1, 129.0);
      await settle(tester);
      await go('/list');
      backend.offline('/rpc/get_nearby_car_washes');
      answer.completeError(http.ClientException('offline'));
      await settle(tester);
      expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
      await go(home);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.textContaining('다시 시도', findRichText: true),
        findsOneWidget,
      );
    });
  });
}
