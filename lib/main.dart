import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/analytics/analytics.dart';
import 'core/constants/app_constants.dart';
import 'core/network/timeout_client.dart';
import 'core/router/app_router.dart';
import 'core/router/system_back_scope.dart';
import 'core/theme/app_theme.dart';
import 'providers/location_provider.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ── Supabase 초기화 ────────────────────────────────────────────
  // Supabase 대시보드 → Authentication → URL Configuration
  // Redirect URLs에 아래 추가 필요:
  // io.supabase.infowash://login-callback
  // 카카오 로그인 콜백 딥링크는 supabase_flutter가 직접 받아 처리한다
  // (앱이 꺼져 있다가 링크로 켜진 경우 포함). 여기서 한 번 더 처리하면 같은 인증
  // 코드를 두 번 써서 하나가 실패하고, 그 예외로 앱이 시작되지 못한다.
  await Supabase.initialize(
    url: AppConstants.supabaseUrl,
    anonKey: AppConstants.supabaseAnonKey,
    httpClient: TimeoutClient(),
    authOptions: const FlutterAuthClientOptions(
      authFlowType: AuthFlowType.pkce,
    ),
  );

  // ── 사용 측정(Umami) — 실패해도 앱 시작에 영향 없음 ───────────
  await Analytics.init();

  // ── 첫 위치 (권한이 있을 때 지도를 준비하는 동안 미리 받는다) ─
  // 지도 화면이 쓰는 것과 같은 요청이다. 따로 요청하면 Google 위치 정확도 창이
  // 두 번 겹쳐 뜬다.
  final container = ProviderContainer();
  try {
    final permission = await Geolocator.checkPermission();
    if ((permission == LocationPermission.always ||
            permission == LocationPermission.whileInUse) &&
        // 꺼져 있을 때 요청하면 시스템 창이 먼저 뜬다. 안내는 지도 화면이 한다.
        await Geolocator.isLocationServiceEnabled()) {
      container.read(locationNotifierProvider);
    }
  } catch (_) {}

  // ── 네이버 지도 SDK 초기화 ─────────────────────────────────────
  await FlutterNaverMap().init(
    clientId: AppConstants.naverMapClientId,
    onAuthFailed: (e) => debugPrint('네이버맵 인증 실패: $e'),
  );

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const InfoWashApp(),
    ),
  );
}

class InfoWashApp extends ConsumerWidget {
  const InfoWashApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: AppConstants.appName,
      theme: AppTheme.lightTheme,
      routerConfig: router,
      builder: (context, child) =>
          SystemBackScope(router: router, child: child!),
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      locale: const Locale('ko', 'KR'),
      supportedLocales: const [
        Locale('ko', 'KR'),
        Locale('en', 'US'),
      ],
    );
  }
}
