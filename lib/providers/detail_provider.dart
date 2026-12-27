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
  int count = 0;
  bool hasMore = true;

  bool get canReadMore => hasMore && count < maxReviewPages;
}

/// 리뷰 목록(최신순, 차단한 사람의 것도 포함).
///
/// 차단한 사람을 빼고 [shownReviews]개가 찰 때까지 [maxReviewPages]묶음 안에서 더 받는다.
class ReviewListNotifier
    extends AutoDisposeFamilyAsyncNotifier<List<Review>, String> {
  @override
  Future<List<Review>> build(String arg) async {
    _filling = null;
    final read = _read = _ReadPages();
    ref.listen(blockListProvider, (_, __) => _fillAfterChange());
    ref.listen(currentUserProvider, (_, __) => _fillAfterChange());
    return _fill(const [], read);
  }

  /// 보이는 리뷰가 모자라면 이어서 받는다.
  Future<List<Review>> _fill(List<Review> reviews, _ReadPages read) async {
    var all = reviews;
    while (read.canReadMore && _shown(all) < shownReviews) {
      final page = await ref
          .read(carWashRepositoryProvider)
          .getReviews(arg, page: read.count);
      read.count++;
      read.hasMore = page.length >= reviewPageSize;
      // 그 사이 새 리뷰가 등록되면 앞 묶음의 끝이 다시 온다.
      final seen = {for (final r in all) r.id};
      all = [...all, ...page.where((r) => seen.add(r.id))];
    }
    return all;
  }

  int _shown(List<Review> reviews) {
    final blocked = ref.read(blockListProvider);
    final myId = ref.read(currentUserProvider)?.id;
    return reviews
        .where((r) => !isHiddenReview(r, blocked: blocked, myId: myId))
        .length;
  }

  late _ReadPages _read;

  /// 차단이 바뀌어 더 받고 있는 묶음
  _ReadPages? _filling;

  /// 차단이나 로그인이 바뀐 뒤. 더 받지 못하면 이미 받은 것만 보여 준다.
  Future<void> _fillAfterChange() async {
    final read = _read;
    if (_filling != null || !state.hasValue || state.isLoading) return;
    final before = state.requireValue;
    if (!read.canReadMore || _shown(before) >= shownReviews) return;
    _filling = read;
    try {
      final filled = await _fill(before, read);
      if (identical(_read, read)) state = AsyncData(filled);
    } catch (e) {
      debugPrint('리뷰 더 받기 실패: ${e.runtimeType}');
    } finally {
      if (identical(_filling, read)) _filling = null;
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
