import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../utils/currency_helper.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../providers/auth_provider.dart';
import '../../../presentation/widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_dialog.dart';

/// شجرة مراكز التكلفة: عرض هرمي قابل للطي والفتح، بحث وتصفية بالحالة،
/// ملخص الاستخدام والميزانية، توزيع التكلفة بين المراكز، وإدارة دورة الحياة
/// (تفعيل/تعليق/إغلاق/حذف) — كلها محكومة بصلاحية `settings.manage_centers`.
class CentersScreen extends StatefulWidget {
  const CentersScreen({super.key});

  @override
  State<CentersScreen> createState() => _CentersScreenState();
}

class _CentersScreenState extends State<CentersScreen> {
  static const String _permission = 'settings.manage_centers';

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Map<String, dynamic>> _centers = [];
  bool _isLoading = true;
  String? _error;

  String _query = '';
  String? _statusFilter; // null = الكل
  final Set<String> _collapsed = <String>{};
  Timer? _debounce;
  int _requestSeq = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  // ── الصلاحيات ──────────────────────────────────────────────────────────────

  AuthProvider? get _auth {
    try {
      return context.read<AuthProvider>();
    } catch (_) {
      return null;
    }
  }

  bool _can(String permission) {
    final auth = _auth;
    if (auth == null || auth.user == null) return true;
    return auth.isSuperAdmin || auth.hasPermission(permission);
  }

  String _denyReason(String permission) {
    final auth = _auth;
    final roles = (auth == null || auth.roles.isEmpty) ? 'غير محدد' : auth.roles.join('، ');
    return 'لا تملك صلاحية $permission (دورك: $roles)';
  }

  // ── التحميل ────────────────────────────────────────────────────────────────

