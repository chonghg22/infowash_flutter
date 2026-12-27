import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/main.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/detail/detail_screen.dart';
import 'package:infowash/presentation/screens/favorite/favorite_screen.dart';
import 'package:infowash/presentation/screens/home/home_map.dart';
import 'package:infowash/presentation/screens/home/home_screen.dart';
import 'package:infowash/presentation/screens/list/list_screen.dart';
import 'package:infowash/presentation/widgets/region_sheet.dart';

import '../support/fake_backend.dart';
import '../support/fake_map.dart';
import '../support/pump_app.dart';

/// Android처럼 뒤로 가기를 넘긴다.
///
/// Android는 앱이 마지막으로 알린 값(`setFrameworkHandlesBack`)이 false이면 앱에
/// 묻지 않고 바로 나간다. `handlePopRoute`만 부르면 이 부분을 놓친다.
class _AndroidBack {
  _AndroidBack(this.tester) {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        appHandlesBack = call.arguments as bool;
      }
      if (call.method == 'SystemNavigator.pop') exited = true;
      return null;
    });
    addTearDown(
        () => m.setMockMethodCallHandler(SystemChannels.platform, null));
    // 앱이 떠 있어야 값을 알린다.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  final WidgetTester tester;
  bool appHandlesBack = false;
  bool exited = false;

  Future<void> press() async {
    if (appHandlesBack) {
      await tester.binding.handlePopRoute();
    } else {
      exited = true;
    }
    await settle(tester);
  }

  /// 화면 가장자리를 미는 뒤로 제스처(Android 14부터 앱이 과정을 받는다).
  Future<void> swipe() async {
    if (!appHandlesBack) {
      exited = true;
      return;
    }
    Future<void> send(String method, [Object? args]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
    Map<String, Object> at(double progress) => {
          'touchOffset': [5.0 + 200 * progress, 300.0],
          'progress': progress,
          'swipeEdge': 0,
        };
    await send('startBackGesture', at(0));
    await tester.pump();
    await send('updateBackGestureProgress', at(0.5));
    await tester.pump();
    await send('commitBackGesture');
    await settle(tester);
  }
}

void main() {
  late GoRouter router;

  Future<_AndroidBack> open(WidgetTester tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    backend.on(
        '/car_wash',
        (req) => jsonResponse([
              if (req.url.queryParameters['id'] != null) carWashRow('x'),
            ]));
    final back = _AndroidBack(tester);
    // 뒤로 가기 값을 바로잡는 곳이 앱 껍데기에 있으므로 실제 앱을 띄운다.
    final c = ProviderContainer(overrides: [
      homeMapBuilderProvider.overrideWithValue(FakeMap().build),
    ]);
    addTearDown(c.dispose);
    router = c.read(appRouterProvider);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const InfoWashApp(),
    ));
    await settle(tester);
    return back;
  }

  for (final (name, gesture) in [
    ('뒤로 버튼을 누르면', false),
    ('뒤로 제스처를 하면', true),
  ]) {
    testWidgets('검색창 → 목록 → 상세에서 $name 목록, 지도, 앱 나감 순서다', (tester) async {
      final back = await open(tester);
      Future<void> goBack() => gesture ? back.swipe() : back.press();
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      expect(back.appHandlesBack, isTrue);
      router.push('/detail/x');
      await settle(tester);
      expect(find.byType(DetailScreen), findsOneWidget);

      await goBack();
      expect(find.byType(DetailScreen), findsNothing);
      expect(find.byType(ListScreen), findsOneWidget);
      expect(back.appHandlesBack, isTrue);

      await goBack();
      expect(back.exited, isFalse);
      expect(find.byType(ListScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(back.appHandlesBack, isFalse);

      await goBack();
      expect(back.exited, isTrue);
    });
  }

  for (final (tab, screen) in [
    ('목록', ListScreen),
    ('즐겨찾기', FavoriteScreen),
  ]) {
    testWidgets('$tab 탭 → 상세에서 뒤로 가면 $tab, 앱 나감 순서다', (tester) async {
      final back = await open(tester);
      await tester.tap(find.text(tab).last);
      await settle(tester);
      expect(back.appHandlesBack, isFalse);
      router.push('/detail/x');
      await settle(tester);
      await back.press();
      expect(find.byType(screen), findsOneWidget);
      expect(back.exited, isFalse);
      await back.press();
      expect(back.exited, isTrue);
    });
  }

  for (final (name, gesture) in [('버튼', false), ('제스처', true)]) {
    testWidgets('검색창 목록 위에 뜬 창은 뒤로 $name(으)로 창만 닫힌다', (tester) async {
      final back = await open(tester);
      Future<void> goBack() => gesture ? back.swipe() : back.press();
      await tester.tap(find.text('세차장 검색'));
      await settle(tester);
      showRegionSheet(tester.element(find.byType(ListScreen)),
              title: '지역', body: '')
          .ignore();
      await settle(tester);
      expect(find.text('제주'), findsWidgets);
      await goBack();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(ListScreen), findsOneWidget);
      await goBack();
      expect(find.byType(ListScreen), findsNothing);
      expect(back.exited, isFalse);
    });
  }

  testWidgets('검색창 목록을 두고 다른 탭으로 가면 뒤로 가기는 앱을 나간다', (tester) async {
    final back = await open(tester);
    await tester.tap(find.text('세차장 검색'));
    await settle(tester);
    router.push('/detail/x');
    await settle(tester);
    await back.press();
    await tester.tap(find.text('즐겨찾기').last);
    await settle(tester);
    expect(back.appHandlesBack, isFalse);
  });

  testWidgets('지도 위 로그인 창은 뒤로 가기로 닫히고, 그다음은 앱을 나간다', (tester) async {
    final back = await open(tester);
    await tester.tap(find.byTooltip('로그인'));
    await settle(tester);
    expect(back.appHandlesBack, isTrue);
    await back.press();
    expect(find.byType(LoginScreen), findsNothing);
    expect(back.exited, isFalse);
    await back.press();
    expect(back.exited, isTrue);
  });
}
