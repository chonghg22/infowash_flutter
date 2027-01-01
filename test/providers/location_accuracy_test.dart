import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:infowash/providers/location_provider.dart';

/// Google 위치 정확도 창이 있는 휴대폰의 상태.
class _Phone {
  /// 위치 요청 순서대로. 정확도가 꺼져 있을 때 창을 띄우는 Google 경로는 'google',
  /// 창이 없는 경로는 'gps'.
  final requests = <String>[];
  bool serviceOn = true;
  Map<String, dynamic>? lastKnown;

  /// 정확도 확인의 답. null은 Google Play 서비스가 없는 등 알 수 없을 때.
  Future<bool?> Function() accuracy = () async => true;
  Future<Object?> Function() google = () async => _pos(37.5);
  Future<Object?> Function() gps = () async => _pos(35.0);

  void turnOff({Future<Object?> Function()? dialog}) {
    accuracy = () async => false;
    google = dialog ?? _declined;
  }

  void turnOn() {
    accuracy = () async => true;
    google = () async => _pos(37.5);
  }
}

/// 창에서 '괜찮습니다'나 뒤로 가기를 누르면 휴대폰 위치가 꺼졌을 때와 같은 오류가 온다.
Future<Object?> _declined() async =>
    throw PlatformException(code: 'LOCATION_SERVICES_DISABLED');