  Future<void> _loadData({bool showSpinner = true}) async {
    final seq = ++_requestSeq;
    if (showSpinner) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    } else {
      setState(() => _error = null);
    }
    try {
      final response = await _api.get('centers');
      final dynamic data = response['data'] ?? response;
      final dynamic raw = data is Map ? data['items'] : data;
      final items = raw is List ? raw : const [];
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _centers = items
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  void _onSearchChanged(String value) {
    setState(() => _query = value);
    // تصفية محلية على القائمة المحمّلة؛ التأجيل يقلّل إعادة البناء أثناء الكتابة.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() {});
    });
  }

  // ── أدوات العرض ────────────────────────────────────────────────────────────

  String _typeLabel(String type) {
    switch (type) {
      case 'department':
        return 'قسم';
      case 'project':
        return 'مشروع';
      case 'cost_center':
        return 'مركز تكلفة';
      default:
        return type;
    }
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'active':
        return 'نشط';
      case 'suspended':
        return 'معلّق';
      case 'closed':
        return 'مغلق';
      default:
        return status;
    }
  }

  Color _statusColor(BuildContext context, String status) {
    switch (status) {
      case 'active':
        return AppColors.successFor(context);
      case 'suspended':
        return AppColors.warningFor(context);
      case 'closed':
        return AppColors.dangerFor(context);
      default:
        return AppColors.textMutedFor(context);
    }
  }

  Color _statusContainer(BuildContext context, String status) {
    switch (status) {
      case 'active':
        return AppColors.successContainerFor(context);
      case 'suspended':
        return AppColors.warningContainerFor(context);
      case 'closed':
        return AppColors.dangerContainerFor(context);
      default:
        return AppColors.surfaceFor(context);
    }
  }

  IconData _statusIcon(String status) {
    switch (status) {
      case 'active':
        return Icons.check_circle;
      case 'suspended':
        return Icons.pause_circle;
      case 'closed':
        return Icons.cancel;
      default:
        return Icons.help_outline;
    }
  }

  bool _matches(Map<String, dynamic> center) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final haystack = [
      center['code'],
      center['name'],
      center['manager_name'],
      _typeLabel((center['center_type'] ?? center['type'] ?? '').toString()),
    ].whereType<Object>().map((e) => e.toString().toLowerCase()).join(' ');
    return haystack.contains(q);
  }

  Map<String, dynamic> _buildTree(List<Map<String, dynamic>> centers) {
    final map = <String, Map<String, dynamic>>{};
    for (final c in centers) {
      final id = c['id']?.toString() ?? '';
      map[id] = {...c, 'children': <Map<String, dynamic>>[]};
    }

    final roots = <Map<String, dynamic>>[];
    for (final c in centers) {
      final id = c['id']?.toString() ?? '';
      final parentId = c['parent_id']?.toString() ??
          c['parent_code']?.toString() ??
          '';
      if (parentId.isNotEmpty && map.containsKey(parentId)) {
        map[parentId]!['children'].add(map[id]!);
      } else {
        roots.add(map[id]!);
      }
    }
    return {'roots': roots, 'map': map};
  }

  Future<void> _copyValue(String label, String value) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    AppToast.info(context, 'تم نسخ $label');
  }

  // ── حوار الإنشاء/التعديل ──────────────────────────────────────────────────

  Future<void> _showCenterDialog({Map<String, dynamic>? center}) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isEdit = center != null;
    final codeCtrl =
        TextEditingController(text: (center?['code'] ?? '').toString());
    final nameCtrl =
        TextEditingController(text: (center?['name'] ?? '').toString());
    final parentCtrl =
        TextEditingController(text: (center?['parent_code'] ?? '').toString());
    final managerCtrl =
        TextEditingController(text: (center?['manager_name'] ?? '').toString());
    final budgetCtrl =
        TextEditingController(text: (center?['budget_total'] ?? '').toString());
    final formKey = GlobalKey<FormState>();
    String selectedType =
        (center?['center_type'] ?? center?['type'] ?? 'department').toString();
    if (!const ['department', 'project', 'cost_center'].contains(selectedType)) {
      selectedType = 'department';
    }
    bool saving = false;

    // رموز المراكز المتاحة كآباء — يُستثنى المركز نفسه لمنع الدوران.
    final parentCodes = _centers
        .map((c) => c['code']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .where((c) => isEdit ? c != (center['code'] ?? '').toString() : true)
        .toList();

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(isEdit ? 'تعديل المركز' : 'إضافة مركز تكلفة'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isEdit)
                      TextFormField(
                        controller: codeCtrl,
                        textInputAction: TextInputAction.next,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'الرمز *',
                          hintText: 'مثال: CC-001',
                          helperText: 'يُحوَّل تلقائياً إلى أحرف كبيرة',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return 'الرمز مطلوب';
                          if (value.length < 2) return 'الرمز قصير جداً';
                          return null;
                        },
                      )
                    else
                      TextFormField(
                        controller: codeCtrl,
                        enabled: false,
                        decoration: const InputDecoration(
                          labelText: 'الرمز',
                          helperText: 'الرمز غير قابل للتعديل بعد الإنشاء',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: nameCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'الاسم *',
                        hintText: 'مثال: قسم المحاسبة',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? 'الاسم مطلوب' : null,
                    ),
                    const SizedBox(height: AppDimens.s3),
                    DropdownButtonFormField<String>(
                      initialValue: selectedType,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'النوع *',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'department', child: Text('قسم')),
                        DropdownMenuItem(value: 'project', child: Text('مشروع')),
                        DropdownMenuItem(
                            value: 'cost_center', child: Text('مركز تكلفة')),
                      ],
                      onChanged: (v) {
                        if (v != null) setDialogState(() => selectedType = v);
                      },
                    ),
                    const SizedBox(height: AppDimens.s3),
                    Autocomplete<String>(
                      initialValue: TextEditingValue(
                        text: parentCtrl.text,
                        selection: TextSelection.collapsed(
                            offset: parentCtrl.text.length),
                      ),
                      optionsBuilder: (value) {
                        if (value.text.isEmpty) {
                          return const Iterable<String>.empty();
                        }
                        final q = value.text.toLowerCase();
                        return parentCodes
                            .where((c) => c.toLowerCase().contains(q));
                      },
                      onSelected: (v) {
                        parentCtrl.text = v;
                        setDialogState(() {});
                      },
                      fieldViewBuilder:
                          (context, controller, focusNode, onSubmitted) {
                        return TextFormField(
                          controller: controller,
                          focusNode: focusNode,
                          decoration: const InputDecoration(
                            labelText: 'المركز الأب (رمز المركز)',
                            hintText: 'اتركه فارغاً إذا كان مركزاً رئيسياً',
                            helperText: 'يجب أن يكون رمزاً لمركز موجود',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (v) => parentCtrl.text = v,
                          validator: (v) {
                            final value = (v ?? '').trim();
                            if (value.isEmpty) return null;
                            if (!parentCodes.contains(value)) {
                              return 'رمز المركز الأب غير موجود';
                            }
                            return null;
                          },
                        );
                      },
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: managerCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'اسم المدير',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: budgetCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: 'الميزانية',
                        suffixText: CurrencyHelper.baseCurrency,
                        border: const OutlineInputBorder(),
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]')),
                      ],
                      validator: (v) {
                        final value = (v ?? '').trim();
                        if (value.isEmpty) return null;
                        final parsed = double.tryParse(value);
                        if (parsed == null) return 'أدخل رقماً صحيحاً';
                        if (parsed < 0) return 'الميزانية لا تكون سالبة';
                        return null;
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                style:
                    TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: isEdit ? 'حفظ' : 'إنشاء',
                variant: AppButtonVariant.success,
                compact: true,
                loading: saving,
                onPressed: saving
                    ? null
                    : () {
                        if (!(formKey.currentState?.validate() ?? false)) {
                          AppToast.warning(ctx, 'يرجى تصحيح الحقول المطلوبة');
                          return;
                        }
                        setDialogState(() => saving = true);
                        Navigator.pop(ctx, true);
                      },
              ),
            ],
          ),
        ),
      );
      if (result != true || !mounted) return;

      setState(() => _busy = true);
      final budgetText = budgetCtrl.text.trim();
      final data = <String, dynamic>{
        'name': nameCtrl.text.trim(),
        'center_type': selectedType,
        'parent_code':
            parentCtrl.text.trim().isEmpty ? null : parentCtrl.text.trim(),
        'manager_name':
            managerCtrl.text.trim().isEmpty ? null : managerCtrl.text.trim(),
        'budget_amount': budgetText.isEmpty ? null : double.tryParse(budgetText),
        'budget_currency': center?['budget_currency'] ?? CurrencyHelper.baseCurrency,
      };
      if (isEdit) {
        data['version'] = center['version'] ?? 1;
        await _api.put('centers/${center['id']}', data: data);
      } else {
        data['code'] = codeCtrl.text.trim().toUpperCase();
        await _api.post('centers', data: data);
      }
      if (!mounted) return;
      AppToast.success(
        context,
        isEdit
            ? 'تم تحديث المركز "${nameCtrl.text.trim()}"'
            : 'تم إنشاء المركز "${nameCtrl.text.trim()}"',
      );
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
      codeCtrl.dispose();
      nameCtrl.dispose();
      parentCtrl.dispose();
      managerCtrl.dispose();
      budgetCtrl.dispose();
    }
  }

  // ── دورة الحياة ───────────────────────────────────────────────────────────

  Future<void> _changeStatus(Map<String, dynamic> center, String action) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = (center['name'] ?? '').toString();
    final code = (center['code'] ?? '').toString();
    final childCount = ((center['children'] as List?) ?? const []).length;

    late final String title;
    late final String message;
    late final String confirmLabel;
    late final bool danger;
    switch (action) {
      case 'activate':
        title = 'تفعيل المركز';
        message = 'سيُعاد استخدام المركز "$name" في القيود والتوزيعات الجديدة.';
        confirmLabel = 'تفعيل';
        danger = false;
      case 'suspend':
        title = 'تعليق المركز';
        message = 'يتوقف المركز "$name" عن استقبال قيود وتوزيعات جديدة، وتبقى حركاته '
            'السابقة محسوبة في التقارير. لا يمكن التعليق إن كان له مراكز فرعية نشطة.'
            '${childCount > 0 ? '\nعدد المراكز الفرعية: $childCount.' : ''}';
        confirmLabel = 'تعليق';
        danger = true;
      case 'close':
        title = 'إغلاق المركز';
        message = 'الإغلاق نهائي: لا يمكن إعادة استخدام المركز "$name" ($code) بعد '
            'إغلاقه، وتبقى بياناته في التقارير التاريخية. استخدم التعليق إذا كان '
            'الإيقاف مؤقتاً.';
        confirmLabel = 'إغلاق نهائي';
        danger = true;
      default:
        return;
    }

    final confirmed = await AppDialog.confirm(
      context,
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      danger: danger,
      icon: action == 'activate'
          ? Icons.check_circle_outline
          : (action == 'close' ? Icons.lock_outline : Icons.pause_circle_outline),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.post('centers/${center['id']}/$action');
      if (!mounted) return;
      final doneLabel = action == 'activate'
          ? 'تم تفعيل'
          : (action == 'suspend' ? 'تم تعليق' : 'تم إغلاق');
      AppToast.success(context, '$doneLabel المركز "$name"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteCenter(Map<String, dynamic> center) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = (center['name'] ?? '').toString();
    final code = (center['code'] ?? '').toString();
    final childCount = ((center['children'] as List?) ?? const []).length;
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف المركز "$name"',
      message: childCount > 0
          ? 'لهذا المركز $childCount مركز/مراكز فرعية. الحذف قد يُفشل أو يفصل '
              'المراكز الفرعية عن شجرتها (الرمز: $code). يُنصح بحذف/نقل المراكز '
              'الفرعية أولاً. لا يمكن التراجع.'
          : 'سيتم حذف المركز "$name" (الرمز: $code) حذفاً منطقياً، وتفشل عملياته '
              'المرتبطة في التقارير القادمة. لا يمكن التراجع.',
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.delete('centers/${center['id']}');
      if (!mounted) return;
      AppToast.success(context, 'تم حذف المركز "$name"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showSummary(Map<String, dynamic> center) async {
    final code = (center['code'] ?? '').toString();
    if (code.isEmpty) {
      AppToast.warning(context, 'لا يمكن عرض الملخص: المركز بدون رمز.');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _CenterSummaryDialog(
        api: _api,
        code: code,
        name: (center['name'] ?? '').toString(),
      ),
    );
  }

  void _showRelatedReportHint(Map<String, dynamic> center) {
    final name = (center['name'] ?? '').toString();
    AppToast.info(
      context,
      'تقارير المركز "$name": من شاشة التقارير اختر «الأرباح والخسائر» أو '
      '«ميزان المراجعة» ثم صفِّ النتائج بمركز التكلفة.',
    );
  }

  // ── توزيع التكلفة ────────────────────────────────────────────────────────

  Future<void> _showAllocationDialog() async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_centers.isEmpty) {
      AppToast.warning(context, 'لا توجد مراكز متاحة للتوزيع بعد.');
      return;
    }
    String sourceCode = '';
    final targetCodes = <String>[];
    DateTime periodStart = DateTime(DateTime.now().year, 1, 1);
    DateTime periodEnd = DateTime.now();
    String method = 'equal';
    final amountController = TextEditingController();
    final descriptionController = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool saving = false;

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            final centerCodes = _centers
                .map((c) => c['code']?.toString() ?? '')
                .where((c) => c.isNotEmpty)
                .toList();

            Future<void> pickDate({required bool isStart}) async {
              final picked = await showDatePicker(
                context: ctx,
                initialDate: isStart ? periodStart : periodEnd,
                firstDate: DateTime(2020),
                lastDate: DateTime(2035),
              );
              if (picked == null) return;
              setDialogState(() {
                if (isStart) {
                  periodStart = picked;
                } else {
                  periodEnd = picked;
                }
              });
            }

            return AlertDialog(
              title: const Text('توزيع التكلفة بين المراكز'),
              content: SingleChildScrollView(
                child: Form(
                  key: formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DropdownButtonFormField<String>(
                        initialValue: sourceCode.isEmpty ? null : sourceCode,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'مركز المصدر *',
                          border: OutlineInputBorder(),
                        ),
                        items: centerCodes
                            .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                            .toList(),
                        onChanged: (v) {
                          setDialogState(() {
                            if (v != null) sourceCode = v;
                          });
                        },
                        validator: (v) =>
                            (v == null || v.isEmpty) ? 'اختر مركز المصدر' : null,
                      ),
                      const SizedBox(height: AppDimens.s3),
                      TextFormField(
                        controller: amountController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: 'المبلغ *',
                          suffixText: CurrencyHelper.baseCurrency,
                          border: const OutlineInputBorder(),
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                        ],
                        validator: (v) {
                          final value = (v ?? '').trim();
                          if (value.isEmpty) return 'المبلغ مطلوب';
                          final parsed = double.tryParse(value);
                          if (parsed == null) return 'أدخل رقماً صحيحاً';
                          if (parsed <= 0) return 'يجب أن يكون المبلغ أكبر من صفر';
                          return null;
                        },
                      ),
                      const SizedBox(height: AppDimens.s3),
                      Text('مراكز الهدف *',
                          style: AppTextStyles.labelMediumFor(ctx)),
                      const SizedBox(height: AppDimens.s1),
                      if (centerCodes.isEmpty)
                        Text('لا توجد مراكز', style: AppTextStyles.hintFor(ctx))
                      else
                        Wrap(
                          spacing: AppDimens.s1,
                          runSpacing: AppDimens.s1,
                          children: centerCodes
                              .where((c) => c != sourceCode)
                              .map(
                                (code) => FilterChip(
                                  label: Text(code),
                                  selected: targetCodes.contains(code),
                                  onSelected: (sel) {
                                    setDialogState(() {
                                      if (sel) {
                                        if (!targetCodes.contains(code)) {
                                          targetCodes.add(code);
                                        }
                                      } else {
                                        targetCodes.remove(code);
                                      }
                                    });
                                  },
                                ),
                              )
                              .toList(),
                        ),
                      if (targetCodes.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: AppDimens.s1),
                          child: Text(
                            'اختر مركز هدف واحداً على الأقل (يُستثنى مركز المصدر).',
                            style: AppTextStyles.hintFor(ctx),
                          ),
                        ),
                      const SizedBox(height: AppDimens.s3),
                      DropdownButtonFormField<String>(
                        initialValue: method,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'طريقة التوزيع',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'equal', child: Text('بالتساوي')),
                          DropdownMenuItem(
                              value: 'percentage', child: Text('بالنسبة')),
                          DropdownMenuItem(
                              value: 'fixed', child: Text('مبلغ ثابت')),
                        ],
                        onChanged: (v) {
                          setDialogState(() {
                            if (v != null) method = v;
                          });
                        },
                      ),
                      const SizedBox(height: AppDimens.s3),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => pickDate(isStart: true),
                              icon: const Icon(Icons.calendar_today, size: 16),
                              label: Text(
                                'من: ${periodStart.toIso8601String().split('T')[0]}',
                              ),
                            ),
                          ),
                          const SizedBox(width: AppDimens.s2),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => pickDate(isStart: false),
                              icon: const Icon(Icons.calendar_today, size: 16),
                              label: Text(
                                'إلى: ${periodEnd.toIso8601String().split('T')[0]}',
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (periodEnd.isBefore(periodStart))
                        Padding(
                          padding: const EdgeInsets.only(top: AppDimens.s1),
                          child: Text(
                            'تاريخ النهاية قبل تاريخ البداية.',
                            style: AppTextStyles.hintFor(ctx)
                                .copyWith(color: AppColors.dangerFor(ctx)),
                          ),
                        ),
                      const SizedBox(height: AppDimens.s3),
                      TextFormField(
                        controller: descriptionController,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: 'الوصف',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx, false),
                  style: TextButton.styleFrom(
                      foregroundColor: AppColors.buttonCancel),
                  child: const Text('إلغاء'),
                ),
                AppButton(
                  label: 'حفظ التوزيع',
                  variant: AppButtonVariant.success,
                  compact: true,
                  loading: saving,
                  onPressed: saving
                      ? null
                      : () async {
                          if (!(formKey.currentState?.validate() ?? false)) {
                            AppToast.warning(ctx, 'يرجى تصحيح الحقول المطلوبة');
                            return;
                          }
                          if (targetCodes.isEmpty) {
                            AppToast.warning(
                                ctx, 'اختر مركز هدف واحداً على الأقل');
                            return;
                          }
                          if (periodEnd.isBefore(periodStart)) {
                            AppToast.warning(
                                ctx, 'تاريخ النهاية يجب أن يكون بعد البداية');
                            return;
                          }
                          setDialogState(() => saving = true);
                          try {
                            await _api.post('centers/allocations', data: {
                              'source_center_code': sourceCode,
                              'target_center_codes': targetCodes,
                              'amount': double.parse(
                                  amountController.text.trim()),
                              'period_start': periodStart
                                  .toIso8601String()
                                  .split('T')[0],
                              'period_end':
                                  periodEnd.toIso8601String().split('T')[0],
                              'method': method,
                              'description':
                                  descriptionController.text.trim().isEmpty
                                      ? null
                                      : descriptionController.text.trim(),
                            });
                            if (!ctx.mounted) return;
                            Navigator.pop(ctx, true);
                          } catch (e) {
                            if (!ctx.mounted) return;
                            setDialogState(() => saving = false);
                            AppToast.error(ctx, ErrorUtils.sanitize(e));
                          }
                        },
                ),
              ],
            );
          },
        ),
      );

      if (result == true && mounted) {
        AppToast.success(context, 'تم إنشاء التوزيع بنجاح');
        await _loadData(showSpinner: false);
      }
    } finally {
      amountController.dispose();
      descriptionController.dispose();
    }
  }

  // ── الواجهة ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canManage = _can(_permission);
    return Scaffold(
      appBar: AppBar(
        title: const Text('مراكز التكلفة'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: Icon(Icons.call_split, color: AppColors.successFor(context)),
            tooltip: canManage ? 'توزيع التكلفة' : _denyReason(_permission),
            onPressed: _showAllocationDialog,
          ),
          IconButton(
            tooltip: canManage ? 'تحديث البيانات' : _denyReason(_permission),
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildToolbar(context),
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              leading: Icon(Icons.wifi_off, color: AppColors.warningFor(context)),
              actions: [
                TextButton(onPressed: _loadData, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainerFor(context),
            ),
          Expanded(child: _buildBody(context)),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: canManage ? 'مركز جديد' : _denyReason(_permission),
        onPressed: _showCenterDialog,
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppDimens.s3,
        AppDimens.s3,
        AppDimens.s3,
        AppDimens.s1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: AppDimens.inputHeight,
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocus,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'بحث بالرمز أو الاسم أو المدير…',
                prefixIcon: const Icon(Icons.search, size: 20),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(height: AppDimens.s2),
          Wrap(
            spacing: AppDimens.s2,
            runSpacing: AppDimens.s1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('الكل'),
                selected: _statusFilter == null,
                onSelected: (_) => setState(() => _statusFilter = null),
              ),
              ChoiceChip(
                label: const Text('نشط'),
                selected: _statusFilter == 'active',
                onSelected: (_) => setState(() => _statusFilter = 'active'),
              ),
              ChoiceChip(
                label: const Text('معلّق'),
                selected: _statusFilter == 'suspended',
                onSelected: (_) => setState(() => _statusFilter = 'suspended'),
              ),
              ChoiceChip(
                label: const Text('مغلق'),
                selected: _statusFilter == 'closed',
                onSelected: (_) => setState(() => _statusFilter = 'closed'),
              ),
              const SizedBox(width: AppDimens.s2),
              Text(
                'عرض ${_visibleCount()} من ${_centers.length}',
                style: AppTextStyles.labelMediumFor(context),
              ),
              if (_collapsed.isNotEmpty)
                TextButton.icon(
                  onPressed: () => setState(_collapsed.clear),
                  icon: const Icon(Icons.unfold_more, size: 16),
                  label: const Text('توسيع الكل'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  int _visibleCount() {
    return _centers.where((center) {
      final status = (center['status'] ?? 'active').toString();
      if (_statusFilter != null && status != _statusFilter) return false;
      return _matches(center);
    }).length;
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const LoadingState();

    final filtered = _centers.where((center) {
      final status = (center['status'] ?? 'active').toString();
      if (_statusFilter != null && status != _statusFilter) return false;
      return _matches(center);
    }).toList();

    if (filtered.isEmpty) {
      final isFiltered = _query.trim().isNotEmpty || _statusFilter != null;
      return EmptyState(
        icon: isFiltered ? Icons.search_off : Icons.account_tree,
        title: isFiltered ? 'لا نتائج مطابقة' : 'لا توجد مراكز تكلفة',
        message: isFiltered
            ? 'جرّب صياغة بحث أخرى أو أزل عوامل التصفية.'
            : 'أضف مركز تكلفة لبدء توزيع المصاريف على الأقسام والمشاريع.',
        actionLabel: isFiltered ? 'إزالة التصفية' : null,
        onAction: isFiltered
            ? () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _statusFilter = null;
                });
              }
            : null,
      );
    }

    final tree = _buildTree(filtered);
    final roots = tree['roots'] as List<Map<String, dynamic>>;

    return RefreshIndicator(
      onRefresh: () => _loadData(showSpinner: false),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppDimens.s3,
          AppDimens.s1,
          AppDimens.s3,
          AppDimens.s6,
        ),
        children: roots
            .map((center) => _buildCenterTile(context, center))
            .toList(),
      ),
    );
  }

  Widget _buildCenterTile(
    BuildContext context,
    Map<String, dynamic> center, {
    int depth = 0,
  }) {
    final status = (center['status'] ?? 'active').toString();
    final id = center['id']?.toString() ?? '';
    final children =
        (center['children'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final hasChildren = children.isNotEmpty;
    final isCollapsed = _collapsed.contains(id);
    final canManage = _can(_permission);
    final statusColor = _statusColor(context, status);

    final tile = Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s1),
      child: ListTile(
        contentPadding: EdgeInsetsDirectional.only(
          // اتجاهيّ: الإزاحة تتبع عمق الشجرة من بداية السطر لا من يمينه.
          start: AppDimens.s3 + (depth * 16.0),
          end: AppDimens.s2,
          top: AppDimens.s1,
          bottom: AppDimens.s1,
        ),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasChildren)
              IconButton(
                tooltip: isCollapsed ? 'توسيع الفروع' : 'طي الفروع',
                icon: Icon(
                  isCollapsed ? Icons.expand_more : Icons.expand_less,
                  size: 20,
                ),
                onPressed: () => setState(() {
                  if (isCollapsed) {
                    _collapsed.remove(id);
                  } else {
                    _collapsed.add(id);
                  }
                }),
              )
            else if (depth > 0)
              SizedBox(
                width: 40,
                child: Icon(
                  Icons.subdirectory_arrow_right,
                  size: 18,
                  color: AppColors.textMutedFor(context),
                ),
              ),
            CircleAvatar(
              radius: 16,
              backgroundColor: _statusContainer(context, status),
              child: Icon(_statusIcon(status), color: statusColor, size: 18),
            ),
          ],
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                (center['name'] ?? '').toString(),
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleMediumFor(context),
              ),
            ),
            const SizedBox(width: AppDimens.s1),
            _CenterBadge(
              label: _statusLabel(status),
              color: statusColor,
              background: _statusContainer(context, status),
            ),
            if (hasChildren && isCollapsed) ...[
              const SizedBox(width: AppDimens.s1),
              _CenterBadge(
                label: '${children.length} فرعي',
                color: AppColors.secondaryFor(context),
                background: AppColors.secondaryContainerFor(context),
              ),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${center['code'] ?? ''} · ${_typeLabel((center['center_type'] ?? center['type'] ?? '').toString())}',
              style: AppTextStyles.labelMediumFor(context),
              overflow: TextOverflow.ellipsis,
            ),
            if ((center['manager_name'] ?? '').toString().isNotEmpty)
              Text(
                'المدير: ${center['manager_name']}',
                style: AppTextStyles.hintFor(context),
                overflow: TextOverflow.ellipsis,
              ),
            if (center['budget_total'] != null)
              Text(
                'الميزانية: ${formatMoney(center['budget_total'])} ${center['budget_currency'] ?? ''}',
                style: AppTextStyles.hintFor(context),
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.start,
              ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          tooltip: canManage ? 'إجراءات المركز' : _denyReason(_permission),
          enabled: canManage,
          onSelected: (value) {
            switch (value) {
              case 'edit':
                _showCenterDialog(center: center);
              case 'summary':
                _showSummary(center);
              case 'report':
                _showRelatedReportHint(center);
              case 'copy':
                _copyValue('رمز المركز', (center['code'] ?? '').toString());
              case 'activate':
                _changeStatus(center, 'activate');
              case 'suspend':
                _changeStatus(center, 'suspend');
              case 'close':
                _changeStatus(center, 'close');
              case 'delete':
                _deleteCenter(center);
            }
          },
          itemBuilder: (ctx) => [
            const PopupMenuItem(
              value: 'edit',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.edit_outlined, size: 18),
                title: Text('تعديل'),
              ),
            ),
            const PopupMenuItem(
              value: 'summary',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.insights_outlined, size: 18),
                title: Text('ملخص الاستخدام'),
              ),
            ),
            const PopupMenuItem(
              value: 'copy',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.copy_all_outlined, size: 18),
                title: Text('نسخ الرمز'),
              ),
            ),
            const PopupMenuItem(
              value: 'report',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.assessment_outlined, size: 18),
                title: Text('التقارير المرتبطة'),
              ),
            ),
            if (status != 'active')
              const PopupMenuItem(
                value: 'activate',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.check_circle_outline, size: 18),
                  title: Text('تفعيل'),
                ),
              ),
            if (status == 'active')
              const PopupMenuItem(
                value: 'suspend',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.pause_circle_outline, size: 18),
                  title: Text('تعليق'),
                ),
              ),
            if (status != 'closed')
              const PopupMenuItem(
                value: 'close',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.lock_outline, size: 18),
                  title: Text('إغلاق'),
                ),
              ),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.delete_outline,
                    size: 18, color: AppColors.dangerFor(ctx)),
                title: Text('حذف',
                    style: TextStyle(color: AppColors.dangerFor(ctx))),
              ),
            ),
          ],
        ),
        onTap: hasChildren
            ? () => setState(() {
                  if (isCollapsed) {
                    _collapsed.remove(id);
                  } else {
                    _collapsed.add(id);
                  }
                })
            : () => _showCenterDialog(center: center),
      ),
    );

    if (!hasChildren) return tile;

    return Column(
      children: [
        tile,
        if (!isCollapsed)
          ...children.map(
            (child) => _buildCenterTile(context, child, depth: depth + 1),
          ),
      ],
    );
  }
}

