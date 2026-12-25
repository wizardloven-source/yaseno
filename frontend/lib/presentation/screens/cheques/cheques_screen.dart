// ============================================================================
// إدارة الشيكات والأوراق التجارية (Cheques Management)
//
// تدعم الشيكات الواردة من العملاء والصادرة للموردين مع دورة حياة كاملة:
//     في الحافظة → تحت التحصيل → محصّل
//                              ↘ مرتجع
// كل انتقال حالة يولّد قيداً محاسبياً متوازناً عبر الخادم.
// ============================================================================

import 'package:flutter/material.dart';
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
import '../../../presentation/widgets/app_dialog.dart';

class ChequesScreen extends StatefulWidget {
  const ChequesScreen({super.key});

  @override
  State<ChequesScreen> createState() => _ChequesScreenState();
}

class _ChequesScreenState extends State<ChequesScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();
  late final TabController _tabs;

  static const _tabStatuses = <String?>[
    null,
    'under_collection',
    'due_soon',
    'collected',
    'bounced',
  ];
  static const _tabLabels = <String>[
    'الكل',
    'تحت التحصيل',
    'قريبة الاستحقاق',
    'المحصّلة',
    'المرتجعة',
  ];

  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic> _summary = {};
  bool _isLoading = true;
  String? _error;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: _tabLabels.length, vsync: this);
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) _load();
    });
    _load();
  }

  @override
  void dispose() {
    _tabs.removeListener(_load);
    _tabs.dispose();
    super.dispose();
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
      final tab = _tabStatuses[_tabs.index];
      List<Map<String, dynamic>> items;

      if (tab == 'due_soon') {
        final alerts = await _api.getChequeAlerts(days: 7);
        final due = (alerts['due_soon'] as List?) ?? [];
        items = due.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      } else {
        items = await _api.getCheques(status: tab, search: _search);
      }

      final summary = await _api.getChequesSummary();
      if (!mounted) return;
      setState(() {
        _items = items;
        _summary = summary;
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

  void _snack(String msg, Color color) {
    if (!mounted) return;
    AppToast.info(context, msg);
  }

  Future<void> _act(
    String id,
    String label,
    Future<Map<String, dynamic>> Function() action,
  ) async {
    setState(() => _isLoading = true);
    try {
      await action();
      _snack('✅ $label', AppColors.success);
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _snack('❌ ${ErrorUtils.sanitize(e)}', AppColors.danger);
    }
  }

  Future<void> _confirmDeposit(Map<String, dynamic> row) async {
    final id = row['id'] as String;
    final ok = await _confirm(
      'إيداع الشيك للتحصيل',
      'سيتم تحويل الشيك ${row['cheque_number']} إلى حالة «تحت التحصيل».',
    );
    if (ok) {
      await _act(id, 'تم إيداع الشيك للتحصيل', () => _api.depositCheque(id));
    }
  }

  Future<void> _confirmCollect(Map<String, dynamic> row) async {
    final id = row['id'] as String;
    final amount = formatMoney(row['amount']);
    final ok = await _confirm(
      'تأكيد تحصيل الشيك',
      'سيُسجَّل قيد: **مدين** البنك/الصندوق ← **دائن** أوراق قبض '
          'بمبلغ $amount.',
    );
    if (ok) {
      await _act(id, 'تم تحصيل الشيك وترحيل القيد',
          () => _api.collectCheque(id));
    }
  }

  Future<void> _confirmBounce(Map<String, dynamic> row) async {
    final id = row['id'] as String;
    final reason = await _askText(
      'تسجيل ارتداد الشيك',
      'سبب الارتداد (اختياري)',
    );
    if (reason == null) return;
    final ok = await _confirm(
      'تأكيد الارتداد',
      'سيُسجَّل قيد عكسي يُعيد المبلغ إلى ذمم العميل ويُلغي أثر الشيك.',
    );
    if (ok) {
      await _act(id, 'تم تسجيل ارتداد الشيك',
          () => _api.bounceCheque(id, reason: reason));
    }
  }

  Future<bool> _confirm(String title, String message) async {
    final result = await AppDialog.confirm(context,
      title: title,
      message: message,
    );
    return result ?? false;
  }

  Future<String?> _askText(String title, String hint) async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('متابعة'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
  }

  // ===========================================================================
  // نموذج تسجيل شيك جديد
  // ===========================================================================

  Future<void> _openCreateDialog() async {
    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ChequeFormDialog(api: _api),
    );
    if (created == true) {
      _snack('✅ تم تسجيل الشيك بنجاح', AppColors.success);
      await _load();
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
        backgroundColor: AppColors.scaffoldFor(context),
        appBar: AppBar(
          title: const Text('إدارة الشيكات والأوراق التجارية'),
          backgroundColor:
              AppColors.isDark(context) ? AppColors.darkSidebar : AppColors.primary,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: 'تحديث',
              icon: const Icon(Icons.refresh),
              onPressed: _load,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: AppButton(
                label: 'شيك جديد',
                icon: Icons.add,
                onPressed: _openCreateDialog,
              ),
            ),
          ],
          bottom: TabBar(
            controller: _tabs,
            isScrollable: true,
            indicatorColor: Colors.white,
            indicatorWeight: 2.5,
            labelColor: Colors.white,
            labelStyle:
                const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            unselectedLabelColor: Colors.white70,
            unselectedLabelStyle: const TextStyle(fontSize: 13),
            tabs: _tabLabels.map((t) => Tab(text: t)).toList(),
          ),
        ),
        body: Column(
          children: [
            _buildSummaryCards(),
            _buildSearchBar(),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryCards() {
    final s = _summary;
    final cards = <Widget>[
      _statCard('إجمالي الشيكات',
          _formatCount(s['count']), Icons.receipt_long,
          AppColors.primaryTextFor(context)),
      _statCard('في الحافظة',
          formatMoney(s['total_in_portfolio']), Icons.inventory_2,
          AppColors.warningFor(context)),
      _statCard('تحت التحصيل',
          formatMoney(s['total_under_collection']), Icons.hourglass_top,
          AppColors.secondaryFor(context)),
      _statCard('المحصّلة',
          formatMoney(s['total_collected']), Icons.check_circle,
          AppColors.successFor(context)),
      _statCard('المرتجعة',
          formatMoney(s['total_bounced']), Icons.cancel,
          AppColors.dangerFor(context)),
    ];

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: cards,
      ),
    );
  }

  Widget _statCard(
      String label, String value, IconData icon, Color color) {
    return SizedBox(
      width: 210,
      child: AppCard(
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor:
                  color.withValues(alpha: AppColors.isDark(context) ? 0.20 : 0.12),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMutedFor(context)),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        decoration: InputDecoration(
          hintText: 'بحث برقم الشيك أو اسم الطرف أو البنك…',
          prefixIcon: const Icon(Icons.search),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          ),
          isDense: true,
          suffixIcon: _search.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    setState(() => _search = '');
                    _load();
                  },
                ),
        ),
        onSubmitted: (v) {
          setState(() => _search = v);
          _load();
        },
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
            Icon(Icons.error_outline,
                size: 48, color: AppColors.dangerFor(context)),
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textFor(context), fontSize: 13)),
            const SizedBox(height: 16),
            AppButton(
              label: 'إعادة المحاولة',
              icon: Icons.refresh,
              onPressed: _load,
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(
        icon: Icons.receipt_long,
        title: 'لا توجد شيكات',
        message: 'سجّل شيكاً جديداً بالضغط على زر «شيك جديد» في الأعلى.',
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
            columnSpacing: 18,
            headingTextStyle: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textFor(context),
            ),
            dataTextStyle: TextStyle(
              fontSize: 12.5,
              color: AppColors.textFor(context),
            ),
            headingRowColor: WidgetStatePropertyAll(
              AppColors.isDark(context)
                  ? AppColors.darkSurfaceElevated
                  : AppColors.primary.withValues(alpha: 0.06),
            ),
            columns: const [
              DataColumn(label: Text('رقم الشيك')),
              DataColumn(label: Text('النوع')),
              DataColumn(label: Text('الطرف')),
              DataColumn(label: Text('البنك')),
              DataColumn(label: Text('المبلغ')),
              DataColumn(label: Text('الاستحقاق')),
              DataColumn(label: Text('الحالة')),
              DataColumn(label: Text('الإجراءات')),
            ],
            rows: _items.map(_buildRow).toList(),
          ),
),
        ),
      ),
    );
  }

  DataRow _buildRow(Map<String, dynamic> row) {
    final status = (row['status'] ?? '') as String;
    final type = (row['cheque_type'] ?? 'incoming') as String;
    final isIncoming = type == 'incoming';

    return DataRow(cells: [
      DataCell(Text(
        (row['cheque_number'] ?? '—').toString(),
        style: TextStyle(
            fontWeight: FontWeight.w700,
            color: AppColors.textFor(context)),
      )),
      DataCell(_chip(
        isIncoming ? 'وارد' : 'صادر',
        isIncoming
            ? AppColors.successFor(context)
            : AppColors.warningFor(context),
      )),
      DataCell(Text((row['party_name'] ?? '—').toString(),
          style: TextStyle(color: AppColors.textFor(context)))),
      DataCell(Text((row['bank_name'] ?? '—').toString(),
          style: TextStyle(color: AppColors.textFor(context)))),
      DataCell(Text(
        formatMoney(row['amount']),
        style: TextStyle(
            fontWeight: FontWeight.bold,
            color: AppColors.textFor(context)),
      )),
      DataCell(Text(_fmtDate(row['due_date']),
          style: TextStyle(color: AppColors.textMutedFor(context)))),
      DataCell(_statusChip(status)),
      DataCell(_actions(row, status)),
    ]);
  }

  Widget _actions(Map<String, dynamic> row, String status) {
    final canDeposit = status == 'in_portfolio';
    final canCollect = status == 'under_collection' || status == 'in_portfolio';
    final canBounce = status == 'in_portfolio' || status == 'under_collection';

    if (!canDeposit && !canCollect && !canBounce) {
      return Text(
        status == 'collected' ? '✔ مكتمل' : '—',
        style:
            TextStyle(color: AppColors.textMutedFor(context), fontSize: 12),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canDeposit)
          IconButton(
            tooltip: 'إيداع للتحصيل',
            icon: Icon(Icons.account_balance_wallet_outlined,
                size: 18, color: AppColors.secondaryFor(context)),
            onPressed: () => _confirmDeposit(row),
          ),
        if (canCollect)
          IconButton(
            tooltip: 'تأكيد التحصيل',
            icon: Icon(Icons.check_circle_outline,
                size: 18, color: AppColors.successFor(context)),
            onPressed: () => _confirmCollect(row),
          ),
        if (canBounce)
          IconButton(
            tooltip: 'تسجيل ارتداد',
            icon: Icon(Icons.cancel_outlined,
                size: 18, color: AppColors.dangerFor(context)),
            onPressed: () => _confirmBounce(row),
          ),
      ],
    );
  }

  Widget _chip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _statusChip(String status) {
    final colors = <String, Color>{
      'in_portfolio': AppColors.warningFor(context),
      'under_collection': AppColors.secondaryFor(context),
      'collected': AppColors.successFor(context),
      'bounced': AppColors.dangerFor(context),
      'cancelled': AppColors.textMutedFor(context),
    };
    const labels = <String, String>{
      'in_portfolio': 'في الحافظة',
      'under_collection': 'تحت التحصيل',
      'collected': 'محصّل',
      'bounced': 'مرتجع',
      'cancelled': 'ملغى',
    };
    return _chip(
      labels[status] ?? status,
      colors[status] ?? AppColors.textMutedFor(context),
    );
  }

  String _fmtDate(dynamic value) {
    if (value == null) return '—';
    try {
      final dt = DateTime.parse(value.toString());
      return DateFormat('yyyy/MM/dd').format(dt);
    } catch (_) {
      return value.toString();
    }
  }

  String _formatCount(dynamic value) {
    final n = value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    return n.toString();
  }
}

