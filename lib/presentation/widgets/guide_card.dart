import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// 지도 아래쪽 안내 카드. 글자가 커져 넘치면 글만 스크롤되고 버튼은 늘 보인다.
/// 가로 화면처럼 버튼을 빼면 글 자리가 없을 만큼 낮으면 버튼까지 함께 스크롤된다.
class GuideCard extends StatefulWidget {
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
  State<GuideCard> createState() => _GuideCardState();
}

class _GuideCardState extends State<GuideCard> {
  /// 이보다 낮으면 버튼까지 함께 스크롤한다.
  static const _minHeightForFixedButtons = 240.0;

  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final texts = Column(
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
                    widget.title,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
              ),
            ),
            if (widget.onClose != null)
              Transform.translate(
                offset: const Offset(12, 0),
                child: IconButton(
                  tooltip: '안내 닫기',
                  color: AppTheme.textSecondary,
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: widget.onClose,
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          widget.body,
          style: const TextStyle(
            fontSize: 14,
            height: 1.45,
            color: AppTheme.textSecondary,
          ),
        ),
      ],
    );
    final buttons = [
      const SizedBox(height: 14),
      ElevatedButton.icon(
        onPressed: widget.onPrimary,
        icon: Icon(widget.primaryIcon, size: 20),
        label: Text(widget.primaryLabel, textAlign: TextAlign.center),
      ),
      if (widget.secondaryLabel != null)
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: AppTheme.primary,
            minimumSize: const Size.fromHeight(48),
          ),
          onPressed: widget.onSecondary,
          child: Text(widget.secondaryLabel!, textAlign: TextAlign.center),
        )
      else
        const SizedBox(height: 12),
    ];
    const padding = EdgeInsets.fromLTRB(20, 8, 20, 8);

    return Card(
      elevation: 6,
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxHeight < _minHeightForFixedButtons) {
            return Scrollbar(
              thumbVisibility: true,
              controller: _scroll,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [texts, ...buttons],
                ),
              ),
            );
          }
          return Padding(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: SingleChildScrollView(child: texts)),
                ...buttons,
              ],
            ),
          );
        },
      ),
    );
  }
}
