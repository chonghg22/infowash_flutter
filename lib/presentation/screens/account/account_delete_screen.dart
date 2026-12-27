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

    setState(() => _deleting = true);
    final error =
        await ref.read(authNotifierProvider.notifier).deleteAccount();

    if (error == null) {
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
      messenger.showSnackBar(
        const SnackBar(content: Text('인포워시에 저장된 계정 정보를 삭제했습니다.')),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _deleting = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text('계정을 삭제하지 못했습니다. 잠시 후 다시 시도해 주세요. ($error)'),
        duration: const Duration(seconds: 6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nickname = ref.watch(userNicknameProvider).valueOrNull ?? '사용자';
    final theme = Theme.of(context);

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
              '• 같은 카카오 계정으로 운영팀의 다른 앱도 쓰고 있으면 인포워시 자료만 지우고, '
              '그 앱에서 쓰는 로그인 계정은 남깁니다.\n'
              '• 같은 카카오 계정으로 다시 로그인하면 새 프로필로 시작합니다.',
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
