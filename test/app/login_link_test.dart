import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/detail/detail_screen.dart';
import 'package:infowash/presentation/screens/review/review_screen.dart';
import 'package:infowash/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

const _callback = 'io.supabase.infowash://login-callback';

void main() {
  /// 앱 링크 플러그인이 보내는 링크를 흉내 낸다.
  Future<(FakeBackend, MockStreamHandlerEventSink)> start(
    WidgetTester tester,
  ) async {
    const events = EventChannel('com.llfbandit.app_links/events');
    late MockStreamHandlerEventSink sink;
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, s) {
          sink = s;
        },
      ),
    );
    addTearDown(() => m.setMockStreamHandler(events, null));
    final backend = (await tester.runAsync(
      () => FakeBackend.start(
        deepLinks: true,
        prefs: {
          'supabase.auth.token-code-verifier': 'verifier',
          'flutter.supabase.auth.token-code-verifier': 'verifier',
        },
      ),
    ))!;
    backend.on(
      '/auth/v1/token',
      (_) => jsonResponse(FakeBackend.sessionJson()),
    );
    backend.on(
      '/car_wash',
      (req) => jsonResponse([
        if (req.url.queryParameters['id'] != null) carWashRow('x'),
      ]),
    );
    return (backend, sink);
  }

  testWidgets('로그인 링크는 인증 코드를 한 번만 쓰고 로그인 화면을 닫는다', (tester) async {
    final (backend, sink) = await start(tester);
    await pumpApp(tester, location: AppRoutes.login);
    expect(find.byType(LoginScreen), findsOneWidget);
    sink.success('$_callback?code=abc');
    await settle(tester);
    expect(backend.to('/auth/v1/token'), hasLength(1));
    expect(Supabase.instance.client.auth.currentUser, isNotNull);
    expect(find.byType(LoginScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('취소한 링크는 서버에 묻지 않고 로그인 화면에 머문다', (tester) async {
    final (backend, sink) = await start(tester);
    await pumpApp(tester, location: AppRoutes.login);
    sink.success(
      '$_callback?error=access_denied'
      '#error=access_denied&error_description=User+cancelled',
    );
    await settle(tester);
    expect(backend.to('/auth/v1/token'), isEmpty);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('카카오 로그인을 시작했다가', () {
    final message = find.text('로그인 중 오류가 발생했습니다.');
    const failure = '$_callback?error=server_error&error_code=unexpected_failure'
        '&error_description=Unable+to+exchange'
        '#error=server_error&error_code=unexpected_failure'
        '&error_description=Unable+to+exchange';

    void states(WidgetTester tester, List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);

    Future<void> comeBack(WidgetTester tester) async {
      states(tester, const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await settle(tester, 2);
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.text('리뷰 작성').last);
      await settle(tester);
    }

    /// 로그인을 눌러 브라우저가 앞에 온 상황.
    Future<void> tapLogin(WidgetTester tester) async {
      await tester.tap(find.text('카카오 로그인'));
      await settle(tester, 2);
      states(tester, const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
    }

    /// 상세 화면에서 로그인 창을 열고 브라우저로 넘어간다.
    late ProviderContainer container;
    Future<(FakeBackend, MockStreamHandlerEventSink)> leave(
      WidgetTester tester,
    ) async {
      final (backend, sink) = await start(tester);
      FakeLauncher();
      container = await pumpApp(tester, location: '/detail/x');
      states(tester, const [AppLifecycleState.resumed]);
      await openSheet(tester);
      await tapLogin(tester);
      return (backend, sink);
    }

    for (final linkFirst in [true, false]) {
      testWidgets('실패하면 짧게 알리고 원문은 숨긴다(링크가 ${linkFirst ? '먼저' : '나중'})',
          (tester) async {
        final (_, sink) = await leave(tester);
        if (!linkFirst) await comeBack(tester);
        sink.success(failure);
        await settle(tester, 2);
        if (linkFirst) await comeBack(tester);
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(message, findsOneWidget);
        expect(find.textContaining('exchange'), findsNothing);
        expect(find.textContaining('server_error'), findsNothing);

        // 다시 누를 수 있고, 누르면 앞선 안내는 사라진다.
        await tester.tap(find.text('카카오 로그인'));
        await tester.pump();
        expect(message, findsNothing);
        await settle(tester, 2);
      });
    }

    for (final (name, handler) in <(String, BackendHandler)>[
      (
        '서버가 코드를 거절',
        (_) => jsonResponse(
              {'error_code': 'flow_state_not_found', 'msg': 'invalid flow'},
              status: 404,
            ),
      ),
      ('인터넷 끊김', (r) => throw http.ClientException('offline', r.url)),
    ]) {
      testWidgets('마지막 단계에서 실패해도 알린다: $name', (tester) async {
        final (backend, sink) = await leave(tester);
        backend.on('/auth/v1/token', handler);
        sink.success('$_callback?code=abc');
        await comeBack(tester);
        await settle(tester);
        expect(message, findsOneWidget);
      });
    }

    testWidgets('직접 취소하면 알리지 않는다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success('$_callback?error=access_denied'
          '&error_description=User+denied+access'
          '#error=access_denied&error_description=User+denied+access');
      await comeBack(tester);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(message, findsNothing);
    });

    testWidgets('취소가 아닌 이유로 거절되면 알린다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success('$_callback?error=access_denied&error_code=user_banned'
          '&error_description=User+is+banned'
          '#error=access_denied&error_code=user_banned'
          '&error_description=User+is+banned');
      await comeBack(tester);
      expect(message, findsOneWidget);
      expect(find.textContaining('banned'), findsNothing);
    });

    testWidgets('실패한 창을 닫고 다시 열면 앞선 안내가 남아 있지 않다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success(failure);
      await comeBack(tester);
      expect(message, findsOneWidget);
      await tester.tap(find.text('취소'));
      await settle(tester);
      await openSheet(tester);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(message, findsNothing);
    });

    void refreshFails() => Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyException(AuthRetryableFetchException(message: 'offline'));

    testWidgets('로그인한 뒤 온 토큰 갱신 오류는 로그인 실패가 아니다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success('$_callback?code=abc');
      await comeBack(tester);
      await settle(tester);
      expect(find.byType(ReviewScreen), findsOneWidget);
      refreshFails();
      await settle(tester, 2);
      expect(container.read(authNotifierProvider).hasError, isFalse);
    });

    testWidgets('취소한 뒤 온 다른 인증 오류는 로그인 실패가 아니다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success('$_callback?error=access_denied'
          '&error_description=User+denied+access'
          '#error=access_denied&error_description=User+denied+access');
      await comeBack(tester);
      refreshFails();
      await settle(tester, 2);
      expect(message, findsNothing);
    });

    testWidgets('실패한 뒤 다시 로그인하면 이어진다', (tester) async {
      final (_, sink) = await leave(tester);
      sink.success(failure);
      await comeBack(tester);
      await tapLogin(tester);
      sink.success('$_callback?code=abc');
      await comeBack(tester);
      await settle(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(ReviewScreen), findsOneWidget);
    });
  });

  testWidgets('로그인을 시작하지 않았으면 인증 오류가 와도 알리지 않는다', (tester) async {
    await start(tester);
    await pumpApp(tester, location: AppRoutes.login);
    Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyException(AuthRetryableFetchException(message: 'offline'));
    await settle(tester);
    expect(find.textContaining('오류'), findsNothing);
  });

  testWidgets('로그인 이벤트가 두 번 와도 리뷰 화면은 하나만 열린다', (tester) async {
    final (_, sink) = await start(tester);
    final c = await pumpApp(tester, location: '/detail/x');
    await tester.tap(find.text('리뷰 작성').last);
    await settle(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    sink.success('$_callback?code=abc');
    await tester.runAsync(FakeBackend.idle);
    Supabase.instance.client.auth
    // ignore: invalid_use_of_internal_member
    .notifyAllSubscribers(AuthChangeEvent.signedIn);
    await settle(tester);
    expect(find.byType(ReviewScreen), findsOneWidget);

    c.read(appRouterProvider).pop();
    await settle(tester);
    expect(find.byType(ReviewScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
  });

  test('Android가 로그인 링크를 화면 라우터에도 넘기지 않게 돼 있다', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(
      manifest,
      matches(
        RegExp(
          r'android:name="flutter_deeplinking_enabled"\s+android:value="false"',
        ),
      ),
    );
  });
}
