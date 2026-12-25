import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:flutter/services.dart' show rootBundle;
import '../../../services/api_service.dart';
import '../../../services/excel_export_service.dart';
import '../../../services/print_dispatch.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/ai_explain_button.dart';
import '../../../presentation/widgets/app_table.dart';

class TrialBalanceReportScreen extends StatefulWidget {
  const TrialBalanceReportScreen({super.key});

  @override
  State<TrialBalanceReportScreen> createState() => _TrialBalanceReportScreenState();
}

class _TrialBalanceReportScreenState extends State<TrialBalanceReportScreen> {
  final ApiService _api = ApiService();
  DateTime _startDate = DateTime(DateTime.now().year, 1, 1);
  DateTime _endDate = DateTime.now();
  List<Map<String, dynamic>> _accounts = [];
  bool _isLoading = false;
  String? _error;
  Decimal _totalDebit = Decimal.zero;
  Decimal _totalCredit = Decimal.zero;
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

  Map<String, dynamic> _queryParams({String? format}) {
    return {
      'from_date': DateFormat('yyyy-MM-dd').format(_startDate),
      'to_date': DateFormat('yyyy-MM-dd').format(_endDate),
      if (format != null) 'format': format,
    };
  }

  Future<void> _loadReport() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response =
          await _api.get('reports/trial-balance', queryParameters: _queryParams());
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];
      final accounts = (items as List).cast<Map<String, dynamic>>();
      final totalDebit = moneySum(
          accounts.map((a) => a['debit'] ?? a['total_debit']));
      final totalCredit = moneySum(
          accounts.map((a) => a['credit'] ?? a['total_credit']));
      setState(() {
        _accounts = accounts;
        _totalDebit = totalDebit;
        _totalCredit = totalCredit;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _pickDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? _startDate : _endDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() {
        if (isStart) {
          _startDate = picked;
        } else {
          _endDate = picked;
        }
      });
      _loadReport();
    }
  }

  // ===========================================================================
  // تصدير Excel
  // ===========================================================================

  bool _isExporting = false;

  Future<void> _exportExcel() async {
    if (_accounts.isEmpty) {
      AppToast.warning(context, 'لا توجد بيانات للتصدير');
      return;
    }

    setState(() => _isExporting = true);
    try {
      final rows = _accounts.map<List<dynamic>>((a) {
        return [
          '${a['account_code'] ?? ''}',
          '${a['name'] ?? a['account_name'] ?? ''}',
          (parseMoney(a['opening_balance']) ?? Decimal.zero).toDouble(),
          (parseMoney(a['debit'] ?? a['total_debit']) ?? Decimal.zero).toDouble(),
          (parseMoney(a['credit'] ?? a['total_credit']) ?? Decimal.zero).toDouble(),
          (parseMoney(a['balance']) ?? Decimal.zero).toDouble(),
        ];
      }).toList();

      // صف الإجمالي
      rows.add([
        'الإجمالي',
        '',
        '',
        _totalDebit.toDouble(),
        _totalCredit.toDouble(),
        (_totalDebit - _totalCredit).toDouble(),
      ]);

      final path = await ExcelExportService.instance.exportReport(
        type: ExcelReportType.trialBalance,
        headers: const [
          'كود الحساب',
          'الاسم',
          'رصيد افتتاحي',
          'مدين',
          'دائن',
          'الرصيد',
        ],
        rows: rows,
        moneyColumns: const {2, 3, 4, 5},
        subtitle:
            'من ${DateFormat('yyyy-MM-dd').format(_startDate)} إلى ${DateFormat('yyyy-MM-dd').format(_endDate)}',
        fileNamePrefix: 'trial_balance',
      );

      if (!mounted) return;
      AppToast.success(context, '✅ تم تصدير ميزان المراجعة\n$path');
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, '❌ فشل التصدير: ${ErrorUtils.sanitize(e)}');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  // ===========================================================================
  // تصدير PDF (يُبنى محلياً — الخادم لا يدعم format=pdf)
  // ===========================================================================

  bool _isPrintingPdf = false;

  /// يبني ميزان المراجعة PDF بالعربية RTL ويطبعه أو يحفظه.
  ///
  /// ملاحظة: `GET /api/settings` مطلوب فقط لاسم المنشأة في الترويسة؛
  /// فشله لا يمنع الطباعة (تُستخدم قيمة افتراضية).
  Future<void> _printPdf() async {
    if (_isPrintingPdf) return;
    if (_accounts.isEmpty) {
      AppToast.warning(context, 'لا توجد بيانات للطباعة');
      return;
    }
    setState(() => _isPrintingPdf = true);
    try {
      final pdf = pw.Document();

      var companyName = 'YAseen ERP';
      var printerName = '';
      try {
        final settings = await _api.getSettings();
        final data = settings['data'] is Map
            ? Map<String, dynamic>.from(settings['data'] as Map)
            : settings;
        final name = '${data['company_name'] ?? ''}'.trim();
        if (name.isNotEmpty) companyName = name;
        printerName = PrintDispatch.preferredFrom(settings);
      } catch (_) {
        // تجاهل: الترويسة تعود للاسم الافتراضي.
      }

      pw.Font? regular;
      pw.Font? bold;
      try {
        regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Cairo-Regular.ttf'));
        bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
      } catch (_) {
        regular ??= pw.Font.helvetica();
        bold ??= regular;
      }

      final cell = pw.TextStyle(font: regular, fontSize: 9);
      final head = pw.TextStyle(
        font: bold,
        fontSize: 9,
        fontWeight: pw.FontWeight.bold,
      );
      final period = 'من ${DateFormat('yyyy-MM-dd').format(_startDate)} '
          'إلى ${DateFormat('yyyy-MM-dd').format(_endDate)}';

      String money(Decimal value) =>
          value.toStringAsFixed(2);

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          textDirection: pw.TextDirection.rtl,
          theme: pw.ThemeData.withFont(base: regular, bold: bold),
          header: (ctx) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.Center(
                child: pw.Text(
                  'ميزان المراجعة',
                  style: pw.TextStyle(font: bold, fontSize: 16),
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Center(child: pw.Text(companyName, style: head)),
              pw.Center(child: pw.Text(period, style: cell)),
              pw.SizedBox(height: 8),
            ],
          ),
          footer: (ctx) => pw.Container(
            alignment: pw.Alignment.center,
            margin: const pw.EdgeInsets.only(top: 6),
            child: pw.Text(
              'صفحة ${ctx.pageNumber} من ${ctx.pagesCount}',
              style: pw.TextStyle(font: regular, fontSize: 8),
            ),
          ),
          build: (ctx) => [
            pw.TableHelper.fromTextArray(
              headers: const [
                'كود الحساب',
                'اسم الحساب',
                'مدين',
                'دائن',
                'الرصيد',
              ],
              data: _accounts.map((a) {
                final debit =
                    parseMoney(a['debit'] ?? a['total_debit']) ?? Decimal.zero;
                final credit =
                    parseMoney(a['credit'] ?? a['total_credit']) ?? Decimal.zero;
                final balance = parseMoney(a['balance']) ?? (debit - credit);
                return <String>[
                  '${a['account_code'] ?? a['code'] ?? ''}',
                  '${a['name'] ?? a['account_name'] ?? ''}',
                  money(debit),
                  money(credit),
                  money(balance),
                ];
              }).toList(),
              headerStyle: head,
              cellStyle: cell,
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey300,
              ),
              cellAlignment: pw.Alignment.centerRight,
              cellAlignments: const {
                0: pw.Alignment.center,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.centerLeft,
                4: pw.Alignment.centerLeft,
              },
              border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.5),
            ),
            pw.SizedBox(height: 10),
            pw.Container(
              alignment: pw.Alignment.centerLeft,
              child: pw.Text(
                'الإجمالي: مدين ${money(_totalDebit)}  •  '
                'دائن ${money(_totalCredit)}  •  '
                'الفرق ${money(_totalDebit - _totalCredit)} $_currencySymbol',
                style: head,
              ),
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      if (!mounted) return;
      await PrintDispatch.send(
        bytes: bytes,
        documentName: 'trial-balance-'
            '${DateFormat('yyyyMMdd').format(_startDate)}-'
            '${DateFormat('yyyyMMdd').format(_endDate)}',
        preferredPrinter: printerName,
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(
        context,
        'تعذّرت طباعة الميزان',
        details: ErrorUtils.sanitize(e),
      );
    } finally {
      if (mounted) setState(() => _isPrintingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ميزان المراجعة'),
        centerTitle: true,
        actions: [
          AiExplainButton(
            compact: true,
            recordKind: 'report',
            label: 'اشرح تقرير ميزان المراجعة',
            question: 'اشرح هذا الميزان: هل هو متوازن؟ وأبرز الملاحظات '
                'المحاسبية التي تستحق الانتباه.',
            summaryBuilder: () => <String, dynamic>{
              'report': 'ميزان المراجعة',
              'from_date': DateFormat('yyyy-MM-dd').format(_startDate),
              'to_date': DateFormat('yyyy-MM-dd').format(_endDate),
              'total_debit': _totalDebit.toString(),
              'total_credit': _totalCredit.toString(),
              'accounts_count': _accounts.length,
              'accounts': _accounts.take(30).map((a) {
                return <String, dynamic>{
                  'code': a['code'] ?? a['account_code'] ?? '',
                  'name': a['name'] ?? a['account_name'] ?? '',
                  'debit': a['debit'] ?? 0,
                  'credit': a['credit'] ?? 0,
                  'balance': a['balance'] ?? 0,
                };
              }).toList(),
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
          Tooltip(
            message: 'طباعة PDF',
            child: IconButton(
              icon: _isPrintingPdf
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.picture_as_pdf_outlined),
              onPressed: _isPrintingPdf ? null : _printPdf,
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
                _dateButton('من', _startDate, () => _pickDate(isStart: true)),
                const SizedBox(width: 12),
                _dateButton('إلى', _endDate, () => _pickDate(isStart: false)),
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
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(AppDimens.s2),
                      children: [
                        _buildTable(),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.all(AppDimens.s3),
                    color: AppColors.primaryContainer,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        Expanded(
                          child: Column(
                            children: [
                              const Text('إجمالي المدين',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.statLabel),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                    formatMoneyCurrency(_totalDebit,
                                        currency: _currencySymbol),
                                    maxLines: 1,
                                    style: AppTextStyles.moneyLarge.copyWith(
                                        color: AppColors.success)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppDimens.s2),
                        Expanded(
                          child: Column(
                            children: [
                              const Text('إجمالي الدائن',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.statLabel),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                    formatMoneyCurrency(_totalCredit,
                                        currency: _currencySymbol),
                                    maxLines: 1,
                                    style: AppTextStyles.moneyLarge.copyWith(
                                        color: AppColors.danger)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppDimens.s2),
                        Column(
                          children: [
                            const Text('التوازن', style: AppTextStyles.statLabel),
                            Icon(
                              (_totalDebit - _totalCredit).abs() < Decimal.parse('0.01')
                                  ? Icons.check_circle
                                  : Icons.error,
                              color: (_totalDebit - _totalCredit).abs() < Decimal.parse('0.01')
                                  ? AppColors.success
                                  : AppColors.danger,
                              size: 24,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTable() {
    final rows = <DataRow>[
      ..._accounts.map((a) {
        final debit = parseMoney(a['debit'] ?? a['total_debit']) ?? Decimal.zero;
        final credit = parseMoney(a['credit'] ?? a['total_credit']) ?? Decimal.zero;
        final balance = parseMoney(a['balance']) ?? Decimal.zero;
        return DataRow(cells: [
          DataCell(Text('${a['account_code'] ?? ''}')),
          DataCell(Text('${a['name'] ?? a['account_name'] ?? ''}')),
          DataCell(Text(formatMoneyCurrency(parseMoney(a['opening_balance']) ?? Decimal.zero, currency: _currencySymbol))),
          DataCell(Text(formatMoneyCurrency(debit, currency: _currencySymbol), style: const TextStyle(color: AppColors.success))),
          DataCell(Text(formatMoneyCurrency(credit, currency: _currencySymbol), style: const TextStyle(color: AppColors.danger))),
          DataCell(Text(formatMoneyCurrency(balance, currency: _currencySymbol))),
        ]);
      }),
      DataRow(
        color: const WidgetStatePropertyAll<Color?>(
          AppColors.primaryContainer,
        ),
        cells: [
          const DataCell(Text('الإجمالي', style: TextStyle(fontWeight: FontWeight.bold))),
          const DataCell(Text('')),
          const DataCell(Text('')),
          DataCell(Text(
            formatMoneyCurrency(_totalDebit, currency: _currencySymbol),
            style: AppTextStyles.moneyLarge.copyWith(color: AppColors.success),
          )),
          DataCell(Text(
            formatMoneyCurrency(_totalCredit, currency: _currencySymbol),
            style: AppTextStyles.moneyLarge.copyWith(color: AppColors.danger),
          )),
          DataCell(Text(
            formatMoneyCurrency(_totalDebit - _totalCredit, currency: _currencySymbol),
            style: AppTextStyles.moneyLarge,
          )),
        ],
      ),
    ];

    return AppTableSurface(
child: DataTable(
      columns: const [
        DataColumn(label: Text('كود الحساب', style: TextStyle(fontWeight: FontWeight.bold))),
        DataColumn(label: Text('الاسم', style: TextStyle(fontWeight: FontWeight.bold))),
        DataColumn(label: Text('رصيد افتتاحي', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
        DataColumn(label: Text('مدين', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
        DataColumn(label: Text('دائن', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
        DataColumn(label: Text('الرصيد', style: TextStyle(fontWeight: FontWeight.bold)), numeric: true),
      ],
      rows: rows,
    ),
);
  }

  Widget _dateButton(String label, DateTime date, VoidCallback onPressed) {
    return Expanded(
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.calendar_today, size: 18),
        label: Text('$label: ${DateFormat('yyyy-MM-dd').format(date)}', style: const TextStyle(fontSize: 12)),
      ),
    );
  }
}
