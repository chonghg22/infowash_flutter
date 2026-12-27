import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

/// 브라우저 대신 쓰는 가짜. 주소를 열어 달라는 요청을 [open]까지 붙잡아 둔다.
class _Browser {
  _Browser() {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'launch') return true;
      final request = Completer<bool>();
      requests.add(request);
      return request.future;
    });
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
  }

  /// 로그인을 시작한 횟수와 같다.
  final List<Completer<bool>> requests = [];
}

void main() {
  void states(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  /// 다른 앱(브라우저)이 앞에 온 상황.
  void leave(WidgetTester tester) => states(tester, const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);

  Future<void> comeBack(WidgetTester tester) async {
    states(tester, const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await settle(tester, 4);
  }

  Future<_Browser> open(WidgetTester tester) async {
    await tester.runAsync(FakeBackend.start);
    final browser = _Browser();
    await pumpApp(tester, location: AppRoutes.home, base: AppRoutes.home);
    states(tester, const [AppLifecycleState.resumed]);
    return browser;
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip('로그인'));
    await settle(tester, 4);
  }

  Future<void> tapTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await settle(tester); // 떠난 화면의 로그인 창이 다 닫힐 때까지
  }

  final spinner = find.descendant(
    of: find.byType(LoginScreen),
    matching: find.byType(CircularProgressIndicator),
  );

  Future<void> logIn(WidgetTester tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .recoverSession(jsonEncode(FakeBackend.sessionJson())));
    // 브라우저에서 돌아온 링크로 로그인하면 이 이벤트가 온다.
    Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyAllSubscribers(AuthChangeEvent.signedIn);
    await settle(tester);
  }

  testWidgets('브라우저가 뜨기 전에 탭을 옮겨도, 돌아와 로그인 창을 열면 다시 누를 수 있다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(find.text('카카오 로그인'));
    await tester.pump();
    await tapTab(tester, '목록');
    expect(find.byType(LoginScreen, skipOffstage: false), findsNothing);
    leave(tester);
    browser.requests.single.complete(true);
    await tester.runAsync(FakeBackend.idle); // 돌아오기 전에 답이 온다
    await comeBack(tester);

    await tapTab(tester, '지도');
    await openSheet(tester);
    expect(spinner, findsNothing);
    await tester.tap(find.text('카카오 로그인'));
    await settle(tester, 2);
    expect(browser.requests, hasLength(2));
    browser.requests.last.complete(true);
    await settle(tester, 2);
  });

  testWidgets('브라우저를 여는 중에 로그인 창을 다시 열어도 로그인을 또 시작하지 못한다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(find.text('카카오 로그인'));
    await tester.pump();
    await tapTab(tester, '목록');
    await tapTab(tester, '지도');
    await openSheet(tester);
    expect(spinner, findsOneWidget);

    // 알림 창을 내렸다 올린 정도로는 풀리지 않는다.
    states(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await tester.pump();
    expect(spinner, findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(LoginScreen), matching: find.byType(ElevatedButton)));
    await tester.pump();
    expect(browser.requests, hasLength(1));

    leave(tester);
    browser.requests.single.complete(true);
    await comeBack(tester);
    expect(spinner, findsNothing);
  });

  testWidgets('브라우저를 열었다는 답이 앱에 돌아온 뒤에 와도 계속 돌지 않는다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(find.text('카카오 로그인'));
    await tester.pump();
    leave(tester);
    await comeBack(tester);
    browser.requests.single.complete(true);
    await settle(tester, 4);
    expect(spinner, findsNothing);
  });

  testWidgets('다시 연 로그인 창은 앞서 시작한 로그인이 끝나면 닫힌다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(find.text('카카오 로그인'));
    await tester.pump();
    await tapTab(tester, '목록');
    leave(tester);
    browser.requests.single.complete(true);
    await comeBack(tester);
    await tapTab(tester, '지도');
    await openSheet(tester);
    expect(find.byType(LoginScreen), findsOneWidget);

    await logIn(tester);
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.byTooltip('내 계정'), findsOneWidget);
    expect(browser.requests, hasLength(1));
  });

  testWidgets('로그인 창이 없을 때 로그인이 끝나도 지도에 로그인된 것으로 나온다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(find.text('카카오 로그인'));
    await tester.pump();
    await tapTab(tester, '목록');
    leave(tester);
    browser.requests.single.complete(true);
    await comeBack(tester);
    await logIn(tester);
    await tapTab(tester, '지도');
    expect(find.byTooltip('내 계정'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  const focusAwayAndBack = [
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ];
  final button = find.text('카카오 로그인');

  Future<void> tapLogin(WidgetTester tester) async {
    await tester.tap(button);
    await settle(tester, 2);
  }

  testWidgets('분할 화면에서 브라우저에 다녀온 뒤에 열었다는 답이 와도 계속 돌지 않는다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tapLogin(tester);
    states(tester, focusAwayAndBack);
    browser.requests.single.complete(true);
    await settle(tester, 2);
    // 브라우저가 이제 오는 중일 수 있어 잠깐은 풀지 않는다.
    expect(spinner, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(spinner, findsNothing);
    await tapLogin(tester);
    expect(browser.requests, hasLength(2));
  });

  testWidgets('알림 창을 내렸다 올린 뒤 브라우저가 뜨면 돌아올 때까지 풀리지 않는다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tapLogin(tester);
    states(tester, focusAwayAndBack);
    browser.requests.single.complete(true);
    await settle(tester, 2);
    expect(spinner, findsOneWidget);

    states(tester, const [AppLifecycleState.inactive]);
    await tester.pump(const Duration(seconds: 3));
    expect(spinner, findsOneWidget);
    expect(browser.requests, hasLength(1));

    states(tester, const [AppLifecycleState.resumed]);
    await settle(tester, 2);
    expect(spinner, findsNothing);
  });

  testWidgets('열었다는 답이 와도 브라우저가 앞에 오기 전에는 풀리지 않는다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tapLogin(tester);
    browser.requests.single.complete(true);
    await settle(tester, 2);
    expect(spinner, findsOneWidget);
    leave(tester);
    await comeBack(tester);
    expect(spinner, findsNothing);
  });

  testWidgets('브라우저를 열지 못하면 오류를 알리고 다시 누를 수 있다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tapLogin(tester);
    browser.requests.last.complete(false);
    await settle(tester, 3);
    expect(spinner, findsNothing);
    expect(find.textContaining('오류'), findsOneWidget);

    await tapLogin(tester);
    expect(browser.requests, hasLength(2));
    browser.requests.last.completeError(PlatformException(code: 'x'));
    await settle(tester, 3);
    await tapLogin(tester);
    expect(browser.requests, hasLength(3));
  });

  testWidgets('버튼을 한 프레임 안에 두 번 눌러도 로그인은 한 번만 시작한다', (tester) async {
    final browser = await open(tester);
    await openSheet(tester);
    await tester.tap(button);
    await tester.tap(button);
    await settle(tester, 2);
    expect(browser.requests, hasLength(1));
  });
}
