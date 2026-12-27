import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:infowash/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';

/// 위치를 두 곳에서 요청하면 Google 위치 정확도 창이 두 번 겹쳐 뜬다.
void main() {
  testWidgets('앱을 켤 때 위치 요청은 한 번만 한다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final m = tester.binding.defaultBinaryMessenger;
    void mock(String name, Future<Object?> Function(MethodCall) h) {
      m.setMockMethodCallHandler(MethodChannel(name), h);
      addTearDown(() => m.setMockMethodCallHandler(MethodChannel(name), null));
    }

    var requests = 0;
    mock('com.llfbandit.app_links/messages', (_) async => null);
    mock('com.llfbandit.app_links/events', (_) async => null);
    mock('flutter_naver_map_sdk', (_) async => null);
    mock('flutter.baseflow.com/geolocator', (call) async {
      if (call.method == 'getCurrentPosition') {
        requests++;
        return Completer<Object?>().future;
      }
      return switch (call.method) {
        'checkPermission' => 2,
        'isLocationServiceEnabled' => true,
        _ => null,
      };
    });

    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      final e = details.exception;
      if (e is PlatformException && e.code == 'unsupportedPlatform') return;
      onError?.call(details);
    };

    await tester.runAsync(() async {
      http.runWithClient(
        app.main,
        () => MockClient((_) => Completer<http.Response>().future),
      );
      for (var i = 0; i < 100; i++) {
        if (find.byType(app.InfoWashApp).evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(requests, 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 3));
    FlutterError.onError = onError;
  });
}
