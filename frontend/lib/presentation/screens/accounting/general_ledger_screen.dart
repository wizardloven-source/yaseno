import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:go_router/go_router.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/services/excel_export_service.dart';
import '../../../services/print_dispatch.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/error_logger.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_toast.dart';
import '../../../presentation/widgets/app_table.dart';

class GeneralLedgerScreen extends StatefulWidget {
  const GeneralLedgerScreen({super.key});

  @override
  State<GeneralLedgerScreen> createState() => _GeneralLedgerScreenState();
}

class _GeneralLedgerScreenState extends State<GeneralLedgerScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _accounts = [];
  String? _selectedAccountCode;
  DateTime _startDate = DateTime(DateTime.now().year, 1, 1);
  DateTime _endDate = DateTime.now();
  List<Map<String, dynamic>> _statementItems = [];
  bool _isLoading = false;
  String? _error;
  Decimal _runningBalance = Decimal.zero;
  Decimal _totalDebit = Decimal.zero;
  Decimal _totalCredit = Decimal.zero;
  String _currencySymbol = ApiService.defaultBaseCurrencySymbol;

  @override
  void initState() {
    super.initState();
    _loadBaseCurrency();
    _loadAccounts();
  }

  Future<void> _loadBaseCurrency() async {
    try {
      final res = await _api.get('currency/base');
      final data = res['data'];
      if (data is Map && mounted) {
        setState(() => _currencySymbol = data['symbol'] ?? ApiService.defaultBaseCurrencySymbol);
      }
    } catch (e, s) {
      await ErrorLogger.log('gl_base_currency', e, s);
    }
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _api.getAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts.map((a) => {'code': a.code, 'name': a.name}).toList();
      });
    } catch (e, s) {
      await ErrorLogger.log('gl_load_accounts', e, s);
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _loadStatement() async {
    if (_selectedAccountCode == null) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get(
        'accounts/$_selectedAccountCode/statement',
        queryParameters: {
          'from_date': DateFormat('yyyy-MM-dd').format(_startDate),
          'to_date': DateFormat('yyyy-MM-dd').format(_endDate),
        },
      );
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];

      Decimal totalDebit = Decimal.zero;
      Decimal totalCredit = Decimal.zero;
      Decimal finalBalance = Decimal.zero;
      final List<Map<String, dynamic>> statement = [];

      for (final item in (items as List)) {
        final map = (item as Map).cast<String, dynamic>();
        final debit = parseMoney(map['debit']) ?? Decimal.zero;
        final credit = parseMoney(map['credit']) ?? Decimal.zero;
        totalDebit += debit;
        totalCredit += credit;
        final balance = parseMoney(map['balance']) ?? Decimal.zero;
        finalBalance = balance;
        statement.add(map);
      }

      setState(() {
        _statementItems = statement;
        _totalDebit = totalDebit;
        _totalCredit = totalCredit;
        _runningBalance = finalBalance;
        _isLoading = false;
      });
    } catch (e, s) {
      await ErrorLogger.log('gl_load_statement', e, s);
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  /// طباعة كشف الحساب كملف PDF عربي (RTL) بمقاس A4
  Future<void> _printStatement() async {
    if (_statementItems.isEmpty) {
      AppToast.info(context, 'لا توجد بيانات للطباعة - اختر حسابًا وحدد الفترة');
      return;
    }

    final account = _accounts.firstWhere(
      (a) => (a['code'] ?? '').toString() == _selectedAccountCode,
      orElse: () => <String, dynamic>{},
    );
    final accountLabel =
        '${account['code'] ?? _selectedAccountCode ?? ''} - ${account['name'] ?? ''}';
    final dateFormat = DateFormat('yyyy-MM-dd');

    try {
      final doc = pw.Document();
      // الأصول المتاحة هي Cairo؛ NotoNaskhArabic غير مضمَّن في الحزمة.
      final fontData = await rootBundle
          .load('assets/fonts/Cairo-Regular.ttf')
          .catchError((_) => rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
      final ttf = pw.Font.ttf(fontData.buffer.asByteData());
      final boldData = await rootBundle
          .load('assets/fonts/Cairo-Bold.ttf')
          .catchError((_) => fontData);
      final ttfBold = pw.Font.ttf(boldData.buffer.asByteData());

      final headerStyle = pw.TextStyle(
        font: ttf,
        fontWeight: pw.FontWeight.bold,
        fontSize: 10,
      );
      final cellStyle = pw.TextStyle(font: ttf, fontSize: 9);
      final titleStyle = pw.TextStyle(
        font: ttfBold,
        fontWeight: pw.FontWeight.bold,
        fontSize: 16,
      );

      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          textDirection: pw.TextDirection.rtl,
          margin: const pw.EdgeInsets.all(24),
          build: (ctx) => [
            pw.Center(
              child: pw.Text('دفتر الأستاذ العام - كشف حساب', style: titleStyle),
            ),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.Text('الحساب: $accountLabel', style: cellStyle),
            ),
            pw.Center(
              child: pw.Text(
                'الفترة: ${dateFormat.format(_startDate)} — ${dateFormat.format(_endDate)}',
                style: cellStyle,
              ),
            ),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
              headerStyle: headerStyle,
              cellStyle: cellStyle,
              headerHeight: 24,
              cellHeight: 22,
              cellAlignments: {
                0: pw.Alignment.center,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.center,
                3: pw.Alignment.center,
                4: pw.Alignment.center,
              },
              headers: const ['التاريخ', 'البيان', 'مدين', 'دائن', 'الرصيد'],
              data: _statementItems.map((item) {
                final debit = parseMoney(item['debit']) ?? Decimal.zero;
                final credit = parseMoney(item['credit']) ?? Decimal.zero;
                final balance = parseMoney(item['balance']) ?? Decimal.zero;
                return <String>[
                  item['date']?.toString() ?? '',
                  item['description']?.toString() ?? '',
                  debit > Decimal.zero
                      ? formatMoneyCurrency(debit, currency: _currencySymbol)
                      : '-',
                  credit > Decimal.zero
                      ? formatMoneyCurrency(credit, currency: _currencySymbol)
                      : '-',
                  balance.toStringAsFixed(2),
                ];
              }).toList(),
            ),
            pw.SizedBox(height: 10),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'إجمالي المدين: ${formatMoneyCurrency(_totalDebit, currency: _currencySymbol)}',
                  style: headerStyle,
                ),
                pw.Text(
                  'إجمالي الدائن: ${formatMoneyCurrency(_totalCredit, currency: _currencySymbol)}',
                  style: headerStyle,
                ),
                pw.Text(
                  'الرصيد النهائي: ${_runningBalance.toStringAsFixed(2)}',
                  style: headerStyle,
                ),
              ],
            ),
          ],
        ),
      );

      final bytes = await doc.save();
      Map<String, dynamic> settings = const {};
      try {
        settings = await _api.getSettings();
      } catch (_) {
        // تجاهل: نطبع بحوار النظام إن تعذّر قراءة الإعدادات.
      }
      final name = 'general-ledger-${_startDate.toIso8601String().substring(0, 10)}'
          '-${_endDate.toIso8601String().substring(0, 10)}';
      await PrintDispatch.send(
        bytes: bytes,
        documentName: name,
        preferredPrinter: PrintDispatch.preferredFrom(settings),
      );
    } catch (e, s) {
      await ErrorLogger.log('gl_print_statement', e, s);
      if (!mounted) return;
      AppToast.error(context, 'تعذرت طباعة الكشف: ${ErrorUtils.sanitize(e)}');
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
    }
  }

  void _openEntry(String? entryId) {
    if (entryId == null || entryId.isEmpty) return;
    context.go('/journal-entries/$entryId');
  }

  // ===========================================================================
  // تصدير Excel
  // ===========================================================================

  bool _isExporting = false;

  Future<void> _exportExcel() async {
    if (_statementItems.isEmpty) {
      AppToast.warning(context, 'لا توجد بيانات للتصدير — اختر حسابًا وحدد الفترة');
      return;
    }

    setState(() => _isExporting = true);
    try {
      final account = _accounts.firstWhere(
        (a) => (a['code'] ?? '').toString() == _selectedAccountCode,
        orElse: () => <String, dynamic>{},
      );
      final accountLabel =
          '${account['code'] ?? _selectedAccountCode ?? ''} - ${account['name'] ?? ''}';

      final rows = _statementItems.map<List<dynamic>>((item) {
        final date = item['date'] ?? item['entry_date'];
        String dateText = '';
        if (date != null) {
          final parsed = DateTime.tryParse(date.toString());
          dateText = parsed == null
              ? date.toString()
              : DateFormat('yyyy-MM-dd').format(parsed);
        }
        return [
          dateText,
          '${item['description'] ?? item['narration'] ?? ''}',
          '${item['reference'] ?? item['entry_number'] ?? ''}',
          (parseMoney(item['debit']) ?? Decimal.zero).toDouble(),
          (parseMoney(item['credit']) ?? Decimal.zero).toDouble(),
          (parseMoney(item['balance']) ?? Decimal.zero).toDouble(),
        ];
      }).toList();

      final path = await ExcelExportService.instance.exportReport(
        type: ExcelReportType.generalLedger,
        headers: const ['التاريخ', 'البيان', 'المستند', 'مدين', 'دائن', 'الرصيد'],
        rows: rows,
        moneyColumns: const {3, 4, 5},
        subtitle:
            '$accountLabel | من ${DateFormat('yyyy-MM-dd').format(_startDate)} إلى ${DateFormat('yyyy-MM-dd').format(_endDate)}',
        fileNamePrefix: 'general_ledger_${_selectedAccountCode ?? ''}',
        summary: {
          'إجمالي مدين': _totalDebit.toString(),
          'إجمالي دائن': _totalCredit.toString(),
          'الرصيد الختامي': _runningBalance.toString(),
        },
      );

      if (!mounted) return;
      AppToast.success(context, '✅ تم تصدير دفتر الأستاذ\n$path');
    } catch (e, s) {
      await ErrorLogger.log('gl_export_excel', e, s);
      if (!mounted) return;
      AppToast.error(context, '❌ فشل التصدير: ${ErrorUtils.sanitize(e)}');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('دفتر الأستاذ العام'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'تصدير إلى Excel',
            icon: _isExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
            onPressed: _isExporting ? null : _exportExcel,
          ),
          IconButton(
            tooltip: 'طباعة كشف الحساب (PDF)',
            icon: const Icon(Icons.picture_as_pdf_outlined),
            onPressed: _isLoading ? null : _printStatement,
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
                TextButton(onPressed: _loadStatement, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          Container(
            padding: const EdgeInsets.all(AppDimens.s3),
            color: AppColors.surfaceContainerHigh,
            child: Column(
              children: [
                DropdownButtonFormField<String>(
                  initialValue: _selectedAccountCode,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'اختر الحساب',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  items: _accounts
                      .map((a) => DropdownMenuItem<String>(
                            value: (a['code'] ?? '').toString(),
                            child: Text('${a['code']} - ${a['name']}'),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _selectedAccountCode = v),
                ),
                const SizedBox(height: AppDimens.s3),
                Row(
                  children: [
                    _dateButton('من', _startDate, () => _pickDate(isStart: true)),
                    const SizedBox(width: AppDimens.s2),
                    _dateButton('إلى', _endDate, () => _pickDate(isStart: false)),
                    const SizedBox(width: AppDimens.s2),
                    AppButton(
                      label: 'عرض',
                      icon: Icons.search,
                      onPressed: _loadStatement,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_isLoading)
            const Expanded(child: LoadingState())
          else if (_selectedAccountCode == null)
            const Expanded(child: EmptyState(
              icon: Icons.account_balance_outlined,
              title: 'اختر حساباً لعرض كشف الحساب',
              compact: true,
            ))
          else
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: _statementItems.isEmpty
                        ? const EmptyState(
                            icon: Icons.receipt_long_outlined,
                            title: 'لا توجد حركات لهذا الحساب',
                            compact: true,
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SingleChildScrollView(
                              child: AppTableSurface(
child: DataTable(
                                columnSpacing: 16,
                                columns: const [
                                  DataColumn(label: Text('التاريخ')),
                                  DataColumn(label: Text('البيان')),
                                  DataColumn(label: Text('مدين')),
                                  DataColumn(label: Text('دائن')),
                                  DataColumn(label: Text('الرصيد')),
                                ],
                                rows: _statementItems.map((item) {
                                  final balance = parseMoney(item['balance']) ?? Decimal.zero;
                                  final entryId = item['entry_id']?.toString();
                                  final open = entryId != null && entryId.isNotEmpty
                                      ? () => _openEntry(entryId)
                                      : null;
                                  final debitVal = parseMoney(item['debit']) ?? Decimal.zero;
                                  final creditVal = parseMoney(item['credit']) ?? Decimal.zero;
                                  return DataRow(cells: [
                                    _tapCell(Text(item['date']?.toString() ?? ''), open),
                                    _tapCell(
                                      Text(item['description']?.toString() ?? '', overflow: TextOverflow.ellipsis),
                                      open,
                                    ),
                                    DataCell(Text(
                                      debitVal > Decimal.zero
                                          ? formatMoneyCurrency(debitVal, currency: _currencySymbol)
                                          : '-',
                                      style: const TextStyle(color: AppColors.success),
                                    )),
                                    DataCell(Text(
                                      creditVal > Decimal.zero
                                          ? formatMoneyCurrency(creditVal, currency: _currencySymbol)
                                          : '-',
                                      style: const TextStyle(color: AppColors.danger),
                                    )),
                                    DataCell(Text(
                                      balance.toStringAsFixed(2),
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: balance >= Decimal.zero ? AppColors.success : AppColors.danger,
                                      ),
                                    )),
                                  ]);
                                }).toList(),
                              ),
),
                            ),
                          ),
                  ),
                  Container(
                    padding: const EdgeInsets.all(AppDimens.s3),
                    color: Theme.of(context).colorScheme.primaryContainer,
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
                                child: Text(_totalDebit.toStringAsFixed(2),
                                    maxLines: 1,
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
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
                                child: Text(_totalCredit.toStringAsFixed(2),
                                    maxLines: 1,
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.danger)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppDimens.s2),
                        Expanded(
                          child: Column(
                            children: [
                              const Text('الرصيد النهائي',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.statLabel),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(_runningBalance.toStringAsFixed(2),
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: _runningBalance >= Decimal.zero
                                          ? AppColors.success
                                          : AppColors.danger,
                                    )),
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
        ],
      ),
    );
  }

  DataCell _tapCell(Widget child, VoidCallback? onTap) {
    return DataCell(
      InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: child),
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
