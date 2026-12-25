// ============================================================================
// الأصول الثابتة والإهلاك الآلي (Fixed Assets & Auto-Depreciation)
//
// سجل الأصول يعرض التكلفة ومجمع الإهلاك وصافي القيمة الدفترية لكل أصل،
// مع زر واحد لاحتساب إهلاك الفترة وترحيله، ومعاينة القيد قبل الترحيل.
//
// معادلة الإهلاك: (تكلفة الشراء − القيمة التخريدية) ÷ العمر الإنتاجي بالأشهر
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../../presentation/widgets/app_table.dart';

class FixedAssetsScreen extends StatefulWidget {
  const FixedAssetsScreen({super.key});

  @override
  State<FixedAssetsScreen> createState() => _FixedAssetsScreenState();
}

class _FixedAssetsScreenState extends State<FixedAssetsScreen> {
  final ApiService _api = ApiService();

  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  bool _isRunning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('assets', queryParameters: {
        'limit': 500,
        'page': 1,
      });
      final data = response['data'] ?? response;
      final raw = (data is Map ? data['items'] : data) ?? [];
      final items = (raw as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  void _snack(String msg, Color color) {
    if (!mounted) return;
    AppToast.info(context, msg);
  }

  // ===========================================================================
  // معاينة وتشغيل الإهلاك
  // ===========================================================================

  Future<void> _runDepreciation() async {
    setState(() => _isRunning = true);
    try {
      final preview = await _api.getDepreciationPreview();
      if (!mounted) {
        setState(() => _isRunning = false);
        return;
      }
      setState(() => _isRunning = false);

      final total = parseMoneyOrZero(preview['total_depreciation']);
      final assetCount = preview['asset_count'] ?? 0;
      final skippedCount = preview['skipped_count'] ?? 0;
      final previewLines =
          (preview['items'] as List?)?.whereType<Map>().toList() ?? [];
      final jp = preview['journal_preview'];

      if (total == Decimal.zero || assetCount == 0) {
        _snack(
          'لا توجد أصول تحتاج إهلاكاً في هذه الفترة'
          '${skippedCount > 0 ? ' ($skippedCount أصل مستنفد أو مكتمل)' : ''}',
          AppColors.warning,
        );
        return;
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => _DepreciationPreviewDialog(
          preview: preview,
          previewLines: previewLines,
          total: total,
          assetCount: assetCount,
          skippedCount: skippedCount,
          journalPreview: jp is Map ? Map<String, dynamic>.from(jp) : null,
        ),
      );
      if (confirmed != true) return;

      setState(() => _isRunning = true);
      final result = await _api.runDepreciation();
      final processed = result['processed'] ?? 0;
      final posted = parseMoneyOrZero(result['total_depreciation']);
      final skipped = (result['skipped'] as List?) ?? [];

      _snack(
        '✅ تم إهلاك $processed أصل بمبلغ ${formatMoney(posted)}'
        '${skipped.isNotEmpty ? ' — تم تجاوز ${skipped.length} أصل' : ''}',
        processed > 0 ? AppColors.success : AppColors.warning,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isRunning = false);
      _snack('❌ ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  // ===========================================================================
  // البناء
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          title: const Text('الأصول الثابتة والإهلاك الآلي'),
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: 'تحديث',
              icon: const Icon(Icons.refresh),
              onPressed: _load,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: AppColors.primary,
                ),
                icon: _isRunning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_circle_outline, size: 18),
                label: const Text('احتساب وترحيل إهلاك الفترة'),
                onPressed: _isRunning ? null : _runDepreciation,
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            _buildTotalsBar(),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildTotalsBar() {
    var cost = Decimal.zero;
    var accum = Decimal.zero;
    var nbv = Decimal.zero;
    for (final a in _items) {
      cost += parseMoneyOrZero(a['acquisition_cost']);
      accum += parseMoneyOrZero(a['accumulated_depreciation']);
      nbv += parseMoneyOrZero(a['net_book_value']);
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          _statCard('عدد الأصول', '${_items.length}', Icons.inventory_2,
              AppColors.primary),
          _statCard('إجمالي التكلفة', formatMoney(cost), Icons.payments,
              AppColors.edit),
          _statCard('مجمع الإهلاك', formatMoney(accum), Icons.trending_down,
              AppColors.warning),
          _statCard('صافي القيمة الدفترية', formatMoney(nbv),
              Icons.account_balance, AppColors.success),
        ],
      ),
    );
  }

