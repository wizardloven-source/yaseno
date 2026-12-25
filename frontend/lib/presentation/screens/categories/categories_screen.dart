// ============================================================================
// CategoriesScreen — إدارة تصنيفات المنتجات (RTL)
// ============================================================================
// لا توجد نقطة نهاية /api/categories على الخادم؛ حقل التصنيف نصّي على المنتج
// (`products.category`). لذلك تُشتق التصنيفات هنا من الأصناف الفعلية، وتُعرض
// مع عدد الأصناف وإجمالي الكميات وقيمة المخزون — أي أن الشاشة «مرآة» لواقع
// البيانات لا مصدر حقيقة مستقل، ما يمنع تعارض التصنيفات.
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../data/models/product_model.dart';
import '../../../data/repositories/product_repository.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/app_table.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// صف تصنيف مجمّع من الأصناف.
class _CategoryRow {
  final String name;
  final int productCount;
  final int totalQty;
  final Decimal stockValue;

  const _CategoryRow({
    required this.name,
    required this.productCount,
    required this.totalQty,
    required this.stockValue,
  });
}

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  final _searchController = TextEditingController();

  bool _loading = true;
  String? _error;
  String _query = '';
  List<_CategoryRow> _rows = const [];
  int _unclassified = 0;
  int _totalProducts = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final products = await ProductRepository.getProducts(
        includeInactive: true,
        limit: 2000,
      );

      final Map<String, List<Product>> grouped = {};
      for (final p in products) {
        final name = (p.category ?? '').trim();
        final key = name.isEmpty ? 'غير مصنّف' : name;
        grouped.putIfAbsent(key, () => []).add(p);
      }

      final rows = <_CategoryRow>[];
      var unclassified = 0;
      for (final entry in grouped.entries) {
        var qty = 0;
        var value = Decimal.zero;
        for (final p in entry.value) {
          qty += p.stockQuantity;
          value += p.unitPrice * Decimal.fromInt(p.stockQuantity);
        }
        if (entry.key == 'غير مصنّف') unclassified = entry.value.length;
        rows.add(_CategoryRow(
          name: entry.key,
          productCount: entry.value.length,
          totalQty: qty,
          stockValue: value,
        ));
      }
      rows.sort((a, b) => b.productCount.compareTo(a.productCount));

      if (!mounted) return;
      setState(() {
        _rows = rows;
        _unclassified = unclassified;
        _totalProducts = products.length;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _loading = false;
      });
    }
  }

  List<_CategoryRow> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _rows;
    return _rows.where((r) => r.name.toLowerCase().contains(q)).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.scaffoldFor(context),
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s5, AppDimens.s4, AppDimens.s5, AppDimens.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.isDark(context)
                      ? AppColors.darkPrimaryContainer
                      : AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                ),
                child: Icon(Icons.category_outlined,
                    size: 20, color: AppColors.primaryTextFor(context)),
              ),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تصنيفات المنتجات',
                      style: AppTextStyles.headlineSmallFor(context)
                          .copyWith(fontSize: 20, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      _loading
                          ? 'جارٍ التحميل...'
                          : '${_rows.length} تصنيفاً — $_totalProducts صنفاً',
                      style: AppTextStyles.bodySmallFor(context),
                    ),
                  ],
                ),
              ),
              if (!_loading && _unclassified > 0)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: AppDimens.s2),
                  child: Tooltip(
                    message: '$_unclassified صنفاً بدون تصنيف',
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.warningContainerFor(context),
                        borderRadius:
                            BorderRadius.circular(AppDimens.radiusChip),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.warning_amber_rounded,
                              size: 14, color: AppColors.warningFor(context)),
                          const SizedBox(width: 4),
                          Text('$_unclassified غير مصنّف',
                              style: AppTextStyles.labelSmall.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppColors.warningFor(context),
                              )),
                        ],
                      ),
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'تحديث',
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          AppTableToolbar(
            searchController: _searchController,
            searchHint: 'بحث في التصنيفات...',
            onSearchChanged: (v) => setState(() => _query = v),
            actions: [
              OutlinedButton.icon(
                onPressed: () => context.go('/products'),
                icon: const Icon(Icons.inventory_2_outlined, size: 17),
                label: const Text('إدارة المنتجات'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppDimens.s4),
        child: LoadingState(skeletonLines: 4, message: 'جارٍ تحميل التصنيفات...'),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_outlined,
                  size: 40, color: AppColors.dangerFor(context)),
              const SizedBox(height: AppDimens.s3),
              Text('تعذّر تحميل التصنيفات',
                  style: AppTextStyles.titleSmallFor(context)
                      .copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: AppDimens.s2),
              Text(_error!,
                  style: AppTextStyles.bodySmallFor(context),
                  textAlign: TextAlign.center),
              const SizedBox(height: AppDimens.s4),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }

    if (_rows.isEmpty) {
      return EmptyState(
        icon: Icons.category_outlined,
        title: 'لا توجد تصنيفات بعد',
        message: 'تُبنى التصنيفات تلقائياً من حقل «التصنيف» في نموذج المنتج. '
            'أضف منتجاً وحدّد تصنيفه ليظهر هنا.',
        actionLabel: 'إضافة أول منتج',
        onAction: () => context.go('/products/create'),
      );
    }

    return Padding(
      padding:
          const EdgeInsets.fromLTRB(AppDimens.s5, 0, AppDimens.s5, AppDimens.s4),
      child: AppTable<_CategoryRow>(
        expand: true,
        columns: const [
          AppTableColumn(label: 'التصنيف', key: 'name', flex: 3),
          AppTableColumn(
              label: 'عدد الأصناف', key: 'count', flex: 1, numeric: true),
          AppTableColumn(
              label: 'إجمالي الكمية', key: 'qty', flex: 1, numeric: true),
          AppTableColumn(
              label: 'قيمة المخزون', key: 'value', flex: 2, numeric: true),
          AppTableColumn(label: 'إجراءات', key: 'actions', width: 92),
        ],
        rows: _filtered,
        emptyPlaceholder: Text(
          'لا توجد تصنيفات مطابقة لـ «$_query»',
          style: AppTextStyles.bodySmallFor(context),
        ),
        onRowDoubleTap: (_) => context.go('/products'),
        cells: (row, col) {
          switch (col.key) {
            case 'name':
              return Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: AppColors.isDark(context)
                          ? AppColors.darkPrimaryContainer
                          : AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                    ),
                    child: Icon(Icons.folder_outlined,
                        size: 15, color: AppColors.primaryTextFor(context)),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Flexible(
                    child: Text(
                      row.name,
                      style: AppTextStyles.bodyMediumFor(context)
                          .copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              );
            case 'count':
              return Text(
                '${row.productCount}',
                style: AppTextStyles.moneyCellFor(context)
                    .copyWith(fontWeight: FontWeight.w700),
              );
            case 'qty':
              return Text(
                formatMoney(row.totalQty),
                style: AppTextStyles.moneyCellFor(context),
              );
            case 'value':
              return Text(
                formatMoneyCurrency(row.stockValue),
                style: AppTextStyles.moneyCellFor(context)
                    .copyWith(fontWeight: FontWeight.w600),
              );
            case 'actions':
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'عرض الأصناف',
                    iconSize: 17,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => context.go('/products'),
                    icon: const Icon(Icons.open_in_new, size: 17),
                  ),
                  IconButton(
                    tooltip: 'إحصاءات التصنيف',
                    iconSize: 17,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showStats(context, row),
                    icon: const Icon(Icons.info_outline, size: 17),
                  ),
                ],
              );
          }
          return const SizedBox.shrink();
        },
      ),
    );
  }

  void _showStats(BuildContext context, _CategoryRow row) {
    final avg =
        row.productCount == 0 ? Decimal.zero : row.stockValue / Decimal.fromInt(row.productCount);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(row.name),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _statLine(ctx, 'عدد الأصناف', '${row.productCount}'),
              _statLine(ctx, 'إجمالي الكمية', formatMoney(row.totalQty)),
              _statLine(ctx, 'قيمة المخزون', formatMoneyCurrency(row.stockValue)),
              _statLine(ctx, 'متوسط قيمة الصنف', formatMoneyCurrency(avg)),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              context.go('/products');
            },
            child: const Text('عرض المنتجات'),
          ),
        ],
      ),
    );
  }

  Widget _statLine(BuildContext ctx, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
              child: Text(label, style: AppTextStyles.bodySmallFor(ctx))),
          Text(
            value,
            style: AppTextStyles.moneyCellFor(ctx)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
