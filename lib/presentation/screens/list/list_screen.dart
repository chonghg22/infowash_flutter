import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/region.dart';
import '../../../providers/list_provider.dart';
import '../../widgets/car_wash_card.dart';

class ListScreen extends ConsumerStatefulWidget {
  const ListScreen({super.key});

  @override
  ConsumerState<ListScreen> createState() => _ListScreenState();
}

class _ListScreenState extends ConsumerState<ListScreen> {
  // 검색어는 탭을 옮겨도 유지되므로 검색창도 같은 값으로 시작한다.
  late final _searchController = TextEditingController(
    text: ref.read(listFilterStateProvider).searchQuery,
  );
  Timer? _searchLogTimer;

  /// 지금 고른 시·도 칩. 지도에서 지역을 골라 들어오면 화면 밖에 있을 수 있다.
  final _selectedCityKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _selectedCityKey.currentContext;
      if (chip != null) Scrollable.ensureVisible(chip, alignment: 0.5);
    });
  }

  @override
  void dispose() {
    _searchLogTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  /// 측정: 현재 필터 결과 건수(0건/1건 이상)만 보낸다. 검색어·지역명은 보내지 않는다.
  void _logSearch(String kind) {
    final count = ref.read(filteredCarWashListProvider).valueOrNull?.length;
    Analytics.instance.listSearch(kind: kind, count: count);
  }

  /// 글자마다 보내지 않도록 입력이 1.5초 멈췄을 때 한 번만 보낸다.
  void _onSearchChanged(String v) {
    ref
        .read(listFilterStateProvider.notifier)
        .update((s) => s.copyWith(searchQuery: v));
    _searchLogTimer?.cancel();
    if (v.trim().isEmpty) return;
    _searchLogTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) _logSearch('text');
    });
  }

  void _selectCity(String? city) {
    ref.read(listFilterStateProvider.notifier).update(
          (s) => s.copyWith(
            selectedCity: city,
            selectedDistrict: null, // 시 변경 시 구 초기화
          ),
        );
    if (city != null) _logSearch('city');
  }

  void _selectDistrict(String? district) {
    ref.read(listFilterStateProvider.notifier).update(
          (s) => s.copyWith(selectedDistrict: district),
        );
    if (district != null) _logSearch('district');
  }

  Future<void> _refresh() async {
    try {
      ref.invalidate(allCarWashListProvider);
      await ref.read(allCarWashListProvider.future);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('새로고침하지 못했어요. 이전 목록을 보여 드려요.')),
      );
    }
  }

  void _resetAll() {
    _searchController.clear();
    ref.read(listFilterStateProvider.notifier).state =
        const ListFilterState();
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(listFilterStateProvider);
    final filteredAsync = ref.watch(filteredCarWashListProvider);
    final districts = filter.selectedCity != null
        ? ref.watch(districtListProvider(filter.selectedCity!))
        : <String>[];
    // 기본 글자 크기에서 48. 글자를 키우면 칩이 잘리지 않게 함께 커진다.
    final chipRowHeight = 28 + MediaQuery.textScalerOf(context).scale(20);

    return Scaffold(
      appBar: AppBar(title: const Text('세차장 목록')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 텍스트 검색바 ────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: '세차장 이름 또는 주소 검색',
                prefixIcon:
                    const Icon(Icons.search, color: AppTheme.primary),
                suffixIcon: filter.searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: '검색어 지우기',
                        onPressed: () {
                          _searchController.clear();
                          ref
                              .read(listFilterStateProvider.notifier)
                              .update((s) => s.copyWith(searchQuery: ''));
                        },
                      )
                    : null,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: Colors.white,
              ),
              onChanged: _onSearchChanged,
            ),
          ),

          // ── 1단계: 시/도 선택 칩 ────────────────────────────────
          SizedBox(
            height: chipRowHeight,
            // 화면 밖의 칩으로도 옮겨 갈 수 있게 17개를 모두 만들어 둔다.
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // 전체 칩
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _CityChip(
                    label: '전체',
                    selected: filter.selectedCity == null,
                    onTap: () => _selectCity(null),
                  ),
                ),
                ...cityNames.map((city) => Padding(
                      key: filter.selectedCity == city
                          ? _selectedCityKey
                          : null,
                      padding: const EdgeInsets.only(right: 8),
                      child: _CityChip(
                        label: city,
                        selected: filter.selectedCity == city,
                        onTap: () => filter.selectedCity == city
                            ? _selectCity(null)
                            : _selectCity(city),
                      ),
                    )),
              ]),
            ),
          ),

          // ── 2단계: 구/군 선택 칩 (AnimatedSize) ─────────────────
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeInOut,
            child: filter.selectedCity == null || districts.isEmpty
                ? const SizedBox.shrink()
                : SizedBox(
                    height: chipRowHeight,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        // 시 전체 칩
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _DistrictChip(
                            label: '${filter.selectedCity} 전체',
                            selected: filter.selectedDistrict == null,
                            onTap: () => _selectDistrict(null),
                          ),
                        ),
                        ...districts.map((d) => Padding(
                              padding:
                                  const EdgeInsets.only(right: 8),
                              child: _DistrictChip(
                                label: d,
                                selected:
                                    filter.selectedDistrict == d,
                                onTap: () =>
                                    filter.selectedDistrict == d
                                        ? _selectDistrict(null)
                                        : _selectDistrict(d),
                              ),
                            )),
                      ],
                    ),
                  ),
          ),

          const Divider(height: 1),

          // ── 결과 수 + 현재 선택 지역 표시 ───────────────────────
          filteredAsync.when(
            data: (list) => Padding(
              padding: const EdgeInsets.only(left: 16, right: 4),
              child: Row(
                children: [
                  const SizedBox(height: 48),
                  Expanded(
                    child: Text(
                      _buildCountLabel(filter, list.length),
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (filter.selectedCity != null ||
                      filter.searchQuery.isNotEmpty)
                    Semantics(
                      button: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _resetAll,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: 12, vertical: 16),
                          child: Text(
                            '초기화',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            loading: () => const SizedBox(height: 48),
            error: (_, __) => const SizedBox(height: 48),
          ),

          // ── 목록 본문 ─────────────────────────────────────────────
          Expanded(
            child: filteredAsync.when(
              // 오류 화면에서 다시 시도하면 로딩을 보여 준다.
              skipLoadingOnRefresh: false,
              loading: () =>
                  const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 48, color: AppTheme.error),
                    const SizedBox(height: 12),
                    const Text(
                      '데이터를 불러올 수 없습니다',
                      style:
                          TextStyle(color: AppTheme.textSecondary),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: () =>
                          ref.invalidate(allCarWashListProvider),
                      child: const Text('다시 시도'),
                    ),
                  ],
                ),
              ),
              data: (list) {
                if (list.isEmpty) {
                  // 글자가 크고 화면이 작아도 초기화 버튼까지 내려갈 수 있게 한다.
                  return Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.search_off,
                              size: 64,
                              color: AppTheme.textSecondary),
                          const SizedBox(height: 16),
                          Text(
                            _buildEmptyLabel(filter),
                            style: const TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: _resetAll,
                            child: const Text('필터 초기화'),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView.separated(
                    padding:
                        const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: list.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final carWash = list[index];
                      return MergeSemantics(
                        child: Semantics(
                          button: true,
                          child: GestureDetector(
                            onTap: () => context
                                .push(AppRoutes.detailPath(carWash.id)),
                            child: CarWashCard(carWash: carWash),
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String _buildCountLabel(ListFilterState filter, int count) {
    final city = filter.selectedCity;
    final district = filter.selectedDistrict;
    if (city == null) return '세차장 $count개';
    if (district == null) return '$city 세차장 $count개';
    return '$city > $district 세차장 $count개';
  }

  String _buildEmptyLabel(ListFilterState filter) {
    final city = filter.selectedCity;
    final district = filter.selectedDistrict;
    final q = filter.searchQuery;

    if (q.isNotEmpty) return "'$q' 검색 결과가 없어요";
    if (district != null) return '$city $district\n근처 세차장이 없어요';
    if (city != null) return '$city\n근처 세차장이 없어요';
    return '주변에 세차장이 없어요';
  }
}

// ── 시/도 선택 칩 ─────────────────────────────────────────────────────────────
class _CityChip extends StatelessWidget {
  const _CityChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 보이는 크기는 그대로 두고 줄 높이 전체를 누를 수 있게 한다.
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? AppTheme.primary : Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color:
                  selected ? AppTheme.primary : AppTheme.divider,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: selected ? Colors.white : AppTheme.textSecondary,
              fontWeight:
                  selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}

// ── 구/군 선택 칩 ──────────────────────────────────────────────────────────────
class _DistrictChip extends StatelessWidget {
  const _DistrictChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          // 보이는 크기는 그대로 두고 줄 높이 전체를 누를 수 있게 한다.
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.primary.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? AppTheme.primary : AppTheme.divider,
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: selected ? AppTheme.primary : AppTheme.textSecondary,
              fontWeight:
                  selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}
