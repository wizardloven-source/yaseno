import 'package:flutter/material.dart';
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
import '../../widgets/loading_state.dart';

/// نموذج إنشاء/تعديل مستخدم: تحقق من البريد، تأكيد كلمة المرور،
/// أدوار من الـAPI بدل القائمة الثابتة، وكل الإجراءات محكومة بالصلاحية.
class UserFormScreen extends StatefulWidget {
  final String? userId;

  const UserFormScreen({super.key, this.userId});

  @override
  State<UserFormScreen> createState() => _UserFormScreenState();
}

class _UserFormScreenState extends State<UserFormScreen> {
  static const String _permission = 'settings.manage_users';
  static const List<Map<String, String>> _fallbackRoles = [
    {'name': 'user', 'display_name': 'مستخدم'},
    {'name': 'accountant', 'display_name': 'محاسب'},
    {'name': 'manager', 'display_name': 'مدير'},
    {'name': 'admin', 'display_name': 'مدير النظام'},
  ];

  final _formKey = GlobalKey<FormState>();
  final _api = ApiService();

  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();

  final _usernameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _firstNameFocus = FocusNode();
  final _lastNameFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _confirmPasswordFocus = FocusNode();

  List<Map<String, String>> _roles = _fallbackRoles;
  String _role = 'user';
  bool _isActive = true;
  bool _isSaving = false;
  bool _isLoadingEdit = false;
  bool _obscurePassword = true;
  String? _loadError;

  /// آخر حالة محفوظة — لكشف التغييرات غير المحفوظة عند محاولة الخروج.
  String _initialSnapshot = '';

  bool get _isEdit => widget.userId != null;

