import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';

void main() {
  ProviderContainer makeContainer() {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    return c;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  test('오프라인에서 로그아웃해도 로그인 오류 상태로 남지 않는다', () async {
    final backend = await FakeBackend.start(signedIn: true);
    backend.offline('/auth/v1/logout');
    final c = makeContainer();
    await c.read(authNotifierProvider.notifier).signOut();
    expect(Supabase.instance.client.auth.currentUser, isNull);
    expect(c.read(authNotifierProvider), isA<AsyncData<User?>>());
  });

  test('인증 스트림에 오류가 와도 로그인 상태는 유지된다', () async {
    await FakeBackend.start(signedIn: true);
    // 시작 직후 토큰 갱신이 네트워크 때문에 실패한 상황
    Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyException(AuthRetryableFetchException(message: 'offline'));
    final c = makeContainer();
    c.listen(isSignedInProvider, (_, __) {});
    await settle();
    expect(c.read(isSignedInProvider), isTrue);
  });

  test('로그인 창을 열지 못하면 로딩에 멈추지 않고 오류가 된다', () async {
    await FakeBackend.start();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final c = makeContainer();
    await c.read(authNotifierProvider.notifier).signInWithKakao();
    expect(c.read(authNotifierProvider), isA<AsyncError<User?>>());
  });

  test('프로필이 없는 새 사용자는 한 번만 만들고 그 닉네임을 보여 준다', () async {
    final backend = await FakeBackend.start(signedIn: true);
    String? inserted;
    backend.on('/user_profile', (req) {
      if (req.method == 'POST') {
        inserted = RegExp('"nickname":"([^"]+)"').firstMatch(req.body)![1];
        return jsonResponse(null, status: 201);
      }
      return jsonResponse([
        if (inserted != null) {'id': FakeBackend.userId, 'nickname': inserted},
      ]);
    });
    final c = makeContainer();
    c.listen(profileInitProvider, (_, __) {});
    c.listen(userNicknameProvider, (_, __) {});
    await settle();
    final nickname = await c.read(userNicknameProvider.future);
    expect(nickname, isNotNull);
    expect(nickname, inserted);
    expect(
      backend.to('/user_profile').where((r) => r.method == 'POST'),
      hasLength(1),
    );
  });
}
