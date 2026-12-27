import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../presentation/screens/account/account_delete_screen.dart';
import '../../presentation/screens/auth/login_screen.dart';
import '../../presentation/screens/block/blocked_users_screen.dart';
import '../../presentation/screens/detail/detail_screen.dart';
import '../../presentation/screens/favorite/favorite_screen.dart';
import '../../presentation/screens/home/home_screen.dart';
import '../../presentation/screens/list/list_screen.dart';
import '../../presentation/screens/report/report_screen.dart';
import '../../presentation/screens/review/review_screen.dart';
import '../../presentation/widgets/main_shell.dart';

// ── Route paths ───────────────────────────────────────────────────────────────
class AppRoutes {
  AppRoutes._();

  static const home = '/home';
  static const list = '/list';
  static const detail = '/detail/:id';
  static const login = '/login';
  static const favorite = '/favorite';
  static const report = '/report';
  static const blockedUsers = '/blocked';
  static const review = '/review/:id';
  static const accountDelete = '/account/delete';

  static String detailPath(String id) => '/detail/$id';
  static String reviewPath(String id) => '/review/$id';
}

// ── Auth 상태 변화 → GoRouter refresh ─────────────────────────────────────────
class _AuthChangeNotifier extends ChangeNotifier {
  _AuthChangeNotifier() {
    _sub = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedIn ||
          data.event == AuthChangeEvent.signedOut ||
          data.event == AuthChangeEvent.initialSession ||
          data.event == AuthChangeEvent.userUpdated) {
        notifyListeners();
      }
    }, onError: (Object _) {
      // 토큰 갱신·로그인 링크 실패. 세션이 끝난 경우는 signedOut 이벤트로 따로 온다.
    });
  }

  late final StreamSubscription<AuthState> _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

// ── Provider ──────────────────────────────────────────────────────────────────
final appRouterProvider = Provider<GoRouter>((ref) {
  final authNotifier = _AuthChangeNotifier();
  ref.onDispose(authNotifier.dispose);

  return GoRouter(
    initialLocation: AppRoutes.home,
    debugLogDiagnostics: kDebugMode,
    refreshListenable: authNotifier,

    redirect: (context, state) {
      // Riverpod StreamProvider 대신 currentUser 직접 체크 (동기, 즉시 반영)
      final user = Supabase.instance.client.auth.currentUser;
      final isLoggedIn = user != null;
      final path = state.matchedLocation;

      // /review/* 는 로그인 필요
      if (path.startsWith('/review') && !isLoggedIn) return AppRoutes.login;
      // 계정 삭제는 로그인 필요. 삭제 완료로 로그아웃되면 홈으로 보낸다.
      if (path == AppRoutes.accountDelete && !isLoggedIn) return AppRoutes.home;
      // 로그인 상태에서 /login 페이지 → 홈으로
      if (path == AppRoutes.login && isLoggedIn) return AppRoutes.home;
      return null;
    },

    routes: [
      // Login
      GoRoute(
        path: AppRoutes.login,
        builder: (context, state) => const LoginScreen(),
      ),

      // Detail (full-screen, no bottom nav)
      GoRoute(
        path: AppRoutes.detail,
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return DetailScreen(id: id);
        },
      ),

      // Review (full-screen, no bottom nav) — 로그인 필요
      // redirect는 상단 전역 redirect에서 처리
      GoRoute(
        path: AppRoutes.review,
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return ReviewScreen(carWashId: id);
        },
      ),

      // 계정 삭제 — 로그인 필요
      GoRoute(
        path: AppRoutes.accountDelete,
        builder: (context, state) => const AccountDeleteScreen(),
      ),

      // 차단한 작성자 — 로그인하지 않아도 쓴다
      GoRoute(
        path: AppRoutes.blockedUsers,
        builder: (context, state) => const BlockedUsersScreen(),
      ),

      // Report (full-screen, no bottom nav) — 로그인 필요
      // 상세 화면이 로그인을 확인하고 연다. redirect로 막으면 작성 중에 로그인이 풀렸을 때
      // 화면이 바뀌어 쓴 내용을 잃는다.
      GoRoute(
        path: AppRoutes.report,
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          final carWashId = extra?['carWashId'] as String?;
          return ReportScreen(carWashId: carWashId);
        },
      ),

      // Shell: screens with bottom navigation
      StatefulShellRoute(
        builder: (context, state, shell) => shell,
        navigatorContainerBuilder: (context, shell, tabs) =>
            MainShell(shownIndex: shell.currentIndex, tabs: tabs),
        branches: [
          StatefulShellBranch(routes: [
            GoRoute(
              path: AppRoutes.home,
              builder: (context, state) => const HomeScreen(),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: AppRoutes.list,
              builder: (context, state) =>
                  const CoveredBackScope(child: ListScreen()),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: AppRoutes.favorite,
              builder: (context, state) => const FavoriteScreen(),
            ),
          ]),
        ],
      ),
    ],

    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Text('페이지를 찾을 수 없습니다.\n${state.error}'),
      ),
    ),
  );
});
