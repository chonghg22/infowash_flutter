import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/nickname_generator.dart';

// ── Supabase Client ───────────────────────────────────────────────────────────
final supabaseClientProvider = Provider<SupabaseClient>((ref) {
  return Supabase.instance.client;
});

// ── 현재 세션 ─────────────────────────────────────────────────────────────────
final authSessionProvider = StreamProvider<AuthState>((ref) {
  return Supabase.instance.client.auth.onAuthStateChange;
});

// ── 현재 User ─────────────────────────────────────────────────────────────────
final currentUserProvider = Provider<User?>((ref) {
  // 스트림은 바뀐 때를 아는 데만 쓴다. 토큰 갱신이 네트워크 때문에 실패하면 스트림에
  // 오류만 남는데, 그때도 세션은 살아 있으므로 실제 값은 클라이언트에서 읽는다.
  ref.watch(authSessionProvider);
  return ref.watch(supabaseClientProvider).auth.currentUser;
});

// ── 로그인 여부 ───────────────────────────────────────────────────────────────
final isSignedInProvider = Provider<bool>((ref) {
  return ref.watch(currentUserProvider) != null;
});

// ── 로그인 수단 ───────────────────────────────────────────────────────────────
/// Apple 로그인은 iPhone과 iPad에만 있다.
bool get appleLoginAvailable => defaultTargetPlatform == TargetPlatform.iOS;

/// 지금 계정에 이어진 로그인 수단('kakao', 'apple'). 같은 사람에게 둘 다 있을 수도 있다.
final loginProvidersProvider = Provider<Set<String>>((ref) {
  final meta = ref.watch(currentUserProvider)?.appMetadata ?? const {};
  final providers = meta['providers'];
  return {
    if (providers is List) ...providers.whereType<String>(),
    if (meta['provider'] case final String first) first,
  };
});

// ── 사용자 닉네임 ─────────────────────────────────────────────────────────────
/// 프로필의 닉네임. 처음 로그인한 사용자는 여기서 프로필을 만든다.
final userNicknameProvider = FutureProvider<String?>((ref) async {
  final userId = ref.watch(currentUserProvider.select((u) => u?.id));
  if (userId == null) return null;
  return _ensureUserProfile(ref.watch(supabaseClientProvider), userId);
});

// ── 프로필 자동 생성 ──────────────────────────────────────────────────────────
/// 홈 화면이 살아 있는 동안 로그인하면 [userNicknameProvider]가 바로 돌아
/// 프로필이 만들어지게 한다.
final profileInitProvider = Provider<void>((ref) {
  ref.listen(
    userNicknameProvider,
    (_, next) {
      if (next.hasError) debugPrint('프로필 확인 실패: ${next.error}');
    },
    fireImmediately: true,
  );
});

Future<String> _ensureUserProfile(SupabaseClient client, String userId) async {
  Future<String?> read() async {
    final row = await client
        .schema('infowash')
        .from('user_profile')
        .select('nickname')
        .eq('id', userId)
        .maybeSingle();
    return row?['nickname'] as String?;
  }

  final existing = await read();
  if (existing != null) return existing;
  final nickname = generateNickname();
  try {
    await client.schema('infowash').from('user_profile').insert({
      'id': userId,
      'nickname': nickname,
    });
    return nickname;
  } on PostgrestException catch (e) {
    // 다른 기기에서 먼저 만든 경우
    if (e.code == '23505') return await read() ?? nickname;
    rethrow;
  }
}

/// 지금 로그인한 사용자 id. 로그인이 풀렸으면 null.
///
/// 만료된 토큰은 여기서 먼저 갱신한다. 보내는 도중에 갱신이 거절되면 요청이
/// 로그인 없이 나갈 수 있다.
Future<String?> signedInUserId(SupabaseClient client) async {
  final auth = client.auth;
  if (auth.currentSession?.isExpired ?? false) {
    try {
      await auth.refreshSession();
    } catch (_) {
      // 거절됐으면 세션이 지워진다. 네트워크 문제면 남아 있고 보낼 때 알린다.
    }
  }
  return auth.currentUser?.id;
}

