import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../providers/block_provider.dart';

/// 차단한 작성자를 보고 해제하는 화면. 로그인하지 않아도 쓴다.
class BlockedUsersScreen extends ConsumerWidget {
  const BlockedUsersScreen({super.key});

  Future<void> _unblock(
    BuildContext context,
    WidgetRef ref,
    BlockedUser user,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = '차단을 해제했어요';
    try {
      await ref.read(blockListProvider.notifier).unblock(user.id);
    } catch (_) {
      message = '해제하지 못했어요. 잠시 후 다시 시도해 주세요.';
    }
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final users = ref.watch(blockListProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('차단한 작성자')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              '차단한 작성자의 리뷰는 이 기기에서 보이지 않습니다.',
              style: TextStyle(fontSize: 14, color: AppTheme.textSecondary),
            ),
            if (users.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 48),
                child: Text(
                  '차단한 작성자가 없어요',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              )
            else
              Container(
                margin: const EdgeInsets.only(top: 16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.divider),
                ),
                child: Column(
                  children: [
                    for (final user in users)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.person,
                              color: AppTheme.textSecondary,
                            ),
                            const SizedBox(width: 14),
                            Expanded(child: Text(user.nickname)),
                            TextButton(
                              onPressed: () => _unblock(context, ref, user),
                              child: Text(
                                '해제',
                                semanticsLabel: '${user.nickname}님 차단 해제',
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
