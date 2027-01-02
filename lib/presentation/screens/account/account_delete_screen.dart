import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/block_provider.dart';
import '../../../providers/favorite_provider.dart';

/// 계정 삭제(회원 탈퇴) 화면.
/// 삭제되는 데이터를 안내하고, 확인 체크 + 최종 확인 다이얼로그를 거쳐 삭제한다.
class AccountDeleteScreen extends ConsumerStatefulWidget {
  const AccountDeleteScreen({super.key});

  @override
  ConsumerState<AccountDeleteScreen> createState() =>
      _AccountDeleteScreenState();
}

class _AccountDeleteScreenState extends ConsumerState<AccountDeleteScreen> {
  bool _agreed = false;
  bool _deleting = false;

  static const _items = <(IconData, String, String)>[
    (Icons.badge_outlined, '프로필', '닉네임과 로그인 계정 정보'),
    (Icons.favorite_border, '즐겨찾기', '저장한 세차장 목록'),
    (Icons.rate_review_outlined, '리뷰', '작성한 리뷰와 첨부한 사진'),
    (Icons.edit_note, '제보와 신고', '보낸 정보 수정 제보와 리뷰·작성자 신고'),
    (Icons.block, '차단 목록', '이 기기에서 차단한 작성자'),
  ];

  /// 연결을 직접 끊는 곳
  /// - https://support.apple.com/ko-kr/102571
  /// - https://developers.kakao.com/docs/latest/ko/kakaologin/utilize (연결된 서비스 관리)
  static const _appleSettings = '설정 > 내 이름 > Apple로 로그인';
  static const _kakaoSettings =
      '카카오톡 더보기 > 설정 > 카카오계정 > 계정 이용 > 연결된 서비스 관리';

  /// 계정을 지운 뒤의 안내. 서버가 끊었다고 알린 연결만 끊은 것으로 본다.
  static String _doneText(Set<String> providers, DeleteResult result) {
    const done = '인포워시에 저장된 계정 정보를 삭제했습니다.';
    final left = providers.difference(result.unlinked);
    String names(Set<String> which) => [
          if (which.contains('kakao')) '카카오',
          if (which.contains('apple')) 'Apple',
        ].join('와 ');
    if (left.isEmpty) {
      return '인포워시에 저장된 계정 정보를 삭제하고 ${names(providers)} 연결을 끊었습니다.';
    }
    // 연결을 끊으면 다른 앱의 로그인이 풀릴 수 있어 끊으라고 하지 않는다.
    if (result.loginKept) {
      return '$done 운영팀의 다른 앱에서 쓰고 있어 로그인 계정과 ${names(left)} 연결은 남겼습니다.';
    }
    final places = [
      if (left.contains('kakao')) _kakaoSettings,
      if (left.contains('apple')) _appleSettings,
    ].join(', ');
    return '$done ${names(left)} 연결은 남아 있습니다. $places에서 끊을 수 있습니다.';
  }

