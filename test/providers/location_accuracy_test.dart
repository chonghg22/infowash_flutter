import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:infowash/providers/location_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Google 위치 정확도 창이 있는 휴대폰의 상태.
/// `forceLocationManager`가 아닌 요청만 창을 띄울 수 있다.
class _Phone {
  /// 위치 요청 순서대로. 창을 띄울 수 있는 요청은 false.
  final requests = <bool>[];
  bool serviceOn = true;
  Map<String, dynamic>? lastKnown;
  Future<Object?> Function() withDialog = () async => _pos(37.5);
  Future<Object?> Function() gps = () async => _pos(35.0);

  void declines() =>
      withDialog = () async =>
          throw PlatformException(code: 'LOCATION_SERVICES_DISABLED');
}

Map<String, dynamic> _pos(double lat) => {
  'latitude': lat,
  'longitude': 127.0,
  'timestamp': 0,
  'accuracy': 1.0,
  'altitude': 0.0,
  'heading': 0.0,
  'speed': 0.0,
  'speed_accuracy': 0.0,
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// 요청을 기록하는 휴대폰.
  _Phone phone() {
    final p = _Phone();
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      final forced =
          (call.arguments as Map?)?['forceLocationManager'] as bool? ?? false;
      if (call.method == 'getCurrentPosition') p.requests.add(forced);
      return switch (call.method) {
        'checkPermission' => 2,
        'isLocationServiceEnabled' => p.serviceOn,
        'getLastKnownPosition' => p.lastKnown,
        'getCurrentPosition' => forced ? await p.gps() : await p.withDialog(),
        _ => null,
      };
    });
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    return p;
  }

  ProviderContainer open(WidgetTester tester) {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(locationNotifierProvider, (_, __) {});
    return c;
  }

  AsyncValue<Position?> location(ProviderContainer c) =>
      c.read(locationNotifierProvider);

  void lifecycle(WidgetTester tester, AppLifecycleState state) =>
      tester.binding.handleAppLifecycleStateChanged(state);

  testWidgets('정확도 창을 거절해도 휴대폰 위치가 켜져 있으면 GPS로 받는다', (tester) async {
    final p = phone()..declines();
    final c = open(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(location(c).value?.latitude, 35.0);
    expect(p.requests, [false, true]);
  });

  testWidgets('한 번 거절했으면 다시 켜도 창을 띄우는 요청을 하지 않는다', (tester) async {
    final p = phone()..declines();
    open(tester);
    await tester.pump(const Duration(seconds: 1));

    p.requests.clear();
    final again = open(tester);
    await tester.pump(const Duration(seconds: 1));
    await again.read(locationNotifierProvider.notifier).refresh();
    expect(p.requests, [true, true]);
  });

  testWidgets('거절했는데 GPS도 답이 없으면 지금처럼 못 찾았다고 알린다', (tester) async {
    phone()
      ..declines()
      ..gps = () => Completer<Object?>().future;
    final c = open(tester);
    await tester.pump(const Duration(seconds: 16));
    expect(location(c).hasError, isTrue);
    expect(LocationFailure.of(location(c).error), LocationProblem.unavailable);
  });

  testWidgets('정확도 창이 떠 있는 시간은 기다리는 시간에 넣지 않는다', (tester) async {
    final answer = Completer<Object?>();
    phone().withDialog = () => answer.future;
    final c = open(tester);
    await tester.pump(const Duration(seconds: 1));
    lifecycle(tester, AppLifecycleState.inactive); // 창이 앱 위에 뜬다
    await tester.pump(const Duration(seconds: 40));
    lifecycle(tester, AppLifecycleState.resumed); // 수락
    await tester.pump(const Duration(seconds: 5));
    expect(location(c).isLoading, isTrue);
    answer.complete(_pos(37.5));
    await tester.pump(const Duration(seconds: 1));
    expect(location(c).value?.latitude, 37.5);
  });

  testWidgets('앱이 앞에 있는데 15초 동안 답이 없으면 그만 기다린다', (tester) async {
    phone().withDialog = () => Completer<Object?>().future;
    final c = open(tester);
    await tester.pump(const Duration(seconds: 14));
    expect(location(c).isLoading, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(location(c).hasError, isTrue);
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('창을 그대로 둔 채여도 끝없이 기다리지는 않는다', (tester) async {
    phone().withDialog = () => Completer<Object?>().future;
    final c = open(tester);
    await tester.pump(const Duration(seconds: 1));
    lifecycle(tester, AppLifecycleState.inactive);
    await tester.pump(const Duration(minutes: 3));
    expect(location(c).hasError, isTrue);
    lifecycle(tester, AppLifecycleState.resumed);
  });

  testWidgets('저장된 위치가 있을 때 뒤에서 하는 갱신은 창을 띄우지 않는다', (tester) async {
    final p = phone()..lastKnown = _pos(36.0);
    final c = open(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(p.requests, [true]);
    expect(location(c).value?.latitude, 35.0);
  });

  testWidgets('길찾기 출발지를 새로 받을 때는 창을 띄우지 않는다', (tester) async {
    final p = phone();
    final c = open(tester);
    await tester.pump(const Duration(seconds: 1));
    p.requests.clear();
    final from = await c
        .read(locationNotifierProvider.notifier)
        .freshPosition();
    expect(from?.latitude, 35.0);
    expect(p.requests, [true]);
  });
}