/// 사용자가 카카오 동의 화면에서 직접 취소한 것인지.
///
/// 정지된 계정처럼 서버가 거절한 경우도 access_denied로 오지만, 그때는 이유를 가리키는
/// error_code(statusCode에 들어온다)가 따로 있다.
bool _isLoginCancelled(Object error) =>
    error is AuthException &&
    error.code == 'access_denied' &&
    error.statusCode == null;

/// Apple이 까닭을 알려 주지 않고 로그인을 끝냈는지.
///
/// 기기에 Apple 계정이 없어서 뜬 안내를 닫아도 이렇게 온다. 다른 실패와 가를 값이
/// 없어 취소로 보지 않고, 사용자가 확인할 수 있는 것을 알린다.
bool isAppleLoginUnfinished(Object? error) =>
    error is PlatformException && error.code == 'unknown';

// ── 계정 삭제 결과 ────────────────────────────────────────────────────────────
/// [error]가 없으면 계정은 지워졌다. 나머지는 로그인 수단의 연결이 어떻게 됐는지다.
typedef DeleteResult = ({
  String? error,

  /// 이 로그인 수단들의 연결을 끊었다('kakao', 'apple'). 없는 것은 연결이 남아 있다.
  Set<String> unlinked,

  /// 운영팀의 다른 앱도 쓰고 있어 로그인 계정과 연결을 일부러 남겼다.
  bool loginKept,
});

// ── AuthNotifier ──────────────────────────────────────────────────────────────
class AuthNotifier extends Notifier<AsyncValue<User?>> {
  /// 브라우저를 여는 중. 이때 풀면 로그인을 또 시작할 수 있다.
  bool _opening = false;

  /// 여는 중에 다른 앱(브라우저)이 앞으로 왔는지
  bool _leftWhileOpening = false;

  /// 여는 중에 앱으로 초점이 돌아왔는지. 알림 창을 내렸다 올렸거나, 분할 화면에서
  /// 브라우저에 다녀온 것이다.
  bool _resumedWhileOpening = false;

  /// 카카오 로그인을 시작하고 아직 결과를 받지 못했는지. 인증 스트림에는 토큰 갱신
  /// 오류도 오므로, 이때 온 것만 로그인 실패로 본다.
  bool _awaitingResult = false;

  /// 브라우저가 앞으로 오는지 지켜보는 시간
  static const _browserGrace = Duration(seconds: 2);
  Timer? _graceTimer;

  @override
  AsyncValue<User?> build() {
    // 브라우저에서 돌아온 것은 여기서 본다. 로그인 화면이 보면, 탭을 옮겨 로그인
    // 창이 닫혔을 때 진행 표시를 풀 곳이 없다.
    final lifecycle = AppLifecycleListener(
      onHide: () => _leftWhileOpening = _opening,
      // 앱을 벗어나는 중이면 돌아올 때 푼다.
      onInactive: () => _graceTimer?.cancel(),
      onResume: () {
        if (_opening) {
          _resumedWhileOpening = true;
        } else {
          _resetIfLoading();
        }
      },
    );
    // 로그인에 실패한 링크는 스트림의 오류로만 온다.
    final events = Supabase.instance.client.auth.onAuthStateChange.listen(
      (event) {
        if (event.session != null) _awaitingResult = false;
      },
      onError: _onLoginFailed,
    );
    ref.onDispose(() {
      events.cancel();
      lifecycle.dispose();
      _graceTimer?.cancel();
    });
    final user = Supabase.instance.client.auth.currentUser;
    return AsyncValue.data(user);
  }

  void _onLoginFailed(Object error, StackTrace stackTrace) {
    if (!_awaitingResult) return;
    _awaitingResult = false;
    _showLoginFailure(error, stackTrace);
  }

  void _showLoginFailure(Object error, StackTrace stackTrace) {
    if (_isLoginCancelled(error)) {
      _resetIfLoading();
    } else {
      state = AsyncValue.error(error, stackTrace);
    }
  }