class _CenterBadge extends StatelessWidget {
  const _CenterBadge({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: AppTextStyles.chip.copyWith(color: color, fontSize: 10),
      ),
    );
  }
}

/// حوار ملخص استخدام المركز: يحمّل الفترة المحددة ويعرض الإجماليات،
/// ويسمح بتغيير الفترة وإعادة التحميل مع عرض الأخطاء بوضوح.
class _CenterSummaryDialog extends StatefulWidget {
  const _CenterSummaryDialog({
    required this.api,
    required this.code,
    required this.name,
  });

  final ApiService api;
  final String code;
  final String name;

  @override
  State<_CenterSummaryDialog> createState() => _CenterSummaryDialogState();
}

class _CenterSummaryDialogState extends State<_CenterSummaryDialog> {
  late DateTime _from = DateTime(DateTime.now().year, 1, 1);
  late DateTime _to = DateTime.now();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await widget.api.get(
        'centers/${widget.code}/summary',
        queryParameters: {
          'from_date': _from.toIso8601String().split('T')[0],
          'to_date': _to.toIso8601String().split('T')[0],
        },
      );
      final dynamic payload = response['data'] ?? const {};
      if (!mounted) return;
      setState(() {
        _data = payload is Map ? Map<String, dynamic>.from(payload) : const {};
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _loading = false;
      });
    }
  }

  Future<void> _pickDate({required bool isStart}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: isStart ? _from : _to,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isStart) {
        _from = picked;
      } else {
        _to = picked;
      }
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final center = _data['center'] is Map ? _data['center'] as Map : null;
    final over = _data['is_over_budget'] == true;
    return AlertDialog(
      title: Text('ملخص "${widget.name}"'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _loading ? null : () => _pickDate(isStart: true),
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text('من: ${_from.toIso8601String().split('T')[0]}'),
                  ),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _loading ? null : () => _pickDate(isStart: false),
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text('إلى: ${_to.toIso8601String().split('T')[0]}'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.s3),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppDimens.s4),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null) ...[
              Text(
                _error!,
                style: AppTextStyles.bodySmallFor(context)
                    .copyWith(color: AppColors.dangerFor(context)),
              ),
              const SizedBox(height: AppDimens.s2),
              AppButton(
                label: 'إعادة المحاولة',
                variant: AppButtonVariant.secondary,
                compact: true,
                onPressed: _load,
              ),
            ] else ...[
              _SummaryRow(label: 'الرمز', value: widget.code),
              if (center != null) ...[
                _SummaryRow(
                  label: 'النوع',
                  value: _centerTypeLabel('${center['center_type'] ?? ''}'),
                ),
                _SummaryRow(label: 'الحالة', value: '${center['status'] ?? ''}'),
              ],
              const Divider(),
              _SummaryRow(
                label: 'إجمالي المخصص',
                value: formatMoney(_data['total_allocated'] ?? 0),
              ),
              _SummaryRow(
                label: 'عدد التوزيعات',
                value: '${_data['allocations_count'] ?? 0}',
              ),
              _SummaryRow(
                label: 'نسبة الاستخدام من الميزانية',
                value: '${formatMoney(_data['budget_utilization'] ?? 0)}%',
              ),
              _SummaryRow(
                label: 'تجاوز الميزانية',
                value: over ? 'نعم' : 'لا',
                valueColor: over ? AppColors.dangerFor(context) : null,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
          child: const Text('إغلاق'),
        ),
      ],
    );
  }

  String _centerTypeLabel(String type) {
    switch (type) {
      case 'department':
        return 'قسم';
      case 'project':
        return 'مشروع';
      case 'cost_center':
        return 'مركز تكلفة';
      case 'active':
        return 'نشط';
      case 'suspended':
        return 'معلّق';
      case 'closed':
        return 'مغلق';
      default:
        return type;
    }
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value, this.valueColor});

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmallFor(context),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: AppTextStyles.moneyCellFor(context).copyWith(
                fontWeight: FontWeight.bold,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
