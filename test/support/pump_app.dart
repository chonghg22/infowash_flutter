import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/core/theme/app_theme.dart';
import 'package:infowash/presentation/screens/home/home_map.dart';

import 'fake_backend.dart';
import 'fake_map.dart';

/// 실제 라우터로 앱을 띄우고 [location]으로 이동한다.
///
/// [base]는 뒤로 갈 화면. 지도는 [FakeMap]으로 바꿔 그린다.
Future<ProviderContainer> pumpApp(
  WidgetTester tester, {
  required String location,
  String base = AppRoutes.list,
  List<Override> overrides = const [],
  double textScale = 1,
  FakeMap? map,
}) async {
  // iOS의 Apple 로그인 버튼은 네이티브가 그린다.
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      SystemChannels.platform_views, (_) async => null);
  addTearDown(() => messenger.setMockMethodCallHandler(
      SystemChannels.platform_views, null));
  final container = ProviderContainer(overrides: [
    homeMapBuilderProvider.overrideWithValue((map ?? FakeMap()).build),
    ...overrides,
  ]);
  addTearDown(container.dispose);
  final GoRouter router = container.read(appRouterProvider);
  router.go(base);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      theme: AppTheme.lightTheme,
      routerConfig: router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
    ),
  ));
  await settle(tester);
  if (location != base) {
    router.push(location);
    await settle(tester);
  }
  return container;
}

/// 가짜 서버 응답(실제 비동기)과 화면 전환을 함께 진행시킨다.
/// 무한 로딩 표시가 있어도 끝나도록 pumpAndSettle은 쓰지 않는다.
Future<void> settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(FakeBackend.idle);
    await tester.pump(const Duration(milliseconds: 100));
  }
}
