import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/auth_provider.dart';
import '../../widgets/policy_links.dart';

/// 리뷰를 쓰려다 연 로그인 창의 안내
const reviewLoginMessage = '리뷰 작성은 로그인이 필요해요';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({
    super.key,
    this.onLoginSuccess,
    this.sheetMessage,
  });

  final VoidCallback? onLoginSuccess;

  /// 바텀시트로 띄웠을 때 앱 이름 아래에 보여 줄 안내. 없으면 로그인 방법을 알린다.
  final String? sheetMessage;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  /// 이 화면의 창. 창이 닫히기 시작하면 didChangeDependencies가 다시 불리는데, 그때
  /// 다시 계산하면 닫히는 동안 문구가 바뀌므로 처음 값을 둔다.
  ModalRoute<dynamic>? _route;
  bool _isBottomSheet = false;

  // 로그인 이벤트가 이어서 와도 화면을 두 번 닫지 않는다.
  bool _handled = false;

  /// 마지막에 누른 것이 Apple인지. 진행 표시를 누른 버튼에 보여 준다.
  bool _usingApple = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authNotifierProvider.notifier).clearError();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_route != null) return;
    _route = ModalRoute.of(context);
    _isBottomSheet = Navigator.canPop(context);
  }

  /// 이미 닫히는 중이면 false. 이때 또 닫으면 아래에서 쓰던 화면이 닫힌다.
  bool get _isOnTop => _route?.isCurrent ?? false;

  void _close() {
    if (_isOnTop && Navigator.canPop(context)) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authNotifierProvider);
    final isLoading = authState is AsyncLoading;

    // 딥링크 콜백 후 signedIn / initialSession 이벤트 감지 (PKCE 플로우)
    ref.listen<AsyncValue<AuthState>>(authSessionProvider, (_, next) {
      next.whenData((authState) {
        if (_handled || authState.session == null) return;
        if (authState.event == AuthChangeEvent.signedIn ||
            authState.event == AuthChangeEvent.initialSession) {
          _handled = true;
          // 사용자가 닫은 창이면 다음 화면도 열지 않는다.
          if (!_isOnTop) return;
          if (widget.onLoginSuccess != null) {
            widget.onLoginSuccess!();
            _close();
          } else if (_isBottomSheet) {
            // 같은 이벤트로 라우터도 새로고침한다. 그보다 먼저 닫으면 새로고침이
            // 닫기 전 화면 목록을 되살려 로그인 화면이 남는다.
            WidgetsBinding.instance.endOfFrame.then((_) {
              if (mounted) _close();
            });
          }
          // 아래에 화면이 없는 /login → app_router redirect가 /home으로 처리
        }
      });
    });

    return Scaffold(
      backgroundColor: _isBottomSheet ? Colors.transparent : null,
      body: SafeArea(
        // 가로 화면이나 큰 글자에서 넘치면 밀어서 본다.
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: IntrinsicHeight(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    children: [
                      const Spacer(flex: 2),

                      // ── 로고 영역 ─────────────────────────────────
                      const Icon(
                        Icons.local_car_wash,
                        size: 80,
                        color: AppTheme.primary,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        AppConstants.appName,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.primary,
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        !_isBottomSheet
                            ? '내 주변 셀프세차장을 한눈에'
                            : widget.sheetMessage ??
                                (appleLoginAvailable
                                    ? '카카오나 Apple 계정으로 로그인해 주세요'
                                    : '카카오 계정으로 로그인해 주세요'),
                        style: const TextStyle(color: AppTheme.textSecondary),
                      ),

                      const Spacer(flex: 2),

                      // ── 오류 메시지 ───────────────────────────────
                      if (authState is AsyncError)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Text(
                            isAppleLoginUnfinished(authState.error)
                                ? 'Apple 로그인을 마치지 못했어요.\n기기의 설정에서 Apple 계정에 '
                                    '로그인되어 있는지 확인해 주세요.'
                                : '로그인 중 오류가 발생했습니다.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: AppTheme.error),
                          ),
                        ),

                      // ── 카카오 로그인 ─────────────────────────────
                      _KakaoLoginButton(
                        isLoading: isLoading && !_usingApple,
                        onPressed: isLoading
                            ? null
                            : () {
                                _usingApple = false;
                                ref
                                    .read(authNotifierProvider.notifier)
                                    .signInWithKakao();
                              },
                      ),
                      if (appleLoginAvailable) ...[
                        const SizedBox(height: 12),
                        AppleLoginButton(
                          isLoading: isLoading && _usingApple,
                          onPressed: isLoading
                              ? null
                              : () {
                                  _usingApple = true;
                                  ref
                                      .read(authNotifierProvider.notifier)
                                      .signInWithApple();
                                },
                        ),
                      ],
                      const SizedBox(height: 16),

                      // ── 취소 / 비로그인 계속하기 ──────────────────
                      TextButton(
                        onPressed: () {
                          if (_isBottomSheet) {
                            _close();
                          } else {
                            context.go(AppRoutes.home);
                          }
                        },
                        child: Text(
                          _isBottomSheet ? '취소' : '로그인 없이 둘러보기',
                          style: const TextStyle(color: AppTheme.textSecondary),
                        ),
                      ),

                      const Spacer(),

                      // ── 약관 ─────────────────────────────────────
                      const LoginPolicyText(),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 바텀시트로 로그인 화면 표시
Future<void> showLoginBottomSheet(
  BuildContext context, {
  VoidCallback? onLoginSuccess,
  String? message,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) =>
        LoginScreen(onLoginSuccess: onLoginSuccess, sheetMessage: message),
  );
}

class _KakaoLoginButton extends StatelessWidget {
  const _KakaoLoginButton({
    required this.isLoading,
    required this.onPressed,
  });

  final bool isLoading;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFFEE500),
          foregroundColor: const Color(0xFF191919),
          elevation: 2,
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: isLoading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Color(0xFF191919),
                ),
              )
            : const Text('카카오 로그인'),
      ),
    );
  }
}

/// Apple이 제공하는 버튼(ios/Runner/AppleLogin.swift). 로고와 문구를 직접 그리지 않아
/// 늘 Apple의 버튼 지침에 맞는다. 모양만 쓰고 누르기와 읽어 주기는 여기서 처리한다.
class AppleLoginButton extends StatelessWidget {
  const AppleLoginButton({
    super.key,
    required this.isLoading,
    required this.onPressed,
  });

  final bool isLoading;
  final VoidCallback? onPressed;

  /// 카카오 버튼과 같은 모서리
  static const _radius = 12.0;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: 'Apple로 로그인',
      onTap: onPressed,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: SizedBox(
          width: double.infinity,
          height: 52,
          child: isLoading
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(_radius),
                  ),
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  ),
                )
              : const IgnorePointer(
                  child: UiKitView(
                    viewType: 'com.infowash.app/apple_button',
                    creationParams: _radius,
                    creationParamsCodec: StandardMessageCodec(),
                  ),
                ),
        ),
      ),
    );
  }
}
