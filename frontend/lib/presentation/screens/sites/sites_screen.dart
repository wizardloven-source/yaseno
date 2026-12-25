import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../utils/money_utils.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_dialog.dart';

/// إدارة المواقع (فروع/مستودعات/مكاتب/متاجر/نقاط تسليم).
/// بحث فوري مع تصفية بالحالة والنوع، إحصائيات، تعيين الافتراضي، وتأكيدات
/// مبنية على بيانات الموقع — كلها محكومة بصلاحية `settings.manage_sites`.
class SitesScreen extends StatefulWidget {
  const SitesScreen({super.key});

  @override
  State<SitesScreen> createState() => _SitesScreenState();
}

class _SitesScreenState extends State<SitesScreen> {
  static const String _permission = 'settings.manage_sites';

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Map<String, dynamic>> _sites = [];
  bool _isLoading = true;
  String? _error;
  String? _defaultSiteId;

  String _query = '';
  String? _activeFilter; // null | 'active' | 'inactive'
  String? _typeFilter; // null = كل الأنواع

  Timer? _debounce;
  int _requestSeq = 0;
  bool _busy = false;

  static const List<String> _siteTypes = [
    'general',
    'branch',
    'warehouse',
    'store',
    'office',
    'delivery',
  ];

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
      final response = await _api.get(
        'sites',
        queryParameters: {
          'include_inactive': true,
          'limit': 500,
          if (_typeFilter != null) 'site_type': _typeFilter,
        },
      );
      final dynamic data = response['data'] ?? response;
      final dynamic raw = data is Map ? data['items'] : data;
      final items = raw is List ? raw : const [];

