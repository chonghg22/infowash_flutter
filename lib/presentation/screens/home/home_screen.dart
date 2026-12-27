import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/car_wash.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/car_wash_provider.dart';
import '../../../providers/list_provider.dart';
import '../../../providers/location_guide_provider.dart';
import '../../../providers/location_provider.dart';
import '../../../core/router/app_router.dart';
import '../auth/login_screen.dart';
import '../../widgets/data_release_badge.dart';
import '../../widgets/guide_card.dart';
import '../../widgets/main_shell.dart' show TabVisibility;
import '../../widgets/policy_links.dart';
import '../../widgets/region_sheet.dart';
import 'home_map.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => HomeScreenState();
}

class HomeScreenState extends ConsumerState<HomeScreen> {
  static const _myLocationZoom = 14.0;

  /// 마커가 다 보이려면 좌표에서 화면 끝까지 필요한 여백
  static const _markerRoom = 40.0;

  /// 화면 폭에 반경 10km가 거의 다 들어오는 줌
  static const _wideZoom = 10.2;
  static const _wideRadiusM = 10000;

  /// 상단 검색창: 위 여백, 높이, 아래 카드와의 최소 간격
  static const _searchBarTop = 12.0;
  static const _searchBarHeight = 48.0;
  static const _searchBarGap = 8.0;

  /// 카드 위 줄(세차장 수, 현재 위치 버튼)의 높이
  static const _aboveCardHeight = 48.0;

  /// 이보다 낮은 화면(옆으로 돌린 휴대폰)에서만 그 줄을 숨길 수 있다. Android가 낮은
  /// 화면으로 나누는 기준이다.
  static const _compactHeight = 480.0;

  NaverMapController? _mapController;
  CarWash? _selectedCarWash;

  /// 손으로 지도를 옮겼는지. 옮긴 뒤에는 늦게 온 위치로 화면을 끌고 가지 않는다.
  bool _userMovedMap = false;

  /// 마지막으로 카메라를 맞춘 내 위치
  Position? _centeredOn;

  /// 내 위치로 지도를 옮긴 뒤, 세차장이 화면에 보이는지 아직 확인하지 않았다.
  bool _fitPending = false;

  /// 지금 지도에 그려 둔 세차장
  Set<CarWash> _drawn = const {};

  /// 이 화면 안에서만 쓰는 안내 띠. 앱 전체 것을 쓰면 상세 화면까지 따라가
  /// 아래쪽 버튼을 가린다.
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  /// '재시도'를 눌렀으면 또 실패했을 때도 알린다.
  bool _retrying = false;

  /// '넓히기'로 줄여 놓은 지도. 뒤늦게 온 정확한 위치가 다시 확대하지 않게 한다.
  bool _widened = false;

  /// 지도 탭이 보이는지. 다른 탭에 있는 동안에도 이 화면은 살아 있으므로, 숨어 있을
  /// 때 온 위치와 오류는 [_onShown]에서 처리한다.
  bool _visible = true;

  /// 이미 알린 위치 오류
  Object? _shownLocationError;

  /// GPS가 늦어 위치를 찾지 못했다는 카드
  bool _showGpsCard = false;

  /// 0곳 카드를 닫았는지. 세차장이 다시 나오면 되돌린다.
  bool _zeroCardClosed = false;

  /// 위치·지역 창이 이미 떠 있는지
  bool _sheetOpen = false;

  /// 휴대폰 설정으로 보낸 이유. 돌아오면 위치를 다시 확인한다.
  LocationProblem? _sentToSettingsFor;

  /// 설정에서 돌아와 확인하는 중. 아직 꺼져 있어도 같은 창을 또 띄우지 않는다.
  bool _recheckingQuietly = false;

  /// 지도가 처음 그려지기 전의 검은 화면을 가리는 밝은 바탕. 지도 그림이 끝내
  /// 오지 않아도(오프라인, 인증 실패) [_coverTimer]가 걷는다.
  bool _mapCovered = true;
  Timer? _coverTimer;

  /// 지금 떠 있는 검색 실패 띠. 닫히면 지도에 '다시 시도' 표시를 남긴다.
  Object? _failureStrip;

