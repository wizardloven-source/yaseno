import 'package:flutter/material.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../presentation/widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_toast.dart';

class FiscalPeriodsScreen extends StatefulWidget {
  const FiscalPeriodsScreen({super.key});

  @override
  State<FiscalPeriodsScreen> createState() => _FiscalPeriodsScreenState();
}

class _FiscalPeriodsScreenState extends State<FiscalPeriodsScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _periods = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadPeriods();
  }

  Future<void> _loadPeriods() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('fiscal-periods');
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];
      setState(() {
        _periods = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _closePeriod(String id) async {
    try {
      await _api.post('fiscal-periods/$id/close');
      if (mounted) {
        AppToast.success(context, 'تم إغلاق الفترة بنجاح');
        _loadPeriods();
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _reopenPeriod(String id) async {
    try {
      await _api.post('fiscal-periods/$id/reopen');
      if (mounted) {
        AppToast.success(context, 'تم إعادة فتح الفترة بنجاح');
        _loadPeriods();
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    }
  }

  // ===========================================================================
  // معالج الإقفال السنوي (Fiscal Year Closing Wizard)
  // ===========================================================================

  /// يفتح معالج الإقفال السنوي خطوة بخطوة للفترة المحددة
  Future<void> _startYearClosingWizard(Map<String, dynamic> period) async {
    final executed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _YearClosingWizard(api: _api, period: period),
    );
    if (executed == true && mounted) {
      await _loadPeriods();
    }
  }

  void _showCreateDialog() {
    final nameController = TextEditingController();
    DateTime? startDate;
    DateTime? endDate;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('إضافة فترة مالية جديدة'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: 'اسم الفترة',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                ListTile(
                  title: Text(
                    startDate != null
                        ? 'من: ${DateFormat('yyyy-MM-dd').format(startDate!)}'
                        : 'تاريخ البداية',
                  ),
                  trailing: const Icon(Icons.calendar_today),
                  shape: RoundedRectangleBorder(
                    side: const BorderSide(color: AppColors.outline),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: DateTime.now(),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setDialogState(() => startDate = picked);
                  },
                ),
                const SizedBox(height: 12),
                ListTile(
                  title: Text(
                    endDate != null
                        ? 'إلى: ${DateFormat('yyyy-MM-dd').format(endDate!)}'
                        : 'تاريخ النهاية',
                  ),
                  trailing: const Icon(Icons.calendar_today),
                  shape: RoundedRectangleBorder(
                    side: const BorderSide(color: AppColors.outline),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: DateTime.now(),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2035),
                    );
                    if (picked != null) setDialogState(() => endDate = picked);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            AppButton(
              label: 'حفظ',
              variant: AppButtonVariant.success,
              onPressed: () async {
                if (nameController.text.trim().isEmpty ||
                    startDate == null ||
                    endDate == null) {
                  AppToast.success(ctx, 'يرجى ملء جميع الحقول');
                  return;
                }
                Navigator.pop(ctx);
                try {
                  await _api.post('fiscal-periods', data: {
                    'name': nameController.text.trim(),
                    'start_date': DateFormat('yyyy-MM-dd').format(startDate!),
                    'end_date': DateFormat('yyyy-MM-dd').format(endDate!),
                  });
                  if (mounted) {
                    AppToast.success(context, 'تم إنشاء الفترة بنجاح');
                    _loadPeriods();
                  }
                } catch (e) {
                  if (mounted) {
                    AppToast.error(context, ErrorUtils.sanitize(e));
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الفترات المالية'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadPeriods,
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
                TextButton(onPressed: _loadPeriods, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _showCreateDialog,
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_periods.isEmpty) {
      return const EmptyState(
      icon: Icons.date_range_outlined,
      title: 'لا توجد فترات مالية',
      message: 'أنشئ فترة مالية للبدء',
    );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(8),
      itemCount: _periods.length,
      itemBuilder: (context, index) {
        final p = _periods[index];
        final bool isOpen = (p['status'] ?? '').toString().toLowerCase() == 'open';
        final id = p['id'] ?? '';
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: isOpen ? AppColors.success.withValues(alpha: 0.15) : AppColors.danger.withValues(alpha: 0.15),
              child: Icon(
                Icons.circle,
                size: 14,
                color: isOpen ? AppColors.success : AppColors.danger,
              ),
            ),
            title: Text(p['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(
              '${DateFormat('yyyy-MM-dd').format(DateTime.parse(p['start_date']))} - ${DateFormat('yyyy-MM-dd').format(DateTime.parse(p['end_date']))}',
              style: const TextStyle(fontSize: 12),
            ),
            trailing: PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'close') _closePeriod(id.toString());
                if (value == 'reopen') _reopenPeriod(id.toString());
                if (value == 'close_year') _startYearClosingWizard(p);
              },
              itemBuilder: (ctx) => [
                if (isOpen)
                  const PopupMenuItem(value: 'close', child: Text('إغلاق')),
                if (isOpen)
                  const PopupMenuItem(
                    value: 'close_year',
                    child: Text('معالج الإقفال السنوي'),
                  ),
                if (!isOpen)
                  const PopupMenuItem(value: 'reopen', child: Text('إعادة الفتح')),
              ],
            ),
          ),
        );
      },
    );
  }
}

// =============================================================================
// معالج الإقفال السنوي — خطوة بخطوة
// =============================================================================

/// معالج الإقفال السنوي متعدد الخطوات:
/// 1) مراجعة الفترة  2) حساب الأرصدة  3) اختيار حساب الأرباح المرحلة
/// 4) معاينة القيد    5) التنفيذ
class _YearClosingWizard extends StatefulWidget {
  const _YearClosingWizard({required this.api, required this.period});

  final ApiService api;
  final Map<String, dynamic> period;

  @override
  State<_YearClosingWizard> createState() => _YearClosingWizardState();
}

class _YearClosingWizardState extends State<_YearClosingWizard> {
  static const int _totalSteps = 5;

  int _step = 0;
  bool _isBusy = false;
  String? _error;

  /// بيانات ملخص الفترة المحسوبة من الخادم
  Map<String, dynamic>? _summary;
  Decimal _revenueTotal = Decimal.zero;
  Decimal _expenseTotal = Decimal.zero;
  Decimal _netProfit = Decimal.zero;

  /// الحسابات المتاحة لاختيار حساب الأرباح المرحلة
  List<Map<String, dynamic>> _retainedAccounts = [];
  String? _selectedRetainedCode;

  /// بيانات القيد المقترح للمعاينة
  List<Map<String, dynamic>> _previewLines = [];

  String get _periodId => (widget.period['id'] ?? '').toString();

  String get _periodName => (widget.period['name'] ?? 'فترة مالية').toString();

  String get _periodRange {
    final start = widget.period['start_date'];
    final end = widget.period['end_date'];
    String fmt(dynamic v) {
      if (v == null) return '—';
      final parsed = DateTime.tryParse(v.toString());
      return parsed == null ? v.toString() : DateFormat('yyyy-MM-dd').format(parsed);
    }

    return '${fmt(start)} — ${fmt(end)}';
  }

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  /// الخطوة 2: جلب ملخص الأرصدة وحسابات حقوق الملكية
  Future<void> _loadSummary() async {
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      final summaryRes =
          await widget.api.get('fiscal-periods/$_periodId/closing-summary');
      final summaryData = summaryRes['data'] ?? summaryRes;
      final summary = summaryData is Map
          ? summaryData.cast<String, dynamic>()
          : <String, dynamic>{};

      final accounts = await widget.api.getAccounts();
      final equityAccounts = accounts
          .where((a) => a.code.startsWith('3') || a.code.startsWith('4'))
          .map<Map<String, dynamic>>((a) => {'code': a.code, 'name': a.name})
          .toList();

      if (!mounted) return;
      setState(() {
        _summary = summary;
        _revenueTotal = parseMoneyOrZero(
            summary['total_revenue'] ?? summary['revenue']);
        _expenseTotal = parseMoneyOrZero(
            summary['total_expense'] ?? summary['expenses']);
        _netProfit = _revenueTotal - _expenseTotal;
        _retainedAccounts = equityAccounts;
        _selectedRetainedCode =
            equityAccounts.isNotEmpty ? equityAccounts.first['code'] as String : null;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isBusy = false;
      });
    }
  }

  /// الخطوة 4: بناء القيد المقترح للمعاينة
  void _buildPreview() {
    final lines = <Map<String, dynamic>>[];

    // إقفال الإيرادات: مدين الإيرادات / دائن الأرباح المرحلة
    if (_revenueTotal > Decimal.zero) {
      lines.add({
        'account': 'إيرادات النشاط (إقفال)',
        'debit': _revenueTotal,
        'credit': Decimal.zero,
      });
    }
    // إقفال المصروفات: دائن المصروفات / مدين الأرباح المرحلة
    if (_expenseTotal > Decimal.zero) {
      lines.add({
        'account': 'مصروفات النشاط (إقفال)',
        'debit': Decimal.zero,
        'credit': _expenseTotal,
      });
    }
    // صافي الربح إلى حساب الأرباح المرحلة
    final net = _netProfit;
    if (net > Decimal.zero) {
      lines.add({
        'account': 'الأرباح المرحلة ($_selectedRetainedCode)',
        'debit': Decimal.zero,
        'credit': net,
      });
    } else if (net < Decimal.zero) {
      lines.add({
        'account': 'الأرباح المرحلة ($_selectedRetainedCode)',
        'debit': net.abs(),
        'credit': Decimal.zero,
      });
    }

    _previewLines = lines;
  }

  /// الخطوة 5: تنفيذ الإقفال السنوي على الخادم
  Future<void> _executeClosing() async {
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      final res = await widget.api.post(
        'fiscal-periods/$_periodId/close-year',
        data: {'retained_earnings_code': _selectedRetainedCode},
      );
      if (!mounted) return;
      final data = res['data'] ?? res;
      final entryNo = data is Map
          ? (data['entry_number'] ?? data['journal_entry_id'] ?? '')
          : '';
      setState(() => _isBusy = false);
      if (!mounted) return;
      Navigator.pop(context, true);
      AppToast.success(context, entryNo.toString().isEmpty ? '✅ تم الإقفال السنوي بنجاح' : '✅ تم الإقفال السنوي — قيد رقم $entryNo');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isBusy = false;
      });
    }
  }

  bool get _canGoNext {
    switch (_step) {
      case 0:
        return true;
      case 1:
        return _summary != null;
      case 2:
        return _selectedRetainedCode != null && _selectedRetainedCode!.isNotEmpty;
      case 3:
        return true;
      default:
        return false;
    }
  }

  void _next() {
    if (_step == 2) {
      _buildPreview();
    }
    if (_step < _totalSteps - 1) {
      setState(() => _step++);
    } else {
      _executeClosing();
    }
  }

  void _back() {
    if (_isBusy) return;
    if (_step == 0) {
      Navigator.pop(context, false);
    } else {
      setState(() => _step--);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.lock_clock, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(child: Text('معالج الإقفال السنوي — $_periodName')),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 460,
        child: Column(
          children: [
            _buildStepper(),
            const SizedBox(height: 12),
            if (_error != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(color: AppColors.danger, fontSize: 12),
                ),
              ),
            Expanded(
              child: _isBusy && _step != 4
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(child: _buildStepContent()),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isBusy ? null : _back,
          child: Text(_step == 0 ? 'إلغاء' : 'السابق'),
        ),
        AppButton(
          label: _step == _totalSteps - 1 ? 'تنفيذ الإقفال' : 'التالي',
          icon: _step == _totalSteps - 1 ? Icons.check_circle_outline : Icons.arrow_back,
          onPressed: (!_canGoNext || _isBusy) ? null : _next,
        ),
      ],
    );
  }

  /// شريط الخطوات
  Widget _buildStepper() {
    const titles = [
      'مراجعة الفترة',
      'الأرصدة',
      'حساب الأرباح',
      'المعاينة',
      'التنفيذ',
    ];

    return Row(
      children: List<Widget>.generate(_totalSteps, (i) {
        final done = i < _step;
        final active = i == _step;
        final color = done || active ? AppColors.primary : AppColors.textMuted;
        return Expanded(
          child: Column(
            children: [
              Row(
                children: [
                  if (i > 0)
                    Expanded(
                      child: Container(
                        height: 2,
                        color: i <= _step ? AppColors.primary : AppColors.outline,
                      ),
                    ),
                  CircleAvatar(
                    radius: 13,
                    backgroundColor:
                        color.withValues(alpha: done || active ? 1 : 0.15),
                    child: done
                        ? const Icon(Icons.check, size: 14, color: Colors.white)
                        : Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              color: active ? Colors.white : AppColors.textMuted,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                  if (i < _totalSteps - 1)
                    Expanded(
                      child: Container(
                        height: 2,
                        color: i < _step ? AppColors.primary : AppColors.outline,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                titles[i],
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  color: color,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _buildStepContent() {
    switch (_step) {
      case 0:
        return _buildReviewStep();
      case 1:
        return _buildBalancesStep();
      case 2:
        return _buildAccountStep();
      case 3:
        return _buildPreviewStep();
      case 4:
        return _buildExecuteStep();
      default:
        return const SizedBox();
    }
  }

  /// الخطوة 1: مراجعة بيانات الفترة
  Widget _buildReviewStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'سيتم إقفال الفترة التالية وترحيل صافي أرباحها إلى حساب الأرباح المرحلة.',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 16),
        _infoTile('اسم الفترة', _periodName),
        _infoTile('المدة', _periodRange),
        _infoTile('الحالة', (widget.period['status'] ?? '—').toString()),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.warningContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Row(
            children: [
              Icon(Icons.info_outline, color: AppColors.warning, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تأكد من ترحيل جميع القيود المعلّقة قبل المتابعة. لا يمكن التراجع عن الإقفال السنوي بعد تنفيذه.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// الخطوة 2: ملخص الأرصدة
  Widget _buildBalancesStep() {
    if (_summary == null) {
      return const Center(child: Text('تعذّر تحميل ملخص الأرصدة'));
    }
    final symbol = (_summary!['currency_symbol'] ?? ApiService.defaultBaseCurrencySymbol).toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('ملخص حركة الفترة قبل الإقفال:', style: TextStyle(fontSize: 13)),
        const SizedBox(height: 12),
        _amountTile('إجمالي الإيرادات', _revenueTotal, symbol, AppColors.success),
        _amountTile('إجمالي المصروفات', _expenseTotal, symbol, AppColors.danger),
        const Divider(),
        _amountTile(
          _netProfit >= Decimal.zero ? 'صافي الربح' : 'صافي الخسارة',
          _netProfit.abs(),
          symbol,
          _netProfit >= Decimal.zero ? AppColors.success : AppColors.danger,
          bold: true,
        ),
      ],
    );
  }

  /// الخطوة 3: اختيار حساب الأرباح المرحلة
  Widget _buildAccountStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'اختر حساب الأرباح المرحلة (حساب حقوق ملكية) الذي سيُرحَّل إليه صافي نتيجة الفترة:',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 16),
        if (_retainedAccounts.isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Text(
              'لا توجد حسابات حقوق ملكية متاحة. أضف حساب أرباح مرحلة أولاً من شجرة الحسابات.',
              style: TextStyle(fontSize: 12, color: AppColors.danger),
            ),
          )
        else
          DropdownButtonFormField<String>(
            initialValue: _selectedRetainedCode,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'حساب الأرباح المرحلة',
              border: OutlineInputBorder(),
            ),
            items: _retainedAccounts
                .map<DropdownMenuItem<String>>(
                  (a) => DropdownMenuItem<String>(
                    value: a['code'] as String,
                    child: Text('${a['code']} — ${a['name']}'),
                  ),
                )
                .toList(),
            onChanged: (v) => setState(() => _selectedRetainedCode = v),
          ),
      ],
    );
  }

  /// الخطوة 4: معاينة القيد المحاسبي
  Widget _buildPreviewStep() {
    if (_previewLines.isEmpty) {
      return const Center(child: Text('لا توجد حركات لإقفالها في هذه الفترة'));
    }
    final symbol = (_summary?['currency_symbol'] ?? ApiService.defaultBaseCurrencySymbol).toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('القيد المحاسبي المقترح للإقفال السنوي:',
            style: TextStyle(fontSize: 13)),
        const SizedBox(height: 12),
        Table(
          border: TableBorder.all(color: AppColors.outline),
          columnWidths: const {
            0: FlexColumnWidth(3),
            1: FlexColumnWidth(2),
            2: FlexColumnWidth(2),
          },
          children: [
            const TableRow(
              decoration: BoxDecoration(color: AppColors.primaryContainer),
              children: [
                _PreviewCell('الحساب', header: true),
                _PreviewCell('مدين', header: true),
                _PreviewCell('دائن', header: true),
              ],
            ),
            ..._previewLines.map((line) {
              final debit = (line['debit'] as Decimal);
              final credit = (line['credit'] as Decimal);
              return TableRow(
                children: [
                  _PreviewCell(line['account'].toString()),
                  _PreviewCell(debit > Decimal.zero
                      ? formatMoneyCurrency(debit, currency: symbol)
                      : '—'),
                  _PreviewCell(credit > Decimal.zero
                      ? formatMoneyCurrency(credit, currency: symbol)
                      : '—'),
                ],
              );
            }),
          ],
        ),
      ],
    );
  }

  /// الخطوة 5: تأكيد التنفيذ
  Widget _buildExecuteStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.check_circle_outline, size: 48, color: AppColors.primary),
        const SizedBox(height: 12),
        const Text(
          'كل شيء جاهز. اضغط «تنفيذ الإقفال» لإنشاء قيد الإقفال وترحيل النتيجة نهائياً.',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 16),
        _infoTile('الفترة', _periodName),
        _infoTile('حساب الأرباح المرحلة', _selectedRetainedCode ?? '—'),
        _infoTile('صافي النتيجة', formatMoney(_netProfit)),
      ],
    );
  }

  Widget _infoTile(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(label,
                style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  Widget _amountTile(
    String label,
    Decimal amount,
    String symbol,
    Color color, {
    bool bold = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13)),
          Text(
            formatMoneyCurrency(amount, currency: symbol),
            style: TextStyle(
              fontSize: bold ? 15 : 13,
              fontWeight: bold ? FontWeight.bold : FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// خلية داخل جدول معاينة القيد
class _PreviewCell extends StatelessWidget {
  const _PreviewCell(this.text, {this.header = false});

  final String text;
  final bool header;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        text,
        textAlign: header ? TextAlign.center : TextAlign.start,
        style: TextStyle(
          fontSize: 12,
          fontWeight: header ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }
}
