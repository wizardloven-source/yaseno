// ============================================================================
// الرواتب وشؤون الموظفين البسيطة (Basic Payroll & Advances)
//
// تبويبان:
//   1) بطاقات الموظفين — الأجر الأساسي والبدلات، وحالة الموظف.
//   2) مسير الرواتب والسلف الشهرية — توليد المسير بضغطة واحدة، إضافة سلفة/
//      مكافأة/خصم، واعتماد المسير الذي يُرحّل قيداً محاسبياً متوازناً.
//
// قيد الاعتماد:
//   مدين  مصروف الرواتب والأجور (5110) + بدلات ومكافآت (5120)
//   دائن  الصندوق/البنك (1010) + سلف الموظفين (1660)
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

class PayrollManagementScreen extends StatefulWidget {
  const PayrollManagementScreen({super.key});

  @override
  State<PayrollManagementScreen> createState() => _PayrollManagementScreenState();
}

class _PayrollManagementScreenState extends State<PayrollManagementScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();
  late final TabController _tabs;

  List<Map<String, dynamic>> _employees = [];
  List<Map<String, dynamic>> _advances = [];
  List<Map<String, dynamic>> _runs = [];
  Map<String, dynamic> _empSummary = {};
  Decimal _openAdvances = Decimal.zero;

  String _period = DateFormat('yyyy-MM').format(DateTime.now());
  bool _isLoading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final empRes = await _api.get('payroll/employees',
          queryParameters: {'limit': 500});
      final advRes =
          await _api.get('payroll/advances', queryParameters: {'limit': 200});
      final runRes =
          await _api.get('payroll/runs', queryParameters: {'limit': 100});

      if (!mounted) return;

      final empData = empRes['data'] is Map ? empRes['data'] : empRes;
      final advData = advRes['data'] is Map ? advRes['data'] : advRes;
      final runData = runRes['data'] is Map ? runRes['data'] : runRes;

      setState(() {
        _employees = _asList(empData is Map ? empData['items'] : empData);
        _empSummary = (empData is Map && empData['summary'] is Map)
            ? Map<String, dynamic>.from(empData['summary'])
            : {};
        _advances = _asList(advData is Map ? advData['items'] : advData);
        _openAdvances = parseMoneyOrZero(
            advData is Map ? advData['open_total'] : null);
        _runs = _asList(runData is Map ? runData['items'] : runData);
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

  List<Map<String, dynamic>> _asList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  void _snack(String msg, Color color) {
    if (!mounted) return;
    AppToast.info(context, msg);
  }

  // ===========================================================================
  // إضافة موظف
  // ===========================================================================

  Future<void> _addEmployee() async {
    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _EmployeeFormDialog(api: _api),
    );
    if (created == true) await _load();
  }

  // ===========================================================================
  // إضافة سلفة / مكافأة / خصم
  // ===========================================================================

  Future<void> _addAdvance() async {
    if (_employees.isEmpty) {
      _snack('أضف موظفاً أولاً قبل تسجيل السلف', AppColors.warning);
      return;
    }
    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _AdvanceFormDialog(
        api: _api,
        employees: _employees,
        period: _period,
      ),
    );
    if (created == true) await _load();
  }

  // ===========================================================================
  // توليد المسير
  // ===========================================================================

  Future<void> _generateRun() async {
    setState(() => _busy = true);
    try {
      final result = await _api.generatePayrollRun({'period': _period});
      final count = result['employee_count'] ?? 0;
      final net = parseMoneyOrZero(result['total_net']);
      _snack(
        '✅ تم توليد مسير $_period لـ $count موظف — صافي ${formatMoney(net)}',
        AppColors.success,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack('❌ ${ErrorUtils.sanitize(e)}', AppColors.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ===========================================================================
  // اعتماد وترحيل المسير
  // ===========================================================================

  Future<void> _approveRun(Map<String, dynamic> run) async {
    final runId = (run['id'] ?? '').toString();
    final number = (run['payrun_number'] ?? '').toString();
    final net = parseMoneyOrZero(run['total_net']);
    final gross = parseMoneyOrZero(run['total_gross']);
    final adv = parseMoneyOrZero(run['total_advances']);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('اعتماد وترحيل مسير $number'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الفترة: ${run['period']}'),
              Text('عدد الموظفين: ${run['employee_count']}'),
              Text('إجمالي الأجور: ${formatMoney(gross)}'),
              Text('خصم السلف: ${formatMoney(adv)}'),
              Text(
                'صافي المستحق: ${formatMoney(net)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                ),
                child: const Text(
                  'سيُسجَّل قيد متوازن:\n'
                  'مدين مصروف الرواتب (5110) + بدلات (5120)\n'
                  'دائن الصندوق/البنك (1010) + سلف الموظفين (1660)',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.check, size: 16),
              onPressed: () => Navigator.pop(ctx, true),
              label: const Text('اعتماد وترحيل'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _busy = true);
    try {
      final res = await _api.approvePayrollRun(runId);
      final je = (res['journal_entry_id'] ?? '').toString();
      _snack(
        '✅ تم اعتماد المسير وترحيل القيد'
        '${je.isNotEmpty ? ' (${je.substring(0, 8)}…)' : ''}',
        AppColors.success,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack('❌ ${ErrorUtils.sanitize(e)}', AppColors.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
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
          title: const Text('الرواتب وشؤون الموظفين'),
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          actions: [
            IconButton(
              tooltip: 'تحديث',
              icon: const Icon(Icons.refresh),
              onPressed: _load,
            ),
          ],
          bottom: TabBar(
            controller: _tabs,
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            tabs: const [
              Tab(icon: Icon(Icons.badge_outlined), text: 'بطاقات الموظفين'),
              Tab(icon: Icon(Icons.payments_outlined), text: 'مسير الرواتب والسلف'),
            ],
          ),
        ),
        body: Column(
          children: [
            _buildSummaryBar(),
            Expanded(
              child: _isLoading
                  ? const LoadingState()
                  : _error != null
                      ? _buildError()
                      : TabBarView(
                          controller: _tabs,
                          children: [
                            _buildEmployeesTab(),
                            _buildPayrollTab(),
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline, size: 48, color: AppColors.danger),
          const SizedBox(height: 12),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          AppButton(
              label: 'إعادة المحاولة', icon: Icons.refresh, onPressed: _load),
        ],
      ),
    );
  }

  Widget _buildSummaryBar() {
    final active = _empSummary['active_count'] ?? _employees.length;
    final basic = parseMoneyOrZero(_empSummary['total_basic']);
    final allow = parseMoneyOrZero(_empSummary['total_allowances']);

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          _statCard('موظفون نشطون', '$active', Icons.people,
              AppColors.primary),
          _statCard('إجمالي الأجور الأساسية', formatMoney(basic),
              Icons.account_balance_wallet, AppColors.edit),
          _statCard('إجمالي البدلات', formatMoney(allow), Icons.add_card,
              AppColors.secondary),
          _statCard('سلف مفتوحة', formatMoney(_openAdvances),
              Icons.request_quote, AppColors.warning),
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

  // ===========================================================================
  // تبويب بطاقات الموظفين
  // ===========================================================================

  Widget _buildEmployeesTab() {
    if (_employees.isEmpty) {
      return EmptyState(
        icon: Icons.badge_outlined,
        title: 'لا توجد بطاقات موظفين',
        message: 'أضف الموظفين بأجرهم الأساسي وبدلاتهم لبدء مسير الرواتب الشهري.',
        actionLabel: 'إضافة موظف',
        onAction: _addEmployee,
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'بطاقات الموظفين — الأجر الأساسي والبدلات',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
              AppButton(
                label: 'إضافة موظف',
                icon: Icons.person_add_alt,
                onPressed: _addEmployee,
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: AppCard(
                child: AppTableSurface(
child: DataTable(
                  columnSpacing: 18,
                  headingRowColor: WidgetStatePropertyAll(
                    AppColors.primary.withValues(alpha: 0.06),
                  ),
                  columns: const [
                    DataColumn(label: Text('الكود')),
                    DataColumn(label: Text('الاسم')),
                    DataColumn(label: Text('المسمى الوظيفي')),
                    DataColumn(label: Text('القسم')),
                    DataColumn(label: Text('تاريخ التعيين')),
                    DataColumn(label: Text('الأجر الأساسي')),
                    DataColumn(label: Text('البدلات')),
                    DataColumn(label: Text('الإجمالي')),
                    DataColumn(label: Text('الحالة')),
                  ],
                  rows: _employees.map((e) {
                    final basic = parseMoneyOrZero(e['salary_amount']);
                    final allow = parseMoneyOrZero(e['allowances_amount']);
                    final status = (e['status'] ?? '').toString();
                    return DataRow(cells: [
                      DataCell(Text((e['employee_code'] ?? '—').toString(),
                          style:
                              const TextStyle(fontWeight: FontWeight.w600))),
                      DataCell(Text((e['name'] ?? '—').toString())),
                      DataCell(Text((e['job_title'] ?? '—').toString())),
                      DataCell(Text((e['department_code'] ?? '—').toString())),
                      DataCell(Text(_fmtDate(e['hire_date']))),
                      DataCell(Text(formatMoney(basic))),
                      DataCell(Text(formatMoney(allow))),
                      DataCell(Text(
                        formatMoney(basic + allow),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      )),
                      DataCell(_chip(
                        status == 'active' ? 'نشط' : 'موقوف',
                        status == 'active'
                            ? AppColors.success
                            : AppColors.textMuted,
                      )),
                    ]);
                  }).toList(),
                ),
),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // تبويب مسير الرواتب والسلف
  // ===========================================================================

  Widget _buildPayrollTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildPeriodBar(),
          const SizedBox(height: 12),
          _buildRunsSection(),
          const SizedBox(height: 16),
          _buildAdvancesSection(),
        ],
      ),
    );
  }

  Widget _buildPeriodBar() {
    return AppCard(
      child: Row(
        children: [
          const Icon(Icons.calendar_month,
              size: 18, color: AppColors.primary),
          const SizedBox(width: 8),
          const Text('فترة المسير:', style: TextStyle(fontSize: 13)),
          const SizedBox(width: 8),
          SizedBox(
            width: 130,
            child: TextFormField(
              initialValue: _period,
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'YYYY-MM',
                border: OutlineInputBorder(),
              ),
              onFieldSubmitted: (v) => setState(() => _period = v.trim()),
              onChanged: (v) {
                if (RegExp(r'^\d{4}-\d{2}$').hasMatch(v.trim())) {
                  _period = v.trim();
                }
              },
            ),
          ),
          const SizedBox(width: 12),
          AppButton(
            label: 'توليد المسير',
            icon: Icons.auto_awesome,
            loading: _busy,
            onPressed: _busy ? null : _generateRun,
          ),
          const SizedBox(width: 8),
          AppButton(
            label: 'إضافة سلفة/مكافأة',
            icon: Icons.request_quote_outlined,
            variant: AppButtonVariant.secondary,
            onPressed: _addAdvance,
          ),
          const Spacer(),
          Text(
            '${_runs.length} مسير مسجَّل',
            style:
                const TextStyle(fontSize: 12, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildRunsSection() {
    if (_runs.isEmpty) {
      return const AppCard(
        child: Padding(
          padding: EdgeInsets.all(20),
          child: Column(
            children: [
              Icon(Icons.payments_outlined,
                  size: 40, color: AppColors.textMuted),
              SizedBox(height: 10),
              Text('لا توجد مسيرات رواتب بعد',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              SizedBox(height: 6),
              Text(
                'اختر الفترة ثم اضغط «توليد المسير» لإنشاء مسوّدة الشهر '
                'من بطاقات الموظفين والسلف المفتوحة.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            ],
          ),
        ),
      );
    }
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppCardTitle(title: 'مسيرات الرواتب'),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: AppTableSurface(
child: DataTable(
              columnSpacing: 16,
              headingRowColor: WidgetStatePropertyAll(
                AppColors.primary.withValues(alpha: 0.06),
              ),
              columns: const [
                DataColumn(label: Text('رقم المسير')),
                DataColumn(label: Text('الفترة')),
                DataColumn(label: Text('الموظفون')),
                DataColumn(label: Text('إجمالي الأجور')),
                DataColumn(label: Text('السلف')),
                DataColumn(label: Text('البدلات/مكافآت')),
                DataColumn(label: Text('الصافي')),
                DataColumn(label: Text('الحالة')),
                DataColumn(label: Text('القيد')),
                DataColumn(label: Text('إجراء')),
              ],
              rows: _runs.map((r) {
                final status = (r['status'] ?? '').toString();
                final posted = status == 'posted';
                final je = (r['journal_entry_id'] ?? '').toString();
                return DataRow(
                  onSelectChanged: r['id'] == null
                      ? null
                      : (_) => context
                          .push('/payroll/runs/${r['id']}')
                          .then((_) {
                        if (mounted) _load();
                      }),
                  cells: [
                  DataCell(Text(
                      (r['payrun_number'] ?? '—').toString(),
                      style: const TextStyle(fontWeight: FontWeight.w600))),
                  DataCell(Text((r['period'] ?? '').toString())),
                  DataCell(Text('${r['employee_count'] ?? 0}')),
                  DataCell(Text(formatMoney(r['total_gross']))),
                  DataCell(Text(formatMoney(r['total_advances']))),
                  DataCell(Text(formatMoney(r['total_allowances']))),
                  DataCell(Text(
                    formatMoney(r['total_net']),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppColors.success),
                  )),
                  DataCell(_chip(
                    posted ? 'معتمد ومرحّل' : 'مسوّدة',
                    posted ? AppColors.success : AppColors.warning,
                  )),
                  DataCell(Text(
                    je.isEmpty ? '—' : '${je.substring(0, 8)}…',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.textMuted),
                  )),
                  DataCell(posted
                      ? const Text('—')
                      : TextButton(
                          onPressed:
                              _busy ? null : () => _approveRun(r),
                          child: const Text('اعتماد وترحيل'),
                        )),
                  ],
                );
              }).toList(),
            ),
),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancesSection() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCardTitle(
            title: 'السلف والمكافآت والخصومات',
            trailing: TextButton.icon(
              onPressed: _addAdvance,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('إضافة'),
            ),
          ),
          const SizedBox(height: 8),
          if (_advances.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'لا توجد سلف أو مكافآت مسجّلة لهذه الفترة.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: AppTableSurface(
child: DataTable(
                columnSpacing: 16,
                headingRowColor: WidgetStatePropertyAll(
                  AppColors.primary.withValues(alpha: 0.06),
                ),
                columns: const [
                  DataColumn(label: Text('الكود')),
                  DataColumn(label: Text('الموظف')),
                  DataColumn(label: Text('النوع')),
                  DataColumn(label: Text('المبلغ')),
                  DataColumn(label: Text('الشهر')),
                  DataColumn(label: Text('التاريخ')),
                  DataColumn(label: Text('الحالة')),
                ],
                rows: _advances.map((a) {
                  final kind = (a['kind'] ?? '').toString();
                  final status = (a['status'] ?? '').toString();
                  return DataRow(cells: [
                    DataCell(Text((a['employee_code'] ?? '—').toString(),
                        style: const TextStyle(fontWeight: FontWeight.w600))),
                    DataCell(Text((a['employee_name'] ?? '—').toString())),
                    DataCell(_chip(
                      (a['kind_label'] ?? kind).toString(),
                      kind == 'bonus'
                          ? AppColors.success
                          : kind == 'deduction'
                              ? AppColors.danger
                              : AppColors.edit,
                    )),
                    DataCell(Text(
                      formatMoney(a['amount']),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    )),
                    DataCell(Text((a['payroll_month'] ?? '—').toString())),
                    DataCell(Text(_fmtDate(a['advance_date']))),
                    DataCell(_chip(
                      status == 'open'
                          ? 'مفتوحة'
                          : status == 'settled'
                              ? 'مُسوّاة'
                              : 'ملغاة',
                      status == 'open'
                          ? AppColors.warning
                          : status == 'settled'
                              ? AppColors.success
                              : AppColors.textMuted,
                    )),
                  ]);
                }).toList(),
              ),
),
            ),
        ],
      ),
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
            fontSize: 11, color: color, fontWeight: FontWeight.w600),
      ),
    );
  }

  String _fmtDate(dynamic value) {
    if (value == null) return '—';
    try {
      return DateFormat('yyyy/MM/dd').format(DateTime.parse(value.toString()));
    } catch (_) {
      return value.toString();
    }
  }
}

// ============================================================================
// نافذة إضافة موظف
// ============================================================================

class _EmployeeFormDialog extends StatefulWidget {
  const _EmployeeFormDialog({required this.api});

  final ApiService api;

  @override
  State<_EmployeeFormDialog> createState() => _EmployeeFormDialogState();
}

class _EmployeeFormDialogState extends State<_EmployeeFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _codeCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _jobCtrl = TextEditingController();
  final _deptCtrl = TextEditingController();
  final _basicCtrl = TextEditingController();
  final _allowCtrl = TextEditingController();
  DateTime _hireDate = DateTime.now();
  bool _saving = false;

  @override
  void dispose() {
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    _jobCtrl.dispose();
    _deptCtrl.dispose();
    _basicCtrl.dispose();
    _allowCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await widget.api.createEmployee({
        if (_codeCtrl.text.trim().isNotEmpty)
          'employee_code': _codeCtrl.text.trim(),
        'name': _nameCtrl.text.trim(),
        if (_jobCtrl.text.trim().isNotEmpty) 'job_title': _jobCtrl.text.trim(),
        if (_deptCtrl.text.trim().isNotEmpty)
          'department_code': _deptCtrl.text.trim(),
        'hire_date': DateFormat('yyyy-MM-dd').format(_hireDate),
        'salary_amount': _basicCtrl.text.trim().isEmpty
            ? '0'
            : _basicCtrl.text.trim(),
        'allowances_amount': _allowCtrl.text.trim().isEmpty
            ? '0'
            : _allowCtrl.text.trim(),
        'salary_currency': 'USD',
        'status': 'active',
      });
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('بطاقة موظف جديدة'),
        content: SizedBox(
          width: 480,
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: _codeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'كود الموظف (اختياري — يُولَّد تلقائياً)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم الموظف *',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'الاسم مطلوب'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _jobCtrl,
                          decoration: const InputDecoration(
                            labelText: 'المسمى الوظيفي',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _deptCtrl,
                          decoration: const InputDecoration(
                            labelText: 'كود القسم',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _basicCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          decoration: const InputDecoration(
                            labelText: 'الأجر الأساسي *',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            final d = parseMoney(v);
                            if (d == null || d < Decimal.zero) {
                              return 'أدخل مبلغاً صحيحاً';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _allowCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          decoration: const InputDecoration(
                            labelText: 'البدلات',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return null;
                            final d = parseMoney(v);
                            if (d == null || d < Decimal.zero) {
                              return 'أدخل مبلغاً صحيحاً';
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _hireDate,
                        firstDate: DateTime(2000),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) setState(() => _hireDate = picked);
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'تاريخ التعيين',
                        border: OutlineInputBorder(),
                        suffixIcon: Icon(Icons.calendar_today, size: 18),
                      ),
                      child:
                          Text(DateFormat('yyyy/MM/dd').format(_hireDate)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            icon: _saving
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save, size: 16),
            onPressed: _saving ? null : _save,
            label: const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// نافذة إضافة سلفة / مكافأة / خصم
// ============================================================================

class _AdvanceFormDialog extends StatefulWidget {
  const _AdvanceFormDialog({
    required this.api,
    required this.employees,
    required this.period,
  });

  final ApiService api;
  final List<Map<String, dynamic>> employees;
  final String period;

  @override
  State<_AdvanceFormDialog> createState() => _AdvanceFormDialogState();
}

class _AdvanceFormDialogState extends State<_AdvanceFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _monthCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String? _employeeCode;
  String _kind = 'advance';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _monthCtrl.text = widget.period;
    if (widget.employees.isNotEmpty) {
      _employeeCode = widget.employees.first['employee_code']?.toString();
    }
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _monthCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_employeeCode == null) return;
    setState(() => _saving = true);
    try {
      await widget.api.createAdvance({
        'employee_code': _employeeCode,
        'kind': _kind,
        'amount': _amountCtrl.text.trim(),
        'payroll_month': _monthCtrl.text.trim(),
        if (_notesCtrl.text.trim().isNotEmpty)
          'notes': _notesCtrl.text.trim(),
      });
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('سلفة / مكافأة / خصم'),
        content: SizedBox(
          width: 440,
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: _employeeCode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'الموظف *',
                      border: OutlineInputBorder(),
                    ),
                    items: widget.employees
                        .map((e) => DropdownMenuItem(
                              value: e['employee_code']?.toString(),
                              child: Text(
                                '${e['employee_code']} — ${e['name']}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (v) => setState(() => _employeeCode = v),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _kind,
                    decoration: const InputDecoration(
                      labelText: 'النوع',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'advance', child: Text('سلفة')),
                      DropdownMenuItem(value: 'bonus', child: Text('مكافأة')),
                      DropdownMenuItem(value: 'deduction', child: Text('خصم')),
                    ],
                    onChanged: (v) =>
                        setState(() => _kind = v ?? 'advance'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _amountCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          decoration: const InputDecoration(
                            labelText: 'المبلغ *',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            final d = parseMoney(v);
                            if (d == null || d <= Decimal.zero) {
                              return 'أدخل مبلغاً أكبر من صفر';
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: _monthCtrl,
                          decoration: const InputDecoration(
                            labelText: 'شهر الاستحقاق *',
                            hintText: 'YYYY-MM',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            if (v == null ||
                                !RegExp(r'^\d{4}-\d{2}$').hasMatch(v.trim())) {
                              return 'صيغة غير صحيحة';
                            }
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظات',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'السلفة تُصرف نقداً بقيد فوري (مدين سلف الموظفين 1660)، '
                    'أما المكافأة والخصم فيُسوّيان عند اعتماد مسير الشهر.',
                    style:
                        TextStyle(fontSize: 11, color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            icon: _saving
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save, size: 16),
            onPressed: _saving ? null : _save,
            label: const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}