  Timer? _debounceTimer;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onReturnFromSettings);
    _uncoverMapAfter(const Duration(seconds: 5));
    // 위치는 이 화면이 뜨기 전부터 찾는다. 그사이 난 오류도 알린다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_visible) return;
      final location = ref.read(locationNotifierProvider);
      if (location.isLoading ||
          !location.hasError ||
          !_isNewLocationError(location.error)) {
        return;
      }
      _showLocationProblem(LocationFailure.of(location.error));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TabVisibility.of(context);
    if (visible == _visible) return;
    _visible = visible;
    // 띠를 닫거나 검색을 고치는 일은 화면을 그리는 중에 할 수 없다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || visible != _visible) return;
      visible ? _onShown() : _onHidden();
    });
  }

  /// 다른 탭으로 갔다. 지도 위에 열어 둔 것(검색창으로 연 목록, 로그인 창)과 이미 본
  /// 실패 안내는 돌아왔을 때 남아 있지 않게 한다.
  void _onHidden() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    _messenger.currentState?.removeCurrentSnackBar();
    if (_showGpsCard) setState(() => _showGpsCard = false);
  }

  /// 지도 탭으로 돌아왔다. 숨어 있는 동안 미룬 일을 한다.
  void _onShown() {
    if (_mapCovered) _uncoverMapAfter(const Duration(seconds: 2));
    final location = ref.read(locationNotifierProvider);
    if (!location.isLoading) {
      if (location.hasError &&
          LocationFailure.of(location.error) == LocationProblem.unavailable &&
          _isNewLocationError(location.error)) {
        setState(() => _showGpsCard = true);
      }
      _followLocation(location);
    }
    unawaited(_fitNearest());
    final nearby = ref.read(mapNearbyCarWashesProvider);
    if (nearby.hasError && !nearby.isLoading) {
      ref.invalidate(mapNearbyCarWashesProvider);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _debounceTimer?.cancel();
    _coverTimer?.cancel();
    _mapController?.dispose();
    super.dispose();
  }

  /// [drawn]이 아니면 그림을 기다리는 한도다. 숨어 있는 동안에는 걷지 않고
  /// 돌아왔을 때 다시 잰다.
  void _uncoverMapAfter(Duration delay, {bool drawn = false}) {
    if (!_mapCovered) return;
    _coverTimer?.cancel();
    _coverTimer = Timer(delay, () {
      if (mounted && (drawn || _visible)) setState(() => _mapCovered = false);
    });
  }

  /// 아직 알리지 않은 위치 오류인지. 확인한 오류는 알린 것으로 적어 둔다.
  bool _isNewLocationError(Object? error) {
    if (identical(_shownLocationError, error)) return false;
    _shownLocationError = error;
    return true;
  }

  // ── 줌 레벨 → 검색 반경(km) ────────────────────────────────────────────────
  double _radiusFromZoom(double zoom) {
    if (zoom >= 15) return 1.0;
    if (zoom >= 13) return 3.0;
    if (zoom >= 11) return 5.0;
    return 10.0;
  }

  // ── 마커 갱신 ──────────────────────────────────────────────────────────────
  void _updateMarkers(List<CarWash> carWashes) {
    final controller = _mapController;
    if (controller == null) return;

    // 거리는 지도 중심에 따라 매번 달라지므로 빼고 비교한다.
    final next = {for (final cw in carWashes) cw.copyWith(distanceM: null)};
    if (setEquals(next, _drawn)) return;
    _drawn = next;

    controller.clearOverlays();
    final markers = carWashes.map((cw) {
      final marker = NMarker(
        id: cw.id,
        position: NLatLng(cw.lat, cw.lng),
        caption: NOverlayCaption(
          text: cw.name,
          textSize: 12,
          color: AppTheme.textPrimary,
          haloColor: Colors.white,
        ),
      );
      marker.setOnTapListener((_) => selectCarWash(cw));
      return marker;
    }).toSet();

    controller.addOverlayAll(markers);
  }

  /// 마커를 눌러 카드를 띄운다. (마커 누름은 네이티브 지도에서 오므로 테스트에서 직접 부른다)
  @visibleForTesting
  void selectCarWash(CarWash carWash) {
    if (mounted) setState(() => _selectedCarWash = carWash);
  }

  // ── 현재 위치로 카메라 이동 ────────────────────────────────────────────────
  void _moveToCurrentPosition() {
    if (!_visible) return;
    final position = ref.read(locationNotifierProvider).valueOrNull;
    final controller = _mapController;
    if (position == null || controller == null) return;
    if (_userMovedMap) return;
    if (_widened) {
      // 넓혀서 찾은 범위 안이면 그대로 둔다. 오래된 위치로 시작해 지금 위치가
      // 그 밖이면 엉뚱한 곳을 보고 있는 것이므로 다시 맞춘다.
      final searched = ref.read(mapSearchParamsProvider);
      if (searched == null ||
          Geolocator.distanceBetween(searched.lat, searched.lng,
                  position.latitude, position.longitude) <
              _wideRadiusM) {
        return;
      }
      _widened = false;
      _zeroCardClosed = false;
    }

    // 처음에는 마지막으로 알려진 위치가 오고 정확한 위치가 뒤따른다.
    // 거의 같은 자리면 다시 움직이지 않는다.
    final last = _centeredOn;
    if (last != null &&
        Geolocator.distanceBetween(last.latitude, last.longitude,
                position.latitude, position.longitude) <
            100) {
      return;
    }
    _centeredOn = position;
    _fitPending = true;
    controller.updateCamera(
      NCameraUpdate.scrollAndZoomTo(
        target: NLatLng(position.latitude, position.longitude),
        zoom: _myLocationZoom,
      ),
    );
  }

  /// 내 위치로 옮긴 직후 한 번만: 반경 안에 세차장이 있는데 화면에 하나도 안 보이면
  /// 가장 가까운 곳이 보일 만큼 지도를 줄인다.
  Future<void> _fitNearest() async {
    final controller = _mapController;
    final me = _centeredOn;
    if (!_fitPending || !_visible || _userMovedMap) return;
    if (controller == null || me == null) return;

    // 내 위치 주변을 다 찾은 뒤에 판단한다.
    final params = ref.read(mapSearchParamsProvider);
    final nearby = ref.read(mapNearbyCarWashesProvider);
    final found = nearby.valueOrNull;
    if (params == null || nearby.isLoading || nearby.hasError) return;
    if (found == null || !_isNear(me, params.lat, params.lng)) return;
    if (params.radiusKm != _radiusFromZoom(_myLocationZoom)) return;

    final camera = await controller.getCameraPosition();
    if (!mounted || !_fitPending || !_visible || _userMovedMap) return;
    final target = camera.target;
    // 아직 옮겨 가는 중이면 멈춘 뒤에 다시 온다.
    if (!_isNear(me, target.latitude, target.longitude) ||
        (camera.zoom - _myLocationZoom).abs() > 0.1) {
      return;
    }
    _fitPending = false;
    if (found.isEmpty || _selectedCarWash != null) return;

    // 검색창 아래부터 화면 끝까지를 보이는 곳으로 친다. 마커는 좌표 위로 솟고
    // 이름은 아래에 붙으므로 그만큼 안쪽이어야 보인다.
    final size = context.size!;
    final safe = MediaQuery.paddingOf(context);
    double room(double half, double taken) =>
        math.max(24, half - taken - _markerRoom);
    final left = room(size.width / 2, safe.left);
    final right = room(size.width / 2, safe.right);
    final up = room(
        size.height / 2, safe.top + _searchBarTop + _searchBarHeight);
    final down = room(size.height / 2, 0);

    final metersPerDp = controller.getMeterPerDpAtLatitude(
        latitude: target.latitude, zoom: camera.zoom);
    final shrink = math.cos(target.latitude * math.pi / 180);
    var nearest = double.infinity;
    var needed = 1.0; // 가장 가까운 곳을 담으려면 줄여야 하는 배수
    for (final cw in found) {
      final east = (cw.lng - target.longitude) * 111320 * shrink / metersPerDp;
      final north = (cw.lat - target.latitude) * 110574 / metersPerDp;
      final times = math.max(
        east < 0 ? -east / left : east / right,
        north < 0 ? -north / down : north / up,
      );
      if (times <= 1) return;
      final distance = east * east + north * north;
      if (distance < nearest) {
        nearest = distance;
        needed = times;
      }
    }
    await controller.updateCamera(
      NCameraUpdate.scrollAndZoomTo(
        target: target,
        zoom: camera.zoom - math.log(needed) / math.ln2,
      ),
    );
  }

  bool _isNear(Position me, double lat, double lng) =>
      Geolocator.distanceBetween(me.latitude, me.longitude, lat, lng) < 100;

  /// 현재 위치 버튼: 지도를 옮겨 둔 상태여도 내 위치로 돌아온다.
  Future<void> _goToMyLocation({bool ask = true}) async {
    _userMovedMap = false;
    _widened = false;
    _centeredOn = null;
    setState(() {
      _showGpsCard = false;
      _zeroCardClosed = false;
    });
    if (ask) unawaited(ref.read(locationGuideProvider.notifier).markDone());
    await ref.read(locationNotifierProvider.notifier).refresh(ask: ask);
    if (mounted) _moveToCurrentPosition();
  }

  Future<void> _onReturnFromSettings() async {
    final reason = _sentToSettingsFor;
    if (reason == null) return;
    _sentToSettingsFor = null;
    // 휴대폰 위치를 켜고 왔으면 하던 대로 권한까지 묻는다. 켜지 않았거나 앱 권한
    // 설정에서 돌아왔으면 다시 묻지 않는다.
    final ask = reason == LocationProblem.serviceOff &&
        await Geolocator.isLocationServiceEnabled().catchError((_) => false);
    if (!mounted) return;
    _recheckingQuietly = !ask;
    try {
      await _goToMyLocation(ask: ask);
    } finally {
      _recheckingQuietly = false;
    }
  }

  // ── 카메라 이동 완료 → debounce 후 재검색 ─────────────────────────────────
  void _onCameraIdle() {
    final controller = _mapController;
    if (controller == null) return;

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      final cameraPos = await controller.getCameraPosition();
      if (!mounted) return;
      final target = cameraPos.target;
      final radius = _radiusFromZoom(cameraPos.zoom);

      ref.read(mapSearchParamsProvider.notifier).state = (
        lat: target.latitude,
        lng: target.longitude,
        radiusKm: radius,
      );
      // 결과가 그대로면 새 소식이 오지 않으므로 여기서도 확인한다.
      unawaited(_fitNearest());
    });
  }

  // ── 검색 파라미터 초기화 (현재 위치 기준) ──────────────────────────────────
  void _initSearchParams(Position position) {
    if (ref.read(mapSearchParamsProvider) != null) return;
    ref.read(mapSearchParamsProvider.notifier).state = (
      lat: position.latitude,
      lng: position.longitude,
      // 곧 내 위치로 확대되므로 그 반경으로 찾는다(넓게 찾았다가 줄지 않게).
      radiusKm: _radiusFromZoom(_myLocationZoom),
    );
  }

  /// 위치를 알면 그곳으로 가고, 모르면 지금 보이는 곳을 찾는다.
  void _followLocation(AsyncValue<Position?> location) {
    final position = location.hasError ? null : location.valueOrNull;
    if (position == null) {
      _searchHereIfIdle();
      return;
    }
    _moveToCurrentPosition();
    _initSearchParams(position);
  }

  /// 위치를 얻지 못했고 아직 검색한 적이 없으면 지금 보이는 곳을 검색한다.
  void _searchHereIfIdle() {
    if (ref.read(mapSearchParamsProvider) == null) _onCameraIdle();
  }

  // ── 위치를 얻지 못했을 때 안내 ─────────────────────────────────────────────
  void _showLocationProblem(LocationProblem problem) {
    if (!mounted) return;
    // 권한도 서비스도 정상인데 GPS가 늦은 경우: 창으로 막지 않고 카드로 알린다.
    if (problem == LocationProblem.unavailable) {
      setState(() => _showGpsCard = true);
      return;
    }
    if (_recheckingQuietly) return;

    void openSettings(Future<bool> Function() open) {
      _sentToSettingsFor = problem;
      open().ignore();
    }

    switch (problem) {
      case LocationProblem.serviceOff:
        _openRegions(
          from: 'service_off',
          title: '휴대폰 위치가 꺼져 있어요',
          body: '지역을 고르거나 휴대폰 위치를 켜 주세요.',
          locationLabel: '휴대폰 위치 켜기',
          onLocation: () => openSettings(Geolocator.openLocationSettings),
        );
      case LocationProblem.deniedForever:
        _openRegions(
          from: 'denied_forever',
          title: '위치 없이도 찾을 수 있어요',
          body: '지역을 고르거나 설정에서 위치 권한을 켜 주세요.',
          locationLabel: '설정에서 위치 켜기',
          onLocation: () => openSettings(Geolocator.openAppSettings),
        );
      case LocationProblem.denied || LocationProblem.unavailable:
        _openRegions(
          from: 'denied',
          title: '위치 없이도 찾을 수 있어요',
          locationLabel: '위치 켜기',
          onLocation: _goToMyLocation,
        );
    }
  }

  // ── 지역 고르기 → 그 지역 목록 ─────────────────────────────────────────────
  Future<void> _openRegions({
    required String from,
    String title = '어느 지역에서 찾을까요?',
    String body = '지역을 고르면 그곳 목록을 보여 드려요.',
    String? locationLabel,
    VoidCallback? onLocation,
  }) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    final RegionChoice? choice;
    try {
      choice = await showRegionSheet(
        context,
        title: title,
        body: body,
        locationLabel: locationLabel,
      );
    } finally {
      _sheetOpen = false;
    }
    if (!mounted || choice == null) return;
    final city = choice.city;
    if (city == null) {
      Analytics.instance.locationGuide(from: from, choice: 'my_location');
      onLocation?.call();
      return;
    }
    Analytics.instance.locationGuide(from: from, choice: 'region');
    unawaited(ref.read(locationGuideProvider.notifier).markDone());
    ref.read(listFilterStateProvider.notifier).state =
        ListFilterState(selectedCity: city);
    context.go(AppRoutes.list);
  }

  // ── 0곳일 때 ───────────────────────────────────────────────────────────────
  Future<void> _widen() async {
    Analytics.instance.locationGuide(from: 'zero', choice: 'widen');
    final controller = _mapController;
    if (controller == null) return;
    _widened = true;
    _fitPending = false;
    final camera = await controller.getCameraPosition();
    if (!mounted) return;
    await controller.updateCamera(
      NCameraUpdate.scrollAndZoomTo(target: camera.target, zoom: _wideZoom),
    );
  }

  void _retrySearch() {
    _retrying = true;
    ref.invalidate(mapNearbyCarWashesProvider);
  }

  void _showNearestList() {
    Analytics.instance.locationGuide(from: 'zero', choice: 'nearest_list');
    ref.read(listFilterStateProvider.notifier).state = const ListFilterState();
    context.go(AppRoutes.list);
  }

  /// 지금 지도에 띄울 안내. 한 번에 하나만 보여 준다.
  Widget? _buildGuideCard({
    required bool askFirst,
    required bool atMyLocation,
    required Position? here,
    required MapSearchParams? params,
    required AsyncValue<List<CarWash>> nearby,
  }) {
    if (_selectedCarWash != null) return null;
    if (askFirst) {
      return GuideCard(
        title: '어디에서 세차장을 찾을까요?',
        body: '위치를 켜면 내 주변부터 보여 드려요.\n켜지 않아도 지역을 골라 찾을 수 있어요.',
        primaryLabel: '내 위치로 찾기',
        primaryIcon: Icons.my_location,
        onPrimary: () {
          Analytics.instance.locationGuide(from: 'first', choice: 'my_location');
          _goToMyLocation();
        },
        secondaryLabel: '지역 고르기',
        onSecondary: () => _openRegions(from: 'first'),
      );
    }
    if (_showGpsCard) {
      return GuideCard(
        title: '현재 위치를 찾지 못했어요',
        body: '건물 안에서는 늦을 수 있어요.',
        primaryLabel: '다시 찾기',
        primaryIcon: Icons.my_location,
        onPrimary: () {
          Analytics.instance
              .locationGuide(from: 'unavailable', choice: 'my_location');
          _goToMyLocation();
        },
        secondaryLabel: '지역 고르기',
        onSecondary: () => _openRegions(from: 'unavailable'),
        onClose: () => setState(() => _showGpsCard = false),
      );
    }

    // 다 찾은 뒤에 정말 0곳일 때만 말한다. 불러오는 중이거나 실패했으면 말하지 않는다.
    final isZero = params != null &&
        !nearby.isLoading &&
        !nearby.hasError &&
        (nearby.valueOrNull?.isEmpty ?? false);
    // 내 위치를 막 알게 돼 지도가 옮겨 가는 중이면 앞 자리의 결과다.
    final moving =
        here != null && !atMyLocation && !_userMovedMap && !_widened;
    if (!isZero || moving || _zeroCardClosed) return null;

    final range =
        '${atMyLocation ? '' : '지도 중심 '}${params.radiusKm.toInt()}km 안에';
    void close() => setState(() => _zeroCardClosed = true);
    void regions() => _openRegions(from: 'zero');
    if (params.radiusKm < 10) {
      return GuideCard(
        title: '$range 세차장이 없어요',
        body: '조금 더 넓은 범위에서 찾아볼까요?',
        primaryLabel: '10km까지 넓히기',
        primaryIcon: Icons.zoom_out_map,
        onPrimary: _widen,
        secondaryLabel: '지역 고르기',
        onSecondary: regions,
        onClose: close,
      );
    }
    // 위치를 모르면 목록도 가까운 순이 아니므로 지역만 고르게 한다.
    if (here == null) {
      return GuideCard(
        title: '$range 세차장이 없어요',
        body: '지역을 고르면 그곳 목록을 보여 드려요.',
        primaryLabel: '지역 고르기',
        primaryIcon: Icons.map_outlined,
        onPrimary: regions,
        onClose: close,
      );
    }
    return GuideCard(
      title: '$range 세차장이 없어요',
      body: '내 위치에서 가까운 곳부터 볼 수 있어요.',
      primaryLabel: '가까운 순으로 보기',
      primaryIcon: Icons.sort,
      onPrimary: _showNearestList,
      secondaryLabel: '지역 고르기',
      onSecondary: regions,
      onClose: close,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 로그인 시 프로필 자동 생성 감지
    ref.watch(profileInitProvider);

    // 위치 상태 감지
    ref.listen(locationNotifierProvider, (prev, next) {
      if (next.isLoading || !_visible) return;
      if (next.hasError) {
        _isNewLocationError(next.error);
        _showLocationProblem(LocationFailure.of(next.error));
      } else if (_showGpsCard) {
        // 카드를 띄운 뒤 늦게 위치를 찾았다.
        setState(() => _showGpsCard = false);
      }
      _followLocation(next);
    });

    // 검색 결과로 마커 갱신 + 에러 스낵바
    ref.listen(mapNearbyCarWashesProvider, (prev, next) {
      next.whenData(_updateMarkers);
      if (next.isLoading) return;
      unawaited(_fitNearest());
      if (_zeroCardClosed && (next.valueOrNull?.isNotEmpty ?? false)) {
        setState(() => _zeroCardClosed = false);
      }
      final notify = _visible &&
          next.hasError &&
          (_retrying || !(prev?.hasError ?? false));
      _retrying = false;
      if (!next.hasError) _messenger.currentState?.clearSnackBars();
      if (notify) {
        _messenger.currentState?.clearSnackBars();
        final strip = _messenger.currentState?.showSnackBar(
          SnackBar(
            // 버튼이 있으면 기본값이 '닫을 때까지 유지'다.
            persist: false,
            content: const Text('주변 세차장을 불러오지 못했어요'),
            action: SnackBarAction(
              label: '재시도',
              onPressed: _retrySearch,
            ),
          ),
        );
        setState(() => _failureStrip = strip);
        strip?.closed.whenComplete(() {
          if (mounted && identical(_failureStrip, strip)) {
            setState(() => _failureStrip = null);
          }
        });
      }
    });

    final nearbyAsync = ref.watch(mapNearbyCarWashesProvider);
    final location = ref.watch(locationNotifierProvider);
    final isSearching = nearbyAsync.isLoading || location.isLoading;
    final selectedCarWash = _selectedCarWash;
    final here = location.valueOrNull;
    final params = ref.watch(mapSearchParamsProvider);
    final guideDone = ref.watch(locationGuideProvider).valueOrNull;
    // 위치를 허용한 적도, 안내에서 고른 적도 없는 사람에게만 먼저 묻는다.
    final askFirst = guideDone == false &&
        !location.isLoading &&
        !location.hasError &&
        here == null;
    final atMyLocation = here != null &&
        params != null &&
        Geolocator.distanceBetween(here.latitude, here.longitude, params.lat,
                params.lng) <
            1000;
    final guideCard = _buildGuideCard(
      askFirst: askFirst,
      atMyLocation: atMyLocation,
      here: here,
      params: params,
      nearby: nearbyAsync,
    );
    final cardHeight =
        _MiniCarWashCard.heightOf(MediaQuery.of(context));
    // 카드 아래로 네이버 로고가 보이게 띄운다.
    final bottomOffset = selectedCarWash != null
        ? math.max(250.0, cardHeight + 16)
        : guideCard != null
            ? 40.0
            : 100.0;

    final safe = MediaQuery.paddingOf(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final searchBarBottom = safe.top + _searchBarTop + _searchBarHeight;
    double roomBelowSearch(BoxConstraints box) =>
        box.maxHeight - searchBarBottom - _searchBarGap;

    final scaffold = Scaffold(
      body: Stack(
        children: [
          // ── 네이버 지도 ────────────────────────────────────────────────────
          ref.watch(homeMapBuilderProvider)(
            options: const NaverMapViewOptions(
              initialCameraPosition: NCameraPosition(
                target: NLatLng(
                  AppConstants.defaultLatitude,
                  AppConstants.defaultLongitude,
                ),
                zoom: AppConstants.defaultZoomLevel,
              ),
              locationButtonEnable: false,
              consumeSymbolTapEvents: false,
            ),
            // 지도 그림이 다 나온 뒤다. 그 그림이 화면에 올라올 틈만 더 준다.
            onMapLoaded: () =>
                _uncoverMapAfter(const Duration(milliseconds: 100), drawn: true),
            onMapReady: (controller) {
              // onMapReady는 지도 객체가 생겼다는 뜻일 뿐 아직 그리기 전이라 검다.
              // 걷는 것은 onMapLoaded가 하고, 이것은 그림이 오지 않을 때의 한도다.
              _uncoverMapAfter(const Duration(seconds: 2));
              _mapController = controller;
              _drawn = const {};
              _moveToCurrentPosition();
              // 이미 위치가 있으면 즉시 초기 검색 파라미터 설정
              final location = ref.read(locationNotifierProvider);
              final pos = location.valueOrNull;
              if (pos != null) {
                _initSearchParams(pos);
              } else if (!location.isLoading) {
                _searchHereIfIdle();
              }
              nearbyAsync.whenData(_updateMarkers);
            },
            onCameraChange: (reason, _) {
              if (reason == NCameraUpdateReason.gesture) {
                _userMovedMap = true;
                _fitPending = false;
              }
            },
            onCameraIdle: _onCameraIdle,
            onMapTapped: () {
              if (_selectedCarWash != null) {
                setState(() => _selectedCarWash = null);
              }
            },
          ),

          if (_mapCovered)
            const Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  key: ValueKey('map_cover'),
                  color: Color(0xFFE9EDF0),
                ),
              ),
            ),

          // ── 상단 검색바 + 로그인 아이콘 ───────────────────────────────────
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, _searchBarTop, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      child: GestureDetector(
                        onTap: () => context.push('/list'),
                        child: Container(
                          height: _searchBarHeight,
                          padding:
                              const EdgeInsets.symmetric(horizontal: 16),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withAlpha(25),
                                blurRadius: 10,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.search,
                                  color: AppTheme.primary, size: 20),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '세차장 검색',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _AuthButton(),
                ],
              ),
            ),
          ),

          // ── 검색 중 LinearProgressIndicator ────────────────────────────────
          if (isSearching)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                minHeight: 3,
                backgroundColor: Colors.transparent,
                color: AppTheme.primary,
              ),
            ),

          // ── 하단: 세차장 수 · 현재 위치 버튼 · 안내 카드 ────────────────────
          // 옆으로 돌리면 내비게이션 막대와 카메라 구멍이 좌우에 온다.
          Positioned(
            left: 16 + safe.left,
            right: 16 + safe.right,
            top: 0,
            bottom: bottomOffset,
            child: CustomMultiChildLayout(
              delegate: _BottomLayout(
                top: searchBarBottom + _searchBarGap,
                maxCardHeight: screenHeight * 0.55,
                fitAbove: screenHeight < _compactHeight &&
                    (guideCard != null || selectedCarWash != null),
              ),
              children: [
                LayoutId(
                  id: _BottomSlot.above,
                  child: LayoutBuilder(builder: (context, box) {
                    // 자리가 모자라면 카드를 다 보여 주는 것이 먼저다.
                    if (box.maxHeight < _aboveCardHeight) {
                      return const SizedBox.shrink();
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            // 위치를 정하기 전의 결과는 기본 자리(서울시청) 주변이라
                            // 내 주변으로 오해하지 않게 숨긴다.
                            child: askFirst
                                ? const SizedBox.shrink()
                                : location.isLoading
                                    ? const _LocatingBadge()
                                    : nearbyAsync.when(
                                        data: (list) => list.isEmpty || params == null
                                            ? const SizedBox.shrink()
                                            : _CountBadge(
                                                count: list.length,
                                                radiusKm: params.radiusKm.toInt(),
                                                atMyLocation: atMyLocation,
                                              ),
                                        loading: () => const _Searching(),
                                        error: (_, __) => nearbyAsync.isLoading
                                            ? const _Searching()
                                            : _failureStrip != null
                                                ? const SizedBox.shrink()
                                                : _RetryBadge(onTap: _retrySearch),
                                      ),
                          ),
                        ),
                        FloatingActionButton.small(
                          heroTag: 'location_fab',
                          backgroundColor: Colors.white,
                          foregroundColor: AppTheme.primary,
                          elevation: 4,
                          tooltip: '현재 위치로 이동',
                          onPressed: _goToMyLocation,
                          child: const Icon(Icons.my_location, size: 20),
                        ),
                      ],
                    );
                  }),
                ),
                if (guideCard != null)
                  LayoutId(id: _BottomSlot.card, child: guideCard),
              ],
            ),
          ),

          // ── 선택된 세차장 미니 카드 ────────────────────────────────────────
          if (selectedCarWash != null)
            LayoutBuilder(builder: (context, box) {
              // 글자를 키우면 '상세 보기'까지 보이도록 처음 높이도 키운다.
              // 자리가 모자라면 검색창 아래까지만 쓰고 카드 안에서 스크롤한다.
              final most = roomBelowSearch(box) / box.maxHeight;
              final initial = math
                  .min(cardHeight / box.maxHeight, most)
                  .clamp(0.22, 0.9);
              final expanded = math.max(math.min(0.45, most), initial);
              return DraggableScrollableSheet(
                key: ValueKey(initial),
                initialChildSize: initial,
                minChildSize: 0.12,
                maxChildSize: expanded,
                snap: true,
                snapSizes: [initial, if (expanded > initial) expanded],
                builder: (ctx, scrollController) {
                  return Container(
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(20)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black12,
                          blurRadius: 12,
                          offset: Offset(0, -2),
                        ),
                      ],
                    ),
                    child: SingleChildScrollView(
                      controller: scrollController,
                      child: SafeArea(
                        top: false,
                        bottom: false,
                        child: _MiniCarWashCard(
                          carWash: selectedCarWash,
                          // 서버가 준 거리는 지도 중심에서 잰 값이라 쓰지 않는다.
                          distanceM: here == null
                              ? null
                              : Geolocator.distanceBetween(
                                  here.latitude,
                                  here.longitude,
                                  selectedCarWash.lat,
                                  selectedCarWash.lng,
                                ),
                          onTap: () =>
                              context.push('/detail/${selectedCarWash.id}'),
                          onClose: () =>
                              setState(() => _selectedCarWash = null),
                        ),
                      ),
                    ),
                  );
                },
              );
            }),
        ],
      ),
    );
    // 지도에는 상단 바가 없어, 다른 탭의 흰 상태 표시줄 글자가 남지 않게 정한다.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: ScaffoldMessenger(key: _messenger, child: scaffold),
    );
  }
}

