import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/review.dart';

/// 앞선 요청이 이미 저장돼 같은 id를 다시 넣지 못한 경우인지.
/// 다른 중복 제한에 걸린 것과 섞이지 않게 기본 키인지까지 본다.
bool isAlreadySaved(PostgrestException e) =>
    e.code == '23505' && e.message.contains('_pkey');

/// 무엇을 신고하는지. [type]은 report 표에 저장하는 값이다.
enum ReviewReportTarget {
  review('REVIEW'),
  author('USER');

  const ReviewReportTarget(this.type);
  final String type;
}

class ReviewRepository {
  ReviewRepository(this._client);

  final SupabaseClient _client;

  static const _schema = 'infowash';
  static const _table = 'review';

  /// 세차장 리뷰 목록
  Future<List<Review>> fetchByCarWash(
    String carWashId, {
    int page = 0,
    int pageSize = 20,
  }) async {
    final data = await _client
        .schema(_schema)
        .from(_table)
        .select()
        .eq('car_wash_id', carWashId)
        .order('created_at', ascending: false)
        .range(page * pageSize, (page + 1) * pageSize - 1);

    return (data as List<dynamic>)
        .map((e) => Review.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 리뷰 작성. 같은 [id]로 이미 저장돼 있으면 새로 만들지 않고 성공으로 본다.
  Future<void> create({
    required String id,
    required String carWashId,
    required String userId,
    required String nickname,
    required int scoreClean,
    required int scoreFacility,
    required int scorePrice,
    required String content,
    List<String> imageUrls = const [],
  }) async {
    try {
      await _client.schema(_schema).from(_table).insert({
        'id': id,
        'car_wash_id': carWashId,
        'user_id': userId,
        'nickname': nickname,
        'score_clean': scoreClean,
        'score_facility': scoreFacility,
        'score_price': scorePrice,
        'content': content,
        'images': imageUrls,
      });
    } on PostgrestException catch (e) {
      if (!isAlreadySaved(e)) rethrow;
    }
  }

  /// 리뷰나 작성자를 신고한다. 같은 [id]로 이미 저장돼 있으면 성공으로 본다.
  ///
  /// 작성자 신고도 리뷰 id만 남긴다. 작성자가 계정을 지운 뒤 신고에 그 사람의 정보가
  /// 남지 않게 하기 위해서다.
  Future<void> report({
    required String id,
    required Review review,
    required ReviewReportTarget target,
    required String userId,
    required String reason,
  }) async {
    try {
      await _client.schema(_schema).from('report').insert({
        'id': id,
        'car_wash_id': review.carWashId,
        'user_id': userId,
        'type': target.type,
        'data': {'review_id': review.id, 'reason': reason},
        'status': 'PENDING',
      });
    } on PostgrestException catch (e) {
      if (!isAlreadySaved(e)) rethrow;
    }
  }

  /// 리뷰 삭제
  Future<void> delete(String reviewId) async {
    await _client.schema(_schema).from(_table).delete().eq('id', reviewId);
  }

  /// 내 리뷰 목록
  Future<List<Review>> fetchByUser(String userId) async {
    final data = await _client
        .schema(_schema)
        .from(_table)
        .select('*, car_wash(name)')
        .eq('user_id', userId)
        .order('created_at', ascending: false);

    return (data as List<dynamic>)
        .map((e) => Review.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}