Future<Object?> _silent() => Completer<Object?>().future;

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
  _Phone phone() {
    final p = _Phone();
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    const accuracy = MethodChannel('com.infowash.app/location_accuracy');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(accuracy, (_) => p.accuracy());
    m.setMockMethodCallHandler(channel, (call) async {
      final forced =
          (call.arguments as Map?)?['forceLocationManager'] as bool? ?? false;
      if (call.method == 'getCurrentPosition') {
        p.requests.add(forced ? 'gps' : 'google');
      }
      return switch (call.method) {
        'checkPermission' => 2,
        'isLocationServiceEnabled' => p.serviceOn,
        'getLastKnownPosition' => p.lastKnown,
        'getCurrentPosition' => forced ? await p.gps() : await p.google(),
        _ => null,
      };
    });
    addTearDown(() {
      m.setMockMethodCallHandler(channel, null);
      m.setMockMethodCallHandler(accuracy, null);
    });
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

  LocationNotifier notifier(ProviderContainer c) =>
      c.read(locationNotifierProvider.notifier);

  const second = Duration(seconds: 1);

  /// 남은 요청의 시간 제한까지 보낸다.
  Future<void> drain(WidgetTester tester) =>
      tester.pump(const Duration(minutes: 5));

  testWidgets('iPhone과 iPad는 정확도를 묻지 않고 한 가지 방법으로만 찾는다', (tester) async {
    var asked = 0;
    final p = phone()
      ..accuracy = () async {
        asked++;
        return null;
      };
    final c = open(tester);
    await tester.pump(second);
    expect(location(c).value?.latitude, 35.0);
    await tester.runAsync(notifier(c).refresh);
    expect(p.requests, ['gps', 'gps']);
    expect(asked, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  group('정확도를 켠 사람은 Google 경로를 쓴다', () {
    testWidgets('GPS만 답이 없어도 첫 위치를 받는다', (tester) async {
      final p = phone()..gps = _silent;
      final c = open(tester);
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
      expect(p.requests, ['google']);
    });

    testWidgets('GPS만 답이 없어도 뒤에서 하는 갱신과 길찾기 출발지를 받는다', (tester) async {
      final p = phone()
        ..lastKnown = _pos(36.0)
        ..gps = _silent;
      final c = open(tester);
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
      Position? from;
      notifier(c).freshPosition().then((v) => from = v);
      await tester.pump(second);
      expect(from?.latitude, 37.5);
      expect(p.requests, ['google', 'google']);
    });
  });

  group('정확도 확인이 2초 걸려도 켠 사람은 Google 경로를 쓴다', () {
    for (final (name, lastKnown) in [
      ('첫 위치', null),
      ('저장된 위치가 있을 때 뒤에서 하는 갱신', _pos(36.0)),
    ]) {
      testWidgets(name, (tester) async {
        final p = phone()
          ..lastKnown = lastKnown
          ..gps = _silent
          ..accuracy = () => Future.delayed(second * 2, () => true);
        final c = open(tester);
        await tester.pump(second * 2);
        await tester.pump(second);
        expect(p.requests, ['google']);
        expect(location(c).value?.latitude, 37.5);
      });
    }
  });

  group('정확도가 꺼져 있으면 누르지 않은 창을 띄우지 않는다', () {
    testWidgets('앱을 켤 때 첫 위치', (tester) async {
      final p = phone()..turnOff();
      final c = open(tester);
      await tester.pump(second);
      expect(location(c).value?.latitude, 35.0);
      expect(p.requests, ['gps']);
    });

    testWidgets('저장된 위치가 있을 때 뒤에서 하는 갱신', (tester) async {
      final p = phone()
        ..turnOff()
        ..lastKnown = _pos(36.0);
      final c = open(tester);
      await tester.pump(second);
      expect(location(c).value?.latitude, 35.0);
      expect(p.requests, ['gps']);
    });

    testWidgets('설정에서 돌아와 다시 확인할 때', (tester) async {
      final p = phone()..turnOff();
      final c = open(tester);
      await tester.pump(second);
      await notifier(c).refresh(ask: false);
      expect(p.requests, ['gps', 'gps']);
    });

    testWidgets('길찾기 출발지', (tester) async {
      final p = phone()..turnOff();
      final c = open(tester);
      await tester.pump(second);
      p.requests.clear();
      expect((await notifier(c).freshPosition())?.latitude, 35.0);
      expect(p.requests, ['gps']);
    });
  });

  group('정확도를 알 수 없으면', () {
    final unknown = <String, Future<bool?> Function()>{
      'Google Play 서비스가 없음': () async => null,
      '확인이 실패함': () async => throw PlatformException(code: 'error'),
      '확인에 답이 없음': () => Completer<bool?>().future,
    };
    for (final MapEntry(key: name, value: answer) in unknown.entries) {
      testWidgets('$name: 자동으로는 창 없는 경로, 누르면 Google 경로', (tester) async {
        final p = phone()..accuracy = answer;
        final c = open(tester);
        await tester.pump(const Duration(seconds: 4));
        expect(location(c).value?.latitude, 35.0);
        expect(p.requests, ['gps']);

        p.requests.clear();
        Position? from;
        notifier(c).freshPosition().then((v) => from = v);
        await tester.pump(const Duration(milliseconds: 1500));
        expect(from?.latitude, 35.0);
        expect(p.requests, ['gps']);

        p.requests.clear();
        notifier(c).refresh();
        await tester.pump(const Duration(milliseconds: 1500));
        expect(location(c).value?.latitude, 37.5);
        expect(p.requests, ['google']);
      });
    }

    testWidgets('확인 채널이 없어도 위치를 받는다', (tester) async {
      phone();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('com.infowash.app/location_accuracy'), null);
      final c = open(tester);
      await tester.runAsync(() => Future<void>.delayed(second));
      await tester.pump(const Duration(seconds: 4));
      expect(location(c).value?.latitude, 35.0);
    });

    testWidgets('확인이 늦어도 길찾기는 3초 안에 끝난다', (tester) async {
      final p = phone();
      final c = open(tester);
      await tester.pump(second);
      p
        ..accuracy = (() => Completer<bool?>().future)
        ..gps = _silent;
      var done = false;
      notifier(c).freshPosition().then((_) => done = true);
      await tester.pump(second);
      await tester.pump(const Duration(milliseconds: 2100));
      expect(done, isTrue);
      await drain(tester);
    });
  });

  group("직접 누른 '다시 찾기'와 위치 버튼", () {
    /// 첫 위치를 못 받은 상태에서 누른다.
    Future<ProviderContainer> failedThenTap(WidgetTester tester, _Phone p) async {
      final gps = p.gps;
      p.gps = _silent;
      final c = open(tester);
      await tester.pump(const Duration(minutes: 3));
      expect(location(c).hasError, isTrue);
      p
        ..gps = gps
        ..requests.clear();
      notifier(c).refresh();
      await tester.pump(second);
      return c;
    }

    testWidgets('창을 거절해도 휴대폰 위치가 켜져 있으면 GPS로 받는다', (tester) async {
      final p = phone()..turnOff();
      final c = await failedThenTap(tester, p);
      expect(location(c).value?.latitude, 35.0);
      expect(p.requests, ['google', 'gps']);
    });

    testWidgets('창을 띄운 사이 휴대폰 위치를 끄면 꺼졌다고 알린다', (tester) async {
      final p = phone();
      p.turnOff(dialog: () async {
        p.serviceOn = false;
        return _declined();
      });
      final c = await failedThenTap(tester, p);
      expect(LocationFailure.of(location(c).error), LocationProblem.serviceOff);
      expect(p.requests, ['google']);
    });

    testWidgets('거절한 뒤 정확도를 켜고 누르면 GPS가 답이 없어도 받는다', (tester) async {
      final p = phone()
        ..turnOff()
        ..gps = _silent;
      final c = await failedThenTap(tester, p);
      await tester.pump(const Duration(seconds: 16));
      expect(LocationFailure.of(location(c).error), LocationProblem.unavailable);

      p
        ..turnOn()
        ..requests.clear();
      notifier(c).refresh();
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
      expect(p.requests, ['google']);
      await drain(tester);
    });

    testWidgets('저장된 위치가 있어도 Google 경로를 먼저 쓴다', (tester) async {
      final p = phone()
        ..turnOff()
        ..lastKnown = _pos(36.0);
      final c = open(tester);
      await tester.pump(second);
      p.requests.clear();
      await notifier(c).refresh();
      await tester.pump(second);
      expect(p.requests, ['google', 'gps']);
      expect(location(c).value?.latitude, 35.0);
    });

    testWidgets('거절하면 앱을 다시 켜도 창을 띄우지 않는다', (tester) async {
      final p = phone()..turnOff();
      await failedThenTap(tester, p);
      p.requests.clear();
      open(tester);
      await tester.pump(second);
      expect(p.requests, ['gps']);
    });

    testWidgets('정확도 창이 떠 있는 시간은 기다리는 시간에 넣지 않는다', (tester) async {
      final answer = Completer<Object?>();
      final p = phone()..turnOff(dialog: () => answer.future);
      final c = await failedThenTap(tester, p);
      lifecycle(tester, AppLifecycleState.inactive); // 창이 앱 위에 뜬다
      await tester.pump(const Duration(seconds: 40));
      lifecycle(tester, AppLifecycleState.resumed); // 수락
      await tester.pump(const Duration(seconds: 5));
      expect(location(c).isLoading, isTrue);
      answer.complete(_pos(37.5));
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
    });

    testWidgets('창을 그대로 둔 채여도 끝없이 기다리지는 않는다', (tester) async {
      final p = phone()..turnOff(dialog: _silent);
      final c = await failedThenTap(tester, p);
      lifecycle(tester, AppLifecycleState.inactive);
      await tester.pump(const Duration(minutes: 3));
      expect(location(c).hasError, isTrue);
      expect(location(c).isLoading, isFalse);
      lifecycle(tester, AppLifecycleState.resumed);
    });
  });

  group('기다리는 시간', () {
    testWidgets('앱이 앞에 있는데 15초 동안 답이 없으면 그만 기다린다', (tester) async {
      phone().google = _silent;
      final c = open(tester);
      await tester.pump(const Duration(seconds: 14));
      expect(location(c).isLoading, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(LocationFailure.of(location(c).error), LocationProblem.unavailable);
      await drain(tester);
    });

    testWidgets('앱을 나가 있는 동안은 세지 않는다', (tester) async {
      phone().google = _silent;
      final c = open(tester);
      await tester.pump(second);
      lifecycle(tester, AppLifecycleState.inactive);
      lifecycle(tester, AppLifecycleState.hidden);
      lifecycle(tester, AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 40));
      expect(location(c).isLoading, isTrue);
      lifecycle(tester, AppLifecycleState.hidden);
      lifecycle(tester, AppLifecycleState.inactive);
      lifecycle(tester, AppLifecycleState.resumed);
      await drain(tester);
    });

    testWidgets('화면을 나눠 다른 앱을 만져도 창이 없으면 15초에 끝난다', (tester) async {
      phone().google = _silent;
      final c = open(tester);
      await tester.pump(second);
      lifecycle(tester, AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 16));
      expect(location(c).hasError, isTrue);
      lifecycle(tester, AppLifecycleState.resumed);
      await drain(tester);
    });

    testWidgets('창을 수락한 뒤 다른 앱을 만져도 끝없이 기다리지 않는다', (tester) async {
      phone().turnOff(dialog: _silent);
      final c = open(tester);
      await tester.pump(second);
      notifier(c).refresh();
      await tester.pump(second);
      lifecycle(tester, AppLifecycleState.inactive); // 창
      await tester.pump(const Duration(seconds: 20));
      lifecycle(tester, AppLifecycleState.resumed); // 수락
      await tester.pump(const Duration(seconds: 2));
      lifecycle(tester, AppLifecycleState.inactive); // 옆 앱
      await tester.pump(const Duration(seconds: 16));
      expect(location(c).isLoading, isFalse);
      expect(location(c).hasError, isTrue);
      lifecycle(tester, AppLifecycleState.resumed);
      await drain(tester);
    });

    testWidgets('15초 뒤 늦게 온 위치도 쓴다', (tester) async {
      final late = Completer<Object?>();
      phone().google = () => late.future;
      final c = open(tester);
      await tester.pump(const Duration(seconds: 16));
      expect(location(c).hasError, isTrue);
      late.complete(_pos(37.5));
      await tester.pump(second);
      expect(location(c).hasError, isFalse);
      expect(location(c).value?.latitude, 37.5);
    });

    testWidgets('새로 누르면 앞 요청의 남은 시간이 아니라 처음부터 기다린다', (tester) async {
      final late = Completer<Object?>();
      final p = phone()..google = () => late.future;
      final c = open(tester);
      final shown = <bool>[];
      c.listen(locationNotifierProvider,
          (_, next) => shown.add(next.hasError && !next.isLoading));
      await tester.pump(const Duration(seconds: 14));
      notifier(c).refresh();
      await tester.pump(const Duration(seconds: 12));
      expect(location(c).isLoading, isTrue);
      expect(shown, isNot(contains(true)));
      expect(p.requests, ['google']); // 겹쳐 요청하지는 않는다
      late.complete(_pos(37.5));
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
    });

    testWidgets('눌러서 찾은 위치를 먼저 시작한 자동 요청의 실패가 지우지 않는다', (tester) async {
      phone()
        ..turnOff(dialog: () async => _pos(37.5)) // 수락
        ..gps = _silent;
      final c = open(tester);
      final errors = <Object>[];
      c.listen(locationNotifierProvider, (_, next) {
        if (next.hasError) errors.add(next.error!);
      });
      await tester.pump(const Duration(seconds: 4));
      notifier(c).refresh();
      await tester.pump(second);
      expect(location(c).value?.latitude, 37.5);
      await tester.pump(const Duration(seconds: 20));
      expect(location(c).value?.latitude, 37.5);
      expect(errors, isEmpty);
      await drain(tester);
    });

    testWidgets('다시 찾는 사이 앞선 요청이 찾은 위치를 이번 실패가 지우지 않는다', (tester) async {
      final late = Completer<Object?>();
      phone()
        ..turnOff(dialog: _silent)
        ..gps = () => late.future;
      final c = open(tester);
      await tester.pump(const Duration(seconds: 16));
      expect(location(c).hasError, isTrue);
      notifier(c).refresh();
      await tester.pump(const Duration(seconds: 3));
      late.complete(_pos(35.0));
      await tester.pump(second);
      expect(location(c).value?.latitude, 35.0);
      await tester.pump(const Duration(seconds: 20));
      expect(location(c).hasError, isFalse);
      expect(location(c).value?.latitude, 35.0);
      await drain(tester);
    });

    testWidgets('앞 요청이 곧 끝나면 새로 요청해 이어서 기다린다', (tester) async {
      final p = phone()..google = _silent;
      final c = open(tester);
      await tester.pump(const Duration(seconds: 115));
      notifier(c).refresh();
      await tester.pump(const Duration(seconds: 3));
      p.google = () async => _pos(37.5);
      await tester.pump(const Duration(seconds: 4));
      expect(p.requests, ['google', 'google']);
      expect(location(c).value?.latitude, 37.5);
    });
  });
}