// ── 하단 배치: 카드 먼저, 남은 자리에 그 위 줄 ─────────────────────────────────
enum _BottomSlot { above, card }

/// 안내 카드를 아래에 놓고, 검색창과의 사이에 남은 높이를 위 줄에 준다. 카드가 실제로
/// 얼마나 높은지는 글자 크기와 화면 폭에 따라 달라 배치해 봐야 안다.
class _BottomLayout extends MultiChildLayoutDelegate {
  _BottomLayout({
    required this.top,
    required this.maxCardHeight,
    required this.fitAbove,
  });

  /// 카드와 위 줄이 넘지 않을 위쪽 끝(검색창 아래)
  final double top;
  final double maxCardHeight;

  /// 위 줄도 [top] 아래에 들어가야 하는지. 아니면 늘 보인다.
  final bool fitAbove;

  static const _gap = 4.0;

  @override
  void performLayout(Size size) {
    var bottom = size.height;
    if (hasChild(_BottomSlot.card)) {
      final card = layoutChild(
        _BottomSlot.card,
        BoxConstraints(
          minWidth: size.width,
          maxWidth: size.width,
          maxHeight: math.max(0, math.min(maxCardHeight, bottom - top)),
        ),
      );
      bottom -= card.height;
      positionChild(_BottomSlot.card, Offset(0, bottom));
      bottom -= _gap;
    }
    final above = layoutChild(
      _BottomSlot.above,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: fitAbove ? math.max(0, bottom - top) : double.infinity,
      ),
    );
    positionChild(_BottomSlot.above, Offset(0, bottom - above.height));
  }

  @override
  bool shouldRelayout(_BottomLayout old) =>
      top != old.top ||
      maxCardHeight != old.maxCardHeight ||
      fitAbove != old.fitAbove;
}

