import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/error_message.dart';
import '../../core/utils/submission_id.dart';
import '../../data/models/review.dart';
import '../../data/repositories/review_repository.dart';
import '../../providers/auth_provider.dart';
import '../screens/auth/login_screen.dart';
import 'app_sheet.dart';

const reviewReportLoginMessage = '신고는 로그인이 필요해요';
const ownReviewMessage = '내가 쓴 리뷰는 신고할 수 없어요';

/// 신고하는 이유. 이용약관의 '올리면 안 되는 내용'과 맞춘다.
const reviewReportReasons = [
  '욕설·비방·혐오',
  '음란·폭력',
  '광고·도배',
  '개인정보 노출',
  '거짓이거나 관련 없는 내용',
  '기타',
];

/// 리뷰나 작성자를 신고하는 창. 로그인한 뒤에 연다.
Future<void> showReviewReportSheet(
  BuildContext context, {
  required Review review,
  required ReviewReportTarget target,
}) {
  final (title, body) = switch (target) {
    ReviewReportTarget.review => ('리뷰 신고', '이 리뷰의 글과 사진을 신고합니다.'),
    ReviewReportTarget.author => (
        '작성자 신고',
        '${review.userNickname ?? '익명'}님을 신고합니다.',
      ),
  };
  return showAppSheet<void>(
    context,
    title: title,
    body: body,
    builder: (_) => _ReviewReportForm(review: review, target: target),
  );
}

class _ReviewReportForm extends ConsumerStatefulWidget {
  const _ReviewReportForm({required this.review, required this.target});

  final Review review;
  final ReviewReportTarget target;

  @override
  ConsumerState<_ReviewReportForm> createState() => _ReviewReportFormState();
}

class _ReviewReportFormState extends ConsumerState<_ReviewReportForm> {
  String? _reason;
  String? _error;
  bool _isSending = false;
  final _submissionId = SubmissionId();

  /// 고른 이유는 이 창에 남는다. 로그인 창이 닫히면 이어서 보내면 된다.
  void _askLogin() =>
      showLoginBottomSheet(context, message: reviewReportLoginMessage);

  /// 이 창이 맨 위에 있는지. 닫히는 중이면 false.
  bool get _isOpen => mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _send() async {
    final reason = _reason;
    if (_isSending || reason == null) return;
    setState(() {
      _isSending = true;
      _error = null;
    });
    // 보내는 사이 이 창을 닫아도 결과는 알린다.
    final messenger = ScaffoldMessenger.of(context);
    final client = ref.read(supabaseClientProvider);
    final review = widget.review;
    try {
      final userId = await signedInUserId(client);
      if (userId == null) {
        _loginExpired(messenger);
        return;
      }
      if (userId == review.userId) {
        // 창을 연 뒤 리뷰를 쓴 계정으로 다시 로그인한 경우
        _fail(messenger, ownReviewMessage);
        return;
      }
      await ReviewRepository(client).report(
        id: _submissionId.forContent([userId, reason]),
        review: review,
        target: widget.target,
        userId: userId,
        reason: reason,
      );
      // 이미 닫히는 중이면 또 닫지 않는다. 아래에 있는 상세 화면이 닫힌다.
      if (mounted && _isOpen) Navigator.pop(context);
      messenger.showSnackBar(
        const SnackBar(content: Text('신고가 접수되었습니다. 운영팀이 확인합니다.')),
      );
    } catch (e) {
      if (client.auth.currentUser == null) {
        _loginExpired(messenger);
      } else {
        _fail(messenger, '접수하지 못했어요. ${userErrorMessage(e)}');
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  void _loginExpired(ScaffoldMessengerState messenger) {
    if (_isOpen) {
      _askLogin();
    } else {
      _fail(messenger, '접수하지 못했어요. 로그인이 만료됐어요. 다시 로그인해 주세요.');
    }
  }

  /// 알림줄은 이 창에 가려지므로 창 안에 적는다. 닫히는 중이면 알림줄로 알린다.
  void _fail(ScaffoldMessengerState messenger, String message) {
    if (_isOpen) {
      setState(() => _error = message);
    } else {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('신고하는 이유', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, box) => Wrap(
              spacing: 8,
              children: [
                for (final reason in reviewReportReasons)
                  ChoiceChip(
                    // 글자가 크면 자르지 않고 줄을 바꾼다. 칩은 안쪽 여백을 빼지 않은
                    // 폭으로 높이를 재므로, 여백을 뺀 폭을 미리 정해 준다.
                    label: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth - 40),
                      child: Text(reason, maxLines: 3, softWrap: true),
                    ),
                    selected: _reason == reason,
                    selectedColor: AppTheme.primary,
                    // 고를 때 폭이 바뀌어 다른 이유의 자리가 밀리지 않게 한다.
                    showCheckmark: false,
                    labelStyle: TextStyle(
                      fontSize: 13,
                      color: _reason == reason
                          ? Colors.white
                          : AppTheme.textPrimary,
                      fontWeight: _reason == reason
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                    onSelected: _isSending
                        ? null
                        : (_) => setState(() => _reason = reason),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (error != null) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: const TextStyle(fontSize: 13, color: AppTheme.error),
              ),
            ),
            const SizedBox(height: 12),
          ],
          ElevatedButton(
            onPressed: _isSending || _reason == null ? null : _send,
            child: _isSending
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  )
                : const Text('신고하기'),
          ),
          const SizedBox(height: 12),
          const Text(
            '운영팀이 확인하고, 이용약관에 어긋나면 리뷰를 삭제합니다. '
            '신고한 사실은 작성자에게 알리지 않습니다.',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
