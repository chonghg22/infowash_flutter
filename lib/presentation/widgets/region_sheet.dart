import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/region.dart';
import 'app_sheet.dart';

/// 지역 고르기 결과. [city]가 null이면 지역 대신 위치 버튼을 눌렀다.
typedef RegionChoice = ({String? city});

/// 시·도 17곳 중에서 고르게 한다. 닫으면 null.
Future<RegionChoice?> showRegionSheet(
  BuildContext context, {
  required String title,
  required String body,
  String? locationLabel,
}) =>
    showAppSheet<RegionChoice>(
      context,
      title: title,
      body: body,
      builder: (context) {
        void pick(String? city) =>
            Navigator.pop<RegionChoice>(context, (city: city));
        // 글자를 크게 쓰면 한 줄에 세 칸만 둔다.
        final large = MediaQuery.textScalerOf(context).scale(15) > 22;
        final columns = large ? 3 : 4;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(builder: (context, box) {
                final width = (box.maxWidth - 8 * (columns - 1)) / columns;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final city in cityNames)
                      SizedBox(
                        width: width,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.textPrimary,
                            side: const BorderSide(color: AppTheme.divider),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 8,
                            ),
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: () => pick(city),
                          child: Text(
                            city,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              }),
              if (locationLabel != null) ...[
                const SizedBox(height: 12),
                const Divider(),
                const SizedBox(height: 4),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.primary,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  onPressed: () => pick(null),
                  icon: const Icon(Icons.my_location, size: 18),
                  label: Text(locationLabel, textAlign: TextAlign.center),
                ),
              ],
            ],
          ),
        );
      },
    );
