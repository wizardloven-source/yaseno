// ============================================================================
// ProjectsScreen — نافذة المشاريع (قائمة + ملخّص + عمليات)
// ============================================================================
// المبادئ المطبّقة:
//   • كل الألوان من الثيم (AppColors.*For / colorScheme) — لا ألوان ثابتة.
//   • فصل الحمولات: PUT /projects/{id} للحقول المسموحة فقط، ثم الميزانية
//     عبر /budget والحالة عبر /status (يمنع 422 من extra="forbid").
//   • أرقام العملات باتجاه LTR + أرقام جدولية كي لا تقفز الرموز.
//   • لا كتم للأخطاء: فشل الملخّص يظهر داخل الشريحة، وفشل القائمة يعطي
//     ErrorState مع إعادة المحاولة.
//   • كل نص عربي، وكل إشعار يفصح عن نجاحه/فشله بلونه الصحيح.
// ============================================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../services/templates/template_entitlement_service.dart';
import '../../../services/templates/template_factory.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/currency_helper.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/loading_state.dart';
import 'project_template_picker.dart';

/// ترتيب قائمة المشاريع (محلي — لا يحتاج تغييراً في الخادم).
enum _ProjectSort {
  newest('الأحدث'),
  deadline('الأقرب موعداً'),
  utilization('أعلى استخداماً');

  const _ProjectSort(this.label);

  final String label;
}

