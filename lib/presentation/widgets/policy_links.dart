import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';

/// 이용약관·개인정보처리방침 문서를 브라우저로 연다.
Future<void> openPolicyPage(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    if (await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    )) {
      return;
    }
  } catch (e) {
    debugPrint('문서 열기 실패: ${e.runtimeType}');
  }
  messenger.showSnackBar(const SnackBar(content: Text('페이지를 열 수 없어요')));
}

/// 로그인 화면의 동의 안내.
class LoginPolicyText extends StatelessWidget {
  const LoginPolicyText({super.key});

  @override
  Widget build(BuildContext context) => const _LinkedText(
        fontSize: 11,
        parts: [
          ('로그인하면 ', null),
          ('이용약관', AppConstants.termsUrl),
          ('에 동의하고\n', null),
          ('개인정보처리방침', AppConstants.privacyPolicyUrl),
          ('을 확인한 것으로 봅니다.', null),
        ],
      );
}

/// 리뷰 등록 단추 위의 동의 안내. 이미 로그인해 둔 사람은 로그인 화면을 다시 보지 않는다.
class ReviewPolicyText extends StatelessWidget {
  const ReviewPolicyText({super.key});

  @override
  Widget build(BuildContext context) => const _LinkedText(
        fontSize: 12,
        parts: [
          ('리뷰를 등록하면 ', null),
          ('이용약관', AppConstants.termsUrl),
          ('에 동의한 것으로 봅니다.', null),
        ],
      );
}

/// 문장 속 일부를 누르면 문서가 열리는 글. 주소가 있는 조각이 링크다.
class _LinkedText extends StatefulWidget {
  const _LinkedText({required this.parts, required this.fontSize});

  final List<(String, String?)> parts;
  final double fontSize;

  @override
  State<_LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<_LinkedText> {
  late final _spans = [
    for (final (text, url) in widget.parts)
      TextSpan(
        text: text,
        recognizer: url == null
            ? null
            : (TapGestureRecognizer()
              ..onTap = () => openPolicyPage(context, url)),
        style: url == null
            ? null
            : const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppTheme.primary,
                decoration: TextDecoration.underline,
                decorationColor: AppTheme.primary,
              ),
      ),
  ];

  @override
  void dispose() {
    for (final span in _spans) {
      span.recognizer?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text.rich(
        TextSpan(children: _spans),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: widget.fontSize,
          // 손가락으로 누를 수 있게 줄 사이를 넓힌다.
          height: 2.2,
          color: AppTheme.textSecondary,
        ),
      );
}
