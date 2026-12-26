import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/submission_id.dart';
import 'umami_client.dart';

/// 앱 사용 이벤트 측정(셀프호스팅 Umami, `POST /api/send` 직접 호출).
///
/// 보내는 값은 이벤트 이름과 아래의 짧은 종류 문자열뿐이다.
/// 위치 좌표, 검색어, 세차장 ID·이름, 기기 ID, 광고 ID, 로그인 사용자 ID는 보내지 않는다.
/// 세션 식별자는 설치마다 새로 만든 무작위 값이다.
///
/// | 이벤트 | data |
/// | --- | --- |
/// | app_open | first(true/false) |
/// | location_permission | result(granted/denied/denied_forever/service_off), step(already/requested) |
/// | map_results | result(zero/some), first — 세션 첫 결과와, 0건↔1건 이상이 바뀔 때만 |
/// | location_guide | from(first/denied/denied_forever/service_off/unavailable/zero), choice(my_location/region/widen/nearest_list) |
/// | list_search | kind(text/city/district), result(zero/some/pending) |
/// | detail_view | - |
/// | directions_click | target(naver_app/kakao_app/kakao_web) |
/// | call_click | - |
///
/// 전송은 릴리스 빌드에서만 켠다. 디버그에서 확인하려면
/// `--dart-define=UMAMI_DEBUG=true` 를 준다. 실패해도 앱 동작에는 영향이 없다.
class Analytics {
  Analytics({UmamiClient? client}) : _client = client;

  /// 앱 전역 인스턴스. [init] 전에는 전송이 꺼진 상태.
  static Analytics instance = Analytics();

  static const host = String.fromEnvironment(
    'UMAMI_HOST',
    defaultValue: 'https://analytics.near-book.com',
  );

  /// Umami website ID(공개 값 — 웹 추적 스크립트에도 그대로 노출되는 식별자).
  static const websiteId = String.fromEnvironment(
    'UMAMI_WEBSITE_ID',
    defaultValue: '74968624-a847-4520-84c2-0a7556035e36',
  );

  static const _debugEnabled = bool.fromEnvironment('UMAMI_DEBUG');

  static const installIdKey = 'analytics_install_id';

  final UmamiClient? _client;
  String? _lastMapResult;
  String? _lastPermission;

  bool get isEnabled => _client?.isEnabled ?? false;

  /// 전역 인스턴스를 만들고 app_open 을 보낸다. 절대 throw 하지 않는다.
  static Future<void> init() async {
    try {
      if (!kReleaseMode && !_debugEnabled) {
        debugPrint('[Analytics] 디버그 빌드 → 전송 끔');
        return;
      }
      const config = UmamiConfig(host: host, websiteId: websiteId);
      if (!config.isEnabled) return;
      final prefs = await SharedPreferences.getInstance();
      final existing = prefs.getString(installIdKey);
      final hasInstallId = existing != null && existing.isNotEmpty;
      // 측정 도입 전 버전에서 업데이트한 사용자(즐겨찾기 등 다른 저장값이 있음)는
      // 첫 실행으로 세지 않는다.
      final firstOpen = !hasInstallId && prefs.getKeys().isEmpty;
      final sessionId = hasInstallId ? existing : randomId();
      if (!hasInstallId) await prefs.setString(installIdKey, sessionId);
      instance = Analytics(
        client: UmamiClient(
          config: config,
          sessionId: sessionId,
          userAgent: _userAgent(),
        ),
      );
      instance.appOpen(firstOpen: firstOpen);
    } catch (e) {
      debugPrint('[Analytics] init 실패(무시): ${e.runtimeType}');
    }
  }

  /// Umami 가 OS 를 구분할 정도만. 기기 모델·OS 버전은 넣지 않는다.
  static String _userAgent() {
    final os = Platform.isIOS
        ? 'iPhone; CPU iPhone OS like Mac OS X'
        : 'Linux; Android';
    return 'Mozilla/5.0 ($os) InfowashApp';
  }

  void appOpen({required bool firstOpen}) =>
      _track('app_open', {'first': firstOpen});

  /// 같은 결과가 한 세션에서 반복되면(위치 새로고침 등) 다시 보내지 않는다.
  void locationPermission(String result, {required String step}) {
    final key = '$result/$step';
    if (_lastPermission == key) return;
    _lastPermission = key;
    _track('location_permission', {'result': result, 'step': step});
  }

  /// 위치 안내 카드·지역 고르기에서 무엇을 골랐는지. 고른 지역 이름은 보내지 않는다.
  void locationGuide({required String from, required String choice}) =>
      _track('location_guide', {'from': from, 'choice': choice});

  /// 지도 주변 검색 결과. 카메라 이동마다 보내지 않도록 세션 첫 결과와
  /// 0건 ↔ 1건 이상이 바뀔 때만 보낸다.
  void mapResults(int count) {
    final result = count > 0 ? 'some' : 'zero';
    if (_lastMapResult == result) return;
    final first = _lastMapResult == null;
    _lastMapResult = result;
    _track('map_results', {'result': result, 'first': first});
  }

  /// 목록 검색·지역 필터. 검색어 자체는 보내지 않는다.
  /// [count]가 null이면 목록을 아직 불러오는 중(result=pending).
  void listSearch({required String kind, int? count}) => _track('list_search', {
    'kind': kind,
    'result': count == null ? 'pending' : (count > 0 ? 'some' : 'zero'),
  });

  void detailView() => _track('detail_view');

  /// naver_app·kakao_app: 그 앱으로 열림 / kakao_web: 지도 앱이 없어 웹으로 열림.
  void directionsClick(String target) =>
      _track('directions_click', {'target': target});

  void callClick() => _track('call_click');

  void _track(String name, [Map<String, Object>? data]) {
    try {
      _client?.track(name, data);
    } catch (_) {}
  }

  /// 설치마다 새로 만드는 무작위 UUID v4 (기기·계정과 무관).
  @visibleForTesting
  static String randomId([Random? random]) => randomUuid(random);
}
