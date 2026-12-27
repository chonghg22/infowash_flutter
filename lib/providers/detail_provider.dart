import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models/review.dart';
import '../data/repositories/car_wash_repository.dart';
import 'auth_provider.dart';
import 'block_provider.dart';
import 'car_wash_provider.dart';
import 'favorite_provider.dart';

/// 상세 화면에 보여 주는 리뷰 수
const shownReviews = 5;

/// 차단한 사람의 리뷰가 많아도 더 받는 묶음 수의 한도
const maxReviewPages = 5;

/// 차단해서 숨길 리뷰인지. 내 리뷰는 차단한 적이 있어도 숨기지 않는다.
bool isHiddenReview(
  Review review, {
  required List<BlockedUser> blocked,
  required String? myId,
}) =>
    review.userId != myId && blocked.any((u) => u.id == review.userId);

/// 지금까지 받은 묶음. 새로 고치면 새로 만들어, 앞서 받던 것과 섞이지 않는다.
class _ReadPages {
  List<Review> reviews = const [];
  int count = 0;
  bool hasMore = true;

  /// 더 받고 있는지
  bool filling = false;

  /// 새로 고쳤거나 화면을 나가서 더 쓰지 않는지
  bool closed = false;

  bool get canReadMore => !closed && hasMore && count < maxReviewPages;

  /// 받은 묶음은 바로 남긴다. 다음 묶음이 실패해도 버리지 않는다.
  void add(List<Review> page) {
    count++;
    hasMore = page.length >= reviewPageSize;
    // 그 사이 새 리뷰가 등록되면 앞 묶음의 끝이 다시 온다.
    final seen = {for (final r in reviews) r.id};
    reviews = [...reviews, ...page.where((r) => seen.add(r.id))];
  }
}

/// 리뷰 목록(최신순, 차단한 사람의 것도 포함).
///
/// 차단한 사람을 빼고 [shownReviews]개가 찰 때까지 [maxReviewPages]묶음 안에서 더 받는다.
/// 더 받다가 실패하면 그때까지 받은 것을 보여 준다.
class ReviewListNotifier
    extends AutoDisposeFamilyAsyncNotifier<List<Review>, String> {
  late _ReadPages _read;

  @override
  Future<List<Review>> build(String arg) async {
    final read = _read = _ReadPages();
    ref.onDispose(() => read.closed = true);
    ref.listen(blockListProvider, (_, __) => _fillAfterChange());
    ref.listen(currentUserProvider, (_, __) => _fillAfterChange());
    await _fill(read);
    return read.reviews;
  }

  /// 보이는 리뷰가 모자라면 이어서 받는다. 하나도 받지 못했을 때만 오류를 낸다.
  Future<void> _fill(_ReadPages read) async {
    read.filling = true;
    try {
      while (read.canReadMore && _shown(read.reviews) < shownReviews) {
        read.add(await ref
            .read(carWashRepositoryProvider)
            .getReviews(arg, page: read.count));
      }
    } catch (e) {
      if (read.reviews.isEmpty) rethrow;
      debugPrint('리뷰 더 받기 실패: ${e.runtimeType}');
    } finally {
      read.filling = false;
    }
  }

  int _shown(List<Review> reviews) {
    final blocked = ref.read(blockListProvider);
    final myId = ref.read(currentUserProvider)?.id;
    return reviews
        .where((r) => !isHiddenReview(r, blocked: blocked, myId: myId))
        .length;
  }

  /// 차단이나 로그인이 바뀐 뒤 모자라면 이어서 받는다.
  Future<void> _fillAfterChange() async {
    final read = _read;
    if (read.filling || !state.hasValue || state.isLoading) return;
    final before = read.reviews;
    if (before.isEmpty) return;
    await _fill(read);
    if (!read.closed && !identical(read.reviews, before)) {
      state = AsyncData(read.reviews);
    }
  }
}

final reviewListProvider = AsyncNotifierProvider.autoDispose
    .family<ReviewListNotifier, List<Review>, String>(ReviewListNotifier.new);

/// 즐겨찾기 상태 — favoriteProvider에서 파생
final isFavoriteProvider =
    Provider.autoDispose.family<bool, String>((ref, id) {
  final favorites = ref.watch(favoriteProvider).valueOrNull ?? [];
  return favorites.any((cw) => cw.id == id);
});