// ── 주변 세차장을 찾는 중 ──────────────────────────────────────────────────────
class _Searching extends StatelessWidget {
  const _Searching();

  @override
  Widget build(BuildContext context) => const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: AppTheme.primary,
        ),
      );
}

// ── 실패 띠가 닫힌 뒤에도 남는 다시 시도 표시 ──────────────────────────────────
class _RetryBadge extends StatelessWidget {
  const _RetryBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Card(
        elevation: 6,
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.refresh, size: 18, color: AppTheme.primary),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text.rich(
                        TextSpan(
                          text: '불러오지 못했어요  ',
                          style: TextStyle(color: AppTheme.textSecondary),
                          children: [
                            TextSpan(
                              text: '다시 시도',
                              style: TextStyle(
                                color: AppTheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 위치를 찾는 중 ─────────────────────────────────────────────────────────────
class _LocatingBadge extends StatelessWidget {
  const _LocatingBadge();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(30),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(width: 8),
            Flexible(
              child: Text(
                '내 위치를 찾고 있어요',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 세차장 수 배지 ─────────────────────────────────────────────────────────────
class _CountBadge extends StatelessWidget {
  const _CountBadge({
    required this.count,
    required this.radiusKm,
    required this.atMyLocation,
  });

  final int count;
  final int radiusKm;

  /// 내 위치 주변의 수인지. 아니면 지도 중심 기준임을 밝힌다.
  final bool atMyLocation;

  @override
  Widget build(BuildContext context) {
    final more = count >= mapResultLimit ? ' 이상' : '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppTheme.primary,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(30),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        '${atMyLocation ? '반경' : '지도 중심'} ${radiusKm}km · $count곳$more',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

// ── 미니 카드 위젯 ─────────────────────────────────────────────────────────────
class _MiniCarWashCard extends StatelessWidget {
  const _MiniCarWashCard({
    required this.carWash,
    required this.distanceM,
    required this.onTap,
    required this.onClose,
  });

  final CarWash carWash;

  /// 내 위치에서의 거리. 위치를 모르면 null
  final double? distanceM;
  final VoidCallback onTap;
  final VoidCallback onClose;

  /// 손잡이부터 '상세 보기'까지 모두 보이는 높이(어림값).
  static double heightOf(MediaQueryData media) {
    final scaler = media.textScaler;
    double line(double size) => scaler.scale(size) * 1.5;
    // 글자가 크거나 화면이 좁으면 거리와 기준일이 두 줄로 나뉜다.
    final twoLines = scaler.scale(10) > 13 || media.size.width < 350;
    final badge = twoLines ? line(10) + 8 : 0;
    final info = line(16) + 4 + line(12) + 6 + line(12) + 4 + badge;
    final button = math.max(48.0, line(16) + 16);
    return 32 + math.max(64.0, info) + 12 + button + 12;
  }

  String _formatDistance(double m) {
    if (m < 1000) return '${m.toInt()}m';
    return '${(m / 1000).toStringAsFixed(1)}km';
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 12, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 드래그 핸들
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0E0E0),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 썸네일
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: carWash.images.isNotEmpty
                        ? Image.network(
                            carWash.images.first,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const _PlaceholderThumb(),
                          )
                        : const _PlaceholderThumb(),
                  ),
                ),
                const SizedBox(width: 14),

                // 정보
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        carWash.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        carWash.roadAddress ?? carWash.address,
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (distanceM != null)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.place,
                                  size: 13,
                                  color: AppTheme.primary,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  _formatDistance(distanceM!),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          const DataReleaseBadge(),
                        ],
                      ),
                    ],
                  ),
                ),

                // 닫기 버튼
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  color: AppTheme.textSecondary,
                  tooltip: '닫기',
                  onPressed: onClose,
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 상세보기 버튼
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: onTap,
                child: const Text('상세 보기'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 로그인/프로필 버튼 ─────────────────────────────────────────────────────────
class _AuthButton extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSignedIn = ref.watch(isSignedInProvider);

    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(25),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: IconButton(
        padding: EdgeInsets.zero,
        tooltip: isSignedIn ? '내 계정' : '로그인',
        icon: Icon(
          isSignedIn ? Icons.person : Icons.login,
          color: AppTheme.primary,
          size: 22,
        ),
        onPressed: () {
          if (isSignedIn) {
            // 앞서 읽지 못했으면 다시 읽는다.
            if (ref.read(userNicknameProvider).hasError) {
              ref.invalidate(userNicknameProvider);
            }
            showDialog<void>(
              context: context,
              builder: (ctx) => AlertDialog(
                scrollable: true,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                title: Consumer(
                  builder: (_, ref, __) => Text(
                    '${ref.watch(userNicknameProvider).valueOrNull ?? '사용자'}님 안녕하세요!',
                  ),
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('로그아웃 하시겠습니까?'),
                    const SizedBox(height: 4),
                    for (final (label, open) in <(String, VoidCallback)>[
                      (
                        '이용약관',
                        () => openPolicyPage(context, AppConstants.termsUrl),
                      ),
                      (
                        '개인정보처리방침',
                        () => openPolicyPage(
                              context,
                              AppConstants.privacyPolicyUrl,
                            ),
                      ),
                      (
                        '차단한 작성자',
                        () => context.push(AppRoutes.blockedUsers),
                      ),
                      (
                        '계정 삭제',
                        () => context.push(AppRoutes.accountDelete),
                      ),
                    ])
                      InkWell(
                        onTap: () {
                          Navigator.pop(ctx);
                          open();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 15),
                          child: Text(
                            label,
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.textSecondary,
                              decoration: TextDecoration.underline,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('닫기'),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      ref
                          .read(authNotifierProvider.notifier)
                          .signOut();
                    },
                    child: const Text('로그아웃'),
                  ),
                ],
              ),
            );
          } else {
            showLoginBottomSheet(context);
          }
        },
      ),
    );
  }
}

class _PlaceholderThumb extends StatelessWidget {
  const _PlaceholderThumb();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFE3F2FD),
      child: const Icon(
        Icons.local_car_wash,
        color: AppTheme.primary,
        size: 32,
      ),
    );
  }
}

