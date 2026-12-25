import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../services/excel_export_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/ai_explain_button.dart';

class BalanceSheetScreen extends StatefulWidget {
  const BalanceSheetScreen({super.key});

  @override
  State<BalanceSheetScreen> createState() => _BalanceSheetScreenState();
}

class _BalanceSheetScreenState extends State<BalanceSheetScreen> {
  final ApiService _api = ApiService();
  DateTime _asOfDate = DateTime.now();
  Map<String, dynamic>? _reportData;
  bool _isLoading = false;
  String? _error;
  String _currencySymbol = ApiService.defaultBaseCurrencySymbol;

  @override
  void initState() {
    super.initState();
    _loadBaseCurrency();
    _loadReport();
  }

  Future<void> _loadBaseCurrency() async {
    try {
      final res = await _api.get('currency/base');
      final data = res['data'];
      if (data is Map && mounted) {
        setState(() => _currencySymbol = data['symbol'] ?? ApiService.defaultBaseCurrencySymbol);
      }
    } catch (_) {}
  }

  Future<void> _loadReport() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.post('reports/balance-sheet', data: {
        'as_of_date': DateFormat('yyyy-MM-dd').format(_asOfDate),
      });
      setState(() {
        _reportData = response['data'] ?? response;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _asOfDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _asOfDate = picked);
      _loadReport();
    }
  }

  // ===========================================================================
  // تصدير Excel
  // ===========================================================================

  bool _isExporting = false;

  Future<void> _exportExcel() async {
    final data = _reportData;
    if (data == null) {
      AppToast.warning(context, 'لا توجد بيانات للتصدير');
      return;
    }

    setState(() => _isExporting = true);
    try {
      final rows = <List<dynamic>>[];

      /// إضافة قسم كامل (أصول / خصوم / حقوق ملكية)
      void addSection(String title, dynamic sectionData, double? total) {
        final items = sectionData is Map ? sectionData : <String, dynamic>{};
        if (items.isNotEmpty) {
          rows.add([title, null]);
          items.forEach((key, value) {
            rows.add(['   $key', _toAmount(value)]);
          });
        }
        if (total != null) {
          rows.add(['إجمالي $title', total]);
        }
      }

      addSection('الأصول', data['assets'],
          _toAmountOrNull(data['total_assets']));
      addSection('الخصوم', data['liabilities'],
          _toAmountOrNull(data['total_liabilities']));
      addSection(
          'حقوق الملكية',
          data['equity'] ?? data['owners_equity'],
          _toAmountOrNull(data['total_equity']));

      final totalAssets = _toAmount(data['total_assets']);
      final totalLiabilities = _toAmount(data['total_liabilities']);
      final totalEquity = _toAmount(data['total_equity']);

      final path = await ExcelExportService.instance.exportReport(
        type: ExcelReportType.balanceSheet,
        headers: const ['البند', 'المبلغ'],
        rows: rows,
        moneyColumns: const {1},
        subtitle:
            'كما في ${DateFormat('yyyy-MM-dd').format(_asOfDate)}',
        fileNamePrefix: 'balance_sheet',
        summary: {
          'إجمالي الأصول': totalAssets.toString(),
          'إجمالي الخصوم': totalLiabilities.toString(),
          'حقوق الملكية': totalEquity.toString(),
        },
      );

      if (!mounted) return;
      AppToast.success(context, '✅ تم تصدير الميزانية العمومية\n$path');
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, '❌ فشل التصدير: ${ErrorUtils.sanitize(e)}');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  /// تحويل قيمة إلى رقم مزدوج
  double _toAmount(dynamic value) {
    return (parseMoney(value) ?? Decimal.zero).toDouble();
  }

  /// تحويل قيمة إلى رقم مزدوج أو null عند غيابها
  double? _toAmountOrNull(dynamic value) {
    if (value == null) return null;
    return _toAmount(value);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الميزانية العمومية'),
        centerTitle: true,
        actions: [
          AiExplainButton(
            compact: true,
            recordKind: 'report',
            label: 'اشرح الميزانية العمومية',
            question: 'اشرح هذه الميزانية: بنية الأصول والخصوم وحقوق الملكية، '
                'وهل معادلة الميزانية متوازنة؟ وما أبرز المخاطر؟',
            summaryBuilder: () => <String, dynamic>{
              'report': 'الميزانية العمومية',
              'as_of_date': DateFormat('yyyy-MM-dd').format(_asOfDate),
              'data': _reportData ?? const <String, dynamic>{},
            },
          ),
          Tooltip(
            message: 'تصدير إلى Excel',
            child: IconButton(
              icon: _isExporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.file_download_outlined),
              onPressed: _isExporting ? null : _exportExcel,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(ErrorUtils.sanitize(_error)),
              leading: const Icon(Icons.wifi_off, color: AppColors.warning),
              actions: [
                TextButton(onPressed: _loadReport, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          Container(
            padding: const EdgeInsets.all(AppDimens.s2),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 18),
                    label: Text('بتاريخ: ${DateFormat('yyyy-MM-dd').format(_asOfDate)}',
                        style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 12),
                AppButton(
                  onPressed: _loadReport,
                  icon: Icons.search,
                  label: 'عرض',
                ),
              ],
            ),
          ),
          if (_isLoading)
            const Expanded(child: LoadingState())
          else
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppDimens.s3),
                children: [
                  if (_reportData != null) ...[
                    _section('الأصول', _reportData!['assets'] ?? {}, AppColors.secondary),
                    _section('الخصوم', _reportData!['liabilities'] ?? {}, AppColors.danger),
                    _section('حقوق الملكية', _reportData!['equity'] ?? _reportData!['owners_equity'] ?? {}, AppColors.success),
                    const Divider(thickness: 2),
                    _balanceCheck(),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _balanceCheck() {
    if (_reportData == null) return const SizedBox();
    final totalAssets = parseMoney(_reportData!['total_assets']) ?? Decimal.zero;
    final totalLiabilities = parseMoney(_reportData!['total_liabilities']) ?? Decimal.zero;
    final totalEquity = parseMoney(_reportData!['total_equity']) ?? Decimal.zero;
    final isBalanced =
        (totalAssets - totalLiabilities - totalEquity).abs() <
            Decimal.parse('0.01');

    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: isBalanced ? AppColors.successContainer : AppColors.errorContainer,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: isBalanced ? AppColors.success : AppColors.danger),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(isBalanced ? Icons.check_circle : Icons.error, color: isBalanced ? AppColors.success : AppColors.danger),
              const SizedBox(width: 8),
              Text(
                isBalanced ? 'الميزانية متوازنة' : 'الميزانية غير متوازنة!',
                style: AppTextStyles.headlineSmall.copyWith(
                  color: isBalanced ? AppColors.success : AppColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _summaryItem('الأصول', totalAssets, AppColors.secondary),
              _summaryItem('الخصوم', totalLiabilities, AppColors.danger),
              _summaryItem('حقوق الملكية', totalEquity, AppColors.success),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryItem(String label, Decimal value, Color color) {
    return Column(
      children: [
        Text(label, style: AppTextStyles.statLabel),
        Text(formatMoneyCurrency(value, currency: _currencySymbol), style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: color)),
      ],
    );
  }

  Widget _section(String title, dynamic data, Color color) {
    final items = data is Map ? data : {};
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppTextStyles.titleMedium.copyWith(color: color)),
            const Divider(),
            ...items.entries.map((e) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text('${e.key}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: AppDimens.s3),
                  Text('${e.value}',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                          fontWeight: FontWeight.bold, color: color)),
                ],
              ),
            )),
          ],
        ),
      ),
    );
  }
}
