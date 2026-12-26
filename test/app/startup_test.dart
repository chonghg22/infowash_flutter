import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';

/// 카카오 로그인을 취소하고 돌아온 링크로 앱이 새로 켜져도 화면이 떠야 한다.
void main() {
  testWidgets('실패한 로그인 링크로 시작해도 앱이 뜬다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final m = tester.binding.defaultBinaryMessenger;
    void mock(String name, Future<Object?> Function(MethodCall) h) {
      m.setMockMethodCallHandler(MethodChannel(name), h);
      addTearDown(() => m.setMockMethodCallHandler(MethodChannel(name), null));
    }

    mock(
      'com.llfbandit.app_links/messages',
      (call) async => call.method == 'getInitialLink'
          ? 'io.supabase.infowash://login-callback?error=access_denied'
              '&error_description=User+cancelled'
          : null,
    );
    mock('com.llfbandit.app_links/events', (_) async => null);
    mock('flutter.baseflow.com/geolocator', (call) async => 0);
    mock('flutter_naver_map_sdk', (_) async => null);

    await tester.runAsync(() async {
      app.main();
      // 앱이 뜨거나(성공) 5초가 지날 때까지(실패) 기다린다.
      for (var i = 0; i < 100; i++) {
        if (find.byType(app.InfoWashApp).evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    expect(find.byType(app.InfoWashApp), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}
