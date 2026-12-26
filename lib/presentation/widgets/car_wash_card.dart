import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/models/car_wash.dart';
import 'data_release_badge.dart';

class CarWashCard extends StatelessWidget {
  const CarWashCard({
    super.key,
    required this.carWash,
  });

  final CarWash carWash;

  @override
  Widget build(BuildContext context) {
    final firstImage =
        carWash.images.isNotEmpty ? carWash.images.first : null;
    // 글자가 크면 이름 옆에 자리가 없으므로 기준일을 아래 줄로 내린다.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            // ── 썸네일 ──────────────────────────────────────
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 72,
                height: 72,
                child: firstImage != null
                    ? Image.network(
                        firstImage,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const _PlaceholderThumbnail(),
                      )
                    : const _PlaceholderThumbnail(),
              ),
            ),
            const SizedBox(width: 14),

            // ── 정보 영역 ────────────────────────────────────
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 이름 + 상태
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          carWash.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                          maxLines: large ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (!large) ...[
                        const SizedBox(width: 8),
                        const DataReleaseBadge(),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),

                  // 주소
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

                  // 거리 + 편의시설 태그
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (carWash.distanceM != null)
                        Text(
                          _formatDistance(carWash.distanceM!),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      if (large) const DataReleaseBadge(),
                    ],
                  ),

                  // 편의시설 태그
                  if (carWash.hasVacuum ||
                      carWash.hasAirGun ||
                      carWash.hasMatWash ||
                      carWash.bayCount > 0) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      children: [
                        if (carWash.bayCount > 0)
                          _MiniTag('베이 ${carWash.bayCount}개'),
                        if (carWash.hasVacuum) const _MiniTag('청소기'),
                        if (carWash.hasAirGun) const _MiniTag('에어건'),
                        if (carWash.hasMatWash) const _MiniTag('매트세척기'),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDistance(double m) {
    if (m < 1000) return '${m.toInt()}m';
    return '${(m / 1000).toStringAsFixed(1)}km';
  }
}

class _PlaceholderThumbnail extends StatelessWidget {
  const _PlaceholderThumbnail();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFE3F2FD),
      child: const Icon(Icons.local_car_wash, color: AppTheme.primary, size: 36),
    );
  }
}


class _MiniTag extends StatelessWidget {
  const _MiniTag(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFE3F2FD),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 10,
          color: AppTheme.primary,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
