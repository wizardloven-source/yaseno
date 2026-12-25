import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// شاشة إدارة المستخدمين: بحث فوري مُهيكل، تصفية بالحالة، تفعيل/تعطيل،
/// إعادة تعيين كلمة المرور، وكلها محكومة بصلاحية `settings.manage_users`.
class UsersListScreen extends StatefulWidget {
  const UsersListScreen({super.key});

  @override
  State<UsersListScreen> createState() => _UsersListScreenState();
}

class _UsersListScreenState extends State<UsersListScreen> {
  static const String _permission = 'settings.manage_users';

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Map<String, dynamic>> _users = [];
  int _total = 0;
  bool _isLoading = true;
  String? _error;

  /// نص البحث الحالي (يُرسل للخادم بعد توقّف الكتابة).
  String _query = '';

  /// `null` = الكل، `true` = النشطون، `false` = المعطّلون.
  bool? _activeFilter;

  Timer? _debounce;

  /// حاجز الطلبات: يمنع نتيجة قديمة من الكتابة فوق نتيجة أحدث.
  int _requestSeq = 0;

  /// حاجز منع الإرسال المزدوج لعمليات التعديل.
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadUsers();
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

  Future<void> _loadUsers({bool showSpinner = true}) async {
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
        'auth/users',
        queryParameters: {
          'limit': 500,
          'offset': 0,
          if (_query.trim().isNotEmpty) 'search': _query.trim(),
          if (_activeFilter != null) 'is_active': _activeFilter,
        },
      );
      if (!mounted || seq != _requestSeq) return;
      final dynamic raw = response['items'];
      final items = raw is List ? raw : const [];
      setState(() {
        _users = items.cast<Map<String, dynamic>>().toList();
        _total = (response['total'] as num?)?.toInt() ?? _users.length;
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
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      _loadUsers(showSpinner: false);
    });
  }

  void _applyStatusFilter(bool? value) {
    if (_activeFilter == value) return;
    setState(() => _activeFilter = value);
    _loadUsers(showSpinner: false);
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
    _loadUsers(showSpinner: false);
  }

  // ── عرض ────────────────────────────────────────────────────────────────────

  String _displayName(Map<String, dynamic> user) {
    final first = (user['first_name'] ?? '').toString().trim();
    final last = (user['last_name'] ?? '').toString().trim();
    final full = '$first $last'.trim();
    if (full.isNotEmpty) return full;
    return (user['username'] ?? '').toString();
  }

  String _roleLabel(Map<String, dynamic> user) {
    final display = (user['role_name'] ?? '').toString().trim();
    if (display.isNotEmpty) return display;
    switch ((user['role'] ?? '').toString()) {
      case 'admin':
        return 'مدير النظام';
      case 'manager':
        return 'مدير';
      case 'accountant':
        return 'محاسب';
      case 'user':
        return 'مستخدم';
      default:
        return (user['role'] ?? 'مستخدم').toString();
    }
  }

  Color _roleColor(BuildContext context, String? role) {
    switch (role) {
      case 'admin':
        return AppColors.dangerFor(context);
      case 'manager':
        return AppColors.warningFor(context);
      case 'accountant':
        return AppColors.secondaryFor(context);
      case 'user':
        return AppColors.successFor(context);
      default:
        return AppColors.textMutedFor(context);
    }
  }

  bool _isActive(Map<String, dynamic> user) => user['is_active'] != false;

  Future<void> _copyValue(String label, String value) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    AppToast.info(context, 'تم نسخ $label');
  }

  // ── الإجراءات ──────────────────────────────────────────────────────────────

  Future<void> _openCreate() async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    await context.push('/users/create');
    if (!mounted) return;
    _loadUsers(showSpinner: false);
  }

  Future<void> _openEdit(Map<String, dynamic> user) async {
    await context.push('/users/${user['id']}');
    if (!mounted) return;
    _loadUsers(showSpinner: false);
  }

  Future<void> _toggleActive(Map<String, dynamic> user) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isActive = _isActive(user);
    final name = _displayName(user);
    final confirmed = await AppDialog.confirm(
      context,
      title: isActive ? 'تعطيل المستخدم' : 'تفعيل المستخدم',
      message: isActive
          ? 'سيفقد "$name" القدرة على تسجيل الدخول فوراً، وتبقى بياناته وسجلاته كما هي.'
          : 'سيستعيد "$name" القدرة على تسجيل الدخول بالدور الحالي: ${_roleLabel(user)}.',
      confirmLabel: isActive ? 'تعطيل' : 'تفعيل',
      icon: isActive ? Icons.lock_outline : Icons.lock_open,
      danger: isActive,
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.put('auth/users/${user['id']}', data: {'is_active': !isActive});
      if (!mounted) return;
      AppToast.success(
        context,
        isActive ? 'تم تعطيل المستخدم "$name"' : 'تم تفعيل المستخدم "$name"',
      );
      await _loadUsers(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword(Map<String, dynamic> user) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = _displayName(user);
    final newPassword = await _askNewPassword(name);
    if (newPassword == null || newPassword.isEmpty) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await _api.put('auth/users/${user['id']}', data: {'password': newPassword});
      if (!mounted) return;
      AppToast.success(context, 'تم تعيين كلمة مرور جديدة للمستخدم "$name"');
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// حوار إدخال كلمة مرور جديدة مع تأكيدها. يعيد النص أو `null`.
  Future<String?> _askNewPassword(String name) async {
    final formKey = GlobalKey<FormState>();
    final passwordCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    bool obscure = true;
    try {
      return await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('إعادة تعيين كلمة المرور'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'سيتم تعيين كلمة مرور جديدة للمستخدم "$name" وإلغاء كلمة المرور الحالية.',
                      style: AppTextStyles.bodySmallFor(ctx),
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: passwordCtrl,
                      obscureText: obscure,
                      autofocus: true,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: 'كلمة المرور الجديدة',
                        helperText: '10 أحرف على الأقل',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: obscure ? 'إظهار' : 'إخفاء',
                          icon: Icon(
                            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                            size: 20,
                          ),
                          onPressed: () => setDialogState(() => obscure = !obscure),
                        ),
                      ),
                      validator: (v) {
                        final value = (v ?? '').trim();
                        if (value.isEmpty) return 'كلمة المرور مطلوبة';
                        if (value.length < 10) return 'كلمة المرور 10 أحرف على الأقل';
                        return null;
                      },
                    ),
                    const SizedBox(height: AppDimens.s3),
                    TextFormField(
                      controller: confirmCtrl,
                      obscureText: obscure,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'تأكيد كلمة المرور',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v ?? '') == passwordCtrl.text ? null : 'كلمتا المرور غير متطابقتين',
                      onFieldSubmitted: (_) {
                        if (formKey.currentState?.validate() ?? false) {
                          Navigator.pop(ctx, passwordCtrl.text);
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
                child: const Text('إلغاء'),
              ),
              TextButton(
                onPressed: () {
                  if (formKey.currentState?.validate() ?? false) {
                    Navigator.pop(ctx, passwordCtrl.text);
                  }
                },
                child: const Text('تعيين'),
              ),
            ],
          ),
        ),
      );
    } finally {
      passwordCtrl.dispose();
      confirmCtrl.dispose();
    }
  }

  Future<void> _deleteUser(Map<String, dynamic> user) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final name = _displayName(user);
    final role = _roleLabel(user);
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف المستخدم "$name"',
      message: 'سيتم حذف الحساب نهائياً. المستخدم بدور "$role" '
          'ولن يظهر في سجل الدخول بعد الحذف. إن أردت تعطيله مؤقتاً فاستخدم «تعطيل» بدلاً من الحذف.',
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.delete('auth/users/${user['id']}');
      if (!mounted) return;
      AppToast.success(context, 'تم حذف المستخدم "$name"');
      await _loadUsers(showSpinner: false);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── الواجهة ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canManage = _can(_permission);
    return Scaffold(
      appBar: AppBar(
        title: const Text('المستخدمون'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: canManage ? 'تحديث البيانات' : _denyReason(_permission),
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadUsers(),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: canManage ? 'مستخدم جديد' : _denyReason(_permission),
        onPressed: _openCreate,
        child: const Icon(Icons.person_add_alt_1),
      ),
      body: Column(
        children: [
          _buildToolbar(context),
          if (_error != null) _buildErrorBanner(context),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final shown = _users.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppDimens.s4, AppDimens.s3, AppDimens.s4, AppDimens.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: AppDimens.inputHeight,
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocus,
              onChanged: _onSearchChanged,
              onSubmitted: (_) => _loadUsers(showSpinner: false),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'بحث بالاسم أو اسم المستخدم أو البريد…',
                prefixIcon: const Icon(Icons.search, size: 20),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                ),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: _clearSearch,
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
                onSelected: (_) => _applyStatusFilter(null),
              ),
              ChoiceChip(
                label: const Text('نشط'),
                selected: _activeFilter == true,
                onSelected: (_) => _applyStatusFilter(true),
              ),
              ChoiceChip(
                label: const Text('معطّل'),
                selected: _activeFilter == false,
                onSelected: (_) => _applyStatusFilter(false),
              ),
              const SizedBox(width: AppDimens.s2),
              Text(
                'عرض $shown من $_total',
                style: AppTextStyles.labelMediumFor(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(BuildContext context) {
    return MaterialBanner(
      content: Text(ErrorUtils.sanitize(_error)),
      leading: Icon(Icons.wifi_off, color: AppColors.warningFor(context)),
      actions: [
        TextButton(onPressed: () => _loadUsers(), child: const Text('إعادة المحاولة')),
      ],
      backgroundColor: AppColors.warningContainerFor(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const LoadingState();
    if (_users.isEmpty) {
      final hasQuery = _query.trim().isNotEmpty || _activeFilter != null;
      return EmptyState(
        icon: hasQuery ? Icons.search_off : Icons.group_outlined,
        title: hasQuery ? 'لا نتائج مطابقة' : 'لا يوجد مستخدمون',
        message: hasQuery
            ? 'جرّب صياغة بحث أخرى أو أزل تصفية الحالة.'
            : 'أضف أول مستخدم لبدء توزيع الأدوار والصلاحيات.',
        actionLabel: hasQuery ? 'إزالة التصفية' : null,
        onAction: hasQuery
            ? () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _activeFilter = null;
                });
                _loadUsers();
              }
            : null,
      );
    }
    return RefreshIndicator(
      onRefresh: () => _loadUsers(showSpinner: false),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(AppDimens.s4, AppDimens.s1, AppDimens.s4, AppDimens.s6),
        itemCount: _users.length,
        itemBuilder: (context, index) => _buildUserCard(context, _users[index]),
      ),
    );
  }

  Widget _buildUserCard(BuildContext context, Map<String, dynamic> user) {
    final isActive = _isActive(user);
    final role = (user['role'] ?? '').toString();
    final accent = _roleColor(context, role);
    final email = (user['email'] ?? '').toString().trim();
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: AppDimens.s3, vertical: AppDimens.s1),
        leading: CircleAvatar(
          backgroundColor: accent.withValues(alpha: 0.12),
          child: Icon(Icons.person, color: accent),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                _displayName(user),
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleMediumFor(context),
              ),
            ),
            const SizedBox(width: AppDimens.s2),
            _StatusBadge(isActive: isActive),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppDimens.s2,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('@${user['username'] ?? ''}', style: AppTextStyles.labelMediumFor(context)),
                Text('•', style: AppTextStyles.hintFor(context)),
                Text(_roleLabel(user), style: AppTextStyles.labelMediumFor(context).copyWith(color: accent)),
              ],
            ),
            if (email.isNotEmpty)
              Text(
                email,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.hintFor(context),
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.start,
              ),
          ],
        ),
        trailing: PopupMenuButton<String>(
          tooltip: 'إجراءات المستخدم',
          onSelected: (value) {
            switch (value) {
              case 'edit':
                _openEdit(user);
              case 'toggle':
                _toggleActive(user);
              case 'password':
                _resetPassword(user);
              case 'copy':
                _copyValue('معرّف المستخدم', (user['id'] ?? '').toString());
              case 'delete':
                _deleteUser(user);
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
              value: 'password',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.key_outlined, size: 18),
                title: Text('إعادة تعيين كلمة المرور'),
              ),
            ),
            PopupMenuItem(
              value: 'toggle',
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
                title: Text('نسخ المعرّف'),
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
        onTap: () => _openEdit(user),
      ),
    );
  }
}

/// شارة حالة صغيرة (نشط/معطّل) بألوان سياقية.
class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.isActive});

  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final color = isActive ? AppColors.successFor(context) : AppColors.textMutedFor(context);
    final background = isActive
        ? AppColors.successContainerFor(context)
        : AppColors.surfaceFor(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        isActive ? 'نشط' : 'معطّل',
        style: AppTextStyles.chip.copyWith(color: color),
      ),
    );
  }
}
