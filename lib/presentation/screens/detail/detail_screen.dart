import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/car_wash.dart';
import '../../../data/models/review.dart';
import '../../../data/repositories/review_repository.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/block_provider.dart';
import '../../../providers/car_wash_provider.dart';
import '../../../providers/detail_provider.dart';
import '../../../providers/favorite_provider.dart';
import '../auth/login_screen.dart';
import '../report/report_screen.dart';
import '../../widgets/contact_actions.dart';
import '../../widgets/data_release_badge.dart';
import '../../widgets/review_report_sheet.dart';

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
        message: reviewLoginMessage,
        onLoginSuccess: () => context.push(AppRoutes.reviewPath(carWash.id)),
      );
      return;
    }
    context.push(AppRoutes.reviewPath(carWash.id));
  }

  /// 로그인하지 않으면 제보가 저장되지 않으므로, 쓰기 전에 로그인부터 안내한다.
  Future<void> _openReport(CarWash carWash) async {
    void open() => context.push(
          AppRoutes.report,
          extra: {'carWashId': carWash.id},
        );
    if (!ref.read(isSignedInProvider)) {
      await showLoginBottomSheet(
        context,
        message: reportLoginMessage,
        onLoginSuccess: open,
      );
      return;
    }
    open();
  }

  void _notify(String message) => ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  Future<void> _reportReview(Review review, ReviewReportTarget target) async {
    if (!ref.read(isSignedInProvider)) {
      // onLoginSuccess에서 창을 열면 로그인 창이 그 아래에 남으므로 닫힌 뒤에 연다.
      await showLoginBottomSheet(context, message: reviewReportLoginMessage);
      if (!mounted) return;
      final userId = ref.read(currentUserProvider)?.id;
      if (userId == null) return;
      if (userId == review.userId) {
        _notify(ownReviewMessage);
        return;
      }
    }
    await showReviewReportSheet(context, review: review, target: target);
  }

  Future<void> _blockAuthor(Review review) async {
    final nickname = review.userNickname ?? '익명';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('이 작성자를 차단할까요?'),
        content: Text('$nickname님의 리뷰가 이 기기에서 보이지 않습니다. 언제든 해제할 수 있어요.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('취소'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('차단'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    var message = '차단했어요. 이 작성자의 리뷰를 숨겼습니다.';
    try {
      await ref
          .read(blockListProvider.notifier)
          .block(BlockedUser(id: review.userId, nickname: nickname));
    } catch (_) {
      message = '차단하지 못했어요. 잠시 후 다시 시도해 주세요.';
    }
    if (mounted) _notify(message);
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(carWashDetailProvider(widget.id));
    // 병합된 곳을 열었으면 정보·리뷰·즐겨찾기 모두 남은 곳 기준으로 한다.
    // 불러오는 동안에는 연 주소의 id로 미리 조회해 기다리는 시간을 줄인다.
    final id = detailAsync.valueOrNull?.id ?? widget.id;
    final reviewAsync = ref.watch(reviewListProvider(id));
    final myId = ref.watch(currentUserProvider.select((u) => u?.id));
    final blocked = ref.watch(blockListProvider);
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

          // 옆으로 돌린 휴대폰처럼 낮은 화면에서는 머리 부분과 버튼 줄을 줄인다.
          final screen = MediaQuery.sizeOf(context);
          final safe = MediaQuery.paddingOf(context);
          final low = screen.width > screen.height && screen.height < 480;
          final headerHeight = !low
              ? 260.0
              : carWash.images.isEmpty
                  ? kToolbarHeight
                  : screen.height * 0.35;

          return Stack(
            children: [
              // ── 스크롤 본문 ────────────────────────────────────────
              CustomScrollView(
                slivers: [
                  // ── SliverAppBar + 이미지 갤러리 ──────────────────
                  SliverAppBar(
                    expandedHeight: headerHeight,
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
                              // 낮은 화면에서는 뒤로 가기 줄만 남아 그림이 겹친다.
                              child: low
                                  ? null
                                  : const Icon(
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
                      // 옆으로 돌리면 카메라 구멍과 내비게이션 막대가 좌우에 온다.
                      padding: EdgeInsets.fromLTRB(
                          20 + safe.left, 20, 20 + safe.right, 120),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ── 이름 & 영업상태 ────────────────────────
                          // 이름이 길거나 글자가 크면 기준일이 아랫줄로 내려간다.
                          SizedBox(
                            width: double.infinity,
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                Text(
                                  carWash.name,
                                  style:
                                      Theme.of(context).textTheme.headlineSmall,
                                ),
                                const DataReleaseBadge(large: true),
                              ],
                            ),
                          ),
                          if (!carWash.isListed) ...[
                            const SizedBox(height: 12),
                            _NotListedNotice(closed: carWash.isClosed),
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
                              onTap: () => callPhone(context, carWash.phone!),
                              child: InkWell(
                                onTap: () => callPhone(context, carWash.phone!),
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
                              final shown = reviews
                                  .where((r) => !isHiddenReview(
                                        r,
                                        blocked: blocked,
                                        myId: myId,
                                      ))
                                  .toList();
                              final hidden = reviews.length - shown.length;
                              return Column(
                                children: [
                                  if (hidden > 0) _HiddenReviews(count: hidden),
                                  for (final r in shown.take(shownReviews))
                                    _ReviewTile(
                                      key: ValueKey(r.id),
                                      review: r,
                                      // 자기 자신은 신고하거나 차단하지 않는다.
                                      onAction: r.userId == myId
                                          ? null
                                          : (action) => switch (action) {
                                                _ReviewAction.reportReview =>
                                                  _reportReview(
                                                    r,
                                                    ReviewReportTarget.review,
                                                  ),
                                                _ReviewAction.reportAuthor =>
                                                  _reportReview(
                                                    r,
                                                    ReviewReportTarget.author,
                                                  ),
                                                _ReviewAction.blockAuthor =>
                                                  _blockAuthor(r),
                                              },
                                    ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 16),

                          // ── 정보 수정 제보 ─────────────────────────
                          Center(
                            child: TextButton(
                              onPressed: () => _openReport(carWash),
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
                    16 + safe.left,
                    low ? 8 : 12,
                    16 + safe.right,
                    safe.bottom + (low ? 8 : 12),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => openDirections(context, ref, carWash),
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
  const _NotListedNotice({required this.closed});

  final bool closed;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade200,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        closed
            ? '폐업 등의 이유로 목록에서 제외된 곳이에요. 방문 전에 확인해 주세요.'
            : '지금은 목록에서 보여 드리지 않는 곳이에요. 방문 전에 영업 여부를 확인해 주세요.',
        style: const TextStyle(fontSize: 13, color: AppTheme.textPrimary),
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

// ── 차단해서 숨긴 리뷰 안내 ─────────────────────────────────────────────────────
class _HiddenReviews extends StatelessWidget {
  const _HiddenReviews({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          const Icon(
            Icons.visibility_off_outlined,
            size: 18,
            color: AppTheme.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '차단한 작성자의 리뷰 $count개를 숨겼어요',
              style: const TextStyle(
                fontSize: 13,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          TextButton(
            onPressed: () => context.push(AppRoutes.blockedUsers),
            child: const Text('차단 관리', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }
}

enum _ReviewAction {
  reportReview('리뷰 신고'),
  reportAuthor('작성자 신고'),
  blockAuthor('작성자 차단');

  const _ReviewAction(this.label);
  final String label;
}

// ── 리뷰 타일 ──────────────────────────────────────────────────────────────────
class _ReviewTile extends StatelessWidget {
  const _ReviewTile({super.key, required this.review, this.onAction});
  final Review review;

  /// 없으면(내 리뷰) 신고·차단 메뉴를 보여 주지 않는다.
  final void Function(_ReviewAction)? onAction;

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
    final nickname = review.userNickname ?? '익명';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                // 글자가 크면 날짜가 아랫줄로 내려간다.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                        Flexible(
                          child: Text(
                            nickname,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                      ],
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
              ),
              if (onAction != null)
                PopupMenuButton<_ReviewAction>(
                  tooltip: '$nickname님의 리뷰 신고, 차단',
                  padding: EdgeInsets.zero,
                  position: PopupMenuPosition.under,
                  color: Colors.white,
                  // 누르는 자리는 48, 점은 오른쪽 끝에 맞춘다.
                  icon: const SizedBox.square(
                    dimension: 48,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Icon(
                        Icons.more_vert,
                        size: 20,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                  onSelected: onAction,
                  itemBuilder: (_) => [
                    for (final action in _ReviewAction.values)
                      PopupMenuItem(value: action, child: Text(action.label)),
                  ],
                ),
            ],
          ),
          if (onAction == null) const SizedBox(height: 6),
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