  /// Apple 확인을 닫았거나 실패했을 때. Apple 계정을 확인할 수 없는 사람도 계정은 지울 수 있어야 한다.
  Future<bool> _deleteWithoutApple() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apple 확인 없이 삭제할까요?'),
        content: const Text(
          '계정과 데이터는 삭제되지만 Apple 연결은 남습니다. 연결은 $_appleSettings에서 끊을 수 있습니다.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('그만두기'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppTheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('그대로 삭제'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// 로그인 수단을 알 수 없으면 카카오로 본다. Apple 로그인이 생기기 전에는 카카오뿐이었다.
  static Set<String> _accountProviders(Set<String> providers) {
    final known = providers.intersection(const {'kakao', 'apple'});
    return known.isEmpty ? const {'kakao'} : known;
  }

  Future<void> _confirmAndDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('정말 삭제할까요?'),
        content: const Text('삭제한 계정과 데이터는 되돌릴 수 없습니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('취소'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    // 삭제 성공 시 로그아웃 → 라우터가 이 화면을 홈으로 바꾸므로 미리 잡아둔다.
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    final blocks = ref.read(blockListProvider.notifier);
    final favorites = ref.read(favoriteProvider.notifier);

    final auth = ref.read(authNotifierProvider.notifier);
    final providers = _accountProviders(ref.read(loginProvidersProvider));
    final usesApple = providers.contains('apple');

    setState(() => _deleting = true);
    String? appleCode;
    if (usesApple && appleLoginAvailable) {
      try {
        appleCode = await auth.appleCodeForDeletion();
      } catch (e) {
        // 기기에 Apple 계정이 없을 때도 여기로 온다. 로그인하고 다시 올 수 있게 묻는다.
        debugPrint('Apple 확인 실패: ${e.runtimeType}');
      }
      if (!mounted) return;
      if (appleCode == null && !await _deleteWithoutApple()) {
        if (mounted) setState(() => _deleting = false);
        return;
      }
      if (!mounted) return;
    }
    final result = await auth.deleteAccount(appleCode: appleCode);

    if (result.error == null) {
      // 이 기기에만 있는 데이터도 안내한 대로 지운다. 실패해도 계정은 이미 지워졌다.
      // 하나가 실패해도 나머지는 지운다.
      for (final clear in [blocks.clear, favorites.clearAll]) {
        try {
          await clear();
        } catch (e) {
          debugPrint('기기 데이터 정리 실패: ${e.runtimeType}');
        }
      }
      router.go(AppRoutes.home);
      final text = _doneText(providers, result);
      messenger.showSnackBar(
        SnackBar(
          content: Text(text),
          duration: Duration(seconds: text.length > 50 ? 10 : 4),
        ),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _deleting = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text('계정을 삭제하지 못했습니다. 잠시 후 다시 시도해 주세요. (${result.error})'),
        duration: const Duration(seconds: 6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nickname = ref.watch(userNicknameProvider).valueOrNull ?? '사용자';
    final theme = Theme.of(context);
    final providers = _accountProviders(ref.watch(loginProvidersProvider));
    final usesApple = providers.contains('apple');
    final usesKakao = providers.contains('kakao');
    final names = [if (usesKakao) '카카오', if (usesApple) 'Apple'];
    final account = names.join('나 ');
    final link = names.join(', ');

    return Scaffold(
      appBar: AppBar(title: const Text('계정 삭제')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
          children: [
            Text('$nickname님의 계정을 삭제합니다',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
              '계정을 삭제하면 아래 정보가 모두 지워지며 복구할 수 없습니다.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 20),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.divider),
              ),
              child: Column(
                children: [
                  for (final (icon, title, desc) in _items)
                    ListTile(
                      leading: Icon(icon, color: AppTheme.primary),
                      title: Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(desc),
                      dense: true,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '• 세차장 정보(지도·목록)는 로그인 없이 계속 이용할 수 있습니다.\n'
              '${usesApple && appleLoginAvailable ? '• 삭제하기 전에 Apple 계정을 한 번 더 확인합니다. Apple 연결을 끊는 데만 씁니다.\n' : ''}'
              '• 인포워시와 $link 연결도 끊습니다. 끊지 못하면 직접 끊는 방법을 알려 드립니다.\n'
              '• 같은 $account 계정으로 운영팀의 다른 앱도 쓰고 있으면 인포워시 자료만 지우고, '
              '그 앱에서 쓰는 로그인 계정과 연결은 남깁니다.\n'
              '• 같은 $account 계정으로 다시 로그인하면 새 프로필로 시작합니다.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: AppTheme.textSecondary, height: 1.6),
            ),
            const SizedBox(height: 20),
            CheckboxListTile(
              value: _agreed,
              onChanged: _deleting
                  ? null
                  : (v) => setState(() => _agreed = v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: const Text('위 내용을 확인했으며 계정 삭제에 동의합니다'),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 52,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.error,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: AppTheme.divider,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: (_agreed && !_deleting) ? _confirmAndDelete : null,
                child: _deleting
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.5, color: Colors.white),
                      )
                    : const Text('계정 삭제',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 16),
            // 웹 삭제 화면은 카카오 로그인만 받는다.
            if (usesKakao)
              Center(
                child: TextButton(
                  onPressed: () => launchUrl(
                    Uri.parse(AppConstants.accountDeletionUrl),
                    mode: LaunchMode.externalApplication,
                  ),
                  child: const Text('앱 없이 삭제 요청하기 (웹 안내)'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