      String? defaultId;
      try {
        final defaultRes = await _api.get('sites/default');
        final defaultData = defaultRes['data'];
        defaultId = defaultData is Map ? defaultData['id']?.toString() : null;
      } catch (_) {
        // لا نُفشل الشاشة بسبب تعذّر جلب الموقع الافتراضي — الشارة تختفي فقط.
        defaultId = null;
      }

      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _sites = items.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _defaultSiteId = defaultId;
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
    // البحث محلي فوري على القائمة المحمّلة، والتأجيل يمنع إعادة بناء مكلفة
    // عند الكتابة السريعة. لا يوجد طلب شبكي هنا فلا حاجة لحماية من ردود قديمة.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() {});
    });
  }

  List<Map<String, dynamic>> get _visibleSites {
    final q = _query.trim().toLowerCase();
    return _sites.where((site) {
      if (_activeFilter == 'active' && site['is_active'] != true) return false;
      if (_activeFilter == 'inactive' && site['is_active'] == true) return false;
      if (q.isEmpty) return true;
      final haystack = [
        site['code'],
        site['name'],
        site['city'],
        site['street'],
        site['phone'],
        site['mobile'],
        _typeLabel((site['site_type'] ?? site['type'] ?? '').toString()),
      ].whereType<Object>().map((e) => e.toString().toLowerCase()).join(' ');
      return haystack.contains(q);
    }).toList();
  }

  String _typeLabel(String type) {
    switch (type) {
      case 'warehouse':
        return 'مستودع';
      case 'branch':
        return 'فرع';
      case 'store':
        return 'متجر';
      case 'office':
        return 'مكتب';
      case 'delivery':
        return 'نقطة تسليم';
      case 'general':
        return 'عام';
      default:
        return type;
    }
  }

  IconData _typeIcon(String type) {
    switch (type) {
      case 'warehouse':
        return Icons.warehouse_outlined;
      case 'branch':
        return Icons.storefront_outlined;
      case 'store':
        return Icons.local_mall_outlined;
      case 'office':
        return Icons.business_center_outlined;
      case 'delivery':
        return Icons.local_shipping_outlined;
      default:
        return Icons.location_city;
    }
  }

  int _siteVersion(Map<String, dynamic> site) {
    final raw = site['version'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 1;
  }

  Future<void> _copyValue(String label, String value) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    AppToast.info(context, 'تم نسخ $label');
  }

  // ── حوار الإنشاء/التعديل ──────────────────────────────────────────────────

  Future<void> _showSiteDialog({Map<String, dynamic>? site}) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isEdit = site != null;
    final codeCtrl = TextEditingController(text: (site?['code'] ?? '').toString());
    final nameCtrl = TextEditingController(text: (site?['name'] ?? '').toString());
    final streetCtrl = TextEditingController(text: (site?['street'] ?? '').toString());
    final cityCtrl = TextEditingController(text: (site?['city'] ?? '').toString());
    final countryCtrl = TextEditingController(text: (site?['country'] ?? 'LB').toString());
    final phoneCtrl = TextEditingController(text: (site?['phone'] ?? '').toString());
    final mobileCtrl = TextEditingController(text: (site?['mobile'] ?? '').toString());
    final emailCtrl = TextEditingController(text: (site?['email'] ?? '').toString());
    final formKey = GlobalKey<FormState>();
    String selectedType =
        (site?['site_type'] ?? site?['type'] ?? 'branch').toString();
    if (!_siteTypes.contains(selectedType)) selectedType = 'general';
    bool saving = false;

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(isEdit ? 'تعديل الموقع' : 'إضافة موقع جديد'),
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
                          hintText: 'مثال: BR-001',
                          helperText: 'يُحوَّل تلقائياً إلى أحرف كبيرة ولا يتكرر',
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
                        hintText: 'مثال: الفرع الرئيسي',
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
                      items: _siteTypes
                          .map(
                            (type) => DropdownMenuItem(
                              value: type,
                              child: Text(_typeLabel(type)),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDialogState(() => selectedType = v);
                      },
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: streetCtrl,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'العنوان / الشارع',
                        border: OutlineInputBorder(),
                      ),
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
                      controller: countryCtrl,
                      textInputAction: TextInputAction.next,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'الدولة',
                        helperText: 'رمز الدولة بحرفين، مثل LB',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) {
                        final value = (v ?? '').trim().toUpperCase();
                        if (value.isEmpty) return null;
                        if (!RegExp(r'^[A-Z]{2}$').hasMatch(value)) {
                          return 'رمز الدولة يجب أن يكون حرفين';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: phoneCtrl,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'الهاتف',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: mobileCtrl,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'الجوال',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: emailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'البريد الإلكتروني',
                        border: OutlineInputBorder(),
                      ),
                      validator: _validateEmail,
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
                label: isEdit ? 'حفظ' : 'إنشاء',
                variant: AppButtonVariant.success,
                loading: saving,
                compact: true,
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
      final data = <String, dynamic>{
        'name': nameCtrl.text.trim(),
        'site_type': selectedType,
        'street': streetCtrl.text.trim(),
        'city': cityCtrl.text.trim(),
        'country': countryCtrl.text.trim().toUpperCase(),
        'phone': phoneCtrl.text.trim(),
        'mobile': mobileCtrl.text.trim(),
        'email': emailCtrl.text.trim(),
      };
      if (isEdit) {
        data['version'] = _siteVersion(site);
        await _api.put('sites/${site['id']}', data: data);
      } else {
        data['code'] = codeCtrl.text.trim().toUpperCase();
        await _api.post('sites', data: data);
      }
      if (!mounted) return;
      AppToast.success(
        context,
        isEdit ? 'تم تحديث الموقع "${nameCtrl.text.trim()}"' : 'تم إنشاء الموقع "${nameCtrl.text.trim()}"',
      );
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
      codeCtrl.dispose();
      nameCtrl.dispose();
      streetCtrl.dispose();
      cityCtrl.dispose();
      countryCtrl.dispose();
      phoneCtrl.dispose();
      mobileCtrl.dispose();
      emailCtrl.dispose();
    }
  }

  String? _validateEmail(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return null;
    final ok = RegExp(r'^[\w.+-]+@[\w-]+\.[\w.-]+$').hasMatch(v);
    return ok ? null : 'صيغة البريد غير صحيحة';
  }

  // ── الإجراءات ─────────────────────────────────────────────────────────────

  Future<void> _toggleActive(Map<String, dynamic> site) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isActive = site['is_active'] == true;
    final isDefault =
        site['id']?.toString() == _defaultSiteId || site['is_default'] == true;
    final name = (site['name'] ?? '').toString();
    if (isActive && isDefault) {
      AppToast.warning(
        context,
        'لا يمكن إيقاف الموقع الافتراضي "$name" — عيّن موقعاً افتراضياً آخر أولاً.',
      );
      return;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: isActive ? 'إيقاف الموقع' : 'تفعيل الموقع',
      message: isActive
          ? 'سيتوقف استخدام الموقع "$name" في المستندات الجديدة، وتبقى حركاته السابقة '
              'ظاهرة في التقارير. المستخدمون المرتبطون به سيفقدون الوصول إليه.'
          : 'سيُعاد استخدام الموقع "$name" في المستندات الجديدة.',
      confirmLabel: isActive ? 'إيقاف' : 'تفعيل',
      icon: isActive ? Icons.block : Icons.check_circle_outline,
      danger: isActive,
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.put('sites/${site['id']}', data: {
        'name': site['name'] ?? '',
        'site_type': site['site_type'] ?? site['type'] ?? 'branch',
        'street': site['street'],
        'city': site['city'],
        'country': site['country'],
        'phone': site['phone'],
        'mobile': site['mobile'],
        'email': site['email'],
        'is_active': !isActive,
        'version': _siteVersion(site),
      });
      if (!mounted) return;
      AppToast.success(
        context,
        isActive ? 'تم إيقاف الموقع "$name"' : 'تم تفعيل الموقع "$name"',
      );
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showStatistics(Map<String, dynamic> site) async {
    final id = site['id'];
    final name = (site['name'] ?? '').toString();
    try {
      final response = await _api.get('sites/$id/statistics');
      if (!mounted) return;
      final dynamic payload = response['data'] ?? const {};
      final stats = (payload is Map && payload['statistics'] is Map)
          ? payload['statistics'] as Map
          : const {};
      final invoices =
          stats['invoices'] is Map ? stats['invoices'] as Map : const {};
      final purchases =
          stats['purchase_orders'] is Map ? stats['purchase_orders'] as Map : const {};
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('إحصائيات "$name"'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _StatRow(
                  label: 'إجمالي المعاملات',
                  value: '${stats['total_transactions'] ?? 0}',
                ),
                _StatRow(label: 'إجمالي المبلغ', value: _money(stats['total_amount'])),
                const Divider(),
                Text('الفواتير', style: AppTextStyles.titleSmallFor(ctx)),
                _StatRow(
                  label: 'عدد الفواتير',
                  value: '${invoices['total_invoices'] ?? 0}',
                ),
                _StatRow(label: 'إجمالي الفواتير', value: _money(invoices['total_amount'])),
                _StatRow(
                  label: 'متوسط الفاتورة',
                  value: _money(invoices['average_amount']),
                ),
                const Divider(),
                Text('أوامر الشراء', style: AppTextStyles.titleSmallFor(ctx)),
                _StatRow(
                  label: 'عدد الأوامر',
                  value: '${purchases['total_orders'] ?? 0}',
                ),
                _StatRow(
                  label: 'إجمالي الأوامر',
                  value: _money(purchases['total_amount']),
                ),
                const SizedBox(height: AppDimens.s2),
                Text(
                  'الإجماليات لا تشمل المستندات الملغاة.',
                  style: AppTextStyles.hintFor(ctx),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  String _money(dynamic value) => formatMoney(value ?? 0);

  Future<void> _deleteSite(Map<String, dynamic> site) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = (site['name'] ?? '').toString();
    final code = (site['code'] ?? '').toString();
    final isDefault =
        site['id']?.toString() == _defaultSiteId || site['is_default'] == true;
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف الموقع "$name"',
      message: isDefault
          ? 'هذا هو الموقع الافتراضي للنظام (الرمز: $code). حذفه يمنع التعبئة التلقائية '
              'للموقع في المستندات الجديدة حتى تعيّن موقعاً آخر. لا يمكن التراجع.'
          : 'سيتم حذف الموقع "$name" (الرمز: $code) حذفاً منطقياً ولن يظهر في القوائم. '
              'حركاته السابقة تبقى في التقارير.',
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.delete('sites/${site['id']}');
      if (!mounted) return;
      AppToast.success(context, 'تم حذف الموقع "$name"');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setAsDefault(Map<String, dynamic> site) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = (site['name'] ?? '').toString();
    if (site['id']?.toString() == _defaultSiteId || site['is_default'] == true) {
      AppToast.info(context, 'هذا الموقع معيّن كافتراضي بالفعل');
      return;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: 'تعيين الموقع الافتراضي',
      message: 'سيصبح "$name" الموقع الافتراضي للنظام، وتُعبّأ به كل المستندات الجديدة '
          'تلقائياً بدلاً من الموقع الافتراضي الحالي.',
      confirmLabel: 'تعيين كافتراضي',
      icon: Icons.star_outline,
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.post('sites/${site['id']}/default');
      if (!mounted) return;
      AppToast.success(context, 'تم تعيين "$name" كموقع افتراضي');
      await _loadData(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showRelatedReportHint(Map<String, dynamic> site) {
    final name = (site['name'] ?? '').toString();
    AppToast.info(
      context,
      'تقارير الموقع "$name": من شاشة التقارير اختر «حركة المخزون» أو «ميزان المراجعة» '
      'ثم صفِّ النتائج بالموقع.',
    );
  }

  // ── الواجهة ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canManage = _can(_permission);
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة المواقع'),
        centerTitle: true,
        actions: [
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
        tooltip: canManage ? 'موقع جديد' : _denyReason(_permission),
        onPressed: _showSiteDialog,
        child: const Icon(Icons.add_location_alt_outlined),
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
                hintText: 'بحث بالرمز أو الاسم أو المدينة…',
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
                selected: _activeFilter == null,
                onSelected: (_) => setState(() => _activeFilter = null),
              ),
              ChoiceChip(
                label: const Text('نشط'),
                selected: _activeFilter == 'active',
                onSelected: (_) => setState(() => _activeFilter = 'active'),
              ),
              ChoiceChip(
                label: const Text('موقوف'),
                selected: _activeFilter == 'inactive',
                onSelected: (_) => setState(() => _activeFilter = 'inactive'),
              ),
              DropdownButton<String?>(
                value: _typeFilter,
                underline: const SizedBox.shrink(),
                hint: const Text('كل الأنواع'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('كل الأنواع'),
                  ),
                  ..._siteTypes.map(
                    (type) => DropdownMenuItem<String?>(
                      value: type,
                      child: Text(_typeLabel(type)),
                    ),
                  ),
                ],
                onChanged: (value) {
                  setState(() => _typeFilter = value);
                  _loadData(showSpinner: false);
                },
              ),
              const SizedBox(width: AppDimens.s2),
              Text(
                'عرض ${_visibleSites.length} من ${_sites.length}',
                style: AppTextStyles.labelMediumFor(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const LoadingState();
    final sites = _visibleSites;
    if (sites.isEmpty) {
      final filtered = _query.trim().isNotEmpty ||
          _activeFilter != null ||
          _typeFilter != null;
      return EmptyState(
        icon: filtered ? Icons.search_off : Icons.location_city,
        title: filtered ? 'لا نتائج مطابقة' : 'لا توجد مواقع',
        message: filtered
            ? 'جرّب صياغة بحث أخرى أو أزل عوامل التصفية.'
            : 'أضف موقعاً لبدء تسجيل العمليات لكل فرع أو مستودع.',
        actionLabel: filtered ? 'إزالة التصفية' : null,
        onAction: filtered
            ? () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _activeFilter = null;
                  _typeFilter = null;
                });
                _loadData(showSpinner: false);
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
        itemCount: sites.length,
        itemBuilder: (context, index) => _buildSiteCard(context, sites[index]),
      ),
    );
  }

  Widget _buildSiteCard(BuildContext context, Map<String, dynamic> site) {
    final isDefault =
        site['id']?.toString() == _defaultSiteId || site['is_default'] == true;
    final isActive = site['is_active'] == true;
    final type = (site['site_type'] ?? site['type'] ?? 'branch').toString();
    final city = (site['city'] ?? '').toString().trim();
    final street = (site['street'] ?? '').toString().trim();
    final address = [street, city].where((e) => e.isNotEmpty).join(' - ');
    final accent = isDefault
        ? AppColors.successFor(context)
        : (isActive ? AppColors.secondaryFor(context) : AppColors.textMutedFor(context));
    final accentContainer = isDefault
        ? AppColors.successContainerFor(context)
        : (isActive
            ? AppColors.secondaryContainerFor(context)
            : AppColors.surfaceFor(context));
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3,
          vertical: AppDimens.s1,
        ),
        leading: CircleAvatar(
          backgroundColor: accentContainer,
          child: Icon(_typeIcon(type), color: accent, size: 20),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                (site['name'] ?? '').toString(),
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleMediumFor(context),
              ),
            ),
            if (isDefault) ...[
              const SizedBox(width: AppDimens.s2),
              _SiteBadge(
                label: 'افتراضي',
                color: AppColors.successFor(context),
                background: AppColors.successContainerFor(context),
                icon: Icons.star,
              ),
            ],
            if (!isActive) ...[
              const SizedBox(width: AppDimens.s2),
              _SiteBadge(
                label: 'موقوف',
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
              '${site['code'] ?? ''} · ${_typeLabel(type)}',
              style: AppTextStyles.labelMediumFor(context),
              overflow: TextOverflow.ellipsis,
            ),
            if (address.isNotEmpty)
              Text(
                address,
                style: AppTextStyles.hintFor(context),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          tooltip: 'إجراءات الموقع',
          onSelected: (value) {
            switch (value) {
              case 'edit':
                _showSiteDialog(site: site);
              case 'stats':
                _showStatistics(site);
              case 'default':
                _setAsDefault(site);
              case 'toggle':
                _toggleActive(site);
              case 'copy':
                _copyValue('رمز الموقع', (site['code'] ?? '').toString());
              case 'report':
                _showRelatedReportHint(site);
              case 'delete':
                _deleteSite(site);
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
              value: 'stats',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.insights_outlined, size: 18),
                title: Text('الإحصائيات'),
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
              enabled: !(isActive && isDefault),
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  isActive ? Icons.block : Icons.check_circle_outline,
                  size: 18,
                ),
                title: Text(isActive ? 'إيقاف الموقع' : 'تفعيل الموقع'),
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
        onTap: () => _showSiteDialog(site: site),
      ),
    );
  }
}

class _SiteBadge extends StatelessWidget {
  const _SiteBadge({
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

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value});

  final String label;
  final String value;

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
              style: AppTextStyles.moneyCellFor(context).copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