// ============================================================================
// نموذج تسجيل شيك جديد
// ============================================================================

class _ChequeFormDialog extends StatefulWidget {
  const _ChequeFormDialog({required this.api});

  final ApiService api;

  @override
  State<_ChequeFormDialog> createState() => _ChequeFormDialogState();
}

class _ChequeFormDialogState extends State<_ChequeFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _numberCtrl = TextEditingController();
  final _bankCtrl = TextEditingController();
  final _branchCtrl = TextEditingController();
  final _drawerCtrl = TextEditingController();
  final _amountCtrl = TextEditingController();
  final _partyNameCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String _type = 'incoming';
  String _partyType = 'customer';
  DateTime _issueDate = DateTime.now();
  DateTime _dueDate = DateTime.now().add(const Duration(days: 30));
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _numberCtrl.dispose();
    _bankCtrl.dispose();
    _branchCtrl.dispose();
    _drawerCtrl.dispose();
    _amountCtrl.dispose();
    _partyNameCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate(bool isIssue) async {
    final current = isIssue ? _issueDate : _dueDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isIssue) {
        _issueDate = picked;
        if (_dueDate.isBefore(_issueDate)) {
          _dueDate = _issueDate.add(const Duration(days: 30));
        }
      } else {
        _dueDate = picked;
      }
    });
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.createCheque({
        'cheque_number': _numberCtrl.text.trim(),
        'cheque_type': _type,
        'bank_name': _bankCtrl.text.trim().isEmpty ? null : _bankCtrl.text.trim(),
        'branch_name':
            _branchCtrl.text.trim().isEmpty ? null : _branchCtrl.text.trim(),
        'drawer_name':
            _drawerCtrl.text.trim().isEmpty ? null : _drawerCtrl.text.trim(),
        'amount': double.parse(_amountCtrl.text.trim()),
        'currency_code': 'USD',
        'issue_date': DateFormat('yyyy-MM-dd').format(_issueDate),
        'due_date': DateFormat('yyyy-MM-dd').format(_dueDate),
        'party_type': _partyType,
        'party_name': _partyNameCtrl.text.trim().isEmpty
            ? null
            : _partyNameCtrl.text.trim(),
        'notes': _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      });
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تسجيل شيك جديد'),
        content: SizedBox(
          width: 560,
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_error != null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.danger.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: AppColors.danger,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _type,
                          decoration:
                              const InputDecoration(labelText: 'نوع الشيك'),
                          items: const [
                            DropdownMenuItem(
                                value: 'incoming', child: Text('وارد')),
                            DropdownMenuItem(
                                value: 'outgoing', child: Text('صادر')),
                          ],
                          onChanged: (v) =>
                              setState(() => _type = v ?? 'incoming'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _partyType,
                          decoration: const InputDecoration(labelText: 'الطرف'),
                          items: const [
                            DropdownMenuItem(
                                value: 'customer', child: Text('عميل')),
                            DropdownMenuItem(
                                value: 'supplier', child: Text('مورد')),
                          ],
                          onChanged: (v) =>
                              setState(() => _partyType = v ?? 'customer'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _numberCtrl,
                          decoration: const InputDecoration(
                            labelText: 'رقم الشيك *',
                          ),
                          validator: (v) => (v == null || v.trim().isEmpty)
                              ? 'رقم الشيك مطلوب'
                              : null,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _amountCtrl,
                          decoration: const InputDecoration(
                            labelText: 'المبلغ *',
                          ),
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          validator: (v) {
                            final d = double.tryParse((v ?? '').trim());
                            if (d == null || d <= 0) {
                              return 'أدخل مبلغاً صحيحاً أكبر من صفر';
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _bankCtrl,
                          decoration:
                              const InputDecoration(labelText: 'اسم البنك'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _branchCtrl,
                          decoration:
                              const InputDecoration(labelText: 'الفرع'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _drawerCtrl,
                          decoration: const InputDecoration(
                              labelText: 'اسم الساحب / المسحوب عليه'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _partyNameCtrl,
                          decoration: const InputDecoration(
                              labelText: 'اسم الطرف (عميل/مورد)'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.event, size: 16),
                          label: Text(
                            'تاريخ الإصدار: ${DateFormat('yyyy/MM/dd').format(_issueDate)}',
                          ),
                          onPressed: () => _pickDate(true),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.event_available, size: 16),
                          label: Text(
                            'تاريخ الاستحقاق: ${DateFormat('yyyy/MM/dd').format(_dueDate)}',
                          ),
                          onPressed: () => _pickDate(false),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'ملاحظات'),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.secondaryContainerFor(context),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _type == 'incoming'
                          ? 'قيد الاستلام: مدين أوراق قبض (1330) ← دائن حساب العميل (1300)'
                          : 'قيد الإصدار: مدين حساب المورد (2100) ← دائن أوراق دفع (2130)',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.isDark(context)
                            ? AppColors.darkTextPrimary
                            : AppColors.textStrong,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('حفظ الشيك'),
          ),
        ],
      ),
    );
  }
}