class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({super.key});

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  // رموز الصلاحيات — تطابق الخادم (api_routers/projects.py).
  static const String _permCreate = 'projects.create_project';
  static const String _permUpdate = 'projects.update_project';
  static const String _permDelete = 'projects.delete_project';
  static const String _permStatus = 'projects.change_status';
  static const String _permExpense = 'projects.record_expense';
  static const String _permBudget = 'projects.set_budget';

  static const List<String> _projectStatuses = [
    'planning',
    'active',
    'on_hold',
    'completed',
    'cancelled',
    'archived',
  ];

  /// التحويلات المسموح بها بين الحالات — نسخة الواجهة من
  /// `core/domain/projects/value_objects.py::ALLOWED_STATUS_TRANSITIONS`.
  static const Map<String, List<String>> _allowedTransitions = {
    'planning': ['active', 'on_hold', 'cancelled', 'archived'],
    'active': ['on_hold', 'completed', 'cancelled', 'archived'],
    'on_hold': ['active', 'completed', 'cancelled', 'archived'],
    'completed': ['archived', 'active'],
    'cancelled': ['archived'],
    'archived': <String>[],
  };

  static const int _pageSize = 20;

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _projects = [];
  Map<String, dynamic>? _overview;
  String? _overviewError;
  bool _isLoading = true;
  String? _error;

  String? _statusFilter;
  String? _search;
  String _searchText = '';
  _ProjectSort _sort = _ProjectSort.newest;
  int _limit = _pageSize;

  Timer? _searchDebounce;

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
    _searchDebounce?.cancel();
    _searchController.dispose();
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

  // =========================================================================
  // الصلاحيات
  // =========================================================================

  /// يقرأ الصلاحيات دون إحداث إعادة بناء. يعيد `null` إن لم يكن المزوّد متاحاً.
  AuthProvider? get _auth {
    try {
      return context.read<AuthProvider>();
    } catch (_) {
      return null;
    }
  }

  /// إخفاء الإجراءات غير المصرّح بها. عند غياب مزوّد المصادقة لا نخفي شيئاً
  /// (الخادم يفرض الصلاحية في كل الأحوال) حتى لا تختفي الواجهة بالخطأ.
  bool _can(String permission) {
    final auth = _auth;
    if (auth == null || auth.user == null) return true;
    return auth.isSuperAdmin || auth.hasPermission(permission);
  }

  // =========================================================================
  // التحميل
  // =========================================================================

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    final query = <String, dynamic>{'limit': _limit, 'offset': 0};
    if (_statusFilter != null && _statusFilter!.isNotEmpty) {
      query['status'] = _statusFilter;
    }
    if (_search != null && _search!.isNotEmpty) {
      query['search'] = _search;
    }

    // الملخّص يُجلب بالتوازي مع القائمة، وفشله لا يُسقط القائمة.
    String? overviewError;
    final overviewFuture = () async {
      try {
        final res = await _api.get('projects/overview');
        final data = res['data'] ?? res;
        if (data is Map) return Map<String, dynamic>.from(data);
        return null;
      } catch (e) {
        overviewError = ErrorUtils.sanitize(e);
        return null;
      }
    }();

    try {
      final response = await _api.get('projects', queryParameters: query);
      final data = response['data'] ?? response;
      final rawItems = (data is Map ? data['items'] : data) ?? const [];
      final items = (rawItems as List)
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      final overview = await overviewFuture;

      if (!mounted) return;
      setState(() {
        _projects = items;
        if (overview != null) _overview = overview;
        _overviewError = overviewError;
        _isLoading = false;
      });
    } catch (e) {
      await overviewFuture;
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _overviewError = overviewError;
        _isLoading = false;
      });
    }
  }

  void _loadMore() {
    setState(() => _limit += _pageSize);
    _loadData();
  }

  // =========================================================================
  // البحث والتصفية
  // =========================================================================

  void _onSearchChanged(String value) {
    setState(() => _searchText = value);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), _applySearch);
  }

  void _applySearch() {
    final value = _searchController.text.trim();
    final next = value.isEmpty ? null : value;
    if (next == _search) return;
    setState(() {
      _search = next;
      _limit = _pageSize;
    });
    _loadData();
  }

  void _clearSearchField() {
    _searchController.clear();
    setState(() => _searchText = '');
    _applySearch();
  }

  void _selectStatus(String? status) {
    if (_statusFilter == status) return;
    setState(() {
      _statusFilter = status;
      _limit = _pageSize;
    });
    _loadData();
  }

  void _clearFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _searchText = '';
      _search = null;
      _statusFilter = null;
      _limit = _pageSize;
    });
    _loadData();
  }

  bool get _hasFilters =>
      _statusFilter != null || (_search?.isNotEmpty ?? false);

  // =========================================================================
  // القيم المساعدة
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
        return AppColors.successFor(context);
      case 'planning':
        return AppColors.infoFor(context);
      case 'on_hold':
        return AppColors.warningFor(context);
      case 'completed':
        return AppColors.primaryFor(context);
      case 'cancelled':
        return AppColors.dangerFor(context);
      default:
        return AppColors.textMutedFor(context);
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
        return 'تجاوز الميزانية';
      default:
        return 'ضمن الميزانية';
    }
  }

  /// الحرج والتجاوز = خطر (أحمر)، التنبيه = تحذير (برتقالي).
  /// سابقاً كان «حرج» يُعرض بالأزرق وهو مضلّل.
  Color _alertColor(String alert) {
    switch (alert) {
      case 'warning':
        return AppColors.warningFor(context);
      case 'critical':
      case 'over':
        return AppColors.dangerFor(context);
      default:
        return AppColors.successFor(context);
    }
  }

  double _numOf(Map<String, dynamic> map, String key) {
    final value = map[key];
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}') ?? 0;
  }

  DateTime? _dateOf(Map<String, dynamic> map, [String key = 'created_at']) {
    final raw = map[key]?.toString();
    if (raw == null || raw.isEmpty || raw == 'null') return null;
    return DateTime.tryParse(raw);
  }

  String _money(dynamic value) {
    try {
      return formatMoney(value);
    } catch (_) {
      return '0';
    }
  }

  String _moneyWith(dynamic value, String currency) =>
      '${_money(value)}${currency.isEmpty ? '' : ' $currency'}';

  /// النسبة بدون فواصل آلاف (وإلا صار 1,200% وهذه نسبة لا مبلغ).
  String _pct(dynamic value) =>
      '${formatMoney(value ?? 0, decimals: 1, grouping: false)}%';

  String? _nullIfEmpty(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  DateTime _parseDate(String value, DateTime fallback) =>
      DateTime.tryParse(value) ?? fallback;

  String _isoDate(DateTime date) => date.toIso8601String().split('T').first;

  /// نص مالي/رقمي: اتجاه LTR + أرقام جدولية كي لا يقفز رمز العملة.
  Widget _numeric(
    String value, {
    TextStyle? style,
    TextAlign? align,
    int maxLines = 1,
  }) {
    return Text(
      value,
      textDirection: TextDirection.ltr,
      textAlign: align ?? TextAlign.start,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style ?? AppTextStyles.moneyCellFor(context),
    );
  }

  List<Map<String, dynamic>> get _visibleProjects {
    final list = List<Map<String, dynamic>>.of(_projects);
    switch (_sort) {
      case _ProjectSort.newest:
        list.sort((a, b) {
          final da = _dateOf(a) ?? _dateOf(a, 'start_date');
          final db = _dateOf(b) ?? _dateOf(b, 'start_date');
          if (da == null && db == null) return 0;
          if (da == null) return 1;
          if (db == null) return -1;
          return db.compareTo(da);
        });
      case _ProjectSort.deadline:
        list.sort((a, b) {
          final da = _dateOf(a, 'end_date');
          final db = _dateOf(b, 'end_date');
          if (da == null && db == null) return 0;
          if (da == null) return 1;
          if (db == null) return -1;
          return da.compareTo(db);
        });
      case _ProjectSort.utilization:
        list.sort(
          (a, b) => _numOf(b, 'budget_utilization_percent')
              .compareTo(_numOf(a, 'budget_utilization_percent')),
        );
    }
    return list;
  }

  List<String> _targets(String current) =>
      _allowedTransitions[current] ?? const <String>[];

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      AppToast.error(context, message);
    } else {
      AppToast.success(context, message);
    }
  }

  // =========================================================================
  // إنشاء / تعديل
  // =========================================================================

  String _formSnapshot() => [
        _nameController.text,
        _codeController.text,
        _descriptionController.text,
        _customerNameController.text,
        _managerNameController.text,
        _budgetController.text,
        _startDateController.text,
        _endDateController.text,
        _selectedStatus,
        _selectedBudgetCurrency,
      ].join('\u0001');

  Future<void> _showProjectDialog({Map<String, dynamic>? project}) async {
    final isEdit = project != null;
    final currentStatus = '${project?['status'] ?? 'planning'}';
    // في التعديل: الحالة الحالية + الحالات المسموح الانتقال إليها فقط.
    final statusOptions = isEdit
        ? <String>[currentStatus, ..._targets(currentStatus)]
        : _projectStatuses;

    _nameController.text = project?['name']?.toString() ?? '';
    _codeController.text = project?['code']?.toString() ?? '';
    _descriptionController.text = project?['description']?.toString() ?? '';
    _customerNameController.text = project?['customer_name']?.toString() ?? '';
    _managerNameController.text = project?['manager_name']?.toString() ?? '';
    _budgetController.text = project?['budget_amount'] == null
        ? ''
        : _money(project!['budget_amount']);
    _selectedStatus =
        statusOptions.contains(currentStatus) ? currentStatus : 'planning';
    _selectedBudgetCurrency =
        project?['budget_currency']?.toString() ?? CurrencyHelper.baseCurrency;
    _startDateController.text = project?['start_date'] != null
        ? project!['start_date'].toString().split('T').first
        : '';
    _endDateController.text = project?['end_date'] != null
        ? project!['end_date'].toString().split('T').first
        : '';

    final initialSnapshot = _formSnapshot();
    final formKey = GlobalKey<FormState>();
    final focusNodes = List<FocusNode>.generate(5, (_) => FocusNode());
    String? endDateError;
    // حالة الحفظ خارج الـbuilder حتى تبقى عبر إعادات البناء.
    var saving = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) async {
              if (didPop) return;
              if (_formSnapshot() == initialSnapshot) {
                Navigator.pop(ctx);
                return;
              }
              final leave = await AppDialog.confirm(
                ctx,
                title: 'تغييرات غير محفوظة',
                message: 'لديك تعديلات لم تُحفظ. هل تريد إغلاق النموذج؟',
                confirmLabel: 'إغلاق بدون حفظ',
                danger: true,
              );
              if (leave == true && ctx.mounted) Navigator.pop(ctx);
            },
            child: AlertDialog(
                title: Text(isEdit ? 'تعديل المشروع' : 'إضافة مشروع جديد'),
                content: SingleChildScrollView(
                  child: Form(
                    key: formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!isEdit) ...[
                          // اختيار قالب: يُعبّئ الحقول وينشئ المشروع ومراكزه دفعة واحدة.
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              onPressed: saving
                                  ? null
                                  : () async {
                                      final draft =
                                          await showProjectTemplatePicker(
                                        ctx,
                                        existingCodes:
                                            await _loadExistingCenterCodes(),
                                      );
                                      if (draft == null) return;
                                      if (!ctx.mounted) return;
                                      setDlg(() => saving = true);
                                      await _applyTemplateDraft(draft, formKey);
                                      if (!ctx.mounted) return;
                                      setDlg(() => saving = false);
                                      if (ctx.mounted) Navigator.pop(ctx);
                                    },
                              icon: const Icon(
                                Icons.dashboard_customize_outlined,
                                size: 18,
                              ),
                              label: const Text('ابدأ من قالب جاهز'),
                            ),
                          ),
                          const Divider(height: AppDimens.s4),
                          TextFormField(
                            controller: _codeController,
                            focusNode: focusNodes[0],
                            textInputAction: TextInputAction.next,
                            onFieldSubmitted: (_) =>
                                focusNodes[1].requestFocus(),
                            decoration: const InputDecoration(
                              labelText: 'الكود (اختياري)',
                            ),
                          ),
                          const SizedBox(height: AppDimens.s3),
                        ],
                        TextFormField(
                          controller: _nameController,
                          focusNode: focusNodes[1],
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) => focusNodes[2].requestFocus(),
                          decoration: const InputDecoration(
                            labelText: 'اسم المشروع',
                            hintText: 'مثال: بناء مستودع زين',
                          ),
                          validator: (v) => (v ?? '').trim().isEmpty
                              ? 'اسم المشروع مطلوب'
                              : null,
                        ),
                        const SizedBox(height: AppDimens.s3),
                        TextFormField(
                          controller: _descriptionController,
                          focusNode: focusNodes[2],
                          maxLines: 2,
                          textInputAction: TextInputAction.next,
                          decoration:
                              const InputDecoration(labelText: 'الوصف'),
                        ),
                        const SizedBox(height: AppDimens.s3),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _customerNameController,
                                textInputAction: TextInputAction.next,
                                decoration: const InputDecoration(
                                    labelText: 'العميل'),
                              ),
                            ),
                            const SizedBox(width: AppDimens.s2),
                            Expanded(
                              child: TextFormField(
                                controller: _managerNameController,
                                textInputAction: TextInputAction.next,
                                decoration: const InputDecoration(
                                    labelText: 'مدير المشروع'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppDimens.s3),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _budgetController,
                                focusNode: focusNodes[3],
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                textDirection: TextDirection.ltr,
                                decoration: const InputDecoration(
                                    labelText: 'الميزانية'),
                                validator: (v) {
                                  final text = (v ?? '').trim();
                                  if (text.isEmpty) return null;
                                  final parsed = double.tryParse(
                                      text.replaceAll(',', ''));
                                  if (parsed == null || parsed < 0) {
                                    return 'مبلغ غير صالح';
                                  }
                                  return null;
                                },
                              ),
                            ),
                            const SizedBox(width: AppDimens.s2),
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                initialValue: _selectedBudgetCurrency,
                                decoration: const InputDecoration(
                                    labelText: 'العملة'),
                                items: CurrencyHelper.currencyCodes
                                    .map((c) => DropdownMenuItem(
                                        value: c, child: Text(c)))
                                    .toList(),
                                onChanged: (v) {
                                  if (v == null) return;
                                  setDlg(() => _selectedBudgetCurrency = v);
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppDimens.s3),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () async {
                                  final picked = await showDatePicker(
                                    context: ctx,
                                    initialDate: _parseDate(
                                        _startDateController.text,
                                        DateTime.now()),
                                    firstDate: DateTime(2000),
                                    lastDate: DateTime(2035),
                                  );
                                  if (picked == null) return;
                                  setDlg(() {
                                    _startDateController.text =
                                        _isoDate(picked);
                                    endDateError = null;
                                  });
                                },
                                icon: const Icon(Icons.calendar_today,
                                    size: 16),
                                label: Text(
                                  _startDateController.text.isEmpty
                                      ? 'تاريخ البداية'
                                      : _startDateController.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppDimens.s2),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () async {
                                  final start = _dateOf2(
                                      _startDateController.text);
                                  final picked = await showDatePicker(
                                    context: ctx,
                                    initialDate: _parseDate(
                                      _endDateController.text,
                                      start ?? DateTime.now(),
                                    ),
                                    firstDate: start ?? DateTime(2000),
                                    lastDate: DateTime(2035),
                                  );
                                  if (picked == null) return;
                                  setDlg(() {
                                    if (start != null &&
                                        picked.isBefore(start)) {
                                      endDateError =
                                          'تاريخ النهاية يجب أن يكون بعد البداية';
                                      return;
                                    }
                                    endDateError = null;
                                    _endDateController.text =
                                        _isoDate(picked);
                                  });
                                },
                                icon:
                                    const Icon(Icons.event_available, size: 16),
                                label: Text(
                                  _endDateController.text.isEmpty
                                      ? 'تاريخ النهاية'
                                      : _endDateController.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (endDateError != null) ...[
                          const SizedBox(height: AppDimens.s2),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              endDateError!,
                              style: AppTextStyles.bodySmallFor(context)
                                  .copyWith(
                                      color: AppColors.dangerFor(context)),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppDimens.s3),
                        DropdownButtonFormField<String>(
                          initialValue: _selectedStatus,
                          decoration: const InputDecoration(
                            labelText: 'الحالة',
                          ),
                          items: statusOptions
                              .map((s) => DropdownMenuItem(
                                  value: s, child: Text(_statusLabel(s))))
                              .toList(),
                          onChanged: (v) {
                            if (v == null) return;
                            setDlg(() => _selectedStatus = v);
                          },
                        ),
                        if (isEdit) ...[
                          const SizedBox(height: AppDimens.s2),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              'الحالات المتاحة حسب دورة حياة المشروع فقط.',
                              style: AppTextStyles.bodySmallFor(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed:
                        saving ? null : () => Navigator.pop(ctx),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textMutedFor(context),
                    ),
                    child: const Text('إلغاء'),
                  ),
                  AppButton(
                    label: 'حفظ',
                    variant: AppButtonVariant.success,
                    loading: saving,
                    onPressed: () async {
                      if (!(formKey.currentState?.validate() ?? false)) return;
                      if (endDateError != null) {
                        _snack(endDateError!, isError: true);
                        return;
                      }
                      setDlg(() => saving = true);
                      final ok = await _persistProject(project);
                      if (!ctx.mounted) return;
                      setDlg(() => saving = false);
                      if (ok) Navigator.pop(ctx);
                    },
                  ),
                ],
              ),
            );
        },
      ),
    );

    for (final node in focusNodes) {
      node.dispose();
    }
  }

  DateTime? _dateOf2(String value) =>
      value.trim().isEmpty ? null : DateTime.tryParse(value.trim());

  // =========================================================================
  // قوالب المشاريع
  // =========================================================================

  /// يُطبِّق مسودة قالب على النموذج ثم ينشئ المشروع ومراكزه.
  ///
  /// ⚠️ الترتيب مقصود: التحقق من اسم المشروع أولاً، ثم إنشاء المشروع، ثم
  /// المراكز. لو أنشأنا المراكز قبل التأكد من صحة النموذج لتركنا مراكز
  /// يتيمة بلا مشروع عند أي فشل في خطوة لاحقة.
  ///
  /// 🔒 لا توجد هنا أي معالجة استحقاق: الحوار لا يُرجع مسودة إلا لقالب مسموح.
  /// هذا فحص دفاعي إضافي فقط (لا يُبلَغ عملياً).
  Future<void> _applyTemplateDraft(
    TemplateDraft draft,
    GlobalKey<FormState> formKey,
  ) async {
    if (draft.template.entitlement.isPaid) {
      final decision = TemplateEntitlementService.none.evaluate(draft.template);
      if (!decision.canApply) {
        _snack(
          'القالب «${draft.template.titleAr}» يحتاج تفعيل '
          '${decision.packTitle.isEmpty ? "باقة" : decision.packTitle}',
          isError: true,
        );
        return;
      }
    }

    // 1) تعبئة الحقول النصية من القالب (لا نستبدل ما كتبه المستخدم).
    if (_nameController.text.trim().isEmpty) {
      _nameController.text = draft.template.titleAr;
    }
    if (_descriptionController.text.trim().isEmpty) {
      _descriptionController.text = draft.template.descriptionAr;
    }
    _selectedBudgetCurrency = draft.currency;

    // 2) التحقق: إن كان الاسم فارغاً لا بد أن يملأه المستخدم أولاً.
    if (!(formKey.currentState?.validate() ?? false)) {
      _snack('أكمل اسم المشروع ثم أعد تطبيق القالب', isError: true);
      return;
    }

    // 3) إنشاء المشروع نفسه.
    final created = await _createProjectFromForm(draft);
    if (created == null) return;

    // 4) إنشاء المراكز المختارة فقط، وتقرير ما نجح وما فشل بصدق.
    final codes = await _loadExistingCenterCodes();
    final centers = <CostCenterDraft>[];
    final taken = <String>{...codes};
    for (final c in draft.selectedCostCenters) {
      centers.add(CostCenterDraft(
        code: _dedupeCode(c.code, taken),
        name: c.name,
        isProfit: c.isProfit,
        note: c.note,
      ));
    }

    var ok = 0;
    final failures = <String>[];
    for (final c in centers) {
      try {
        await _api.post('centers', data: <String, dynamic>{
          'code': c.code,
          'name': c.name,
          'center_type': c.isProfit ? 'project' : 'cost_center',
          'budget_currency': draft.currency,
        });
        ok++;
      } catch (e) {
        failures.add('${c.name}: ${ErrorUtils.sanitize(e)}');
      }
    }

    if (!mounted) return;
    if (failures.isEmpty) {
      _snack('تم إنشاء المشروع و$ok مركز كلفة من القالب');
    } else if (ok == 0) {
      _snack(
        'أُنشئ المشروع، لكن تعذّر إنشاء المراكز (${failures.length})',
        isError: true,
      );
    } else {
      _snack(
        'أُنشئ المشروع و$ok مركزاً، وتعذّر ${failures.length}',
        isError: true,
      );
    }
    await _loadData();
  }

  /// إنشاء المشروع من النموذج الحالي — يُرجع الخريطة المنشأة أو `null`.
  Future<Map<String, dynamic>?> _createProjectFromForm(TemplateDraft draft) async {
    final budgetText = _budgetController.text.trim();
    final budgetValue = budgetText.isEmpty
        ? null
        : double.tryParse(budgetText.replaceAll(',', ''));
    if (budgetText.isNotEmpty && budgetValue == null) {
      _snack('مبلغ الميزانية غير صالح', isError: true);
      return null;
    }

    final payload = <String, dynamic>{
      'name': _nameController.text.trim(),
      'description': _nullIfEmpty(_descriptionController.text),
      'customer_name': _nullIfEmpty(_customerNameController.text),
      'manager_name': _nullIfEmpty(_managerNameController.text),
      'start_date': _nullIfEmpty(_startDateController.text),
      'end_date': _nullIfEmpty(_endDateController.text),
      'budget_amount': budgetValue,
      'budget_currency': _selectedBudgetCurrency,
      'status': _selectedStatus,
    };
    final code = _codeController.text.trim();
    if (code.isNotEmpty) payload['code'] = code;

    // الوسوم تحمل معرّف القالب وتصاميمه — تُستخدم لاحقاً للطباعة وتتبّع المصدر.
    final tags = TemplateFactory.tagsFor(draft);
    if (tags.isNotEmpty) payload['tags'] = tags.join(',');

    try {
      final response = await _api.post('projects', data: payload);
      return Map<String, dynamic>.from(response);
    } catch (e) {
      _snack(ErrorUtils.sanitize(e), isError: true);
      return null;
    }
  }

  /// أكواد المراكز الموجودة (لتفادي التصادم). فشل القراءة لا يوقف العملية.
  Future<Set<String>> _loadExistingCenterCodes() async {
    try {
      final response = await _api.get('centers');
      final list = response['items'] ?? response;
      if (list is! List) return <String>{};
      return list
          .whereType<Map>()
          .map((m) => '${m['code'] ?? ''}'.trim().toUpperCase())
          .where((c) => c.isNotEmpty)
          .toSet();
    } catch (_) {
      return <String>{};
    }
  }

  /// يضمن تفرد الكود داخل مجموعة معيّنة.
  String _dedupeCode(String raw, Set<String> taken) {
    final base = raw.trim().isEmpty ? 'CC' : raw.trim().toUpperCase();
    if (taken.add(base)) return base;
    for (var i = 2; i < 1000; i++) {
      final candidate = '$base-$i';
      if (taken.add(candidate)) return candidate;
    }
    return base;
  }

  /// حفظ المشروع: يفصل الحمولات بحسب ما يقبله كل مسار في الخادم.
  /// `PUT /projects/{id}` لا يقبل budget_amount ولا status (extra="forbid")،
  /// لذلك تُرسل الميزانية إلى /budget والحالة إلى /status كلٌّ على حدة.
  Future<bool> _persistProject(Map<String, dynamic>? project) async {
    final id = project?['id'];
    final budgetText = _budgetController.text.trim();
    final budgetValue = budgetText.isEmpty
        ? null
        : double.tryParse(budgetText.replaceAll(',', ''));
    if (budgetText.isNotEmpty && budgetValue == null) {
      _snack('مبلغ الميزانية غير صالح', isError: true);
      return false;
    }

    final payload = <String, dynamic>{
      'name': _nameController.text.trim(),
      'description': _nullIfEmpty(_descriptionController.text),
      'customer_name': _nullIfEmpty(_customerNameController.text),
      'manager_name': _nullIfEmpty(_managerNameController.text),
      'start_date': _nullIfEmpty(_startDateController.text),
      'end_date': _nullIfEmpty(_endDateController.text),
    };

    try {
      if (id != null) {
        payload['version'] = (project?['version'] as num?)?.toInt() ?? 1;
        await _api.put('projects/$id', data: payload);

        // المقارنة بالقيمة الخام من الخادم (لا بالنص المنسّق) لتجنّب
        // إرسال طلب ميزانية بلا تغيير حقيقي.
        final oldBudget = (project?['budget_amount'] as num?)?.toDouble();
        final oldCurrency = '${project?['budget_currency'] ?? ''}';
        final budgetChanged = budgetValue != null &&
            (oldBudget == null ||
                (budgetValue - oldBudget).abs() > 0.0001 ||
                _selectedBudgetCurrency != oldCurrency);
        if (budgetChanged) {
          await _api.post('projects/$id/budget', data: {
            'amount': budgetValue,
            'currency': _selectedBudgetCurrency,
          });
        }

        final oldStatus = '${project?['status'] ?? ''}';
        if (_selectedStatus != oldStatus) {
          await _api.post('projects/$id/status', data: {
            'status': _selectedStatus,
          });
        }
        _snack('تم تحديث المشروع');
      } else {
        payload['budget_amount'] = budgetValue;
        payload['budget_currency'] = _selectedBudgetCurrency;
        payload['status'] = _selectedStatus;
        final code = _codeController.text.trim();
        if (code.isNotEmpty) payload['code'] = code;
        await _api.post('projects', data: payload);
        _snack('تم إنشاء المشروع');
      }
      await _loadData();
      return true;
    } catch (e) {
      _snack(ErrorUtils.sanitize(e), isError: true);
      return false;
    }
  }

  // =========================================================================
  // تغيير الحالة
  // =========================================================================

  Future<void> _showStatusDialog(Map<String, dynamic> project) async {
    final current = '${project['status'] ?? 'planning'}';
    final targets = _targets(current);
    if (targets.isEmpty) {
      _snack('المشروع مؤرشف — لا توجد حالة تالية متاحة', isError: true);
      return;
    }

    String newStatus = targets.first;
    bool saving = false;
    final reasonController = TextEditingController();
    final spent = _numOf(project, 'actual_amount');
    final currency = '${project['budget_currency'] ?? ''}';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final destructive =
              newStatus == 'cancelled' || newStatus == 'archived';
          return AlertDialog(
              title: const Text('تغيير حالة المشروع'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'الحالة الحالية: ${_statusLabel(current)}',
                      style: AppTextStyles.bodySmallFor(context),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: targets
                          .map((s) => ChoiceChip(
                                label: Text(_statusLabel(s)),
                                selected: newStatus == s,
                                onSelected: saving
                                    ? null
                                    : (_) =>
                                        setDlg(() => newStatus = s),
                              ))
                          .toList(),
                    ),
                    if (destructive && spent > 0) ...[
                      const SizedBox(height: AppDimens.s3),
                      Container(
                        padding: const EdgeInsets.all(AppDimens.s3),
                        decoration: BoxDecoration(
                          color: AppColors.warningContainerFor(context),
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusSmall),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_rounded,
                                size: 18,
                                color: AppColors.warningFor(context)),
                            const SizedBox(width: AppDimens.s2),
                            Expanded(
                              child: Text(
                                'المشروع عليه مصروفات مسجّلة بمبلغ '
                                '${_moneyWith(spent, currency)}. '
                                'تغيير الحالة لا يحذفها.',
                                style: AppTextStyles.bodySmallFor(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: AppDimens.s3),
                    TextField(
                      controller: reasonController,
                      decoration: const InputDecoration(
                          labelText: 'السبب (اختياري)'),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.textMutedFor(context),
                  ),
                  child: const Text('إلغاء'),
                ),
                AppButton(
                  label: 'تغيير الحالة',
                  variant: AppButtonVariant.success,
                  loading: saving,
                  onPressed: () async {
                    setDlg(() => saving = true);
                    try {
                      await _api.post('projects/${project['id']}/status',
                          data: {
                            'status': newStatus,
                            'reason': _nullIfEmpty(reasonController.text),
                          });
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);
                      if (!mounted) return;
                      _snack('تم تغيير الحالة إلى ${_statusLabel(newStatus)}');
                      await _loadData();
                    } catch (e) {
                      if (!mounted) return;
                      setDlg(() => saving = false);
                      _snack(ErrorUtils.sanitize(e), isError: true);
                    }
                  },
                ),
              ],
            );
        },
      ),
    );
    reasonController.dispose();
  }

  // =========================================================================
  // المصروفات والميزانية
  // =========================================================================

  Future<void> _showExpenseDialog(Map<String, dynamic> project) async {
    _expenseController.clear();
    _expenseNotesController.clear();
    final currency = '${project['budget_currency'] ?? ''}';
    final remaining = _moneyWith(project['remaining_amount'], currency);
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          return AlertDialog(
            title: const Text('تسجيل مصروف'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${project['code'] ?? ''} - ${project['name'] ?? ''}',
                    style: AppTextStyles.bodyMediumFor(context)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: AppDimens.s1),
                  Row(
                    children: [
                      Text('المتبقي: ',
                          style: AppTextStyles.bodySmallFor(context)),
                      _numeric(
                        remaining,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontFeatures: kTabularFigures,
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppDimens.s3),
                  TextField(
                    controller: _expenseController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'المبلغ'),
                  ),
                  const SizedBox(height: AppDimens.s3),
                  TextField(
                    controller: _expenseNotesController,
                    decoration: const InputDecoration(labelText: 'ملاحظات'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textMutedFor(context),
                ),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'تسجيل',
                variant: AppButtonVariant.success,
                loading: saving,
                onPressed: () async {
                  final amount = double.tryParse(
                      _expenseController.text.trim().replaceAll(',', ''));
                  if (amount == null || amount <= 0) {
                    _snack('أدخل مبلغاً صحيحاً', isError: true);
                    return;
                  }
                  setDlg(() => saving = true);
                  try {
                    await _api.post('projects/${project['id']}/expenses',
                        data: {
                          'amount': amount,
                          'notes': _nullIfEmpty(_expenseNotesController.text),
                        });
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    _snack('تم تسجيل المصروف');
                    await _loadData();
                  } catch (e) {
                    if (!mounted) return;
                    setDlg(() => saving = false);
                    _snack(ErrorUtils.sanitize(e), isError: true);
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showBudgetDialog(Map<String, dynamic> project) async {
    _budgetNewController.clear();
    String currency =
        '${project['budget_currency'] ?? CurrencyHelper.baseCurrency}';
    final spent = _moneyWith(project['actual_amount'], currency);
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          return AlertDialog(
            title: const Text('تعيين الميزانية'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('المصروف الحالي: ',
                          style: AppTextStyles.bodySmallFor(context)),
                      _numeric(
                        spent,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontFeatures: kTabularFigures,
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppDimens.s3),
                  TextField(
                    controller: _budgetNewController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textDirection: TextDirection.ltr,
                    decoration:
                        const InputDecoration(labelText: 'الميزانية الجديدة'),
                  ),
                  const SizedBox(height: AppDimens.s3),
                  DropdownButtonFormField<String>(
                    initialValue: currency,
                    decoration: const InputDecoration(labelText: 'العملة'),
                    items: CurrencyHelper.currencyCodes
                        .map((c) =>
                            DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: saving
                        ? null
                        : (v) => setDlg(() {
                              if (v != null) currency = v;
                            }),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textMutedFor(context),
                ),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'حفظ',
                variant: AppButtonVariant.success,
                loading: saving,
                onPressed: () async {
                  final amount = double.tryParse(
                      _budgetNewController.text.trim().replaceAll(',', ''));
                  if (amount == null || amount < 0) {
                    _snack('أدخل مبلغاً صحيحاً', isError: true);
                    return;
                  }
                  setDlg(() => saving = true);
                  try {
                    await _api.post('projects/${project['id']}/budget',
                        data: {'amount': amount, 'currency': currency});
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    _snack('تم تحديث الميزانية');
                    await _loadData();
                  } catch (e) {
                    if (!mounted) return;
                    setDlg(() => saving = false);
                    _snack(ErrorUtils.sanitize(e), isError: true);
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  // =========================================================================
  // التفاصيل
  // =========================================================================

  void _openAccounting(Map<String, dynamic> project) {
    final pid = project['id']?.toString();
    if (pid == null || pid.isEmpty) return;
    context.push('/projects/$pid/accounting');
  }

  void _showDetails(Map<String, dynamic> project) {
    final currency = '${project['budget_currency'] ?? ''}';
    final canEdit = _can(_permUpdate);
    final canStatus = _can(_permStatus);
    final canExpense = _can(_permExpense);
    final canBudget = _can(_permBudget);

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${project['code'] ?? ''} - ${project['name'] ?? ''}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _detailRow('الحالة', _statusLabel('${project['status'] ?? ''}')),
              _detailRow('العميل', '${project['customer_name'] ?? '—'}'),
              _detailRow('المدير', '${project['manager_name'] ?? '—'}'),
              _detailRow('الميزانية',
                  _moneyWith(project['budget_amount'], currency)),
              _detailRow('المصروف الفعلي',
                  _moneyWith(project['actual_amount'], currency)),
              _detailRow(
                  'المتبقي', _moneyWith(project['remaining_amount'], currency)),
              _detailRow('نسبة الاستخدام',
                  _pct(project['budget_utilization_percent'])),
              _detailRow(
                  'تنبيه الميزانية', _alertLabel('${project['budget_alert']}')),
              _detailRow(
                'تاريخ البداية',
                project['start_date']?.toString().split('T').first ?? '—',
              ),
              _detailRow(
                'تاريخ النهاية',
                project['end_date']?.toString().split('T').first ?? '—',
              ),
              if (project['description'] != null)
                _detailRow('الوصف', '${project['description']}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textMutedFor(context),
            ),
            child: const Text('إغلاق'),
          ),
          if (canExpense)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showExpenseDialog(project);
              },
              icon: const Icon(Icons.payments_outlined, size: 18),
              label: const Text('مصروف'),
            ),
          if (canBudget)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showBudgetDialog(project);
              },
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
              label: const Text('الميزانية'),
            ),
          if (canStatus)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showStatusDialog(project);
              },
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: const Text('الحالة'),
            ),
          if (canEdit)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _showProjectDialog(project: project);
              },
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('تعديل'),
            ),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _openAccounting(project);
            },
            icon: const Icon(Icons.insights_outlined, size: 18),
            label: const Text('المحاسبة'),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    // الأرقام والعملات تُعرض LTR، والنصوص العربية كما هي.
    final looksNumeric = RegExp(r'^[\d\s.,%\-]+').hasMatch(value.trim()) &&
        RegExp(r'\d').hasMatch(value);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmallFor(context).copyWith(
                color: AppColors.textMutedFor(context),
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            flex: 6,
            child: looksNumeric
                ? _numeric(
                    value,
                    align: TextAlign.end,
                    style: AppTextStyles.bodyMediumFor(context).copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: kTabularFigures,
                    ),
                  )
                : Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: AppTextStyles.bodyMediumFor(context).copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // الحذف
  // =========================================================================

  Future<void> _deleteProject(Map<String, dynamic> project) async {
    final confirmed = await AppDialog.confirm(
      context,
      title: 'حذف المشروع',
      message: 'هل أنت متأكد من حذف "${project['name']}"؟',
      confirmLabel: 'حذف',
      danger: true,
    );
    if (confirmed != true) return;
    try {
      await _api.delete('projects/${project['id']}');
      _snack('تم حذف المشروع');
      await _loadData();
    } catch (e) {
      _snack(ErrorUtils.sanitize(e), isError: true);
    }
  }

  // =========================================================================
  // البناء
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    final canCreate = _can(_permCreate);
    return Scaffold(
      appBar: AppBar(
        title: const Text('المشاريع'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'تحديث البيانات',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _loadData,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_overview != null)
            _buildOverview(_overview!)
          else if (_overviewError != null)
            _buildOverviewError(),
          _buildToolbar(),
          _buildStatusChips(),
          Expanded(child: _buildBody()),
        ],
      ),
      floatingActionButton: canCreate
          ? FloatingActionButton.extended(
              onPressed: () => _showProjectDialog(),
              icon: const Icon(Icons.add),
              label: const Text('إضافة مشروع'),
              tooltip: 'إضافة مشروع جديد',
            )
          : null,
    );
  }

  Widget _buildOverview(Map<String, dynamic> o) {
    final currency = '${o['currency'] ?? ''}';
    final total = o['total_projects'] ?? 0;
    final active = o['active_projects'] ?? 0;
    return Container(
      margin: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 4),
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.totalContainerFor(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.folder_copy_outlined,
                  size: 20, color: AppColors.totalAccentFor(context)),
              const SizedBox(width: AppDimens.s2),
              _numeric(
                '$total',
                style: AppTextStyles.moneyLargeFor(context).copyWith(
                  color: AppColors.totalAccentFor(context),
                ),
              ),
              const SizedBox(width: AppDimens.s1),
              Text('مشروع', style: AppTextStyles.bodySmallFor(context)),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.s2, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.successContainerFor(context),
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.play_arrow_rounded,
                        size: 14, color: AppColors.successFor(context)),
                    const SizedBox(width: 2),
                    _numeric(
                      '$active',
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                        fontFeatures: kTabularFigures,
                        fontWeight: FontWeight.w700,
                        color: AppColors.successFor(context),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Text('نشط',
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          color: AppColors.successFor(context),
                        )),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          Row(
            children: [
              Expanded(
                child: _overviewMetric(
                  'الميزانية',
                  _moneyWith(o['total_budget'], currency),
                ),
              ),
              Expanded(
                child: _overviewMetric(
                  'المصروف',
                  _moneyWith(o['total_actual'], currency),
                  color: AppColors.warningFor(context),
                ),
              ),
              Expanded(
                child: _overviewMetric(
                  'المتبقي',
                  _moneyWith(o['total_remaining'], currency),
                  color: AppColors.primaryFor(context),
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
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.bodySmallFor(context).copyWith(fontSize: 11),
        ),
        _numeric(
          value,
          style: AppTextStyles.moneyCellFor(context).copyWith(
            fontSize: 13,
            color: color ?? AppColors.textFor(context),
          ),
        ),
      ],
    );
  }

  /// فشل الملخّص لم يعد يُكتم: يظهر مكان الشريحة مع إعادة المحاولة.
  Widget _buildOverviewError() {
    return Container(
      margin: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 4),
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.warningContainerFor(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: AppColors.warningFor(context).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              size: 20, color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              'تعذّر تحميل ملخّص المشاريع: ${_overviewError ?? ''}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmallFor(context),
            ),
          ),
          IconButton(
            tooltip: 'إعادة محاولة تحميل الملخّص',
            icon: const Icon(Icons.refresh, size: 18),
            onPressed: _isLoading ? null : _loadData,
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: AppDimens.inputHeight,
              child: TextField(
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onChanged: _onSearchChanged,
                onSubmitted: (_) => _applySearch(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'بحث بالاسم أو الكود',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _searchText.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'مسح البحث',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: _clearSearchField,
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          PopupMenuButton<_ProjectSort>(
            tooltip: 'ترتيب المشاريع',
            initialValue: _sort,
            onSelected: (value) => setState(() => _sort = value),
            itemBuilder: (_) => _ProjectSort.values
                .map((sort) => PopupMenuItem(
                      value: sort,
                      child: Row(
                        children: [
                          if (sort == _sort)
                            Icon(Icons.check,
                                size: 16,
                                color: AppColors.primaryFor(context))
                          else
                            const SizedBox(width: 16),
                          const SizedBox(width: AppDimens.s2),
                          Text(sort.label),
                        ],
                      ),
                    ))
                .toList(),
            child: Container(
              height: AppDimens.inputHeight,
              padding:
                  const EdgeInsets.symmetric(horizontal: AppDimens.s2),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.borderFor(context)),
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sort, size: 18, color: AppColors.textFor(context)),
                  const SizedBox(width: 4),
                  Text(
                    _sort.label,
                    style: AppTextStyles.bodySmallFor(context),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// شرائح تصفية الحالة + عدّاداتها من `overview.by_status` (شريط أفقي آمن
  /// من Overflow على الشاشات الضيقة).
  Widget _buildStatusChips() {
    final counts = <String, int>{};
    final raw = _overview?['by_status'];
    if (raw is Map) {
      raw.forEach((key, value) {
        final code = key.toString().toLowerCase();
        counts[code] = int.tryParse('${value ?? 0}') ?? 0;
      });
    }
    final totalProjects =
        int.tryParse('${_overview?['total_projects'] ?? 0}') ?? 0;

    final chips = <Widget>[
      _statusChip(
        label: 'الكل',
        count: _overview == null ? null : totalProjects,
        selected: _statusFilter == null,
        onTap: () => _selectStatus(null),
      ),
      for (final status in _projectStatuses)
        if (_statusFilter == status || (counts[status] ?? 0) > 0)
          _statusChip(
            label: _statusLabel(status),
            count: counts[status],
            selected: _statusFilter == status,
            color: _statusColor(status),
            onTap: () => _selectStatus(status),
          ),
      if (_hasFilters)
        Padding(
          padding: const EdgeInsetsDirectional.only(end: AppDimens.s2),
          child: Center(
            child: TextButton.icon(
              onPressed: _clearFilters,
              icon: const Icon(Icons.filter_alt_off, size: 16),
              label: const Text('مسح التصفية'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: AppColors.textMutedFor(context),
              ),
            ),
          ),
        ),
    ];

    return SizedBox(
      height: 46,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            for (final chip in chips)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: chip,
              ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    int? count,
    Color? color,
  }) {
    final accent = color ?? AppColors.primaryFor(context);
    return Center(
      child: FilterChip(
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            if (count != null && count > 0) ...[
              const SizedBox(width: 4),
              _numeric(
                '$count',
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  fontSize: 11,
                  fontFeatures: kTabularFigures,
                  color: selected
                      ? AppColors.textFor(context)
                      : AppColors.textMutedFor(context),
                ),
              ),
            ],
          ],
        ),
        selected: selected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        selectedColor: accent.withValues(alpha: 0.16),
        side: BorderSide(color: selected ? accent : AppColors.borderFor(context)),
        onSelected: (_) => onTap(),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading && _projects.isEmpty && _error == null) {
      return const LoadingState();
    }
    if (_error != null && _projects.isEmpty) {
      return ErrorState(
        title: 'تعذّر تحميل المشاريع',
        message: _error,
        hint: 'تأكد من الاتصال ثم أعد المحاولة.',
        onRetry: _loadData,
      );
    }
    if (_projects.isEmpty) {
      if (_hasFilters) {
        return EmptyState(
          icon: Icons.filter_alt_off,
          title: 'لا نتائج مطابقة',
          message: 'لا يوجد مشروع يطابق البحث أو تصفية الحالة الحالية.',
          actionLabel: 'مسح التصفية',
          onAction: _clearFilters,
        );
      }
      final canCreate = _can(_permCreate);
      return EmptyState(
        icon: Icons.folder_open,
        title: 'لا توجد مشاريع',
        message: 'ابدأ بإنشاء مشروع جديد لربط الإيرادات والمصروفات به.',
        actionLabel: canCreate ? 'إضافة مشروع' : null,
        onAction: canCreate ? () => _showProjectDialog() : null,
      );
    }

    final items = _visibleProjects;
    final canLoadMore = items.length >= _limit;
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
        children: [
          if (_error != null)
            Container(
              margin: const EdgeInsets.only(bottom: AppDimens.s2),
              padding: const EdgeInsets.all(AppDimens.s2),
              decoration: BoxDecoration(
                color: AppColors.warningContainerFor(context),
                borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              ),
              child: Row(
                children: [
                  Icon(Icons.wifi_off,
                      size: 16, color: AppColors.warningFor(context)),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Text(
                      'آخر تحديث فشل — تُعرض بيانات محفوظة. $_error',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context),
                    ),
                  ),
                ],
              ),
            ),
          ...items.map(_buildProjectCard),
          if (canLoadMore)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppDimens.s2),
              child: Center(
                child: TextButton.icon(
                  onPressed: _isLoading ? null : _loadMore,
                  icon: const Icon(Icons.expand_more, size: 18),
                  label: Text(_isLoading ? 'جارٍ التحميل…' : 'عرض المزيد'),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: AppDimens.s1),
            child: Center(
              child: Text(
                canLoadMore
                    ? 'المعروض ${items.length} — قد توجد مشاريع إضافية'
                    : 'المعروض ${items.length} من المشاريع المحمّلة',
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  fontFeatures: kTabularFigures,
                  color: AppColors.textMutedFor(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProjectCard(Map<String, dynamic> p) {
    final status = '${p['status'] ?? ''}';
    final alert = '${p['budget_alert'] ?? 'none'}';
    final currency = '${p['budget_currency'] ?? ''}';
    final util = _numOf(p, 'budget_utilization_percent');
    final canEdit = _can(_permUpdate);
    final canStatus = _can(_permStatus);
    final canExpense = _can(_permExpense);
    final canBudget = _can(_permBudget);
    final canDelete = _can(_permDelete);
    final hasActions =
        canEdit || canStatus || canExpense || canBudget || canDelete;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showDetails(p),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(_statusIcon(status),
                      color: _statusColor(status), size: 26),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${p['name'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyLargeFor(context).copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          '${p['code'] ?? ''} • ${_statusLabel(status)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 12,
                            color: AppColors.textMutedFor(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (hasActions)
                    PopupMenuButton<String>(
                      tooltip: 'إجراءات المشروع',
                      onSelected: (v) {
                        switch (v) {
                          case 'details':
                            _showDetails(p);
                          case 'accounting':
                            _openAccounting(p);
                          case 'status':
                            _showStatusDialog(p);
                          case 'expense':
                            _showExpenseDialog(p);
                          case 'budget':
                            _showBudgetDialog(p);
                          case 'edit':
                            _showProjectDialog(project: p);
                          case 'delete':
                            _deleteProject(p);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'details',
                          child: Text('التفاصيل'),
                        ),
                        const PopupMenuItem(
                          value: 'accounting',
                          child: Text('محاسبة المشروع'),
                        ),
                        if (canStatus)
                          const PopupMenuItem(
                            value: 'status',
                            child: Text('تغيير الحالة'),
                          ),
                        if (canExpense)
                          const PopupMenuItem(
                            value: 'expense',
                            child: Text('تسجيل مصروف'),
                          ),
                        if (canBudget)
                          const PopupMenuItem(
                            value: 'budget',
                            child: Text('تعيين الميزانية'),
                          ),
                        if (canEdit)
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('تعديل'),
                          ),
                        if (canDelete) ...[
                          const PopupMenuDivider(),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(
                              'حذف',
                              style: TextStyle(
                                color: AppColors.dangerFor(context),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _metric(
                      'الميزانية',
                      _moneyWith(p['budget_amount'], currency),
                    ),
                  ),
                  Expanded(
                    child: _metric(
                      'المصروف',
                      _moneyWith(p['actual_amount'], currency),
                    ),
                  ),
                  Expanded(
                    child: _metric(
                      'المتبقي',
                      _moneyWith(p['remaining_amount'], currency),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppDimens.s2),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: (util / 100).clamp(0.0, 1.0),
                        minHeight: 6,
                        backgroundColor:
                            Theme.of(context).colorScheme.surfaceContainerHighest,
                        valueColor: AlwaysStoppedAnimation<Color>(
                            _alertColor(alert)),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  _numeric(
                    _pct(util),
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12,
                      fontFeatures: kTabularFigures,
                      color: AppColors.textMutedFor(context),
                    ),
                  ),
                  if (alert != 'none') ...[
                    const SizedBox(width: 6),
                    Chip(
                      label: Text(_alertLabel(alert)),
                      backgroundColor:
                          _alertColor(alert).withValues(alpha: 0.15),
                      labelStyle: TextStyle(
                        color: _alertColor(alert),
                        fontSize: 11,
                      ),
                      side: BorderSide.none,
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
                    if (p['customer_name'] != null)
                      'العميل: ${p['customer_name']}',
                    if (p['manager_name'] != null)
                      'المدير: ${p['manager_name']}',
                  ].join('   •   '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontSize: 12,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ],
              // شريط إجراءات سريع — لا يحتاج فتح القائمة المنسدلة.
              Wrap(
                spacing: 4,
                children: [
                  if (canEdit)
                    _quickAction(
                      icon: Icons.edit_outlined,
                      label: 'تعديل',
                      onTap: () => _showProjectDialog(project: p),
                    ),
                  if (canStatus)
                    _quickAction(
                      icon: Icons.swap_horiz,
                      label: 'حالة',
                      onTap: () => _showStatusDialog(p),
                    ),
                  if (canExpense)
                    _quickAction(
                      icon: Icons.payments_outlined,
                      label: 'مصروف',
                      onTap: () => _showExpenseDialog(p),
                    ),
                  _quickAction(
                    icon: Icons.insights_outlined,
                    label: 'المحاسبة',
                    onTap: () => _openAccounting(p),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: AppDimens.s2),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: AppColors.primaryFor(context),
        textStyle: AppTextStyles.bodySmallFor(context).copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _metric(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: 11,
            color: AppColors.textMutedFor(context),
          ),
        ),
        _numeric(
          value,
          style: AppTextStyles.moneyCellFor(context).copyWith(fontSize: 13),
        ),
      ],
    );
  }
}
