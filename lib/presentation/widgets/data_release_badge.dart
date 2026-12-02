import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../providers/data_release_provider.dart';

/// 앱 전체 공통 '정보 기준일 YYYY-MM' 배지. 기준일을 모르면 아무것도 그리지 않는다.
class DataReleaseBadge extends ConsumerWidget {
  const DataReleaseBadge({super.key, this.large = false});

  /// 상세 화면용(조금 크게)
  final bool large;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final date = ref.watch(dataReleaseDateProvider).valueOrNull;
    if (date == null) return const SizedBox.shrink();
    return Container(
      padding: large
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
          : const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(large ? 20 : 4),
      ),
      child: Text(
        formatDataReleaseLabel(date),
        style: TextStyle(
          fontSize: large ? 12 : 10,
          fontWeight: FontWeight.w600,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }
}
