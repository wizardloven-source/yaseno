// ============================================================================
// القيود الدورية المجدولة تلقائياً (Recurring Entries)
//
// تسمح بتعريف قيود محاسبية تتكرر شهرياً أو ربع سنوياً أو سنوياً في يوم محدد
// من الشهر، ثم توليدها تلقائياً عند استحقاقها. كل قيد يُسجَّل كمسودة (أو
// يُرحَّل تلقائياً عند تفعيل خيار الترحيل الآلي) ويُحدَّث تاريخ الاستحقاق
// التالي لمنع التوليد المزدوج في الفترة نفسها.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../data/models/accounting/account.dart';
import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../../presentation/widgets/app_dialog.dart';

class RecurringEntriesScreen extends StatefulWidget {
  const RecurringEntriesScreen({super.key});

  @override
  State<RecurringEntriesScreen> createState() => _RecurringEntriesScreenState();
}

class _RecurringEntriesScreenState extends State<RecurringEntriesScreen> {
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

  // ===========================================================================
  // تحميل البيانات
  // ===========================================================================

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await _api.getRecurringEntries();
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

  // ===========================================================================
  // الإجراءات
  // ===========================================================================

  Future<void> _runDue() async {
    setState(() => _isRunning = true);
    try {
      final result = await _api.runDueRecurringEntries();
      final generated = result['generated'] ?? 0;
      if (!mounted) return;
      AppToast.success(context, generated == 0 ? 'لا توجد قيود دورية مستحقة الآن' : '✅ تم توليد $generated قيد دوري');
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack('❌ فشل تنفيذ القيود: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    } finally {
      if (mounted) setState(() => _isRunning = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> item) async {
    final id = item['id'];
    if (id is! int) return;
    try {
      await _api.toggleRecurringEntry(id);
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack('تعذر تغيير الحالة: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final id = item['id'];
    if (id is! int) return;
    final confirmed = await AppDialog.confirmDelete(context,
      title: 'تأكيد الحذف',
      message: 'هل تريد حذف القيد الدوري «${item['title'] ?? ''}»؟',
    );
    if (confirmed != true) return;
    try {
      await _api.deleteRecurringEntry(id);
      if (!mounted) return;
      _snack('تم حذف القيد الدوري', AppColors.success);
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack('تعذر الحذف: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  Future<void> _openCreateDialog() async {
    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const _RecurringEntryDialog(),
    );
    if (created == true) await _load();
  }

  void _snack(String message, Color color) {
    AppToast.info(context, message);
  }

  // ===========================================================================
  // البناء
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('القيود الدورية المجدولة'),
        centerTitle: true,
        actions: [
          TextButton.icon(
            onPressed: _isRunning ? null : _runDue,
            icon: _isRunning
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_circle_outline),
            label: const Text('تنفيذ القيود المستحقة الآن'),
          ),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
            tooltip: 'تحديث',
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openCreateDialog,
        icon: const Icon(Icons.add),
        label: const Text('قيد دوري جديد'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(
        icon: Icons.event_repeat_outlined,
        title: 'لا توجد قيود دورية',
        message: 'أنشئ قيداً دورياً ليُولَّد تلقائياً في موعده كل شهر أو ربع أو سنة',
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) => _buildCard(_items[index]),
      ),
    );
  }

  Widget _buildCard(Map<String, dynamic> item) {
    final isActive = item['is_active'] == true;
    final autoPost = item['auto_post'] == true;
    final frequency = '${item['frequency_label'] ?? item['frequency'] ?? ''}';
    final nextRun = '${item['next_run_date'] ?? ''}'.split('T').first;
    final endDate = item['end_date'] == null
        ? null
        : '${item['end_date']}'.split('T').first;

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive ? AppColors.outlineVariant : AppColors.danger,
          width: isActive ? 1 : 1.4,
        ),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '${item['title'] ?? ''}',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _chip(
                          isActive ? 'مُفعّل' : 'موقوف',
                          isActive ? AppColors.success : AppColors.danger,
                        ),
                        if (autoPost) ...[
                          const SizedBox(width: 6),
                          _chip('ترحيل آلي', AppColors.primary),
                        ],
                      ],
                    ),
                    if ('${item['description'] ?? ''}'.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '${item['description']}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Switch(
                value: isActive,
                onChanged: (_) => _toggle(item),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                color: AppColors.danger,
                tooltip: 'حذف',
                onPressed: () => _delete(item),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              _meta('التكرار', frequency),
              _meta('يوم الشهر', '${item['day_of_month'] ?? '-'}'),
              _meta('تاريخ البداية',
                  '${item['start_date'] ?? ''}'.split('T').first),
              if (endDate != null) _meta('تاريخ الانتهاء', endDate),
              _meta('الاستحقاق القادم', nextRun.isEmpty ? '-' : nextRun),
              _meta('عدد التنفيذات', '${item['run_count'] ?? 0}'),
              _meta(
                'المبلغ',
                formatMoney(item['total_amount'], decimals: 3),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }

  Widget _meta(String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label: ',
          style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
        Text(
          value,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

// ============================================================================
// نافذة إنشاء قيد دوري
// ============================================================================

class _RecurringEntryDialog extends StatefulWidget {
  const _RecurringEntryDialog();

  @override
  State<_RecurringEntryDialog> createState() => _RecurringEntryDialogState();
}

class _RecurringLine {
  String? accountCode;
  final TextEditingController debit = TextEditingController();
  final TextEditingController credit = TextEditingController();
  final TextEditingController description = TextEditingController();

  void dispose() {
    debit.dispose();
    credit.dispose();
    description.dispose();
  }
}

class _RecurringEntryDialogState extends State<_RecurringEntryDialog> {
  final ApiService _api = ApiService();
  final DateFormat _dateFormat = DateFormat('yyyy-MM-dd');

  final TextEditingController _title = TextEditingController();
  final TextEditingController _description = TextEditingController();

  List<Account> _accounts = [];
  final List<_RecurringLine> _lines = [];
  String _frequency = 'monthly';
  int _dayOfMonth = 1;
  DateTime _startDate = DateTime.now();
  DateTime? _endDate;
  bool _autoPost = false;
  bool _isSaving = false;
  bool _isLoadingAccounts = true;

  @override
  void initState() {
    super.initState();
    _addLine();
    _addLine();
    _loadAccounts();
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _api.getAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _isLoadingAccounts = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingAccounts = false);
      _snack('تعذر تحميل دليل الحسابات: ${ErrorUtils.sanitize(e)}',
          AppColors.danger);
    }
  }

  void _addLine() => setState(() => _lines.add(_RecurringLine()));

  void _removeLine(int index) {
    if (_lines.length <= 2) {
      _snack('القيد يحتاج بندين على الأقل', AppColors.warning);
      return;
    }
    setState(() {
      _lines.removeAt(index).dispose();
    });
  }

  void _snack(String message, Color color) {
    AppToast.info(context, message);
  }

  bool get _isBalanced {
    var debit = parseMoneyOrZero(0);
    var credit = parseMoneyOrZero(0);
    for (final line in _lines) {
      debit += parseMoneyOrZero(line.debit.text.trim());
      credit += parseMoneyOrZero(line.credit.text.trim());
    }
    final diff = (debit - credit).abs();
    return diff < parseMoneyOrZero('0.01');
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.length < 2) {
      _snack('أدخل اسم القيد الدوري', AppColors.warning);
      return;
    }

    final lines = <Map<String, dynamic>>[];
    for (final line in _lines) {
      final code = (line.accountCode ?? '').trim();
      if (code.isEmpty) {
        _snack('اختر حساباً لكل بند', AppColors.warning);
        return;
      }
      final debit = parseMoneyOrZero(line.debit.text.trim());
      final credit = parseMoneyOrZero(line.credit.text.trim());
      if (debit == parseMoneyOrZero(0) && credit == parseMoneyOrZero(0)) {
        _snack('كل بند يحتاج مبلغاً مديناً أو دائناً', AppColors.warning);
        return;
      }
      lines.add({
        'account_code': code,
        'debit': debit.toString(),
        'credit': credit.toString(),
        if (line.description.text.trim().isNotEmpty)
          'description': line.description.text.trim(),
      });
    }

    if (!_isBalanced) {
      _snack('القيد غير متوازن: المدين يجب أن يساوي الدائن', AppColors.danger);
      return;
    }

    setState(() => _isSaving = true);
    try {
      await _api.createRecurringEntry({
        'title': title,
        if (_description.text.trim().isNotEmpty)
          'description': _description.text.trim(),
        'frequency': _frequency,
        'day_of_month': _dayOfMonth,
        'start_date': _dateFormat.format(_startDate),
        if (_endDate != null) 'end_date': _dateFormat.format(_endDate!),
        'auto_post': _autoPost,
        'lines': lines,
      });
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      _snack('تعذر الحفظ: ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  Future<void> _pickDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? _startDate : (_endDate ?? _startDate),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('قيد دوري جديد'),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      content: SizedBox(
        width: 780,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _title,
                      decoration: const InputDecoration(
                        labelText: 'اسم القيد الدوري',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _description,
                      decoration: const InputDecoration(
                        labelText: 'الوصف (اختياري)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 160,
                    child: DropdownButtonFormField<String>(
                      initialValue: _frequency,
                      decoration: const InputDecoration(
                        labelText: 'التكرار',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(value: 'monthly', child: Text('شهري')),
                        DropdownMenuItem(
                            value: 'quarterly', child: Text('ربع سنوي')),
                        DropdownMenuItem(value: 'yearly', child: Text('سنوي')),
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => _frequency = value);
                      },
                    ),
                  ),
                  SizedBox(
                    width: 160,
                    child: DropdownButtonFormField<int>(
                      initialValue: _dayOfMonth,
                      decoration: const InputDecoration(
                        labelText: 'يوم الشهر',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        for (var d = 1; d <= 28; d++)
                          DropdownMenuItem(value: d, child: Text('$d')),
                      ],
                      onChanged: (value) {
                        if (value != null) setState(() => _dayOfMonth = value);
                      },
                    ),
                  ),
                  _dateField('تاريخ البداية', _startDate,
                      () => _pickDate(isStart: true)),
                  _dateField(
                    'تاريخ الانتهاء',
                    _endDate,
                    () => _pickDate(isStart: false),
                    emptyLabel: 'بلا نهاية',
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _autoPost,
                        onChanged: (value) =>
                            setState(() => _autoPost = value ?? false),
                      ),
                      const Text('ترحيل آلي'),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  const Text(
                    'بنود القيد',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _addLine,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('إضافة بند'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ..._lines.asMap().entries.map(
                    (entry) => _buildLineRow(entry.key, entry.value),
                  ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Spacer(),
                  Text(
                    _isBalanced ? 'متوازن ✓' : 'غير متوازن',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _isBalanced
                          ? AppColors.success
                          : AppColors.danger,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('إلغاء'),
        ),
        AppButton(
          label: 'حفظ القيد',
          icon: Icons.save_outlined,
          variant: AppButtonVariant.success,
          loading: _isSaving,
          onPressed: _isLoadingAccounts ? null : _save,
        ),
      ],
    );
  }

  Widget _dateField(
    String label,
    DateTime? value,
    VoidCallback onTap, {
    String? emptyLabel,
  }) {
    return SizedBox(
      width: 180,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            isDense: true,
            suffixIcon: const Icon(Icons.calendar_today, size: 16),
          ),
          child: Text(
            value == null ? (emptyLabel ?? '-') : _dateFormat.format(value),
          ),
        ),
      ),
    );
  }

  Widget _buildLineRow(int index, _RecurringLine line) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: DropdownButtonFormField<String>(
              initialValue: line.accountCode,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'الحساب',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: _accounts.map((a) {
                return DropdownMenuItem<String>(
                  value: a.code,
                  child: Text(
                    '${a.code} — ${a.name}',
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              }).toList(),
              onChanged: (value) => setState(() => line.accountCode = value),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: TextField(
              controller: line.debit,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'مدين',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: TextField(
              controller: line.credit,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'دائن',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 3,
            child: TextField(
              controller: line.description,
              decoration: const InputDecoration(
                labelText: 'بيان البند',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline),
            color: AppColors.danger,
            tooltip: 'حذف البند',
            onPressed: () => _removeLine(index),
          ),
        ],
      ),
    );
  }
}