  /// 앞선 로그인의 실패 안내를 지운다. 로그인 화면을 새로 열 때 쓴다.
  void clearError() {
    if (state is AsyncError) {
      state = AsyncValue.data(Supabase.instance.client.auth.currentUser);
    }
  }

  static const _callbackScheme = 'io.supabase.infowash';

  // 빈 스코프로 기본 스코프 요청 방지 (KOE205 해결)
  static const _kakaoParams = {'scope': ''};

  /// 네이티브 쪽은 ios/Runner의 WebLogin.swift와 AppleLogin.swift에 있다.
  static const _webLoginChannel = MethodChannel('com.infowash.app/web_login');
  static const _appleLoginChannel =
      MethodChannel('com.infowash.app/apple_login');

  /// iOS는 앱 안의 인증 창에서 로그인한다. 결과나 취소를 바로 알려 주므로
  /// 앱을 떠났다 돌아왔는지, 인증 스트림에 오류가 왔는지 볼 필요가 없다.
  Future<void> _signInOnIos(Future<void> Function(GoTrueClient auth) logIn) async {
    try {
      await logIn(Supabase.instance.client.auth);
      _opening = false;
      _resetIfLoading();
    } catch (e, st) {
      _opening = false;
      _showLoginFailure(e, st);
    }
  }

  static Future<void> _kakaoOnIos(GoTrueClient auth) async {
    final login = await auth.getOAuthSignInUrl(
      provider: OAuthProvider.kakao,
      redirectTo: '$_callbackScheme://login-callback',
      queryParams: _kakaoParams,
    );
    final callback = await _webLoginChannel.invokeMethod<String>(
      'start',
      {'url': login.url, 'scheme': _callbackScheme},
    );
    if (callback != null) await auth.getSessionFromUrl(Uri.parse(callback));
  }

  static Future<void> _appleOnIos(GoTrueClient auth) async {
    final nonce = auth.generateRawNonce();
    final answer = await _askApple(nonce: nonce);
    if (answer == null) return;
    final idToken = answer['idToken'];
    if (idToken == null) throw const AuthException('Apple 인증 값이 없습니다.');
    await auth.signInWithIdToken(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: nonce,
    );
  }

  /// Apple 인증 창을 띄운다. 사용자가 닫으면 null.
  static Future<Map<String, String>?> _askApple({String? nonce}) =>
      _appleLoginChannel.invokeMapMethod<String, String>(
        'start',
        {if (nonce != null) 'nonce': nonce},
      );

  /// iPhone과 iPad에서만 부른다. 이름과 이메일은 받지 않는다. 닉네임은 카카오처럼 앱이 만든다.
  Future<void> signInWithApple() async {
    if (_opening) return;
    _opening = true;
    state = const AsyncValue.loading();
    return _signInOnIos(_appleOnIos);
  }

  /// 계정을 지우기 직전에 Apple 연결을 끊을 인증 코드를 받는다. 사용자가 닫으면 null.
  ///
  /// 코드는 5분 동안 한 번만 쓸 수 있어 로그인할 때 받아 둘 수 없다. 대신 토큰을 서버에
  /// 저장하지 않아도 된다.
  Future<String?> appleCodeForDeletion() async {
    final answer = await _askApple();
    if (answer == null) return null;
    return answer['code'] ?? (throw const AuthException('Apple 인증 값이 없습니다.'));
  }

