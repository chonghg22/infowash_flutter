import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef BackendHandler = FutureOr<http.Response> Function(http.Request request);

/// 실제 서버 대신 쓰는 가짜 Supabase. 네트워크에 나가지 않는다.
///
/// 경로 끝(`/rest/v1/review` 등)마다 응답을 정해 두고, 받은 요청을 기록한다.
class FakeBackend {
  FakeBackend._();

  final Map<String, BackendHandler> _handlers = {};
  final List<http.Request> requests = [];

  static const userId = '11111111-1111-4111-8111-111111111111';

  /// [signedIn]이면 로그인된 세션이 저장된 상태로 시작한다. [providers]는 그 계정의 로그인 수단.
  static Future<FakeBackend> start({
    bool signedIn = false,
    bool deepLinks = false,
    Map<String, Object> prefs = const {},
    List<String> providers = const [],
  }) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(prefs);
    final backend = FakeBackend._();
    await Supabase.initialize(
      url: 'https://fake.invalid',
      anonKey: 'anon',
      debug: false,
      httpClient: MockClient(backend._handle),
      authOptions: FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: deepLinks,
        localStorage: signedIn
            ? _SessionStorage(jsonEncode(sessionJson(providers)))
            : const EmptyLocalStorage(),
      ),
    );
    addTearDown(() => Supabase.instance.dispose());
    // initialize가 기다리지 않고 돌리는 세션 복구가 끝나게 한다.
    await idle();
    return backend;
  }

  /// 앞서 보낸 요청의 응답이 모두 풀릴 때까지 기다린다.
  ///
  /// Supabase는 응답 JSON을 한 개의 isolate에서 순서대로 푼다. 정해진 시간을 기다리면
  /// 컴퓨터가 바쁠 때 실패하므로, 뒤에 요청을 하나 더 보내 그 차례가 오는 것으로 확인한다.
  /// 응답을 받아 다시 요청하는 흐름까지 끝나도록 몇 번 되풀이한다.
  static Future<void> idle() async {
    for (var i = 0; i < 4; i++) {
      await Supabase.instance.client.from(_idlePath).select();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
  }

  static const _idlePath = 'fake_backend_idle';

  static Map<String, dynamic> sessionJson([
    List<String> providers = const [],
  ]) {
    String part(Map<String, dynamic> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    final exp =
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000;
    return {
      'access_token': '${part({'alg': 'none'})}.${part({'exp': exp})}.sig',
      'refresh_token': 'refresh',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': userId,
        'app_metadata': <String, dynamic>{
          if (providers.isNotEmpty) ...{
            'provider': providers.first,
            'providers': providers,
          },
        },
        'user_metadata': <String, dynamic>{},
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
      },
    };
  }

  void on(String pathSuffix, BackendHandler handler) =>
      _handlers[pathSuffix] = handler;

  void json(String pathSuffix, Object? body, {int status = 200}) =>
      on(pathSuffix, (_) => jsonResponse(body, status: status));

  /// 네트워크 끊김.
  void offline(String pathSuffix) =>
      on(pathSuffix, (r) => throw http.ClientException('offline', r.url));

  Iterable<http.Request> to(String pathSuffix) =>
      requests.where((r) => r.url.path.endsWith(pathSuffix));

  Future<http.Response> _handle(http.Request request) async {
    if (request.url.path.endsWith(_idlePath)) {
      return http.Response('[]', 200, request: request);
    }
    requests.add(request);
    for (final e in _handlers.entries) {
      if (request.url.path.endsWith(e.key)) {
        final res = await e.value(request);
        // postgrest가 request를 참조하므로 붙여 준다.
        return http.Response.bytes(
          res.bodyBytes,
          res.statusCode,
          headers: res.headers,
          request: request,
        );
      }
    }
    if (request.url.path.contains('/storage/v1/object/')) {
      return http.Response('{"Key":"uploaded"}', 200, request: request);
    }
    return http.Response('[]', 200, request: request);
  }
}

http.Response jsonResponse(Object? body, {int status = 200}) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _SessionStorage extends LocalStorage {
  _SessionStorage(this._session);
  String? _session;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => _session != null;
  @override
  Future<String?> accessToken() async => _session;
  @override
  Future<void> removePersistedSession() async => _session = null;
  @override
  Future<void> persistSession(String s) async => _session = s;
}

/// Apple 인증 창(ios/Runner/AppleLogin.swift) 대신 쓰는 가짜. 받은 값을 [calls]에 남긴다.
class FakeApple {
  FakeApple(Future<Map<String, String>?> Function() answer) {
    const channel = MethodChannel('com.infowash.app/apple_login');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(Map<String, String>.from(call.arguments as Map));
      return answer();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  final List<Map<String, String>> calls = [];
}

/// url_launcher 채널을 가로채 열린 주소를 기록한다.
class FakeLauncher {
  FakeLauncher({
    this.canLaunch = true,
    this.launches = true,
    this.schemes,
  }) {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final url = (call.arguments as Map)['url'] as String;
      if (call.method == 'canLaunch') {
        return schemes?.contains(Uri.parse(url).scheme) ?? canLaunch;
      }
      launched.add(url);
      if (!launches) throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  final bool canLaunch;

  /// 값이 있으면 이 앱(주소 종류)만 설치된 것으로 본다.
  final Set<String>? schemes;
  final bool launches;
  final List<String> launched = [];
}

Map<String, dynamic> carWashRow(
  String id, {
  String name = '테스트 세차장',
  double lat = 37.5,
  double lng = 127.0,
  String address = '서울 강남구 1',
  String? roadAddress,
  String status = 'ACTIVE',
  String? mergedInto,
  String? phone,
}) =>
    {
      'id': id,
      'name': name,
      'address': address,
      'road_address': roadAddress,
      'lat': lat,
      'lng': lng,
      'phone': phone,
      'status': status,
      'merged_into': mergedInto,
    };
