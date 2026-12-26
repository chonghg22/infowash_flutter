import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// 앱 전체 '정보 기준일' — 월간 데이터 파이프라인이 기록하는
/// `infowash.data_release`의 최신 APPLIED 행.
///
/// 테이블이 아직 없거나(마이그레이션 전), 행이 없거나, 네트워크·권한 오류면
/// null을 돌려주고 화면은 기준일 표시를 숨긴다. 절대 throw하지 않는다.
final dataReleaseDateProvider = FutureProvider<DateTime?>((ref) async {
  // 디버그 빌드 화면 확인용(릴리스에서는 무시): --dart-define=DATA_RELEASE_PREVIEW=2026-12-01
  const preview = String.fromEnvironment('DATA_RELEASE_PREVIEW');
  if (!kReleaseMode && preview.isNotEmpty) return DateTime.tryParse(preview);
  try {
    final rows = await Supabase.instance.client
        .schema('infowash')
        .from('data_release')
        .select('id, collected_at, applied_at')
        .eq('status', 'APPLIED')
        .order('applied_at', ascending: false)
        .limit(1);
    return parseDataReleaseDate(rows as List<dynamic>);
  } catch (e) {
    debugPrint('[dataRelease] 기준일 조회 실패 → 표시 안 함: ${e.runtimeType}');
    return null;
  }
});

/// 최신 release 행에서 기준일을 고른다: 원본 수집일(collected_at) → 반영일(applied_at).
/// 형식이 틀리거나 행이 없으면 null.
@visibleForTesting
DateTime? parseDataReleaseDate(List<dynamic> rows) {
  if (rows.isEmpty || rows.first is! Map) return null;
  final row = rows.first as Map;
  for (final key in ['collected_at', 'applied_at']) {
    final v = row[key];
    if (v is String) {
      final d = DateTime.tryParse(v);
      if (d != null) return d.toLocal();
    }
  }
  return null;
}

/// '정보 기준일 YYYY-MM'
String formatDataReleaseLabel(DateTime d) =>
    '정보 기준일 ${d.year}-${d.month.toString().padLeft(2, '0')}';
