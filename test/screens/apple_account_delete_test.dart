import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  const ios = TargetPlatformVariant({TargetPlatform.iOS});
  const path = '/functions/v1/delete-account';
  final linkLeft = find.textContaining('Apple 연결은 남아 있습니다');
  final kept = find.textContaining('로그인 계정과 Apple 연결은 남겼습니다');

  Future<FakeBackend> open(WidgetTester tester, List<String> providers) async {
    tester.view.physicalSize = const Size(400 * 3, 1000 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final backend = (await tester.runAsync(
      () => FakeBackend.start(signedIn: true, providers: providers),
    ))!;
    backend.json(path, {'ok': true});
    backend.on('/auth/v1/token',
        (_) => jsonResponse(FakeBackend.sessionJson(providers)));
    await pumpApp(tester, location: '/account/delete');
    return backend;
  }

  Future<void> delete(WidgetTester tester) async {
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.widgetWithText(ElevatedButton, '계정 삭제'));
    await settle(tester);
    await tester.tap(find.text('삭제'));
    await settle(tester, 20);
  }

  testWidgets('Apple 사용자는 새 인증 코드를 보내고, 연결까지 끊기면 따로 알리지 않는다',
      (tester) async {
    final apple = FakeApple(() async => {'idToken': 'id', 'code': 'fresh'});
    final backend = await open(tester, ['apple']);
    backend.json(path, {'ok': true, 'apple_revoked': true});
    expect(find.textContaining('같은 Apple 계정으로'), findsOneWidget);
    expect(find.textContaining('카카오'), findsNothing);
    expect(find.textContaining('인포워시와 Apple 연결도 끊습니다'), findsOneWidget);
    expect(find.textContaining('앱 없이 삭제'), findsNothing);
    await delete(tester);

    expect(apple.calls, [isEmpty]);
    expect(backend.to(path).single.body, '{"apple_code":"fresh"}');
    expect(find.text('인포워시에 저장된 계정 정보를 삭제하고 Apple 연결을 끊었습니다.'), findsOneWidget);
    expect(Supabase.instance.client.auth.currentUser, isNull);
  }, variant: ios);

  testWidgets('서버가 연결을 끊지 못해도 삭제는 끝나고 직접 끊는 곳을 알린다', (tester) async {
    FakeApple(() async => {'code': 'fresh'});
    await open(tester, ['apple']);
    await delete(tester);
    expect(linkLeft, findsOneWidget);
    expect(find.textContaining('설정 > 내 이름 > Apple로 로그인'), findsOneWidget);
    expect(Supabase.instance.client.auth.currentUser, isNull);
  }, variant: ios);

  for (final (name, answer) in <(String, Future<Map<String, String>?> Function())>[
    ('닫으면', () async => null),
    ('실패하면', () => throw PlatformException(code: 'failed')),
  ]) {
    testWidgets('Apple 확인을 $name 멈추고 다시 묻는다', (tester) async {
      final apple = FakeApple(answer);
      final backend = await open(tester, ['apple']);
      await delete(tester);
      expect(find.text('Apple 확인 없이 삭제할까요?'), findsOneWidget);
      expect(backend.to(path), isEmpty);

      await tester.tap(find.text('그만두기'));
      await settle(tester);
      expect(backend.to(path), isEmpty);
      expect(Supabase.instance.client.auth.currentUser, isNotNull);

      // 다시 눌러 이번에는 그대로 삭제한다.
      await tester.tap(find.widgetWithText(ElevatedButton, '계정 삭제'));
      await settle(tester);
      await tester.tap(find.text('삭제'));
      await settle(tester);
      await tester.tap(find.text('그대로 삭제'));
      await settle(tester, 20);
      expect(apple.calls, hasLength(2));
      expect(backend.to(path).single.body, isEmpty);
      expect(linkLeft, findsOneWidget);
    }, variant: ios);
  }

  testWidgets('다른 앱도 쓰는 계정이면 연결을 끊으라고 하지 않고 남긴 까닭을 알린다', (tester) async {
    FakeApple(() async => {'code': 'fresh'});
    final backend = await open(tester, ['apple']);
    backend.json(path, {'ok': true, 'login_kept': true});
    await delete(tester);
    expect(kept, findsOneWidget);
    expect(find.textContaining('끊을 수 있습니다'), findsNothing);
  }, variant: ios);

  testWidgets('카카오 사용자는 Apple 확인 없이 전과 같이 본문 없는 요청을 보낸다', (tester) async {
    final apple = FakeApple(() async => {'code': 'x'});
    final backend = await open(tester, ['kakao']);
    backend.json(path, {'ok': true, 'kakao_unlinked': true});
    expect(find.textContaining('같은 카카오 계정으로'), findsOneWidget);
    expect(find.textContaining('Apple'), findsNothing);
    expect(find.textContaining('앱 없이 삭제'), findsOneWidget);
    await delete(tester);
    expect(apple.calls, isEmpty);
    expect(backend.to(path).single.body, isEmpty);
    expect(find.text('인포워시에 저장된 계정 정보를 삭제하고 카카오 연결을 끊었습니다.'), findsOneWidget);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.iOS, TargetPlatform.android}));

  group('카카오 연결이', () {
    const where = '카카오톡 더보기 > 설정 > 카카오계정 > 계정 이용 > 연결된 서비스 관리에서 끊을 수 있습니다';
    for (final (name, answer, expected) in [
      (
        '끊겼다는 답이 없으면 남았다고 하고 끊는 곳을 알린다',
        {'ok': true},
        '인포워시에 저장된 계정 정보를 삭제했습니다. 카카오 연결은 남아 있습니다. $where.',
      ),
      (
        '다른 앱 때문에 남았으면 끊으라고 하지 않는다',
        {'ok': true, 'login_kept': true},
        '인포워시에 저장된 계정 정보를 삭제했습니다. '
            '운영팀의 다른 앱에서 쓰고 있어 로그인 계정과 카카오 연결은 남겼습니다.',
      ),
    ]) {
      testWidgets(name, (tester) async {
        final backend = await open(tester, ['kakao']);
        backend.json(path, answer);
        expect(find.textContaining('인포워시와 카카오 연결도 끊습니다'), findsOneWidget);
        await delete(tester);
        expect(find.text(expected), findsOneWidget);
      },
          variant: const TargetPlatformVariant(
              {TargetPlatform.iOS, TargetPlatform.android}));
    }
  });

  for (final (name, answer, expected) in [
    (
      '둘 다 끊음',
      {'kakao_unlinked': true, 'apple_revoked': true},
      '삭제하고 카카오와 Apple 연결을 끊었습니다.'
    ),
    ('카카오만 남음', {'apple_revoked': true}, '삭제했습니다. 카카오 연결은 남아 있습니다.'),
    ('Apple만 남음', {'kakao_unlinked': true}, '삭제했습니다. Apple 연결은 남아 있습니다.'),
    ('둘 다 남음', <String, bool>{}, '삭제했습니다. 카카오와 Apple 연결은 남아 있습니다.'),
  ]) {
    testWidgets('두 방법이 이어진 계정: $name', (tester) async {
      FakeApple(() async => {'code': 'x'});
      final backend = await open(tester, ['kakao', 'apple']);
      backend.json(path, {'ok': true, ...answer});
      await delete(tester);
      expect(find.textContaining(expected), findsOneWidget);
    }, variant: ios);
  }

  testWidgets('두 방법이 이어진 계정은 둘 다 적고 Apple 연결도 끊는다', (tester) async {
    final apple = FakeApple(() async => {'code': 'x'});
    await open(tester, ['kakao', 'apple']);
    expect(find.textContaining('같은 카카오나 Apple 계정으로'), findsOneWidget);
    expect(find.textContaining('앱 없이 삭제'), findsOneWidget);
    await delete(tester);
    expect(apple.calls, hasLength(1));
  }, variant: ios);

  test('Apple 로그인은 iOS에만 있다', () => expect(appleLoginAvailable, isFalse));
}
