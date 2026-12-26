import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// 지도 아래쪽 안내 카드. 글자가 커져 넘치면 글만 스크롤되고 버튼은 늘 보인다.
class GuideCard extends StatelessWidget {
  const GuideCard({
    super.key,
    required this.title,
    required this.body,
    required this.primaryLabel,
    required this.primaryIcon,
    required this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
    this.onClose,
  });

  final String title;
  final String body;
  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 11),
                            child: Semantics(
                              header: true,
                              liveRegion: true,
                              child: Text(
                                title,
                                style: Theme.of(
                                  context,
                                ).textTheme.headlineSmall,
                              ),
                            ),
                          ),
                        ),
                        if (onClose != null)
                          Transform.translate(
                            offset: const Offset(12, 0),
                            child: IconButton(
                              tooltip: '안내 닫기',
                              color: AppTheme.textSecondary,
                              icon: const Icon(Icons.close, size: 20),
                              onPressed: onClose,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      body,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.45,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: onPrimary,
              icon: Icon(primaryIcon, size: 20),
              label: Text(primaryLabel, textAlign: TextAlign.center),
            ),
            if (secondaryLabel != null)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.primary,
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: onSecondary,
                child: Text(secondaryLabel!, textAlign: TextAlign.center),
              )
            else
              const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