  @override
  void initState() {
    super.initState();
    if (_isEdit) {
      _loadUser();
    } else {
      _loadRoles();
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    _usernameFocus.dispose();
    _emailFocus.dispose();
    _firstNameFocus.dispose();
    _lastNameFocus.dispose();
    _passwordFocus.dispose();
    _confirmPasswordFocus.dispose();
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

  Future<void> _loadRoles() async {
    try {
      final response = await _api.get('roles', queryParameters: {'limit': 100});
      final dynamic raw = response['items'];
      final items = raw is List ? raw : const [];
      final parsed = <Map<String, String>>[];
      for (final item in items) {
        if (item is! Map) continue;
        final name = (item['name'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        parsed.add({
          'name': name,
          'display_name': (item['display_name'] ?? name).toString(),
        });
      }
      if (!mounted) return;
      if (parsed.isNotEmpty) setState(() => _roles = parsed);
    } catch (_) {
      // فشل جلب الأدوار غير حاسم — نبقى على القائمة الاحتياطية.
    }
  }

  Future<void> _loadUser() async {
    setState(() {
      _isLoadingEdit = true;
      _loadError = null;
    });
    try {
      final response = await _api.get('auth/users/${widget.userId}');
      final data = response['data'] is Map
          ? Map<String, dynamic>.from(response['data'] as Map)
          : response;
      if (!mounted) return;
      setState(() {
        _usernameController.text = (data['username'] ?? '').toString();
        _emailController.text = (data['email'] ?? '').toString();
        _firstNameController.text = (data['first_name'] ?? '').toString();
        _lastNameController.text = (data['last_name'] ?? '').toString();
        _role = (data['role'] ?? data['role_name'] ?? 'user').toString();
        _isActive = data['is_active'] != false;
      });
      _snapshot();
      await _loadRoles();
      if (!mounted) return;
      // إن كان دور المستخدم غير موجود في القائمة، أضفه حتى لا يفشل العرض.
      if (!_roles.any((r) => r['name'] == _role)) {
        setState(() {
          _roles = [
            ..._roles,
            {'name': _role, 'display_name': (data['role_name'] ?? _role).toString()},
          ];
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _isLoadingEdit = false);
    }
  }

  // ── حالة النموذج ───────────────────────────────────────────────────────────

  String _snapshotNow() => [
        _usernameController.text,
        _emailController.text,
        _firstNameController.text,
        _lastNameController.text,
        _role,
        _isActive ? '1' : '0',
        _passwordController.text,
        _confirmPasswordController.text,
      ].join('\u0001');

  void _snapshot() => _initialSnapshot = _snapshotNow();

  bool get _isDirty =>
      _initialSnapshot.isNotEmpty && _snapshotNow() != _initialSnapshot;

  String? _validateEmail(String? value) {
    final email = (value ?? '').trim();
    if (email.isEmpty) return 'البريد الإلكتروني مطلوب';
    final pattern = RegExp(r'^[\w.+-]+@[\w-]+\.[\w.-]+$');
    if (!pattern.hasMatch(email)) return 'صيغة البريد الإلكتروني غير صحيحة';
    return null;
  }

  String? _validatePassword(String? value) {
    final password = value ?? '';
    if (!_isEdit && password.isEmpty) return 'كلمة المرور مطلوبة';
    if (password.isNotEmpty && password.length < 10) {
      return 'كلمة المرور يجب ألا تقل عن 10 أحرف';
    }
    return null;
  }

  // ── الحفظ ──────────────────────────────────────────────────────────────────

  Future<void> _save() async {
    if (_isSaving) return;
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      AppToast.warning(context, 'يرجى تصحيح الحقول المُعلَّمة بالأحمر قبل الحفظ');
      return;
    }
    setState(() => _isSaving = true);
    try {
      final body = <String, dynamic>{
        'username': _usernameController.text.trim(),
        'email': _emailController.text.trim(),
        'first_name': _firstNameController.text.trim(),
        'last_name': _lastNameController.text.trim(),
        'role': _role,
        'is_active': _isActive,
      };
      if (_passwordController.text.isNotEmpty) {
        body['password'] = _passwordController.text;
      }
      final passwordChanged = _passwordController.text.isNotEmpty;
      if (_isEdit) {
        await _api.put('auth/users/${widget.userId}', data: body);
      } else {
        await _api.post('auth/users', data: body);
      }
      if (!mounted) return;
      _snapshot();
      final name = _usernameController.text.trim();
      final message = _isEdit
          ? 'تم تحديث بيانات المستخدم "$name"${passwordChanged ? ' وكلمة مروره' : ''}'
          : 'تم إنشاء المستخدم "$name" بنجاح';
      AppToast.success(context, message);
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDiscard() async {
    if (!_isDirty) {
      Navigator.pop(context);
      return;
    }
    final discard = await AppDialog.confirm(
      context,
      title: 'تجاهل التغييرات؟',
      message: 'لديك تعديلات لم تُحفظ على هذا المستخدم. الخروج الآن سيفقدها.',
      confirmLabel: 'تجاهل',
      cancelLabel: 'متابعة التعديل',
      danger: true,
      icon: Icons.warning_amber_outlined,
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  // ── الواجهة ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canManage = _can(_permission);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isEdit ? 'تعديل المستخدم' : 'مستخدم جديد'),
          leading: IconButton(
            tooltip: 'رجوع',
            icon: const Icon(Icons.arrow_back),
            onPressed: _confirmDiscard,
          ),
        ),
        body: _isLoadingEdit
            ? const LoadingState(skeleton: false)
            : _buildForm(context, canManage),
      ),
    );
  }

  Widget _buildForm(BuildContext context, bool canManage) {
    return Padding(
      padding: const EdgeInsets.all(AppDimens.s3),
      child: Form(
        key: _formKey,
        child: ListView(
          children: [
            if (!canManage) ...[
              _DenyNotice(message: _denyReason(_permission)),
              const SizedBox(height: AppDimens.s3),
            ],
            if (_loadError != null) ...[
              _ErrorNotice(message: _loadError!, onRetry: _loadUser),
              const SizedBox(height: AppDimens.s3),
            ],
            TextFormField(
              controller: _usernameController,
              focusNode: _usernameFocus,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              decoration: const InputDecoration(
                labelText: 'اسم المستخدم',
                helperText: 'يُستخدم لتسجيل الدخول — بدون مسافات',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                final value = (v ?? '').trim();
                if (value.isEmpty) return 'مطلوب';
                if (value.contains(' ')) return 'لا يُسمح بالمسافات';
                if (value.length < 3) return '3 أحرف على الأقل';
                return null;
              },
              onFieldSubmitted: (_) => _emailFocus.requestFocus(),
            ),
            const SizedBox(height: AppDimens.s3),
            TextFormField(
              controller: _emailController,
              focusNode: _emailFocus,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.email],
              decoration: const InputDecoration(
                labelText: 'البريد الإلكتروني',
                border: OutlineInputBorder(),
              ),
              validator: _validateEmail,
              onFieldSubmitted: (_) => _firstNameFocus.requestFocus(),
            ),
            const SizedBox(height: AppDimens.s3),
            LayoutBuilder(
              builder: (context, constraints) {
                final stack = constraints.maxWidth < 420;
                final first = TextFormField(
                  controller: _firstNameController,
                  focusNode: _firstNameFocus,
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'الاسم الأول',
                    border: OutlineInputBorder(),
                  ),
                  onFieldSubmitted: (_) => _lastNameFocus.requestFocus(),
                );
                final last = TextFormField(
                  controller: _lastNameController,
                  focusNode: _lastNameFocus,
                  textInputAction: TextInputAction.next,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'اسم العائلة',
                    border: OutlineInputBorder(),
                  ),
                  onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                );
                if (stack) {
                  return Column(
                    children: [
                      first,
                      const SizedBox(height: AppDimens.s3),
                      last,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: first),
                    const SizedBox(width: AppDimens.s3),
                    Expanded(child: last),
                  ],
                );
              },
            ),
            const SizedBox(height: AppDimens.s3),
            DropdownButtonFormField<String>(
              initialValue: _role,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'الدور',
                border: OutlineInputBorder(),
              ),
              items: _roles
                  .map((r) => DropdownMenuItem<String>(
                        value: r['name'],
                        child: Text(r['display_name'] ?? r['name']!),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v == null) return;
                setState(() => _role = v);
              },
            ),
            const SizedBox(height: AppDimens.s3),
            SwitchListTile(
              title: const Text('نشط'),
              subtitle: Text(
                _isActive
                    ? 'يستطيع تسجيل الدخول حالياً'
                    : 'الحساب معطّل ولن يستطيع تسجيل الدخول',
                style: AppTextStyles.hintFor(context),
              ),
              value: _isActive,
              activeThumbColor: AppColors.successFor(context),
              contentPadding: EdgeInsets.zero,
              onChanged: (v) => setState(() => _isActive = v),
            ),
            const SizedBox(height: AppDimens.s3),
            TextFormField(
              controller: _passwordController,
              focusNode: _passwordFocus,
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.newPassword],
              decoration: InputDecoration(
                labelText: _isEdit
                    ? 'كلمة المرور (اتركها فارغة لعدم التغيير)'
                    : 'كلمة المرور',
                helperText: '10 أحرف على الأقل',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _obscurePassword ? 'إظهار' : 'إخفاء',
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              validator: _validatePassword,
              onFieldSubmitted: (_) => _confirmPasswordFocus.requestFocus(),
            ),
            const SizedBox(height: AppDimens.s3),
            TextFormField(
              controller: _confirmPasswordController,
              focusNode: _confirmPasswordFocus,
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'تأكيد كلمة المرور',
                helperText: _isEdit ? 'مطلوب فقط عند تغيير كلمة المرور' : null,
                border: const OutlineInputBorder(),
              ),
              validator: (v) {
                if (_passwordController.text.isEmpty) return null;
                if ((v ?? '').isEmpty) return 'تأكيد كلمة المرور مطلوب';
                if (v != _passwordController.text) {
                  return 'كلمتا المرور غير متطابقتين';
                }
                return null;
              },
              onFieldSubmitted: (_) => _save(),
            ),
            const SizedBox(height: AppDimens.s4),
            AppButton(
              label: _isEdit ? 'تحديث' : 'إنشاء',
              icon: Icons.save,
              variant: AppButtonVariant.success,
              loading: _isSaving,
              expanded: true,
              onPressed: _isSaving ? null : _save,
            ),
            const SizedBox(height: AppDimens.s2),
            Text(
              _isEdit
                  ? 'يُسجَّل اسمك كمُنفّذ للتعديل في سجل التدقيق.'
                  : 'سيُسجَّل المستخدم الجديد بدور "${_roleLabel(_role)}".',
              textAlign: TextAlign.center,
              style: AppTextStyles.hintFor(context),
            ),
          ],
        ),
      ),
    );
  }

  String _roleLabel(String name) {
    for (final role in _roles) {
      if (role['name'] == name) return role['display_name'] ?? name;
    }
    return name;
  }
}

class _DenyNotice extends StatelessWidget {
  const _DenyNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.dangerContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.dangerFor(context).withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.lock_outline, size: 18, color: AppColors.dangerFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              message,
              style: AppTextStyles.bodySmallFor(context)
                  .copyWith(color: AppColors.dangerFor(context)),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorNotice extends StatelessWidget {
  const _ErrorNotice({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.warningContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.warningFor(context).withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(message, style: AppTextStyles.bodySmallFor(context)),
          ),
          TextButton(onPressed: onRetry, child: const Text('إعادة المحاولة')),
        ],
      ),
    );
  }
}