  Widget _statCard(
      String label, String value, IconData icon, Color color) {
    return SizedBox(
      width: 220,
      child: AppCard(
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.12),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.textSecondary)),
                  const SizedBox(height: 4),
                  Text(value,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: color)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: AppColors.danger),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            AppButton(
                label: 'إعادة المحاولة',
                icon: Icons.refresh,
                onPressed: _load),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(
        icon: Icons.business_center,
        title: 'لا توجد أصول ثابتة مسجّلة',
        message:
            'سجّل الأصل الثابت أولاً (التكلفة، القيمة التخريدية، العمر الإنتاجي) '
            'ثم استخدم زر «احتساب وترحيل إهلاك الفترة».',
      );
    }
    return _buildTable();
  }

  Widget _buildTable() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: AppCard(
        child: SizedBox(
          width: double.infinity,
          child: AppTableSurface(
child: DataTable(
            columnSpacing: 16,
            headingRowColor: WidgetStatePropertyAll(
              AppColors.primary.withValues(alpha: 0.06),
            ),
            columns: const [
              DataColumn(label: Text('كود الأصل')),
              DataColumn(label: Text('اسم الأصل')),
              DataColumn(label: Text('التكلفة')),
              DataColumn(label: Text('القيمة التخريدية')),
              DataColumn(label: Text('العمر (شهر)')),
              DataColumn(label: Text('مجمع الإهلاك')),
              DataColumn(label: Text('صافي القيمة')),
              DataColumn(label: Text('آخر إهلاك')),
              DataColumn(label: Text('الحالة')),
            ],
            rows: _items.map(_buildRow).toList(),
          ),
),
        ),
      ),
    );
  }

  DataRow _buildRow(Map<String, dynamic> row) {
    final cost = parseMoneyOrZero(row['acquisition_cost']);
    final accum = parseMoneyOrZero(row['accumulated_depreciation']);
    final nbv = parseMoneyOrZero(row['net_book_value']);
    final months = row['useful_life_months'] ??
        ((row['useful_life_years'] as num?)?.toInt() ?? 0) * 12;

    return DataRow(
      onSelectChanged: row['id'] == null
          ? null
          : (_) => context.push('/fixed-assets/${row['id']}').then((_) {
                if (mounted) _load();
              }),
      cells: [
      DataCell(Text(
        (row['code'] ?? '—').toString(),
        style: const TextStyle(fontWeight: FontWeight.w600),
      )),
      DataCell(Text((row['name'] ?? '—').toString())),
      DataCell(Text(formatMoney(cost))),
      DataCell(Text(formatMoney(row['salvage_value'] ?? 0))),
      DataCell(Text('$months')),
      DataCell(Text(
        formatMoney(accum),
        style: const TextStyle(color: AppColors.warning),
      )),
      DataCell(Text(
        formatMoney(nbv),
        style: const TextStyle(
            fontWeight: FontWeight.bold, color: AppColors.success),
      )),
      DataCell(Text(_fmtDate(row['last_depreciation_date']))),
      DataCell(_statusChip((row['status'] ?? '').toString())),
    ]);
  }

  Widget _statusChip(String status) {
    const colors = <String, Color>{
      'draft': AppColors.textMuted,
      'active': AppColors.success,
      'depreciating': AppColors.edit,
      'fully_depreciated': AppColors.textMuted,
      'disposed': AppColors.danger,
      'sold': AppColors.danger,
      'under_maintenance': AppColors.warning,
    };
    const labels = <String, String>{
      'draft': 'مسودة',
      'active': 'نشط',
      'depreciating': 'قيد الإهلاك',
      'fully_depreciated': 'مستنفد',
      'disposed': 'مستبعد',
      'sold': 'مباع',
      'under_maintenance': 'تحت الصيانة',
    };
    final color = colors[status] ?? AppColors.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        labels[status] ?? status,
        style: TextStyle(
            fontSize: 11, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }

  String _fmtDate(dynamic value) {
    if (value == null) return '—';
    try {
      return DateFormat('yyyy/MM').format(DateTime.parse(value.toString()));
    } catch (_) {
      return value.toString();
    }
  }
}

// ============================================================================
// نافذة معاينة قيد الإهلاك قبل الترحيل
// ============================================================================

class _DepreciationPreviewDialog extends StatelessWidget {
  const _DepreciationPreviewDialog({
    required this.preview,
    required this.previewLines,
    required this.total,
    required this.assetCount,
    required this.skippedCount,
    this.journalPreview,
  });

  final Map<String, dynamic> preview;
  final List<Map> previewLines;
  final Decimal total;
  final int assetCount;
  final int skippedCount;
  final Map<String, dynamic>? journalPreview;

  @override
  Widget build(BuildContext context) {
    final period = (preview['period'] ?? '').toString();
    final debit = (journalPreview?['debit_account'] ?? '5140').toString();
    final credit = (journalPreview?['credit_account'] ?? '1510').toString();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.play_circle_outline, color: AppColors.primary),
            const SizedBox(width: 8),
            Expanded(child: Text('معاينة إهلاك الفترة $period')),
          ],
        ),
        content: SizedBox(
          width: 640,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.06),
                    borderRadius:
                        BorderRadius.circular(AppDimens.radiusCard),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'أصول ستُهلَك: $assetCount — إجمالي المبلغ: ${formatMoney(total)}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      if (skippedCount > 0) ...[
                        const SizedBox(height: 6),
                        Text(
                          'أصول ستُتجاوز: $skippedCount (مستنفدة أو مكتملة)',
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.warning),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Text(
                        'القيد المحاسبي: '
                        'مدين مصروف الإهلاك ($debit) ← دائن مجمع الإهلاك ($credit)',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (previewLines.isNotEmpty)
                  Container(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: SingleChildScrollView(
                      child: AppTableSurface(
child: DataTable(
                        columnSpacing: 14,
                        headingRowHeight: 34,
                        dataRowMinHeight: 30,
                        dataRowMaxHeight: 34,
                        columns: const [
                          DataColumn(label: Text('الأصل')),
                          DataColumn(label: Text('مبلغ الإهلاك')),
                        ],
                        rows: previewLines
                            .map((e) => DataRow(cells: [
                                  DataCell(Text(
                                    '${e['asset_code'] ?? ''} — ${e['name'] ?? e['asset_name'] ?? ''}',
                                    style: const TextStyle(fontSize: 12),
                                  )),
                                  DataCell(Text(
                                    formatMoney(e['depreciation_amount'] ??
                                        e['amount']),
                                    style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold),
                                  )),
                                ]))
                            .toList(),
                      ),
),
                    ),
                  ),
                const SizedBox(height: 10),
                const Text(
                  'سيُسجَّل قيد محاسبي متوازن لكل أصل ويُحدَّث مجمع الإهلاك. '
                  'لا يمكن التراجع تلقائياً بعد الترحيل.',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.check, size: 16),
            onPressed: () => Navigator.pop(context, true),
            label: const Text('ترحيل الإهلاك'),
          ),
        ],
      ),
    );
  }
}
