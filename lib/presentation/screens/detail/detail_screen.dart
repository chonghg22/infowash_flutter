import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/car_wash.dart';
import '../../../data/models/review.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/car_wash_provider.dart';
import '../../../providers/detail_provider.dart';
import '../../../providers/favorite_provider.dart';
import '../auth/login_screen.dart';
import '../../widgets/data_release_badge.dart';

class DetailScreen extends ConsumerStatefulWidget {
  const DetailScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends ConsumerState<DetailScreen> {
  int _imageIndex = 0;

  @override
  void initState() {
    super.initState();
    Analytics.instance.detailView();
  }

  Future<void> _launchPhone(String phone) async {
    Analytics.instance.callClick();
    final uri = Uri(scheme: 'tel', path: phone);
    try {
      if (await canLaunchUrl(uri) && await launchUrl(uri)) return;
    } catch (e) {
      debugPrint('전화 연결 실패: $e');
    }
    _notify('전화 앱을 열 수 없어요');
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _launchNaverMap(CarWash carWash) async {
    final naverMapUrl =
        'nmap://navigation?dlat=${carWash.lat}&dlng=${carWash.lng}'
        '&dname=${Uri.encodeComponent(carWash.name)}&appname=com.infowash.app';
    final uri = Uri.parse(naverMapUrl);

    try {
      if (await canLaunchUrl(uri)) {
        Analytics.instance.directionsClick('naver_app');
        if (await launchUrl(uri)) return;
      } else {
        Analytics.instance.directionsClick('store');
        final opened = await launchUrl(
          Uri.parse('market://details?id=com.nhn.android.nmap'),
          mode: LaunchMode.externalApplication,
        );
        if (opened) return;
      }
    } catch (e) {
      debugPrint('길찾기 열기 실패: $e');
    }
    _notify('네이버지도를 열 수 없어요');
  }

  Future<void> _toggleFavorite(CarWash carWash) async {
    final notifier = ref.read(favoriteProvider.notifier);
    if (notifier.isFavorite(carWash.id) || notifier.isFavorite(widget.id)) {
      await notifier.removeFavorite(carWash.id);
      await notifier.removeFavorite(widget.id);
    } else {
      await notifier.addFavorite(carWash);
    }
  }

  Future<void> _openReview(CarWash carWash) async {
    if (!ref.read(isSignedInProvider)) {
      await showLoginBottomSheet(
        context,
        onLoginSuccess: () => context.push(AppRoutes.reviewPath(carWash.id)),
      );
      return;
    }
    context.push(AppRoutes.reviewPath(carWash.id));
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(carWashDetailProvider(widget.id));
    // 병합된 곳을 열었으면 정보·리뷰·즐겨찾기 모두 남은 곳 기준으로 한다.
    // 불러오는 동안에는 연 주소의 id로 미리 조회해 기다리는 시간을 줄인다.
    final id = detailAsync.valueOrNull?.id ?? widget.id;
    final reviewAsync = ref.watch(reviewListProvider(id));
    final isFav = ref.watch(isFavoriteProvider(id)) ||
        ref.watch(isFavoriteProvider(widget.id));

    return Scaffold(
      // 본문에 상단 바가 없는 상태에서도 뒤로 갈 수 있게 한다.
      appBar: detailAsync.valueOrNull == null ? AppBar() : null,
      body: detailAsync.when(
        skipLoadingOnRefresh: detailAsync.hasValue,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('세차장 정보를 불러오지 못했어요'),
              TextButton(
                onPressed: () {
                  ref.invalidate(carWashDetailProvider(widget.id));
                  ref.invalidate(reviewListProvider(widget.id));
                },
                child: const Text('다시 시도'),
              ),
            ],
          ),
        ),
        data: (carWash) {
          if (carWash == null) {
            return const Center(child: Text('세차장 정보를 찾을 수 없습니다.'));
          }

          return Stack(
            children: [
              // ── 스크롤 본문 ────────────────────────────────────────
              CustomScrollView(
                slivers: [
                  // ── SliverAppBar + 이미지 갤러리 ──────────────────
                  SliverAppBar(
                    expandedHeight: 260,
                    pinned: true,
                    actions: [
                      IconButton(
                        icon: Icon(
                          isFav ? Icons.favorite : Icons.favorite_border,
                          color: isFav ? Colors.red : Colors.white,
                        ),
                        tooltip: isFav ? '즐겨찾기 해제' : '즐겨찾기 추가',
                        onPressed: () => _toggleFavorite(carWash),
                      ),
                    ],
                    flexibleSpace: FlexibleSpaceBar(
                      background: carWash.images.isEmpty
                          ? Container(
                              color: AppTheme.primaryLight,
                              child: const Icon(
                                Icons.local_car_wash,
                                size: 80,
                                color: Colors.white54,
                              ),
                            )
                          : Stack(
                              fit: StackFit.expand,
                              children: [
                                PageView.builder(
                                  itemCount: carWash.images.length,
                                  onPageChanged: (i) =>
                                      setState(() => _imageIndex = i),
                                  itemBuilder: (context, i) => Image.network(
                                    carWash.images[i],
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Container(
                                      color: AppTheme.primaryLight,
                                      child: const Icon(
                                        Icons.local_car_wash,
                                        size: 80,
                                        color: Colors.white54,
                                      ),
                                    ),
                                  ),
                                ),
                                if (carWash.images.length > 1)
                                  Positioned(
                                    bottom: 12,
                                    right: 16,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius:
                                            BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        '${_imageIndex + 1}/${carWash.images.length}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),

                  // ── 본문 ──────────────────────────────────────────
                  SliverToBoxAdapter(
                    child: Padding(
                      // 하단 버튼 영역만큼 패딩
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ── 이름 & 영업상태 ────────────────────────
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  carWash.name,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall,
                                ),
                              ),
                              const DataReleaseBadge(large: true),
                            ],
                          ),
                          if (!carWash.isListed) ...[
                            const SizedBox(height: 12),
                            const _NotListedNotice(),
                          ],
                          const SizedBox(height: 16),
                          const Divider(),
                          const SizedBox(height: 16),

                          // ── 기본 정보 ──────────────────────────────
                          _InfoRow(
                            icon: Icons.location_on_outlined,
                            text: carWash.roadAddress ?? carWash.address,
                          ),
                          if (carWash.phone != null) ...[
                            // 누르는 영역 48 확보(위 여백 12를 이 안에 포함)
                            Semantics(
                              label: '전화 걸기 ${carWash.phone}',
                              button: true,
                              excludeSemantics: true,
                              onTap: () => _launchPhone(carWash.phone!),
                              child: InkWell(
                                onTap: () => _launchPhone(carWash.phone!),
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(minHeight: 48),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    heightFactor: 1,
                                    child: _InfoRow(
                                      icon: Icons.phone_outlined,
                                      text: carWash.phone!,
                                      textColor: AppTheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (carWash.openHours != null) ...[
                            const SizedBox(height: 12),
                            _InfoRow(
                              icon: Icons.access_time,
                              text: carWash.openHours!,
                            ),
                          ],
                          if (carWash.bayCount > 0) ...[
                            const SizedBox(height: 12),
                            _InfoRow(
                              icon: Icons.garage_outlined,
                              text: '베이 ${carWash.bayCount}개',
                            ),
                          ],
                          if (carWash.priceInfo != null) ...[
                            const SizedBox(height: 12),
                            _InfoRow(
                              icon: Icons.payments_outlined,
                              text: carWash.priceInfo!,
                            ),
                          ],
                          const SizedBox(height: 20),
                          const Divider(),
                          const SizedBox(height: 16),

                          // ── 편의시설 아이콘 행 — 정보가 하나도 없으면 칸 숨김
                          if (carWash.hasAnyFacility) ...[
                          Text(
                            '편의시설',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              _FacilityIcon(
                                icon: Icons.cleaning_services,
                                label: '진공청소기',
                                enabled: carWash.hasVacuum,
                              ),
                              _FacilityIcon(
                                icon: Icons.air,
                                label: '에어건',
                                enabled: carWash.hasAirGun,
                              ),
                              _FacilityIcon(
                                icon: Icons.local_laundry_service,
                                label: '매트세척기',
                                enabled: carWash.hasMatWash,
                              ),
                              _FacilityIcon(
                                icon: Icons.wc,
                                label: '화장실',
                                enabled: carWash.hasToilet,
                              ),
                              _FacilityIcon(
                                icon: Icons.weekend,
                                label: '대기공간',
                                enabled: carWash.hasWaiting,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          const Divider(),
                          const SizedBox(height: 16),
                          ],

                          // ── 리뷰 섹션 ──────────────────────────────
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '리뷰',
                                style:
                                    Theme.of(context).textTheme.titleMedium,
                              ),
                              TextButton(
                                onPressed: () => _openReview(carWash),
                                child: const Text('리뷰 작성'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          reviewAsync.when(
                            loading: () => const Center(
                                child: CircularProgressIndicator()),
                            error: (_, __) => Center(
                              child: Column(
                                children: [
                                  const Text(
                                    '리뷰를 불러오지 못했어요',
                                    style: TextStyle(
                                        color: AppTheme.textSecondary),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        ref.invalidate(reviewListProvider(id)),
                                    child: const Text('다시 시도'),
                                  ),
                                ],
                              ),
                            ),
                            data: (reviews) {
                              if (reviews.isEmpty) {
                                return const Padding(
                                  padding:
                                      EdgeInsets.symmetric(vertical: 24),
                                  child: Center(
                                    child: Text(
                                      '아직 리뷰가 없어요',
                                      style: TextStyle(
                                          color: AppTheme.textSecondary),
                                    ),
                                  ),
                                );
                              }
                              return Column(
                                children: reviews
                                    .take(5)
                                    .map((r) => _ReviewTile(review: r))
                                    .toList(),
                              );
                            },
                          ),
                          const SizedBox(height: 16),

                          // ── 정보 수정 제보 ─────────────────────────
                          Center(
                            child: TextButton(
                              onPressed: () => context.push(
                                AppRoutes.report,
                                extra: {'carWashId': carWash.id},
                              ),
                              child: const Text(
                                '정보 수정 제보',
                                style: TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              // ── 하단 고정 버튼 ─────────────────────────────────────
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, -2),
                      ),
                    ],
                  ),
                  padding: EdgeInsets.fromLTRB(
                    16,
                    12,
                    16,
                    MediaQuery.of(context).padding.bottom + 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _launchNaverMap(carWash),
                          icon: const Icon(Icons.directions, size: 18),
                          label: const Text('길찾기'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => _openReview(carWash),
                          icon: const Icon(Icons.rate_review, size: 18),
                          label: const Text('리뷰 작성'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ── 목록에서 빠진 곳 안내 ─────────────────────────────────────────────────────
class _NotListedNotice extends StatelessWidget {
  const _NotListedNotice();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade200,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Text(
        '폐업 등의 이유로 목록에서 제외된 곳이에요. 방문 전에 확인해 주세요.',
        style: TextStyle(fontSize: 13, color: AppTheme.textPrimary),
      ),
    );
  }
}

// ── 정보 행 ────────────────────────────────────────────────────────────────────
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.text,
    this.textColor,
  });

  final IconData icon;
  final String text;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: AppTheme.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 14,
              color: textColor,
            ),
          ),
        ),
      ],
    );
  }
}

// ── 편의시설 아이콘 ─────────────────────────────────────────────────────────────
class _FacilityIcon extends StatelessWidget {
  const _FacilityIcon({
    required this.icon,
    required this.label,
    required this.enabled,
  });

  final IconData icon;
  final String label;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final color = enabled ? AppTheme.primary : Colors.grey.shade300;

    return Column(
      children: [
        Icon(icon, size: 28, color: color),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: enabled ? AppTheme.primary : AppTheme.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

// ── 리뷰 타일 ──────────────────────────────────────────────────────────────────
class _ReviewTile extends StatelessWidget {
  const _ReviewTile({required this.review});
  final Review review;

  int get _score =>
      ((review.scoreClean + review.scoreFacility + review.scorePrice) / 3)
          .round();

  /// 서버는 UTC로 준다. 그대로 쓰면 한국에서 오전에 쓴 리뷰가 하루 전으로 보인다.
  String get _date {
    final d = review.createdAt!.toLocal();
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.'
        '${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 별점
              Semantics(
                label: '별점 5점 중 $_score점',
                child: Row(
                  children: List.generate(5, (i) {
                    return Icon(
                      i < _score ? Icons.star : Icons.star_border,
                      size: 14,
                      color: AppTheme.starColor,
                    );
                  }),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  review.userNickname ?? '익명',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
              if (review.createdAt != null)
                Text(
                  _date,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppTheme.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            review.content,
            style: const TextStyle(fontSize: 13),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          if (review.imageUrls.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 100,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: review.imageUrls.length,
                itemBuilder: (context, index) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => _ImageViewerScreen(
                          imageUrls: review.imageUrls,
                          initialIndex: index,
                        ),
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: CachedNetworkImage(
                        imageUrl: review.imageUrls[index],
                        width: 100,
                        height: 100,
                        // 원본(수천 px)을 그대로 풀지 않고 보이는 크기로 줄여 읽는다.
                        memCacheWidth:
                            (100 * MediaQuery.devicePixelRatioOf(context) * 2)
                                .round(),
                        fit: BoxFit.cover,
                        placeholder: (context, url) => const SizedBox(
                          width: 100,
                          height: 100,
                          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                        ),
                        errorWidget: (context, url, error) => const SizedBox(
                          width: 100,
                          height: 100,
                          child: Icon(Icons.broken_image),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          const Divider(),
        ],
      ),
    );
  }
}

// ── 이미지 전체화면 뷰어 ──────────────────────────────────────────────────────
class _ImageViewerScreen extends StatefulWidget {
  const _ImageViewerScreen({
    required this.imageUrls,
    required this.initialIndex,
  });

  final List<String> imageUrls;
  final int initialIndex;

  @override
  State<_ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends State<_ImageViewerScreen> {
  // build에서 만들면 화면을 돌릴 때마다 처음 사진으로 돌아간다.
  late final _controller = PageController(initialPage: widget.initialIndex);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final imageUrls = widget.imageUrls;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: PhotoViewGallery.builder(
        itemCount: imageUrls.length,
        pageController: _controller,
        builder: (context, i) => PhotoViewGalleryPageOptions(
          imageProvider: CachedNetworkImageProvider(imageUrls[i]),
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.covered * 2,
        ),
        scrollPhysics: const BouncingScrollPhysics(),
        backgroundDecoration: const BoxDecoration(color: Colors.black),
      ),
    );
  }
}
