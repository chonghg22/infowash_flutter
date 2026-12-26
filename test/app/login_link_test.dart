import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/detail/detail_screen.dart';
import 'package:infowash/presentation/screens/review/review_screen.dart';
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
