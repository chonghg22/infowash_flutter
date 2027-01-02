import 'dart:async';
import 'dart:convert';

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

void main() {
  const ios = TargetPlatformVariant({TargetPlatform.iOS});
  const error = '로그인 중 오류가 발생했습니다.';
  final button = find.byType(AppleLoginButton);
  final spinner = find.descendant(
    of: find.byType(LoginScreen),
    matching: find.byType(CircularProgressIndicator),
  );

  Future<FakeBackend> openLogin(WidgetTester tester,
      {int tokenStatus = 200}) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.json(
      '/auth/v1/token',
      tokenStatus == 200
          ? FakeBackend.sessionJson(['apple'])
          : {'msg': 'Nonces mismatch'},
      status: tokenStatus,
    );
    await pumpApp(tester, location: AppRoutes.home, base: AppRoutes.home);
    await tester.tap(find.byTooltip('로그인'));
    await settle(tester, 4);
    return backend;
  }

  Future<Map<String, String>?> granted() async =>
      {'idToken': 'id-token', 'code': 'code'};

  testWidgets('Apple이 준 값과 해시하기 전 nonce로 로그인하고 창을 닫는다', (tester) async {
    final apple = FakeApple(granted);
    final backend = await openLogin(tester);
    await tester.tap(button);
    await settle(tester);

    final request = backend.to('/auth/v1/token').single;
    expect(request.url.queryParameters['grant_type'], 'id_token');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['provider'], 'apple');
    expect(body['id_token'], 'id-token');
    expect(body['nonce'], apple.calls.single['nonce']);
    expect((body['nonce'] as String).length, greaterThanOrEqualTo(20));
    expect(Supabase.instance.client.auth.currentUser?.id, FakeBackend.userId);
    expect(find.byType(LoginScreen), findsNothing);
  }, variant: ios);

  testWidgets('이름과 이메일이 없어도 닉네임을 만들어 프로필을 등록한다', (tester) async {
    FakeApple(granted);
    final backend = await openLogin(tester);
    backend.on(
      '/rest/v1/user_profile',
      (r) => r.method == 'POST'
          ? jsonResponse(null, status: 201)
          : jsonResponse(<Object>[]),
    );
    await tester.tap(button);
    await settle(tester, 12);

    expect(Supabase.instance.client.auth.currentUser?.email, isNull);
    final created = backend
        .to('/rest/v1/user_profile')
        .singleWhere((r) => r.method == 'POST');
    final row = jsonDecode(created.body) as Map<String, dynamic>;
    expect(row['id'], FakeBackend.userId);
    expect(row['nickname'], isNotEmpty);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets('인증 창을 닫으면 오류 없이 다시 누를 수 있고 nonce는 매번 다르다', (tester) async {
    final apple = FakeApple(() async => null);
    final backend = await openLogin(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(button);
      await settle(tester, 2);
      expect(spinner, findsNothing);
      expect(find.text(error), findsNothing);
    }
    expect(apple.calls, hasLength(2));
    expect(apple.calls[0]['nonce'], isNot(apple.calls[1]['nonce']));
    expect(backend.to('/auth/v1/token'), isEmpty);
  }, variant: ios);

  for (final (name, answer) in <(String, Future<Map<String, String>?> Function())>[
    ('띄울 화면이 없으면', () => throw PlatformException(code: 'no_window')),
    ('Apple이 실패를 알리면', () => throw PlatformException(code: 'failed')),
    ('인증 값이 비어 있으면', () async => {'code': 'code'}),
  ]) {
    testWidgets('$name 오류를 알리고 다시 누를 수 있다', (tester) async {
      final apple = FakeApple(answer);
      final backend = await openLogin(tester);
      await tester.tap(button);
      await settle(tester, 2);
      expect(spinner, findsNothing);
      expect(find.text(error), findsOneWidget);
      expect(backend.to('/auth/v1/token'), isEmpty);
      await tester.tap(button);
      await settle(tester, 2);
      expect(apple.calls, hasLength(2));
    }, variant: ios);
  }

  testWidgets('Apple이 까닭 없이 끝내면 Apple 계정을 확인하라고 알린다', (tester) async {
    FakeApple(() => throw PlatformException(code: 'unknown'));
    final backend = await openLogin(tester);
    await tester.tap(button);
    await settle(tester, 2);
    expect(spinner, findsNothing);
    expect(find.text(error), findsNothing);
    expect(find.textContaining('Apple 로그인을 마치지 못했어요.'), findsOneWidget);
    expect(find.textContaining('Apple 계정에 로그인되어 있는지'), findsOneWidget);
    expect(backend.to('/auth/v1/token'), isEmpty);

    // 카카오로 다시 시도하면 Apple 안내는 사라진다.
    final m = tester.binding.defaultBinaryMessenger;
    const web = MethodChannel('com.infowash.app/web_login');
    m.setMockMethodCallHandler(web, (_) async => null);
    addTearDown(() => m.setMockMethodCallHandler(web, null));
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester, 2);
    expect(find.textContaining('Apple 로그인을 마치지 못했어요.'), findsNothing);
  }, variant: ios);

  testWidgets('서버가 거절하면 오류를 알리고 로그인하지 않는다', (tester) async {
    FakeApple(granted);
    await openLogin(tester, tokenStatus: 400);
    await tester.tap(button);
    await settle(tester);
    expect(Supabase.instance.client.auth.currentUser, isNull);
    expect(spinner, findsNothing);
    expect(find.text(error), findsOneWidget);
  }, variant: ios);

  testWidgets('인증 창이 떠 있는 동안에는 Apple도 카카오도 또 시작하지 않는다', (tester) async {
    final answer = Completer<Map<String, String>?>();
    final apple = FakeApple(() => answer.future);
    var kakao = 0;
    final m = tester.binding.defaultBinaryMessenger;
    const web = MethodChannel('com.infowash.app/web_login');
    m.setMockMethodCallHandler(web, (_) async {
      kakao++;
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(web, null));

    await openLogin(tester);
    await tester.tap(button);
    await settle(tester, 2);
    // 진행 표시는 누른 버튼에만 나온다.
    expect(spinner, findsOneWidget);
    expect(find.descendant(of: button, matching: spinner), findsOneWidget);

    await tester.tap(button);
    await tester.tap(find.text('카카오 로그인'));
    final notifier =
        ProviderScope.containerOf(tester.element(find.byType(LoginScreen)))
            .read(authNotifierProvider.notifier);
    notifier.signInWithApple().ignore();
    notifier.signInWithKakao().ignore();
    await settle(tester, 2);
    expect(apple.calls, hasLength(1));
    expect(kakao, 0);

    answer.complete(null);
    await settle(tester, 2);
    expect(spinner, findsNothing);
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester, 2);
    expect(kakao, 1);
  }, variant: ios);

  testWidgets('iOS에는 두 방법을 모두 안내하고, 버튼은 카카오와 크기가 같다', (tester) async {
    await openLogin(tester);
    expect(find.text('카카오나 Apple 계정으로 로그인해 주세요'), findsOneWidget);
    final kakao = find.widgetWithText(ElevatedButton, '카카오 로그인');
    expect(tester.getSize(button), tester.getSize(kakao));
    expect(tester.getTopLeft(button).dy,
        greaterThan(tester.getBottomLeft(kakao).dy));
    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(button),
      matchesSemantics(
        label: 'Apple로 로그인',
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  }, variant: ios);

  testWidgets('Android에는 Apple 버튼이 없고 안내도 그대로다', (tester) async {
    await openLogin(tester);
    expect(button, findsNothing);
    expect(find.text('카카오 계정으로 로그인해 주세요'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
