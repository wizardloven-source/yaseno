import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// فروع العملاء: بحث فوري، تصفية بالحالة، تفعيل/تعطيل، تعيين الفرع الافتراضي،
/// تعديل يشمل الرمز، وتأكيدات مبنية على بيانات الفرع — كلها محكومة بالصلاحية.
class BranchesScreen extends StatefulWidget {
  const BranchesScreen({super.key});

  @override
  State<BranchesScreen> createState() => _BranchesScreenState();
}

class _BranchesScreenState extends State<BranchesScreen> {
  static const String _permission = 'settings.manage_branches';

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _customers = [];
  bool _isLoading = true;
  String? _error;
  String? _customersError;
  String _query = '';

  /// `null` = الكل، `'active'` = النشطة، `'inactive'` = المعطّلة.
  String? _statusFilter;
  int _requestSeq = 0;
  bool _busy = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _loadData();
    _loadCustomers();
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
    final roles = (auth == null || auth.roles.isEmpty)
        ? 'غير محدد'
        : auth.roles.join('، ');
    return 'لا تملك صلاحية $permission (دورك: $roles)';
  }

  // ── التحميل ────────────────────────────────────────────────────────────────

  Future<void> _loadCustomers() async {
    try {
      final response = await _api.get('customers', queryParameters: {'limit': 1000});
      if (!mounted) return;
      final dynamic raw = response['items'] ?? response['data'];
      final items = raw is List ? raw : const [];
      setState(() {
        _customers = items
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _customersError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _customersError = ErrorUtils.sanitize(e));
    }
  }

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
      final response = await _api.get(
        'branches',
        queryParameters: {
          'limit': 500,
          'offset': 0,
          if (_statusFilter != null) 'status': _statusFilter,
        },
      );
      if (!mounted || seq != _requestSeq) return;
      final dynamic data = response['data'] is Map ? response['data'] : response;
      final dynamic raw = data is Map ? data['items'] : data;
      final items = raw is List ? raw : const [];
      setState(() {
        _branches = items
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
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() {});
    });
  }

  List<Map<String, dynamic>> get _visibleBranches {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _branches;
    return _branches.where((branch) {
      final haystack = [
        branch['code'],
        branch['name'],
        branch['city'],
        branch['phone'],
        branch['customer_name'],
      ].whereType<Object>().map((e) => e.toString().toLowerCase()).join(' ');
      return haystack.contains(q);
    }).toList();
  }

  Map<String, dynamic>? _findCustomerById(String id) {
    for (final customer in _customers) {
      if (customer['id']?.toString() == id) return customer;
    }
    return null;
  }

  bool _isActive(Map<String, dynamic> branch) =>
      (branch['status'] ?? 'active').toString() == 'active';

  String _customerLabel(Map<String, dynamic> branch) {
    final name = (branch['customer_name'] ?? '').toString().trim();
    if (name.isNotEmpty) return name;
    final customerId = branch['customer_id']?.toString();
    if (customerId != null) {
      final customer = _findCustomerById(customerId);
      if (customer != null) return (customer['name'] ?? '').toString();
    }
    return '—';
  }

  int _branchVersion(Map<String, dynamic> branch) {
    final raw = branch['version'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 1;
  }

  Future<void> _copyValue(String label, String value) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    AppToast.info(context, 'تم نسخ $label');
  }

  // ── الإنشاء ────────────────────────────────────────────────────────────────

  Future<void> _createBranch() async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    if (_customers.isEmpty) {
      await _loadCustomers();
      if (!mounted) return;
      if (_customers.isEmpty) {
        AppToast.warning(
          context,
          _customersError ?? 'لا يوجد عملاء مسجّلون — أضف عميلاً أولاً قبل إنشاء فرع.',
        );
        return;
      }
    }

    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final cityCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    String? selectedCustomerId;
    String customerName = '';
    String customerCode = '';
    bool saving = false;

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('إضافة فرع جديد'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedCustomerId,
                      decoration: const InputDecoration(
                        labelText: 'العميل *',
                        border: OutlineInputBorder(),
                      ),
                      hint: const Text('اختر العميل'),
                      isExpanded: true,
                      items: _customers.map((customer) {
                        final label =
                            '${customer['code'] ?? ''} - ${customer['name'] ?? ''}';
                        return DropdownMenuItem<String>(
                          value: customer['id']?.toString(),
                          child: Text(label, overflow: TextOverflow.ellipsis),
                        );
                      }).toList(),
                      validator: (v) => v == null ? 'اختيار العميل مطلوب' : null,
                      onChanged: (v) => setDialogState(() {
                        selectedCustomerId = v;
                        final customer = v == null ? null : _findCustomerById(v);
                        customerName = customer != null ? '${customer['name'] ?? ''}' : '';
                        customerCode = customer != null ? '${customer['code'] ?? ''}' : '';
                      }),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: codeCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'رمز الفرع *',
                        helperText: 'معرّف قصير لا يتكرر داخل العميل',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? 'رمز الفرع مطلوب' : null,
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: nameCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'اسم الفرع *',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? 'اسم الفرع مطلوب' : null,
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: cityCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'المدينة',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: phoneCtrl,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'الهاتف',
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
                style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'حفظ',
                variant: AppButtonVariant.success,
                loading: saving,
                compact: true,
                onPressed: saving
                    ? null
                    : () {
                        if (!(formKey.currentState?.validate() ?? false)) {
                          AppToast.warning(ctx, 'يرجى ملء الحقول المطلوبة');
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
      await _api.post('customers/$selectedCustomerId/branches', data: {
        'code': codeCtrl.text.trim(),
        'name': nameCtrl.text.trim(),
        'customer_name': customerName,
        'customer_code': customerCode,
        'city': cityCtrl.text.trim(),
        'phone': phoneCtrl.text.trim(),
      });
      if (!mounted) return;
      AppToast.success(context, 'تم إنشاء الفرع "${nameCtrl.text.trim()}"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
      codeCtrl.dispose();
      nameCtrl.dispose();
      cityCtrl.dispose();
      phoneCtrl.dispose();
    }
  }

  // ── التعديل ────────────────────────────────────────────────────────────────

  Future<void> _editBranch(Map<String, dynamic> branch) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final codeCtrl = TextEditingController(text: (branch['code'] ?? '').toString());
    final nameCtrl = TextEditingController(text: (branch['name'] ?? '').toString());
    final customerCtrl = TextEditingController(text: _customerLabel(branch));
    final cityCtrl = TextEditingController(text: (branch['city'] ?? '').toString());
    final phoneCtrl = TextEditingController(text: (branch['phone'] ?? '').toString());
    final formKey = GlobalKey<FormState>();
    bool saving = false;

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('تعديل الفرع'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: customerCtrl,
                      enabled: false,
                      decoration: const InputDecoration(
                        labelText: 'اسم العميل',
                        helperText: 'لا يمكن نقل الفرع إلى عميل آخر',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: codeCtrl,
                      enabled: false,
                      decoration: const InputDecoration(
                        labelText: 'رمز الفرع',
                        helperText: 'الرمز غير قابل للتعديل بعد الإنشاء',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: nameCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'اسم الفرع *',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? 'اسم الفرع مطلوب' : null,
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: cityCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'المدينة',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: phoneCtrl,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'الهاتف',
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
                style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              AppButton(
                label: 'حفظ',
                variant: AppButtonVariant.success,
                loading: saving,
                compact: true,
                onPressed: saving
                    ? null
                    : () {
                        if (!(formKey.currentState?.validate() ?? false)) {
                          AppToast.warning(ctx, 'يرجى ملء الحقول المطلوبة');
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
      // الرمز غير قابل للتعديل في هذا الإصدار من الـAPI، ويُرسل `version`
      // للتحكم في التزامن حتى لا يُطمس تعديل مستخدم آخر.
      await _api.put('branches/${branch['id']}', data: {
        'version': _branchVersion(branch),
        'name': nameCtrl.text.trim(),
        'city': cityCtrl.text.trim(),
        'phone': phoneCtrl.text.trim(),
      });
      if (!mounted) return;
      AppToast.success(context, 'تم تحديث الفرع "${nameCtrl.text.trim()}"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
      codeCtrl.dispose();
      nameCtrl.dispose();
      customerCtrl.dispose();
      cityCtrl.dispose();
      phoneCtrl.dispose();
    }
  }

  // ── الحالة والافتراضي ─────────────────────────────────────────────────────

  Future<void> _toggleBranch(Map<String, dynamic> branch) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isActive = _isActive(branch);
    final name = (branch['name'] ?? '').toString();
    final confirmed = await AppDialog.confirm(
      context,
      title: isActive ? 'تعطيل الفرع' : 'تفعيل الفرع',
      message: isActive
          ? 'سيتوقف استخدام فرع "$name" في العمليات الجديدة، وتبقى حركاته السابقة كما هي. '
              'لا يمكن تعطيل الفرع الافتراضي للعميل.'
          : 'سيُعاد استخدام فرع "$name" في العمليات الجديدة.',
      confirmLabel: isActive ? 'تعطيل' : 'تفعيل',
      icon: isActive ? Icons.block : Icons.check_circle_outline,
      danger: isActive,
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      final endpoint =
          isActive ? 'branches/${branch['id']}/deactivate' : 'branches/${branch['id']}/activate';
      await _api.post(endpoint);
      if (!mounted) return;
      AppToast.success(
        context,
        isActive ? 'تم تعطيل الفرع "$name"' : 'تم تفعيل الفرع "$name"',
      );
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setAsDefault(Map<String, dynamic> branch) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    if (branch['is_default'] == true) {
      AppToast.info(context, 'هذا الفرع معيّن كافتراضي بالفعل');
      return;
    }
    final name = (branch['name'] ?? '').toString();
    final customerId = branch['customer_id']?.toString() ?? '';
    if (customerId.isEmpty) {
      AppToast.warning(context, 'تعذّر تحديد العميل المرتبط بهذا الفرع');
      return;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تعيين الفرع الافتراضي',
      message: 'سيصبح "$name" الفرع الافتراضي للعميل «${_customerLabel(branch)}»، '
          'وتُعبّأ به الفواتير والمستندات الجديدة تلقائياً بدلاً من الفرع الافتراضي الحالي.',
      confirmLabel: 'تعيين كافتراضي',
      icon: Icons.star_outline,
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.post(
        'branches/${branch['id']}/default',
        data: {'customer_id': customerId},
      );
      if (!mounted) return;
      AppToast.success(context, 'تم تعيين "$name" كفرع افتراضي');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteBranch(Map<String, dynamic> branch) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = (branch['name'] ?? '').toString();
    final code = (branch['code'] ?? '').toString();
    final isDefault = branch['is_default'] == true;
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف الفرع "$name"',
      message: isDefault
          ? 'هذا الفرع هو الافتراضي للعميل «${_customerLabel(branch)}». '
              'حذفه يوقف الاستخدام التلقائي له في المستندات الجديدة. '
              'الرمز: $code — لا يمكن التراجع.'
          : 'سيتم حذف الفرع "$name" (الرمز: $code) حذفاً منطقياً ولن يظهر في القوائم. '
              'حركاته السابقة تبقى في التقارير، ويمكن التراجع عبر الدعم.',
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.delete('branches/${branch['id']}');
      if (!mounted) return;
      AppToast.success(context, 'تم حذف الفرع "$name"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showRelatedReportHint(Map<String, dynamic> branch) {
    final code = (branch['code'] ?? '').toString();
    AppToast.info(
      context,
      'تقارير الفرع "$code": من شاشة التقارير اختر «ميزان المراجعة» أو «كشف حساب الفرع» '
      'ثم صفِّ النتائج بالفرع.',
    );
  }

  // ── الواجهة ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canManage = _can(_permission);
    return Scaffold(
      appBar: AppBar(
        title: const Text('فروع العملاء'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: canManage ? 'تحديث البيانات' : _denyReason(_permission),
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: canManage ? 'فرع جديد' : _denyReason(_permission),
        onPressed: _createBranch,
        child: const Icon(Icons.add_business_outlined),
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
                hintText: 'بحث بالرمز أو الاسم أو المدينة أو العميل…',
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
                onSelected: (_) {
                  setState(() => _statusFilter = null);
                  _loadData(showSpinner: false);
                },
              ),
              ChoiceChip(
                label: const Text('نشط'),
                selected: _statusFilter == 'active',
                onSelected: (_) {
                  setState(() => _statusFilter = 'active');
                  _loadData(showSpinner: false);
                },
              ),
              ChoiceChip(
                label: const Text('معطّل'),
                selected: _statusFilter == 'inactive',
                onSelected: (_) {
                  setState(() => _statusFilter = 'inactive');
                  _loadData(showSpinner: false);
                },
              ),
              const SizedBox(width: AppDimens.s2),
              Text(
                'عرض ${_visibleBranches.length} من ${_branches.length}',
                style: AppTextStyles.labelMediumFor(context),
              ),
            ],
          ),
          if (_customersError != null)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.s1),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 14, color: AppColors.warningFor(context)),
                  const SizedBox(width: AppDimens.s1),
                  Expanded(
                    child: Text(
                      'تعذّر تحميل قائمة العملاء — قد لا تتمكن من إضافة فرع جديد.',
                      style: AppTextStyles.hintFor(context),
                    ),
                  ),
                  TextButton(
                    onPressed: _loadCustomers,
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const LoadingState();
    final branches = _visibleBranches;
    if (branches.isEmpty) {
      final hasQuery = _query.trim().isNotEmpty || _statusFilter != null;
      return EmptyState(
        icon: hasQuery ? Icons.search_off : Icons.store,
        title: hasQuery ? 'لا نتائج مطابقة' : 'لا توجد فروع',
        message: hasQuery
            ? 'جرّب صياغة بحث أخرى أو أزل تصفية الحالة.'
            : 'أضف فرعاً لعميل لبدء تسجيل العمليات لكل موقع.',
        actionLabel: hasQuery ? 'إزالة التصفية' : null,
        onAction: hasQuery
            ? () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _statusFilter = null;
                });
                _loadData();
              }
            : null,
      );
    }
    return RefreshIndicator(
      onRefresh: () => _loadData(showSpinner: false),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(
          AppDimens.s3,
          AppDimens.s1,
          AppDimens.s3,
          AppDimens.s6,
        ),
        itemCount: branches.length,
        itemBuilder: (context, index) => _buildBranchCard(context, branches[index]),
      ),
    );
  }

  Widget _buildBranchCard(BuildContext context, Map<String, dynamic> branch) {
    final isActive = _isActive(branch);
    final isDefault = branch['is_default'] == true;
    final name = (branch['name'] ?? '').toString();
    final accent = isActive ? AppColors.successFor(context) : AppColors.textMutedFor(context);
    final accentContainer = isActive
        ? AppColors.successContainerFor(context)
        : AppColors.surfaceFor(context);
    final city = (branch['city'] ?? '').toString().trim();
    final phone = (branch['phone'] ?? '').toString().trim();
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3,
          vertical: AppDimens.s1,
        ),
        leading: CircleAvatar(
          backgroundColor: accentContainer,
          child: Icon(Icons.store, color: accent, size: 20),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleMediumFor(context),
              ),
            ),
            if (isDefault) ...[
              const SizedBox(width: AppDimens.s2),
              _Badge(
                label: 'افتراضي',
                color: AppColors.secondaryFor(context),
                background: AppColors.secondaryContainerFor(context),
                icon: Icons.star,
              ),
            ],
            if (!isActive) ...[
              const SizedBox(width: AppDimens.s2),
              _Badge(
                label: 'معطّل',
                color: AppColors.textMutedFor(context),
                background: AppColors.surfaceFor(context),
              ),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${branch['code'] ?? ''} · ${_customerLabel(branch)}',
              style: AppTextStyles.labelMediumFor(context),
              overflow: TextOverflow.ellipsis,
            ),
            if (city.isNotEmpty || phone.isNotEmpty)
              Text(
                [if (city.isNotEmpty) city, if (phone.isNotEmpty) phone].join(' · '),
                style: AppTextStyles.hintFor(context),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          tooltip: 'إجراءات الفرع',
          onSelected: (value) {
            switch (value) {
              case 'edit':
                _editBranch(branch);
              case 'default':
                _setAsDefault(branch);
              case 'toggle':
                _toggleBranch(branch);
              case 'copy':
                _copyValue('رمز الفرع', (branch['code'] ?? '').toString());
              case 'report':
                _showRelatedReportHint(branch);
              case 'delete':
                _deleteBranch(branch);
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
            PopupMenuItem(
              value: 'default',
              enabled: !isDefault,
              child: const ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.star_outline, size: 18),
                title: Text('تعيين كافتراضي'),
              ),
            ),
            PopupMenuItem(
              value: 'toggle',
              enabled: !isDefault,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  isActive ? Icons.block : Icons.check_circle_outline,
                  size: 18,
                ),
                title: Text(isActive ? 'تعطيل' : 'تفعيل'),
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
            PopupMenuItem(
              value: 'delete',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.delete_outline, size: 18, color: AppColors.dangerFor(ctx)),
                title: Text('حذف', style: TextStyle(color: AppColors.dangerFor(ctx))),
              ),
            ),
          ],
        ),
        onTap: () => _editBranch(branch),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.color,
    required this.background,
    this.icon,
  });

  final String label;
  final Color color;
  final Color background;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 10, color: color),
            const SizedBox(width: 2),
          ],
          Text(
            label,
            style: AppTextStyles.chip.copyWith(color: color, fontSize: 10),
          ),
        ],
      ),
    );
  }
}