  Future<void> signInWithKakao() async {
    if (_opening) return;
    _opening = true;
    _leftWhileOpening = false;
    _resumedWhileOpening = false;
    _graceTimer?.cancel();
    state = const AsyncValue.loading();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return _signInOnIos(_kakaoOnIos);
    }
    _awaitingResult = true;
    try {
      // redirectTo: Supabase가 카카오 인증 처리 완료 후 앱으로 돌아올 딥링크
      // (카카오 → Supabase 콜백은 Supabase가 자동 처리, 별개의 URL)
      final opened = await Supabase.instance.client.auth.signInWithOAuth(
        OAuthProvider.kakao,
        redirectTo: '$_callbackScheme://login-callback',
        authScreenLaunchMode: LaunchMode.externalApplication,
        queryParams: _kakaoParams,
      );
      if (!opened) throw Exception('로그인 창을 열지 못했습니다.');
      // 브라우저가 열리고 즉시 반환됨 — 실제 로그인 완료는 authSessionProvider가 감지
      // 상태를 즉시 리셋하지 않고 loading 유지 (앱으로 돌아오면 리셋)
      _opening = false;
      // 열었다는 답보다 먼저 돌아와 있으면 돌아올 때 풀지 못했으므로 지금 푼다.
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        if (_leftWhileOpening) {
          _resetIfLoading();
        } else if (_resumedWhileOpening) {
          // 알림 창만 내렸다 올렸으면 이제 브라우저가 앞으로 온다. 바로 풀면 그 사이에
          // 또 시작할 수 있으므로, 앱이 계속 앞에 있을 때만(분할 화면) 푼다.
          _graceTimer = Timer(_browserGrace, _resetIfLoading);
        }
      }
    } catch (e, st) {
      _opening = false;
      _awaitingResult = false;
      state = AsyncValue.error(e, st);
    }
  }

  /// 브라우저에서 복귀했지만 로그인하지 않은 경우 상태 초기화
  void _resetIfLoading() {
    if (state is AsyncLoading) {
      final user = Supabase.instance.client.auth.currentUser;
      state = AsyncValue.data(user);
    }
  }

  /// 계정 삭제: Edge Function `delete-account`가 JWT로 본인을 확인한 뒤
  /// 스토리지 사진·리뷰·즐겨찾기·제보·프로필·auth 사용자를 삭제한다.
  /// 성공하면 로컬 세션을 지우고 error는 null, 실패하면 error에 사용자에게 보여줄 사유를 준다.
  /// 서버가 카카오 연결도 끊고, [appleCode]가 있으면 Apple 연결도 끊는다. 끊지 못해도
  /// 삭제는 성공이다.
  Future<DeleteResult> deleteAccount({String? appleCode}) async {
    DeleteResult failed(String reason) =>
        (error: reason, unlinked: const {}, loginKept: false);
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) return failed('로그인 정보가 없습니다.');
    final Object? data;
    try {
      // 만료 직전 토큰으로 401이 나지 않도록 먼저 갱신을 시도한다.
      try {
        await client.auth.refreshSession();
      } catch (_) {}
      final res = await client.functions.invoke(
        'delete-account',
        body: appleCode == null ? null : {'apple_code': appleCode},
      );
      if (res.status != 200) return failed('서버 응답 ${res.status}');
      data = res.data;
    } on FunctionException catch (e) {
      debugPrint('🗑️ delete-account 실패: ${e.status} ${e.details}');
      return failed('서버 응답 ${e.status}');
    } catch (e) {
      debugPrint('🗑️ delete-account 오류: ${e.runtimeType}');
      return failed('네트워크 연결을 확인해 주세요.');
    }
    // 서버에서 사용자가 지워졌으므로 로컬 세션만 정리한다.
    try {
      await client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {}
    state = const AsyncValue.data(null);
    bool says(String key) => data is Map && data[key] == true;
    return (
      error: null,
      unlinked: {
        if (says('kakao_unlinked')) 'kakao',
        if (says('apple_revoked')) 'apple',
      },
      loginKept: says('login_kept'),
    );
  }

  Future<void> signOut() async {
    state = const AsyncValue.loading();
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (e) {
      // 이 기기의 세션은 서버 응답과 관계없이 먼저 지워진다. 오류 상태로 두면
      // 다음 로그인 화면에 '로그인 중 오류'가 뜬다.
      debugPrint('서버 로그아웃 실패(기기에서는 로그아웃됨): ${e.runtimeType}');
    }
    state = const AsyncValue.data(null);
  }
}

final authNotifierProvider =
    NotifierProvider<AuthNotifier, AsyncValue<User?>>(() => AuthNotifier());
