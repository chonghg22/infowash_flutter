import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

/// iPhone과 iPad는 브라우저로 나가지 않고 앱 안의 인증 창에서 로그인한다.
void main() {
  const channel = MethodChannel('com.infowash.app/web_login');
  const ios = TargetPlatformVariant({TargetPlatform.iOS});

  final spinner = find.descendant(
    of: find.byType(LoginScreen),
    matching: find.byType(CircularProgressIndicator),
  );

  /// 로그인 창을 열고 카카오 로그인을 누른다. 인증 창의 답은 [answer]가 준다.
  Future<(FakeBackend, List<Uri>)> logIn(
    WidgetTester tester,
    Future<String?> Function() answer, {
    int tokenStatus = 200,
  }) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.json(
      '/auth/v1/token',
      tokenStatus == 200 ? FakeBackend.sessionJson() : {'msg': 'invalid code'},
      status: tokenStatus,
    );
    final opened = <Uri>[];
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      expect(args['scheme'], 'io.supabase.infowash');
      opened.add(Uri.parse(args['url'] as String));
      return answer();
    });
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final launcher = FakeLauncher();
    await pumpApp(tester, location: AppRoutes.home, base: AppRoutes.home);
    await tester.tap(find.byTooltip('로그인'));
    await settle(tester, 4);
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester);
    expect(launcher.launched, isEmpty);
    return (backend, opened);
  }

  testWidgets('인증 창이 돌려준 주소로 로그인하고 로그인 창을 닫는다', (tester) async {
    final (backend, opened) = await logIn(
      tester,
      () async => 'io.supabase.infowash://login-callback?code=abc',
    );
    final query = opened.single.queryParameters;
    expect(query['provider'], 'kakao');
    expect(query['redirect_to'], 'io.supabase.infowash://login-callback');
    expect(backend.to('/auth/v1/token'), hasLength(1));
    expect(Supabase.instance.client.auth.currentUser?.id, FakeBackend.userId);
    expect(find.byType(LoginScreen), findsNothing);
  }, variant: ios);

  testWidgets('인증 창을 닫으면 오류 없이 다시 누를 수 있다', (tester) async {
    final (_, opened) = await logIn(tester, () async => null);
    expect(spinner, findsNothing);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsNothing);
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester, 2);
    expect(opened, hasLength(2));
  }, variant: ios);

  testWidgets('카카오 동의를 취소하면 오류로 보이지 않는다', (tester) async {
    await logIn(
      tester,
      () async => 'io.supabase.infowash://login-callback'
          '?error=access_denied&error_description=User+denied+access',
    );
    expect(spinner, findsNothing);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsNothing);
  }, variant: ios);

  testWidgets('인증 창을 열지 못하면 오류를 알린다', (tester) async {
    await logIn(tester, () => throw PlatformException(code: 'no_window'));
    expect(spinner, findsNothing);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsOneWidget);
  }, variant: ios);

  testWidgets('인증 코드를 바꾸지 못하면 오류를 알리고 다시 누를 수 있다', (tester) async {
    final (_, opened) = await logIn(
      tester,
      () async => 'io.supabase.infowash://login-callback?code=expired',
      tokenStatus: 400,
    );
    expect(Supabase.instance.client.auth.currentUser, isNull);
    expect(spinner, findsNothing);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsOneWidget);
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester, 2);
    expect(opened, hasLength(2));
  }, variant: ios);

  testWidgets('인증 창이 떠 있는 동안에는 또 시작하지 않고, 다른 인증 오류에도 기다린다', (tester) async {
    final answer = Completer<String?>();
    final (_, opened) = await logIn(tester, () => answer.future);
    expect(spinner, findsOneWidget);

    final container =
        ProviderScope.containerOf(tester.element(find.byType(LoginScreen)));
    container.read(authNotifierProvider.notifier).signInWithKakao().ignore();
    await settle(tester, 2);
    expect(opened, hasLength(1));

    Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyException(const AuthException('토큰 갱신 실패'), StackTrace.empty);
    await settle(tester, 2);
    expect(spinner, findsOneWidget);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsNothing);

    answer.complete(null);
    await settle(tester, 2);
    expect(spinner, findsNothing);
    expect(find.text('로그인 중 오류가 발생했습니다.'), findsNothing);
  }, variant: ios);
}
