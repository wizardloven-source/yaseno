import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/currency_helper.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../presentation/widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';

class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({super.key});

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _projects = [];
  Map<String, dynamic>? _overview;
  bool _isLoading = true;
  String? _error;

  String? _statusFilter;
  String? _search;

  final _nameController = TextEditingController();
  final _codeController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _customerNameController = TextEditingController();
  final _managerNameController = TextEditingController();
  final _budgetController = TextEditingController();
  final _startDateController = TextEditingController();
  final _endDateController = TextEditingController();
  final _expenseController = TextEditingController();
  final _expenseNotesController = TextEditingController();
  final _budgetNewController = TextEditingController();
  String _selectedStatus = 'planning';
  String _selectedBudgetCurrency = 'USD';

  @override
  void initState() {
    super.initState();
    _selectedBudgetCurrency = CurrencyHelper.baseCurrency;
    _loadData();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _codeController.dispose();
    _descriptionController.dispose();
    _customerNameController.dispose();
    _managerNameController.dispose();
    _budgetController.dispose();
    _startDateController.dispose();
    _endDateController.dispose();
    _expenseController.dispose();
    _expenseNotesController.dispose();
    _budgetNewController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final query = <String, dynamic>{};
      if (_statusFilter != null && _statusFilter!.isNotEmpty) {
        query['status'] = _statusFilter;
      }
      if (_search != null && _search!.isNotEmpty) {
        query['search'] = _search;
      }
      final response = await _api.get('projects', queryParameters: query);
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];

      Map<String, dynamic>? overview = null;
      try {
        final ovResponse = await _api.get('projects/overview');
        final ovData = ovResponse['data'] ?? ovResponse;
        if (ovData is Map<String, dynamic>) {
          overview = ovData;
        } else if (ovData is Map) {
          overview = Map<String, dynamic>.from(ovData);
        }
      } catch (_) {
        overview = null;
      }

      if (!mounted) return;
      setState(() {
        _projects = (items as List).cast<Map<String, dynamic>>();
        _overview = overview;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  // =========================================================================
  // Labels & Colors
  // =========================================================================

  String _statusLabel(String status) {
    switch (status) {
      case 'planning':
        return 'تخطيط';
      case 'active':
        return 'نشط';
      case 'on_hold':
        return 'معلّق';
      case 'completed':
        return 'مكتمل';
      case 'cancelled':
        return 'ملغي';
      case 'archived':
        return 'مؤرشف';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'active':
        return AppColors.success;
      case 'planning':
        return AppColors.info;
      case 'on_hold':
        return AppColors.warning;
      case 'completed':
        return AppColors.primary;
      case 'cancelled':
        return AppColors.danger;
      case 'archived':
        return AppColors.textSecondary;
      default:
        return AppColors.textSecondary;
    }
  }

  IconData _statusIcon(String status) {
    switch (status) {
      case 'active':
        return Icons.play_circle_fill;
      case 'planning':
        return Icons.event_note;
      case 'on_hold':
        return Icons.pause_circle;
      case 'completed':
        return Icons.check_circle;
      case 'cancelled':
        return Icons.cancel;
      case 'archived':
        return Icons.archive;
      default:
        return Icons.help_outline;
    }
  }

  String _alertLabel(String alert) {
    switch (alert) {
      case 'warning':
        return 'تنبيه';
      case 'critical':
        return 'حرج';
      case 'over':
        return 'تجاوز';
      default:
        return 'ضمن الميزانية';
    }
  }

  Color _alertColor(String alert) {
    switch (alert) {
      case 'warning':
        return AppColors.warning;
      case 'critical':
        return AppColors.primary;
      case 'over':
        return AppColors.danger;
      default:
        return AppColors.success;
    }
  }

  String _fmt(dynamic value) {
    if (value == null) return '0';
    try {
      return formatMoney(value);
    } catch (_) {
      return value.toString();
    }
  }

  // =========================================================================
  // إنشاء / تعديل
  // =========================================================================

  void _showProjectDialog({Map<String, dynamic>? project}) {
    final isEdit = project != null;
    _nameController.text = project?['name'] ?? '';
    _codeController.text = project?['code'] ?? '';
    _descriptionController.text = project?['description'] ?? '';
    _customerNameController.text = project?['customer_name'] ?? '';
    _managerNameController.text = project?['manager_name'] ?? '';
    _budgetController.text = (project?['budget_amount'] ?? '').toString();
    _selectedStatus = project?['status'] ?? 'planning';
    _selectedBudgetCurrency =
        project?['budget_currency'] ?? CurrencyHelper.baseCurrency;
    _startDateController.text = project?['start_date'] != null
        ? (project!['start_date'].toString().split('T').first)
        : '';
    _endDateController.text = project?['end_date'] != null
        ? (project!['end_date'].toString().split('T').first)
        : '';

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(isEdit ? 'تعديل المشروع' : 'إضافة مشروع جديد'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isEdit)
                  TextField(
                    controller: _codeController,
                    decoration: const InputDecoration(
                      labelText: 'الكود (اختياري - يُولّد تلقائياً)',
                    ),
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'اسم المشروع',
                    hintText: 'مثال: بناء مستودع زين',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _descriptionController,
                  decoration: const InputDecoration(labelText: 'الوصف'),
                  maxLines: 2,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _customerNameController,
                        decoration:
                            const InputDecoration(labelText: 'اسم العميل'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _managerNameController,
                        decoration:
                            const InputDecoration(labelText: 'اسم المدير'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _budgetController,
                        decoration: const InputDecoration(labelText: 'الميزانية'),
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _selectedBudgetCurrency,
                        decoration: const InputDecoration(labelText: 'العملة'),
                        items: CurrencyHelper.currencyCodes
                            .map((c) =>
                                DropdownMenuItem(value: c, child: Text(c)))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) _selectedBudgetCurrency = v;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: DateTime.now(),
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            _startDateController.text =
                                picked.toIso8601String().split('T').first;
                          }
                        },
                        icon:
                            const Icon(Icons.calendar_today, size: 16),
                        label: Text(
                            'البداية: ${_startDateController.text.isEmpty ? '...' : _startDateController.text}'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: DateTime.now(),
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            _endDateController.text =
                                picked.toIso8601String().split('T').first;
                          }
                        },
                        icon:
                            const Icon(Icons.calendar_today, size: 16),
                        label: Text(
                            'النهاية: ${_endDateController.text.isEmpty ? '...' : _endDateController.text}'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _selectedStatus,
                  decoration: const InputDecoration(labelText: 'الحالة'),
                  items: const [
                    DropdownMenuItem(value: 'planning', child: Text('تخطيط')),
                    DropdownMenuItem(value: 'active', child: Text('نشط')),
                    DropdownMenuItem(value: 'on_hold', child: Text('معلّق')),
                    DropdownMenuItem(value: 'completed', child: Text('مكتمل')),
                    DropdownMenuItem(value: 'cancelled', child: Text('ملغي')),
                    DropdownMenuItem(value: 'archived', child: Text('مؤرشف')),
                  ],
                  onChanged: (v) {
                    if (v != null) _selectedStatus = v;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.buttonCancel),
              child: const Text('إلغاء'),
            ),
            AppButton(
              label: 'حفظ',
              variant: AppButtonVariant.success,
              onPressed: () => _saveProject(ctx, project),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveProject(
      BuildContext dialogContext, Map<String, dynamic>? project) async {
    final id = project?['id'];
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _snack('اسم المشروع مطلوب', isError: true);
      return;
    }

    final data = <String, dynamic>{
      'name': name,
      'description': _descriptionController.text.trim().isEmpty
          ? null
          : _descriptionController.text.trim(),
      'customer_name': _customerNameController.text.trim().isEmpty
          ? null
          : _customerNameController.text.trim(),
      'manager_name': _managerNameController.text.trim().isEmpty
          ? null
          : _managerNameController.text.trim(),
      'budget_amount': double.tryParse(_budgetController.text),
      'budget_currency': _selectedBudgetCurrency,
      'status': _selectedStatus,
      'start_date': _startDateController.text.isEmpty
          ? null
          : _startDateController.text,
      'end_date': _endDateController.text.isEmpty
          ? null
          : _endDateController.text,
    };

    try {
      if (id != null) {
        data['version'] = project?['version'] ?? 1;
        data.remove('status');
        await _api.put('projects/$id', data: data);
      } else {
        final code = _codeController.text.trim();
        if (code.isNotEmpty) data['code'] = code;
        await _api.post('projects', data: data);
      }
      if (!dialogContext.mounted) return;
      Navigator.pop(dialogContext);
      if (!mounted) return;
      _loadData();
    } catch (e) {
      if (mounted) {
        _snack(ErrorUtils.sanitize(e), isError: true);
      }
    }
  }

  // =========================================================================
  // الحالة
  // =========================================================================

  void _showStatusDialog(Map<String, dynamic> project) {
    String newStatus = project['status'] ?? 'planning';
    final reasonController = TextEditingController();

    final priorities = <String>[
      'planning',
      'active',
      'on_hold',
      'completed',
      'cancelled',
      'archived',
    ];

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text('تغيير حالة المشروع'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: priorities
                      .map((s) => FilterChip(
                            label: Text(_statusLabel(s)),
                            selected: newStatus == s,
                            onSelected: (_) =>
                                setDialogState(() => newStatus = s),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  decoration:
                      const InputDecoration(labelText: 'السبب (اختياري)'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'تغيير الحالة',
                variant: AppButtonVariant.success,
                onPressed: () async {
                  try {
                    await _api.post('projects/${project['id']}/status', data: {
                      'status': newStatus,
                      'reason': reasonController.text.trim().isEmpty
                          ? null
                          : reasonController.text.trim(),
                    });
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    _loadData();
                  } catch (e) {
                    if (!mounted) return;
                    if (mounted) {
                      _snack(ErrorUtils.sanitize(e), isError: true);
                    }
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // المصروفات والميزانية
  // =========================================================================

  void _showExpenseDialog(Map<String, dynamic> project) {
    _expenseController.clear();
    _expenseNotesController.clear();

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('تسجيل مصروف'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${project['code']} - ${project['name']}'),
              const SizedBox(height: 4),
              Text(
                'المتبقي: ${_fmt(project['remaining_amount'])} ${project['budget_currency'] ?? ''}',
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _expenseController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'المبلغ'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _expenseNotesController,
                decoration: const InputDecoration(labelText: 'ملاحظات'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.buttonCancel),
              child: const Text('إلغاء'),
            ),
            AppButton(
              label: 'تسجيل',
              variant: AppButtonVariant.success,
              onPressed: () async {
                final amount = double.tryParse(_expenseController.text.trim());
                if (amount == null || amount <= 0) {
                  _snack('أدخل مبلغاً صحيحاً', isError: true);
                  return;
                }
                try {
                  await _api.post('projects/${project['id']}/expenses',
                      data: {
                        'amount': amount,
                        'notes': _expenseNotesController.text.trim().isEmpty
                            ? null
                            : _expenseNotesController.text.trim(),
                      });
                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);
                  if (!mounted) return;
                  _loadData();
                } catch (e) {
                  if (!mounted) return;
                  if (mounted) {
                    _snack(ErrorUtils.sanitize(e), isError: true);
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showBudgetDialog(Map<String, dynamic> project) {
    _budgetNewController.clear();
    String currency = project['budget_currency'] ?? CurrencyHelper.baseCurrency;

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('تعيين الميزانية'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'المصروف الحالي: ${_fmt(project['actual_amount'])} ${project['budget_currency'] ?? ''}',
                  style: const TextStyle(
                      color: AppColors.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _budgetNewController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'الميزانية الجديدة'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: currency,
                  decoration: const InputDecoration(labelText: 'العملة'),
                  items: CurrencyHelper.currencyCodes
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) => setDialogState(() {
                    if (v != null) currency = v;
                  }),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'حفظ',
                variant: AppButtonVariant.success,
                onPressed: () async {
                  final amount =
                      double.tryParse(_budgetNewController.text.trim());
                  if (amount == null || amount < 0) {
                    _snack('أدخل مبلغاً صحيحاً', isError: true);
                    return;
                  }
                  try {
                    await _api.post('projects/${project['id']}/budget',
                        data: {'amount': amount, 'currency': currency});
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    _loadData();
                  } catch (e) {
                    if (!mounted) return;
                    if (mounted) {
                      _snack(ErrorUtils.sanitize(e), isError: true);
                    }
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // التفاصيل
  // =========================================================================

  void _showDetails(Map<String, dynamic> project) {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('${project['code']} - ${project['name']}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _detailRow('الحالة', _statusLabel(project['status'] ?? '')),
                _detailRow('العميل', project['customer_name'] ?? '—'),
                _detailRow('المدير', project['manager_name'] ?? '—'),
                _detailRow(
                    'الميزانية',
                    '${_fmt(project['budget_amount'])} ${project['budget_currency'] ?? ''}'),
                _detailRow(
                    'المصروف الفعلي',
                    '${_fmt(project['actual_amount'])} ${project['budget_currency'] ?? ''}'),
                _detailRow(
                    'المتبقي',
                    '${_fmt(project['remaining_amount'])} ${project['budget_currency'] ?? ''}'),
                _detailRow(
                    'نسبة الاستخدام',
                    '${_fmt(project['budget_utilization_percent'])}%'),
                _detailRow(
                    'تنبيه الميزانية', _alertLabel(project['budget_alert'] ?? '')),
                _detailRow('تاريخ البداية',
                    project['start_date']?.toString().split('T').first ?? '—'),
                _detailRow('تاريخ النهاية',
                    project['end_date']?.toString().split('T').first ?? '—'),
                if (project['description'] != null)
                  _detailRow('الوصف', project['description'].toString()),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.buttonCancel),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: const TextStyle(color: AppColors.textSecondary)),
          Text(value,
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  // =========================================================================
  // الحذف
  // =========================================================================

  Future<void> _deleteProject(Map<String, dynamic> project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف المشروع'),
          content: Text('هل أنت متأكد من حذف "${project['name']}"؟'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حذف',
                    style: TextStyle(color: AppColors.danger))),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.delete('projects/${project['id']}');
      _loadData();
    } catch (e) {
      if (mounted) {
        _snack(ErrorUtils.sanitize(e), isError: true);
      }
    }
  }

  void _snack(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppColors.danger : AppColors.success,
      ),
    );
  }

  // =========================================================================
  // البناء
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('المشاريع'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.filter_list),
            tooltip: 'تصفية',
            onPressed: _showFilterDialog,
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(ErrorUtils.sanitize(_error)),
              leading: const Icon(Icons.wifi_off, color: AppColors.warning),
              actions: [
                TextButton(
                    onPressed: _loadData, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          if (_overview != null) _buildOverview(_overview!),
          if (_statusFilter != null || (_search?.isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  if (_statusFilter != null)
                    Chip(
                      label: Text('الحالة: ${_statusLabel(_statusFilter!)}'),
                      onDeleted: () {
                        setState(() => _statusFilter = null);
                        _loadData();
                      },
                    ),
                  if (_search?.isNotEmpty ?? false)
                    Chip(
                      label: Text('بحث: $_search'),
                      onDeleted: () {
                        setState(() => _search = null);
                        _loadData();
                      },
                    ),
                ],
              ),
            ),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showProjectDialog(),
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildOverview(Map<String, dynamic> o) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.primaryDark, AppColors.primary],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${o['total_projects'] ?? 0}',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 6),
              const Text('مشروع',
                  style: TextStyle(color: Colors.white70, fontSize: 13)),
              const Spacer(),
              Text(
                '${o['active_projects'] ?? 0} نشط',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _overviewMetric(
                  'الميزانية',
                  '${_fmt(o['total_budget'])} ${o['currency'] ?? ''}',
                ),
              ),
              Expanded(
                child: _overviewMetric(
                  'المصروف',
                  '${_fmt(o['total_actual'])} ${o['currency'] ?? ''}',
                  color: Colors.amberAccent,
                ),
              ),
              Expanded(
                child: _overviewMetric(
                  'المتبقي',
                  '${_fmt(o['total_remaining'])} ${o['currency'] ?? ''}',
                  color: Colors.lightGreenAccent,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _overviewMetric(String label, String value, {Color? color}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(color: Colors.white70, fontSize: 11)),
        Text(value,
            style: TextStyle(color: color ?? Colors.white, fontSize: 13,
                fontWeight: FontWeight.bold)),
      ],
    );
  }

  void _showFilterDialog() {
    String? localStatus = _statusFilter;
    final searchController = TextEditingController(text: _search ?? '');
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('تصفية المشاريع'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: searchController,
                  decoration: const InputDecoration(
                    labelText: 'بحث بالاسم أو الكود',
                    prefixIcon: Icon(Icons.search),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: localStatus,
                  decoration: const InputDecoration(labelText: 'الحالة'),
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('الكل')),
                    ...['planning', 'active', 'on_hold', 'completed', 'cancelled', 'archived']
                        .map((s) => DropdownMenuItem<String?>(
                            value: s, child: Text(_statusLabel(s)))),
                  ],
                  onChanged: (v) => setDialogState(() => localStatus = v),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'تطبيق',
                variant: AppButtonVariant.success,
                onPressed: () {
                  final s = searchController.text.trim();
                  Navigator.pop(ctx);
                  setState(() {
                    _statusFilter = localStatus;
                    _search = s.isEmpty ? null : s;
                  });
                  _loadData();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_projects.isEmpty) {
      return const EmptyState(
        icon: Icons.folder_open,
        title: 'لا توجد مشاريع',
        message: 'اضغط + لإضافة مشروع جديد',
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: _projects.map(_buildProjectCard).toList(),
      ),
    );
  }

  Widget _buildProjectCard(Map<String, dynamic> p) {
    final status = p['status'] ?? 'planning';
    final alert = p['budget_alert'] ?? 'none';

    // شريط الاستخدام
    final util = double.tryParse(
            (p['budget_utilization_percent'] ?? 0).toString()) ??
        0;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(_statusIcon(status), color: _statusColor(status), size: 28),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p['name'] ?? '',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 15)),
                      Text(
                        '${p['code'] ?? ''} • ${_statusLabel(status)}',
                        style: const TextStyle(
                            color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton(
                  itemBuilder: (ctx) => [
                    const PopupMenuItem(value: 'details', child: Text('التفاصيل')),
                    const PopupMenuItem(
                        value: 'accounting', child: Text('محاسبة المشروع')),
                    const PopupMenuItem(
                        value: 'status', child: Text('تغيير الحالة')),
                    const PopupMenuItem(
                        value: 'expense', child: Text('تسجيل مصروف')),
                    const PopupMenuItem(
                        value: 'budget', child: Text('تعيين الميزانية')),
                    const PopupMenuItem(
                        value: 'edit',
                        child: Text('تعديل')),
                    const PopupMenuItem(
                        value: 'delete',
                        child: Text('حذف',
                            style: TextStyle(color: AppColors.danger))),
                  ],
                  onSelected: (v) {
                    if (v == 'details') _showDetails(p);
                    if (v == 'accounting') {
                      final pid = p['id']?.toString();
                      if (pid != null && pid.isNotEmpty) {
                        context.push('/projects/$pid/accounting');
                      }
                    }
                    if (v == 'status') _showStatusDialog(p);
                    if (v == 'expense') _showExpenseDialog(p);
                    if (v == 'budget') _showBudgetDialog(p);
                    if (v == 'edit') _showProjectDialog(project: p);
                    if (v == 'delete') _deleteProject(p);
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _metric(
                    'الميزانية',
                    '${_fmt(p['budget_amount'])} ${p['budget_currency'] ?? ''}',
                  ),
                ),
                Expanded(
                  child: _metric(
                    'المصروف',
                    '${_fmt(p['actual_amount'])} ${p['budget_currency'] ?? ''}',
                  ),
                ),
                Expanded(
                  child: _metric(
                    'المتبقي',
                    '${_fmt(p['remaining_amount'])} ${p['budget_currency'] ?? ''}',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (util > 1 ? 1.0 : util) / 100,
                      minHeight: 6,
                      backgroundColor: AppColors.primaryContainer,
                      valueColor: AlwaysStoppedAnimation<Color>(
                          _alertColor(alert)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${_fmt(p['budget_utilization_percent'])}%',
                  style: const TextStyle(fontSize: 12),
                ),
                if (alert != 'none') ...[
                  const SizedBox(width: 6),
                  Chip(
                    label: Text(_alertLabel(alert)),
                    backgroundColor: _alertColor(alert).withValues(alpha: 0.15),
                    labelStyle: TextStyle(
                        color: _alertColor(alert), fontSize: 11),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ],
              ],
            ),
            if (p['customer_name'] != null || p['manager_name'] != null) ...[
              const SizedBox(height: 6),
              Text(
                [
                  if (p['customer_name'] != null) 'العميل: ${p['customer_name']}',
                  if (p['manager_name'] != null) 'المدير: ${p['manager_name']}',
                ].join('   •   '),
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                color: AppColors.textSecondary, fontSize: 11)),
        Text(value,
            style:
                const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
      ],
    );
  }
}