import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:infowash/main.dart' as app;
import 'package:infowash/presentation/screens/home/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

    // 첫 화면이 지도인데 시험 환경에는 네이버 지도가 없다. 그 오류만 넘긴다.
    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      final e = details.exception;
      if (e is PlatformException && e.code == 'unsupportedPlatform') return;
      onError?.call(details);
    };
    addTearDown(() => FlutterError.onError = onError);

    await tester.runAsync(() async {
      // 앱이 만드는 HTTP 클라이언트를 응답하지 않는 것으로 바꾼다.
      http.runWithClient(
        app.main,
        () => MockClient((_) => Completer<http.Response>().future),
      );
      // 앱이 뜨거나(성공) 5초가 지날 때까지(실패) 기다린다.
      for (var i = 0; i < 100; i++) {
        if (find.byType(app.InfoWashApp).evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    expect(find.byType(app.InfoWashApp), findsOneWidget);
    // 고정 대기 없이 첫 화면이 바로 지도다.
    expect(find.byType(HomeScreen), findsOneWidget);

    // 앱의 서버 요청에 시간 제한이 걸려 있는지: 응답 없는 서버에 물어본다.
    Object? error;
    unawaited(() async {
      try {
        await Supabase.instance.client.from('x').select();
      } catch (e) {
        error = e;
      }
    }());
    await tester.pump(const Duration(seconds: 16));
    expect(error, isA<TimeoutException>());
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    FlutterError.onError = onError;
  });
}
