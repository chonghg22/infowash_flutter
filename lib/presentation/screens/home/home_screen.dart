import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/car_wash.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/car_wash_provider.dart';
import '../../../providers/location_provider.dart';
import '../../../core/router/app_router.dart';
import '../auth/login_screen.dart';
import '../../widgets/data_release_badge.dart';
import 'home_map.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => HomeScreenState();
}

class HomeScreenState extends ConsumerState<HomeScreen> {
  NaverMapController? _mapController;
  CarWash? _selectedCarWash;

  /// 손으로 지도를 옮겼는지. 옮긴 뒤에는 늦게 온 위치로 화면을 끌고 가지 않는다.
  bool _userMovedMap = false;

  /// 마지막으로 카메라를 맞춘 내 위치
  Position? _centeredOn;

  /// 지금 지도에 그려 둔 세차장
  Set<CarWash> _drawn = const {};

  /// '재시도'를 눌렀으면 또 실패했을 때도 알린다.
  bool _retrying = false;

  Timer? _debounceTimer;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _mapController?.dispose();
    super.dispose();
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
    final position = ref.read(locationNotifierProvider).valueOrNull;
    final controller = _mapController;
    if (position == null || controller == null || _userMovedMap) return;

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
    controller.updateCamera(
      NCameraUpdate.scrollAndZoomTo(
        target: NLatLng(position.latitude, position.longitude),
        zoom: 14,
      ),
    );
  }

  /// 현재 위치 버튼: 지도를 옮겨 둔 상태여도 내 위치로 돌아온다.
  Future<void> _goToMyLocation() async {
    _userMovedMap = false;
    _centeredOn = null;
    await ref.read(locationNotifierProvider.notifier).refresh();
    if (mounted) _moveToCurrentPosition();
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
    });
  }

  // ── 검색 파라미터 초기화 (현재 위치 기준) ──────────────────────────────────
  void _initSearchParams(Position position) {
    if (ref.read(mapSearchParamsProvider) != null) return;
    ref.read(mapSearchParamsProvider.notifier).state = (
      lat: position.latitude,
      lng: position.longitude,
      radiusKm: AppConstants.searchRadiusKm,
    );
  }

  /// 위치를 얻지 못했고 아직 검색한 적이 없으면 지금 보이는 곳을 검색한다.
  void _searchHereIfIdle() {
    if (ref.read(mapSearchParamsProvider) == null) _onCameraIdle();
  }

  // ── 위치를 얻지 못했을 때 안내 ─────────────────────────────────────────────
  void _showLocationProblem(LocationProblem problem) {
    if (!mounted) return;
    void retry() => ref.read(locationNotifierProvider.notifier).refresh();

    // 권한도 서비스도 정상인데 GPS가 늦은 경우: 창으로 막지 않고 짧게 알린다.
    if (problem == LocationProblem.unavailable) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('현재 위치를 찾지 못했어요'),
        action: SnackBarAction(label: '다시 시도', onPressed: retry),
      ));
      return;
    }

    final (title, message, label, action) = switch (problem) {
      LocationProblem.serviceOff => (
          '위치 서비스 꺼짐',
          '휴대전화의 위치 서비스가 꺼져 있습니다.\n설정에서 위치를 켜주세요.',
          '설정으로 이동',
          () {
            Geolocator.openLocationSettings();
          },
        ),
      LocationProblem.deniedForever => (
          '위치 권한 필요',
          '위치 권한이 영구적으로 거부되었습니다.\n설정 앱에서 위치 권한을 허용해주세요.',
          '설정으로 이동',
          () {
            Geolocator.openAppSettings();
          },
        ),
      _ => (
          '위치 권한 필요',
          '주변 세차장을 찾으려면 위치 권한이 필요합니다.',
          '다시 시도',
          retry,
        ),
    };
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('닫기'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              action();
            },
            child: Text(label),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 로그인 시 프로필 자동 생성 감지
    ref.watch(profileInitProvider);

    // 위치 상태 감지
    ref.listen(locationNotifierProvider, (prev, next) {
      if (next.isLoading) return;
      if (next.hasError) {
        _showLocationProblem(LocationFailure.of(next.error));
        _searchHereIfIdle();
      } else if (next.value != null) {
        _moveToCurrentPosition();
        _initSearchParams(next.value!);
      }
    });

    // 검색 결과로 마커 갱신 + 에러 스낵바
    ref.listen(mapNearbyCarWashesProvider, (prev, next) {
      next.whenData(_updateMarkers);
      if (next.isLoading) return;
      final notify = next.hasError && (_retrying || !(prev?.hasError ?? false));
      _retrying = false;
      if (notify) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('주변 세차장을 불러오지 못했어요'),
            action: SnackBarAction(
              label: '재시도',
              onPressed: () {
                _retrying = true;
                ref.invalidate(mapNearbyCarWashesProvider);
              },
            ),
          ),
        );
      }
    });

    final nearbyAsync = ref.watch(mapNearbyCarWashesProvider);
    final isSearching = nearbyAsync.isLoading;
    final selectedCarWash = _selectedCarWash;
    final here = ref.watch(
      locationNotifierProvider.select((v) => v.valueOrNull),
    );
    final bottomOffset = selectedCarWash != null ? 250.0 : 100.0;

    return Scaffold(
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
            onMapReady: (controller) {
              _mapController = controller;
              _drawn = const {};
              _moveToCurrentPosition();
              // 이미 위치가 있으면 즉시 초기 검색 파라미터 설정
              final location = ref.read(locationNotifierProvider);
              final pos = location.valueOrNull;
              if (pos != null) {
                _initSearchParams(pos);
              } else if (location.hasError) {
                _searchHereIfIdle();
              }
              nearbyAsync.whenData(_updateMarkers);
            },
            onCameraChange: (reason, _) {
              if (reason == NCameraUpdateReason.gesture) _userMovedMap = true;
            },
            onCameraIdle: _onCameraIdle,
            onMapTapped: () {
              if (_selectedCarWash != null) {
                setState(() => _selectedCarWash = null);
              }
            },
          ),

          // ── 상단 검색바 + 로그인 아이콘 ───────────────────────────────────
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      child: GestureDetector(
                        onTap: () => context.push('/list'),
                        child: Container(
                          height: 48,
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
                              Text(
                                '세차장 검색',
                                style: TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 15,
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

          // ── 주변 세차장 수 뱃지 ────────────────────────────────────────────
          nearbyAsync.when(
            data: (list) => Positioned(
              left: 16,
              bottom: bottomOffset,
              child: AnimatedOpacity(
                opacity: list.isNotEmpty ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 300),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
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
                    list.length >= mapResultLimit
                        ? '주변 ${list.length}개 이상'
                        : '주변 ${list.length}개',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
            loading: () => Positioned(
              left: 16,
              bottom: bottomOffset,
              child: const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppTheme.primary,
                ),
              ),
            ),
            error: (_, __) => const SizedBox.shrink(),
          ),

          // ── 우하단 FAB: 현재 위치로 이동 ──────────────────────────────────
          Positioned(
            right: 16,
            bottom: bottomOffset,
            child: FloatingActionButton.small(
              heroTag: 'location_fab',
              backgroundColor: Colors.white,
              foregroundColor: AppTheme.primary,
              elevation: 4,
              tooltip: '현재 위치로 이동',
              onPressed: _goToMyLocation,
              child: const Icon(Icons.my_location, size: 20),
            ),
          ),

          // ── 선택된 세차장 미니 카드 ────────────────────────────────────────
          if (selectedCarWash != null)
            DraggableScrollableSheet(
              initialChildSize: 0.22,
              minChildSize: 0.12,
              maxChildSize: 0.45,
              snap: true,
              snapSizes: const [0.22, 0.45],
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
                );
              },
            ),
        ],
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
                      Row(
                        children: [
                          if (distanceM != null) ...[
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
                            const SizedBox(width: 8),
                          ],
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
      width: 44,
      height: 44,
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
                    InkWell(
                      onTap: () {
                        Navigator.pop(ctx);
                        context.push(AppRoutes.accountDelete);
                      },
                      child: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 15),
                        child: Text(
                          '계정 삭제',
                          style: TextStyle(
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

