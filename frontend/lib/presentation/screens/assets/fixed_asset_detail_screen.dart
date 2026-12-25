// ============================================================================
// FixedAssetDetailScreen — بطاقة الأصل الثابت وسجل الإهلاك (RTL)
// ============================================================================
// تجلب GET /api/assets/{id} وهو يُرجع كائن الأصل مع مصفوفة `schedule`
// (إهلاك كل فترة: المبلغ، المجمع، صافي القيمة الدفترية، هل رُحّل؟) وسجل
// التصرف `disposal_record`.
//
// تعرض الشاشة: مؤشرات سريعة (التكلفة/المجمع/الصافي/العمر)، بيانات الأصل،
// جدول جدولة الإهلاك لـ48 شهراً، وإجراء التصرف في الأصل.
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_table.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/loading_state.dart';
import 'package:provider/provider.dart';

class FixedAssetDetailScreen extends StatefulWidget {
  final String assetId;

  const FixedAssetDetailScreen({super.key, required this.assetId});

  @override
  State<FixedAssetDetailScreen> createState() => _FixedAssetDetailScreenState();
}

class _FixedAssetDetailScreenState extends State<FixedAssetDetailScreen> {
  final _api = ApiService();
  final _searchController = TextEditingController();

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _asset;
  String _query = '';
  bool _onlyUnposted = false;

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
      final res = await _api.get('assets/${widget.assetId}');
      final data = res['data'];
      if (data is! Map) throw Exception('استجابة غير متوقعة من النظام');
      if (!mounted) return;
      setState(() {
        _asset = Map<String, dynamic>.from(data);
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

  String _d(dynamic v) {
    if (v == null) return '—';
    final s = v.toString();
    if (s.isEmpty) return '—';
    try {
      final dt = DateTime.parse(s);
      return DateFormat('yyyy/MM/dd').format(dt);
    } catch (_) {
      return s;
    }
  }

  String _s(dynamic v) {
    final s = (v ?? '').toString().trim();
    return s.isEmpty ? '—' : s;
  }

  List<Map<String, dynamic>> get _schedule {
    final raw = _asset?['schedule'];
    if (raw is! List) return const [];
    var rows = raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (_onlyUnposted) {
      rows = rows.where((r) => r['is_posted'] != true).toList();
    }
    final q = _query.trim();
    if (q.isNotEmpty) {
      rows = rows
          .where((r) =>
              (r['year'] ?? '').toString().contains(q) ||
              (r['month'] ?? '').toString().contains(q) ||
              (r['period'] ?? '').toString().contains(q))
          .toList();
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.scaffoldFor(context),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(AppDimens.s4), child: LoadingState(skeletonLines: 4, message: 'جارٍ تحميل بيانات الأصل...'))
          : _error != null
              ? _buildError()
              : _buildContent(context),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined,
                size: 40, color: AppColors.dangerFor(context)),
            const SizedBox(height: AppDimens.s3),
            Text('تعذّر تحميل بيانات الأصل',
                style: AppTextStyles.titleSmallFor(context)
                    .copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: AppDimens.s2),
            Text(_error!,
                style: AppTextStyles.bodySmallFor(context),
                textAlign: TextAlign.center),
            const SizedBox(height: AppDimens.s4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: () => context.go('/fixed-assets'),
                  icon: const Icon(Icons.arrow_forward, size: 17),
                  label: const Text('العودة للسجل'),
                ),
                const SizedBox(width: AppDimens.s2),
                FilledButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh, size: 17),
                  label: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final a = _asset!;
    final cost = parseMoneyOrZero(a['acquisition_cost']);
    final accum = parseMoneyOrZero(a['accumulated_depreciation']);
    final nbv = a['net_book_value'] != null
        ? parseMoneyOrZero(a['net_book_value'])
        : cost - accum;
    final salvage = parseMoneyOrZero(a['salvage_value']);
    final months = (a['useful_life_months'] as num?)?.toInt() ??
        ((a['useful_life_years'] as num?)?.toInt() ?? 0) * 12;
    final status = (a['status'] ?? '').toString();
    final isDepreciated = a['is_fully_depreciated'] == true;
    final pct = cost > Decimal.zero
        ? (accum / cost).toDouble().clamp(0.0, 1.0)
        : 0.0;

    return Column(
      children: [
        _buildHeader(context, a, status),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
                AppDimens.s5, 0, AppDimens.s5, AppDimens.s5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── مؤشرات سريعة ──
                Row(
                  children: [
                    Expanded(
                      child: _kpi(
                        context,
                        label: 'تكلفة الاقتناء',
                        value: formatMoneyCurrency(cost, currency: a['currency']?.toString()),
                        icon: Icons.payments_outlined,
                        color: AppColors.primaryTextFor(context),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s3),
                    Expanded(
                      child: _kpi(
                        context,
                        label: 'مجمع الإهلاك',
                        value: formatMoneyCurrency(accum, currency: a['currency']?.toString()),
                        icon: Icons.trending_down,
                        color: AppColors.warningFor(context),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s3),
                    Expanded(
                      child: _kpi(
                        context,
                        label: 'صافي القيمة الدفترية',
                        value: formatMoneyCurrency(nbv, currency: a['currency']?.toString()),
                        icon: Icons.account_balance_wallet_outlined,
                        color: AppColors.successFor(context),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s3),
                    Expanded(
                      child: _kpi(
                        context,
                        label: 'القيمة التخريدية',
                        value: formatMoneyCurrency(salvage, currency: a['currency']?.toString()),
                        icon: Icons.savings_outlined,
                        color: AppColors.textMutedFor(context),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.s3),

                // ── شريط الإهلاك ──
                _card(
                  context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('نسبة الإهلاك المتراكم',
                              style: AppTextStyles.titleSmallFor(context)
                                  .copyWith(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700)),
                          const Spacer(),
                          Text('${(pct * 100).toStringAsFixed(1)}%',
                              style: AppTextStyles.moneyCellFor(context)
                                  .copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.primaryTextFor(context))),
                        ],
                      ),
                      const SizedBox(height: AppDimens.s2),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: pct,
                          minHeight: 7,
                          backgroundColor: AppColors.borderFor(context),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            isDepreciated
                                ? AppColors.warningFor(context)
                                : AppColors.primaryTextFor(context),
                          ),
                        ),
                      ),
                      const SizedBox(height: AppDimens.s2),
                      Text(
                        isDepreciated
                            ? 'الأصل مُهلك بالكامل — صافي القيمة الدفترية يساوي القيمة التخريدية.'
                            : 'العمر الإنتاجي: $months شهراً · الطريقة: ${_methodLabel(a['depreciation_method'])}',
                        style: AppTextStyles.bodySmallFor(context),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppDimens.s3),

                // ── بيانات الأصل ──
                _card(
                  context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('بيانات الأصل',
                          style: AppTextStyles.titleSmallFor(context)
                              .copyWith(fontSize: 13, fontWeight: FontWeight.w700)),
                      const SizedBox(height: AppDimens.s3),
                      _infoGrid(context, [
                        ('الكود', _s(a['code'])),
                        ('اسم الأصل', _s(a['name'])),
                        ('التصنيف', _s(a['category'])),
                        ('نوع الأصل', _methodLabel(a['asset_type'])),
                        ('تاريخ الاقتناء', _d(a['acquisition_date'])),
                        ('العملة', _s(a['currency'])),
                        ('الموقع', _s(a['location'])),
                        ('المسؤول', _s(a['responsible_person'])),
                        ('الرقم التسلسلي', _s(a['serial_number'])),
                        ('المورّد', _s(a['supplier_name'])),
                        ('آخر إهلاك', _d(a['last_depreciation_date'])),
                        ('الإهلاك القادم', _d(a['next_depreciation_date'])),
                      ]),
                      if ((a['notes'] ?? '').toString().trim().isNotEmpty) ...[
                        const SizedBox(height: AppDimens.s3),
                        Divider(color: AppColors.borderFor(context), height: 1),
                        const SizedBox(height: AppDimens.s3),
                        Text('ملاحظات',
                            style: AppTextStyles.labelSmall.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textMutedFor(context))),
                        const SizedBox(height: 4),
                        Text(a['notes'].toString(),
                            style: AppTextStyles.bodySmallFor(context)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppDimens.s3),

                // ── سجل التصرف ──
                if (a['disposal_record'] is Map)
                  _card(
                    context,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.info_outline,
                                size: 16, color: AppColors.warningFor(context)),
                            const SizedBox(width: 6),
                            Text('تم التصرف في هذا الأصل',
                                style: AppTextStyles.titleSmallFor(context)
                                    .copyWith(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: AppDimens.s2),
                        ...(() {
                          final dr = Map<String, dynamic>.from(
                              a['disposal_record'] as Map);
                          return [
                            _kv(context, 'تاريخ التصرف', _d(dr['disposal_date'])),
                            _kv(context, 'طريقة التصرف',
                                _methodLabel(dr['disposal_method'])),
                            _kv(context, 'مبلغ البيع',
                                formatMoneyCurrency(dr['sale_amount'] ?? 0)),
                            _kv(context, 'القيمة التخريدية',
                                formatMoneyCurrency(dr['scrap_value'] ?? 0)),
                            if ((dr['reason'] ?? '').toString().isNotEmpty)
                              _kv(context, 'السبب', dr['reason'].toString()),
                          ];
                        })(),
                      ],
                    ),
                  ),
                if (a['disposal_record'] is Map) const SizedBox(height: AppDimens.s3),

                // ── جدول الإهلاك ──
                _buildScheduleSection(context),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildScheduleSection(BuildContext context) {
    final rows = _schedule;
    final all = (_asset?['schedule'] as List?) ?? const [];
    final posted = all
        .whereType<Map>()
        .where((r) => r['is_posted'] == true)
        .length;

    return _card(
      context,
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppDimens.s4, AppDimens.s3, AppDimens.s4, AppDimens.s4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text('جدول الإهلاك',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.titleSmallFor(context)
                          .copyWith(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: AppDimens.s2),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.successContainerFor(context),
                    borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                  ),
                  child: Text('$posted مُرحّل من ${all.length}',
                      style: AppTextStyles.labelSmall.copyWith(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: AppColors.successFor(context))),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.s3),
            AppTableToolbar(
              searchController: _searchController,
              searchHint: 'بحث بالسنة أو الشهر...',
              onSearchChanged: (v) => setState(() => _query = v),
              quickFilters: const [
                AppQuickFilter('كل الفترات', 'all'),
                AppQuickFilter('غير المُرحّلة', 'unposted'),
              ],
              selectedFilter: _onlyUnposted ? 'unposted' : 'all',
              onFilterSelected: (v) =>
                  setState(() => _onlyUnposted = v == 'unposted'),
            ),
            const SizedBox(height: AppDimens.s3),
            SizedBox(
              height: 420,
              child: AppTable<Map<String, dynamic>>(
                expand: true,
                columns: const [
                  AppTableColumn(label: 'الفترة', key: 'period', width: 80),
                  AppTableColumn(label: 'من', key: 'from', width: 110),
                  AppTableColumn(label: 'إلى', key: 'to', width: 110),
                  AppTableColumn(
                      label: 'مبلغ الإهلاك', key: 'amount', flex: 1, numeric: true),
                  AppTableColumn(
                      label: 'مجمع الإهلاك', key: 'accum', flex: 1, numeric: true),
                  AppTableColumn(
                      label: 'صافي القيمة', key: 'nbv', flex: 1, numeric: true),
                  AppTableColumn(label: 'الحالة', key: 'status', width: 100),
                ],
                rows: rows,
                emptyPlaceholder: Text('لا توجد فترات مطابقة',
                    style: AppTextStyles.bodySmallFor(context)),
                cells: (row, col) {
                  switch (col.key) {
                    case 'period':
                      return Text('${row['year']}/${row['month']}',
                          style: AppTextStyles.moneyCellFor(context)
                              .copyWith(fontWeight: FontWeight.w600));
                    case 'from':
                      return Text(_d(row['start_date']),
                          style: AppTextStyles.bodySmallFor(context));
                    case 'to':
                      return Text(_d(row['end_date']),
                          style: AppTextStyles.bodySmallFor(context));
                    case 'amount':
                      return Text(
                          formatMoneyCurrency(row['depreciation_amount'] ?? 0),
                          style: AppTextStyles.moneyCellFor(context));
                    case 'accum':
                      return Text(
                          formatMoneyCurrency(
                              row['accumulated_depreciation'] ?? 0),
                          style: AppTextStyles.moneyCellFor(context));
                    case 'nbv':
                      return Text(
                          formatMoneyCurrency(row['net_book_value'] ?? 0),
                          style: AppTextStyles.moneyCellFor(context)
                              .copyWith(fontWeight: FontWeight.w600));
                    case 'status':
                      final ok = row['is_posted'] == true;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: ok
                              ? AppColors.successContainerFor(context)
                              : AppColors.warningContainerFor(context),
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusChip),
                        ),
                        child: Text(ok ? 'مُرحّل' : 'معلّق',
                            style: AppTextStyles.labelSmall.copyWith(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: ok
                                    ? AppColors.successFor(context)
                                    : AppColors.warningFor(context))),
                      );
                  }
                  return const SizedBox.shrink();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
      BuildContext context, Map<String, dynamic> a, String status) {
    final auth = context.watch<AuthProvider>();
    final canDispose = auth.isSuperAdmin ||
        auth.hasPermission('assets.dispose_asset') ||
        auth.hasPermission('system_config');
    final isDisposed = status == 'disposed';

    return Container(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s5, AppDimens.s4, AppDimens.s5, AppDimens.s3),
      child: Row(
        children: [
          IconButton(
            tooltip: 'رجوع',
            onPressed: () => context.canPop()
                ? context.pop()
                : context.go('/fixed-assets'),
            icon: const Icon(Icons.arrow_forward, size: 20),
          ),
          const SizedBox(width: AppDimens.s2),
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: AppColors.isDark(context)
                  ? AppColors.darkPrimaryContainer
                  : AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            ),
            child: Icon(Icons.business,
                size: 20, color: AppColors.primaryTextFor(context)),
          ),
          const SizedBox(width: AppDimens.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _s(a['name']),
                        style: AppTextStyles.headlineSmallFor(context).copyWith(
                            fontSize: 19, fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppDimens.s2),
                    _statusPill(context, status, isDisposed),
                  ],
                ),
                Text(
                  '${_s(a['code'])} · ${_s(a['category'])}',
                  style: AppTextStyles.bodySmallFor(context),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (canDispose && !isDisposed)
            OutlinedButton.icon(
              onPressed: () => _disposeDialog(a),
              icon: const Icon(Icons.archive_outlined, size: 17),
              label: const Text('التصرف في الأصل'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.dangerFor(context),
                side: BorderSide(
                    color:
                        AppColors.dangerFor(context).withValues(alpha: 0.45)),
              ),
            ),
          const SizedBox(width: AppDimens.s2),
          IconButton(
            tooltip: 'تحديث',
            onPressed: _load,
            icon: const Icon(Icons.refresh, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(BuildContext context, String status, bool isDisposed) {
    final (Color bg, Color fg, String label) = switch (status) {
      'active' => (
          AppColors.successContainerFor(context),
          AppColors.successFor(context),
          'نشط'
        ),
      'disposed' => (
          AppColors.dangerContainerFor(context),
          AppColors.dangerFor(context),
          'مُتصرَّف فيه'
        ),
      'fully_depreciated' => (
          AppColors.warningContainerFor(context),
          AppColors.warningFor(context),
          'مُهلك بالكامل'
        ),
      'maintenance' => (
          AppColors.warningContainerFor(context),
          AppColors.warningFor(context),
          'صيانة'
        ),
      _ => (
          AppColors.isDark(context)
              ? AppColors.darkSurfaceElevated
              : const Color(0xFFF1F5F9),
          AppColors.textMutedFor(context),
          status.isEmpty ? 'غير محدّد' : status
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Text(label,
          style: AppTextStyles.labelSmall.copyWith(
              fontSize: 10.5, fontWeight: FontWeight.w700, color: fg)),
    );
  }

  String _methodLabel(dynamic m) {
    return switch ((m ?? '').toString()) {
      'straight_line' => 'القسط الثابت',
      'declining_balance' => 'القسط المتناقص',
      'sum_of_years' => 'مجموع أرقام السنوات',
      'units_of_production' => 'وحدات الإنتاج',
      'vehicle' => 'مركبات',
      'machinery' => 'آلات ومعدات',
      'equipment' => 'تجهيزات',
      'building' => 'مبانٍ',
      'furniture' => 'أثاث',
      'it_equipment' => 'أجهزة حاسوب',
      'land' => 'أراضٍ',
      '' => '—',
      final other => other,
    };
  }

  Widget _card(BuildContext context,
      {required Widget child, EdgeInsetsGeometry? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(AppDimens.s4),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context), width: 1),
      ),
      child: child,
    );
  }

  Widget _kpi(
    BuildContext context, {
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label,
                    style: AppTextStyles.labelSmall.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMutedFor(context)),
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(value,
                style: AppTextStyles.moneyCellFor(context).copyWith(
                    fontSize: 15, fontWeight: FontWeight.w700, color: color)),
          ),
        ],
      ),
    );
  }

