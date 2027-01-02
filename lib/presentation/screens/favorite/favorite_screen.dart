import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/car_wash.dart';
import '../../../providers/favorite_provider.dart';
import '../../widgets/contact_actions.dart';

class FavoriteScreen extends ConsumerWidget {
  const FavoriteScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favoritesAsync = ref.watch(favoriteProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('즐겨찾기')),
      body: favoritesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => const Center(
          child: Text('즐겨찾기를 불러오지 못했어요'),
        ),
        data: (favorites) {
          if (favorites.isEmpty) {
            return const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.favorite_border,
                      size: 64, color: AppTheme.textSecondary),
                  SizedBox(height: 16),
                  Text(
                    '즐겨찾기한 세차장이 없습니다.',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                  SizedBox(height: 8),
                  Text(
                    '세차장 상세 화면에서 ♥를 눌러 추가해보세요.',
                    style: TextStyle(
                        color: AppTheme.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: favorites.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final cw = favorites[index];
              return Dismissible(
                key: ValueKey(cw.id),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  decoration: BoxDecoration(
                    color: Colors.red.shade400,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.delete_outline,
                      color: Colors.white, size: 28),
                ),
                onDismissed: (_) {
                  ref
                      .read(favoriteProvider.notifier)
                      .removeFavorite(cw.id);
                },
                child: Card(
                  child: Column(
                    children: [
                      ListTile(
                        contentPadding: const EdgeInsets.all(12),
                        leading: Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE3F2FD),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: cw.images.isNotEmpty
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Image.network(
                                    cw.images.first,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => const Icon(
                                      Icons.local_car_wash,
                                      color: AppTheme.primary,
                                    ),
                                  ),
                                )
                              : const Icon(
                                  Icons.local_car_wash,
                                  color: AppTheme.primary,
                                ),
                        ),
                        title: Text(
                          cw.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          cw.isListed
                              ? cw.roadAddress ?? cw.address
                              : '${cw.isClosed ? '목록에서 제외된 곳' : '지금은 목록에 없는 곳'}'
                                  ' · ${cw.roadAddress ?? cw.address}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right,
                          color: AppTheme.textSecondary,
                        ),
                        onTap: () => context.push(AppRoutes.detailPath(cw.id)),
                      ),
                      const Divider(),
                      _Actions(carWash: cw),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ── 카드 아래 전화·길찾기 ──────────────────────────────────────────────────────
class _Actions extends ConsumerWidget {
  const _Actions({required this.carWash});

  final CarWash carWash;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phone = carWash.phone?.trim() ?? '';
    final style = TextButton.styleFrom(
      foregroundColor: AppTheme.primary,
      minimumSize: const Size.fromHeight(48),
    );
    // 카드마다 같은 버튼이 있으므로 화면 읽기에는 어느 곳인지 함께 알린다.
    return Row(
      children: [
        if (phone.isNotEmpty)
          Expanded(
            child: TextButton.icon(
              style: style,
              onPressed: () => callPhone(context, phone),
              icon: const Icon(Icons.phone_outlined, size: 18),
              label: Text('전화', semanticsLabel: '${carWash.name} 전화 걸기'),
            ),
          ),
        Expanded(
          child: TextButton.icon(
            style: style,
            onPressed: () => openDirections(context, ref, carWash),
            icon: const Icon(Icons.directions, size: 18),
            label: Text('길찾기', semanticsLabel: '${carWash.name} 길찾기'),
          ),
        ),
      ],
    );
  }
}