  Widget _infoGrid(BuildContext context, List<(String, String)> pairs) {
    final cols = AppDimens.formColumns(MediaQuery.sizeOf(context).width);
    return LayoutBuilder(
      builder: (ctx, c) {
        final n = cols.clamp(1, 3);
        final w = (c.maxWidth - (n - 1) * AppDimens.s3) / n;
        return Wrap(
          spacing: AppDimens.s3,
          runSpacing: AppDimens.s2,
          children: [
            for (final (label, value) in pairs)
              SizedBox(
                width: w,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: AppTextStyles.labelSmall.copyWith(
                            fontSize: 10.5,
                            color: AppColors.textMutedFor(context))),
                    const SizedBox(height: 1),
                    Text(value,
                        style: AppTextStyles.bodySmallFor(context)
                            .copyWith(fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _kv(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: AppTextStyles.bodySmallFor(context)
                    .copyWith(color: AppColors.textMutedFor(context))),
          ),
          Text(value,
              style: AppTextStyles.moneyCellFor(context)
                  .copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // ─────────────────────── التصرف في الأصل ───────────────────────

  Future<void> _disposeDialog(Map<String, dynamic> a) async {
    final ok = await AppDialog.confirmDelete(
      context,
      title: 'التصرف في الأصل',
      message: 'سيتمّ إنهاء الأصل «${_s(a['name'])}» وترحيل قيد التصرف. '
          'لا يمكن التراجع عن هذه العملية.',
      confirmLabel: 'تنفيذ التصرف',
    );
    if (ok != true || !mounted) return;

    try {
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final res = await _api.post('assets/${widget.assetId}/dispose', data: {
        'disposal_date': today,
        'disposal_method': 'scrap',
        'scrap_value': parseMoneyOrZero(a['net_book_value']).toDouble(),
        'reason': 'تصرف من واجهة بطاقة الأصل',
      });
      if (!mounted) return;
      if (res['success'] == true) {
        AppToast.success(context, res['message']?.toString() ?? 'تم التصرف في الأصل');
        _load();
      } else {
        AppToast.error(context, res['message']?.toString() ?? 'فشل التصرف',
            details: (res['errors'] is List && (res['errors'] as List).isNotEmpty)
                ? (res['errors'] as List).first.toString()
                : null);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, 'تعذّر تنفيذ التصرف',
          details: ErrorUtils.sanitize(e));
    }
  }
}
