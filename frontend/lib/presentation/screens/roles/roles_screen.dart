import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../services/api_client.dart';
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

/// إدارة الأدوار والصلاحيات: تجميع الصلاحيات بحسب الفئة، اختيار سريع،
/// نسخ دور، وتأكيدات قبل الحذف — بلا نصوص تُوحي بالنجاح عند الفشل.
class RolesScreen extends StatefulWidget {
  const RolesScreen({super.key});

  @override
  State<RolesScreen> createState() => _RolesScreenState();
}

class _RolesScreenState extends State<RolesScreen> {
  static const String _permission = 'settings.manage_users';

  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Map<String, dynamic>> _roles = [];
  List<Map<String, dynamic>> _permissions = [];
  bool _isLoading = true;
  String? _error;
  String _query = '';

  /// حاجز منع الإرسال المزدوج وتعديل متزامن.
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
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

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final rolesResponse = await _api.get('roles', queryParameters: {'limit': 100});
      final permsResponse = await _api.get('permissions', queryParameters: {'limit': 500});
      if (!mounted) return;
      final dynamic rawRoles = rolesResponse['items'];
      final dynamic rawPerms = permsResponse['items'];
      setState(() {
        _roles = (rawRoles is List ? rawRoles : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _permissions = (rawPerms is List ? rawPerms : const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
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

  List<Map<String, dynamic>> get _visibleRoles {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _roles;
    return _roles.where((role) {
      final haystack = [
        role['name'],
        role['display_name'],
        role['description'],
      ].whereType<Object>().map((e) => e.toString().toLowerCase()).join(' ');
      return haystack.contains(q);
    }).toList();
  }

  List<Map<String, dynamic>> _permissionsOf(Map<String, dynamic> role) {
    final dynamic raw = role['permissions'] ?? role['permission_ids'];
    if (raw is! List) return const [];
    final ids = raw.map((e) {
      if (e is Map) return e['id']?.toString();
      return e?.toString();
    }).whereType<String>().toSet();
    return _permissions.where((p) => ids.contains(p['id']?.toString())).toList();
  }

  /// تجميع الصلاحيات بحسب الفئة مع عدّاد لكل مجموعة.
  Map<String, List<Map<String, dynamic>>> _groupedPermissions() {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final permission in _permissions) {
      final category = (permission['category'] ?? 'عام').toString();
      groups.putIfAbsent(category, () => []).add(permission);
    }
    final keys = groups.keys.toList()..sort();
    return {for (final key in keys) key: groups[key]!};
  }

  String _categoryLabel(String category) {
    const labels = {
      'sales': 'المبيعات',
      'purchases': 'المشتريات',
      'inventory': 'المخزون',
      'accounting': 'المحاسبة',
      'reports': 'التقارير',
      'settings': 'الإعدادات',
      'hr': 'الموارد البشرية',
      'pos': 'نقاط البيع',
      'general': 'عام',
    };
    return labels[category.toLowerCase()] ?? category;
  }

  String _permissionLabel(Map<String, dynamic> permission) {
    final display = (permission['display_name'] ?? permission['description'] ?? '')
        .toString()
        .trim();
    if (display.isNotEmpty) return display;
    return (permission['name'] ?? '').toString();
  }

  // ── الإجراءات ──────────────────────────────────────────────────────────────

  Future<void> _showRoleDialog({Map<String, dynamic>? role, bool duplicate = false}) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final isEdit = role != null && !duplicate;
    final nameCtrl = TextEditingController(
      text: duplicate ? '' : (role?['name'] ?? '').toString(),
    );
    final displayNameCtrl = TextEditingController(
      text: (role?['display_name'] ?? '').toString(),
    );
    final descCtrl = TextEditingController(
      text: (role?['description'] ?? '').toString(),
    );
    final formKey = GlobalKey<FormState>();
    bool isAdmin = role?['is_admin'] == true;
    Set<String> selectedPermIds = duplicate || isEdit
        ? _permissionsOf(role!).map((p) => p['id'].toString()).toSet()
        : <String>{};
    bool saving = false;

    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final groups = _groupedPermissions();
            final width = MediaQuery.sizeOf(dialogContext).width;
            final panelWidth = width >= 900 ? 520.0 : (width * 0.86).clamp(300.0, 520.0);
            return AlertDialog(
              title: Text(
                isEdit
                    ? 'تعديل الدور'
                    : (duplicate ? 'نسخة من دور "${role?['display_name'] ?? role?['name']}"' : 'دور جديد'),
              ),
              content: SizedBox(
                width: panelWidth,
                child: SingleChildScrollView(
                  child: Form(
                    key: formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextFormField(
                          controller: nameCtrl,
                          enabled: !isEdit,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: 'الاسم البرمجي (بالإنجليزية)',
                            helperText: isEdit
                                ? 'لا يمكن تغيير الاسم البرمجي بعد الإنشاء'
                                : 'مثال: sales_manager — بدون مسافات',
                            border: const OutlineInputBorder(),
                          ),
                          validator: (v) {
                            if (isEdit) return null;
                            final value = (v ?? '').trim();
                            if (value.isEmpty) return 'الاسم البرمجي مطلوب';
                            if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(value)) {
                              return 'حروف إنجليزية صغيرة وأرقام وشرطة سفلية فقط';
                            }
                            if (_roles.any((r) => r['name'] == value)) {
                              return 'هذا الاسم مستخدم بالفعل';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: AppDimens.s3),
                        TextFormField(
                          controller: displayNameCtrl,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: 'الاسم المعروض (بالعربية)',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) =>
                              (v ?? '').trim().isEmpty ? 'الاسم المعروض مطلوب' : null,
                        ),
                        const SizedBox(height: AppDimens.s3),
                        TextFormField(
                          controller: descCtrl,
                          textInputAction: TextInputAction.done,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: 'الوصف (اختياري)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: AppDimens.s2),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('دور إداري كامل'),
                          subtitle: Text(
                            'يمنح كل الصلاحيات الحالية والمستقبلية',
                            style: AppTextStyles.hintFor(dialogContext),
                          ),
                          value: isAdmin,
                          activeThumbColor: AppColors.warningFor(dialogContext),
                          onChanged: (value) => setDialogState(() => isAdmin = value),
                        ),
                        const Divider(),
                        Row(
                          children: [
                            Text(
                              'الصلاحيات',
                              style: AppTextStyles.labelLargeFor(dialogContext),
                            ),
                            const SizedBox(width: AppDimens.s2),
                            Text(
                              '${selectedPermIds.length} من ${_permissions.length}',
                              style: AppTextStyles.hintFor(dialogContext),
                            ),
                            const Spacer(),
                            TextButton(
                              onPressed: isAdmin
                                  ? null
                                  : () => setDialogState(() {
                                        if (selectedPermIds.length == _permissions.length) {
                                          selectedPermIds = <String>{};
                                        } else {
                                          selectedPermIds = _permissions
                                              .map((p) => p['id'].toString())
                                              .toSet();
                                        }
                                      }),
                              child: Text(
                                selectedPermIds.length == _permissions.length
                                    ? 'إلغاء الكل'
                                    : 'تحديد الكل',
                              ),
                            ),
                          ],
                        ),
                        if (isAdmin)
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppDimens.s2),
                            child: Text(
                              'الدور الإداري يتجاوز الاختيار الفردي للصلاحيات.',
                              style: AppTextStyles.hintFor(dialogContext),
                            ),
                          ),
                        if (_permissions.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: AppDimens.s3),
                            child: Text(
                              'لا توجد صلاحيات مسجّلة في النظام.',
                              style: AppTextStyles.hintFor(dialogContext),
                            ),
                          )
                        else
                          // كل فئة داخل بطاقة قابلة للطي — لا صندوق ثابت الارتفاع.
                          ...groups.entries.map((entry) {
                            final perms = entry.value;
                            final selectedCount = perms
                                .where((p) => selectedPermIds.contains(p['id'].toString()))
                                .length;
                            return Theme(
                              data: Theme.of(dialogContext)
                                  .copyWith(dividerColor: Colors.transparent),
                              child: ExpansionTile(
                                tilePadding: EdgeInsets.zero,
                                childrenPadding: const EdgeInsetsDirectional.only(
                                  // متساويان ⇒ لا فرق بصرياً، لكن الاتجاهيّ
                                  // يمنع عودة الفيزيائي عند تعديل أحدهما لاحقاً.
                                  start: AppDimens.s2,
                                  end: AppDimens.s2,
                                  bottom: AppDimens.s1,
                                ),
                                title: Text(
                                  _categoryLabel(entry.key),
                                  style: AppTextStyles.titleSmallFor(dialogContext),
                                ),
                                subtitle: Text(
                                  '$selectedCount من ${perms.length}',
                                  style: AppTextStyles.hintFor(dialogContext),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Checkbox(
                                      value: selectedCount == perms.length,
                                      tristate: false,
                                      onChanged: isAdmin
                                          ? null
                                          : (checked) => setDialogState(() {
                                                final ids =
                                                    perms.map((p) => p['id'].toString());
                                                if (checked == true) {
                                                  selectedPermIds.addAll(ids);
                                                } else {
                                                  selectedPermIds.removeAll(ids);
                                                }
                                              }),
                                    ),
                                    const Icon(Icons.expand_more, size: 18),
                                  ],
                                ),
                                children: perms
                                    .map((permission) => CheckboxListTile(
                                          dense: true,
                                          contentPadding: EdgeInsets.zero,
                                          controlAffinity:
                                              ListTileControlAffinity.leading,
                                          value: selectedPermIds
                                              .contains(permission['id'].toString()),
                                          title: Text(
                                            _permissionLabel(permission),
                                            style:
                                                AppTextStyles.bodySmallFor(dialogContext),
                                          ),
                                          subtitle: Text(
                                            (permission['name'] ?? '').toString(),
                                            style: AppTextStyles.hintFor(dialogContext),
                                            textDirection: TextDirection.ltr,
                                          ),
                                          onChanged: isAdmin
                                              ? null
                                              : (checked) => setDialogState(() {
                                                    final id =
                                                        permission['id'].toString();
                                                    if (checked == true) {
                                                      selectedPermIds.add(id);
                                                    } else {
                                                      selectedPermIds.remove(id);
                                                    }
                                                  }),
                                        ))
                                    .toList(),
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext, false),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.buttonCancel,
                  ),
                  child: const Text('إلغاء'),
                ),
                AppButton(
                  label: 'حفظ',
                  variant: AppButtonVariant.success,
                  loading: saving,
                  compact: true,
                  onPressed: saving
                      ? null
                      : () async {
                          if (!(formKey.currentState?.validate() ?? false)) {
                            AppToast.warning(
                              dialogContext,
                              'يرجى تصحيح الحقول المطلوبة قبل الحفظ',
                            );
                            return;
                          }
                          if (!isAdmin && selectedPermIds.isEmpty) {
                            AppToast.warning(
                              dialogContext,
                              'اختر صلاحية واحدة على الأقل أو فعّل «دور إداري كامل»',
                            );
                            return;
                          }
                          setDialogState(() => saving = true);
                          final roleName = isEdit
                              ? (role['name'] ?? '').toString()
                              : nameCtrl.text.trim();
                          final ok = await _persistRole(
                            role: isEdit ? role : null,
                            name: roleName,
                            displayName: displayNameCtrl.text.trim(),
                            description: descCtrl.text.trim(),
                            isAdmin: isAdmin,
                            permissionIds: selectedPermIds.toList(),
                            dialogContext: dialogContext,
                          );
                          if (!dialogContext.mounted) return;
                          if (ok) {
                            Navigator.pop(dialogContext, true);
                          } else {
                            setDialogState(() => saving = false);
                          }
                        },
                ),
              ],
            );
          },
        ),
      );
      if (result == true && mounted) {
        await _loadData();
      }
    } finally {
      nameCtrl.dispose();
      displayNameCtrl.dispose();
      descCtrl.dispose();
    }
  }

  /// ينفّذ PUT/POST للدور. يعيد `true` عند النجاح (مع إشعار)، و`false` عند الفشل.
  Future<bool> _persistRole({
    required Map<String, dynamic>? role,
    required String name,
    required String displayName,
    required String description,
    required bool isAdmin,
    required List<String> permissionIds,
    required BuildContext dialogContext,
  }) async {
    final isEdit = role != null;
    try {
      final body = <String, dynamic>{
        'display_name': displayName,
        'description': description,
        'is_admin': isAdmin,
        'permission_ids': permissionIds,
      };
      if (isEdit) {
        await _api.put('roles/${role['id']}', data: body);
      } else {
        body['name'] = name;
        await _api.post('roles', data: body);
      }
      if (!mounted) return false;
      AppToast.success(context, isEdit ? 'تم تحديث الدور "$displayName"' : 'تم إنشاء الدور "$displayName"');
      // أعِد تحميل صلاحيات المستخدم الحالي إن كان الدور يخصّه.
      try {
        await ApiClient().loadMyPermissions();
      } catch (_) {
        // تجاهل: تحديث الصلاحيات ليس حرجاً لإتمام العملية.
      }
      if (mounted) setState(() {});
      return true;
    } catch (e) {
      if (!mounted) return false;
      // إشعار الخطأ يُعرض على سياق الحوار إن كان ما زال حياً، وإلا على الشاشة.
      if (dialogContext.mounted) {
        AppToast.error(dialogContext, ErrorUtils.sanitize(e));
      } else {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
      return false;
    }
  }

  Future<void> _deleteRole(Map<String, dynamic> role) async {
    if (!_can(_permission)) {
      AppToast.warning(context, _denyReason(_permission));
      return;
    }
    if (_busy) return;
    final display = (role['display_name'] ?? role['name'] ?? '').toString();
    final permCount = _permissionsOf(role).length;
    final isAdmin = role['is_admin'] == true;
    if (isAdmin) {
      AppToast.warning(
        context,
        'الدور "$display" إداري كامل ولا يمكن حذفه من هنا. عطّله أو عدّل صلاحياته أولاً.',
      );
      return;
    }
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف الدور "$display"',
      message: 'سيُحذف الدور مع ارتباطه بـ $permCount صلاحية. '
          'المستخدمون الذين يحملون هذا الدور فقط سيفقدون الوصول إلى الشاشات المرتبطة به.',
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _api.delete('roles/${role['id']}');
      if (!mounted) return;
      AppToast.success(context, 'تم حذف الدور "$display"');
      await _loadData();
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
        title: const Text('الأدوار والصلاحيات'),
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
        tooltip: canManage ? 'دور جديد' : _denyReason(_permission),
        onPressed: () => _showRoleDialog(),
        child: const Icon(Icons.add_moderator_outlined),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppDimens.s3,
              AppDimens.s3,
              AppDimens.s3,
              AppDimens.s1,
            ),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: AppDimens.inputHeight,
                    child: TextField(
                      controller: _searchController,
                      focusNode: _searchFocus,
                      onChanged: (value) => setState(() => _query = value),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: 'بحث باسم الدور أو الوصف…',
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
                ),
                const SizedBox(width: AppDimens.s2),
                Text(
                  '${_visibleRoles.length} من ${_roles.length}',
                  style: AppTextStyles.labelMediumFor(context),
                ),
              ],
            ),
          ),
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

  Widget _buildBody(BuildContext context) {
    if (_isLoading) return const LoadingState();
    final roles = _visibleRoles;
    if (roles.isEmpty) {
      return EmptyState(
        icon: Icons.security,
        title: _query.trim().isEmpty ? 'لا توجد أدوار مسجلة' : 'لا نتائج مطابقة',
        message: _query.trim().isEmpty
            ? 'أنشئ دوراً لتجميع الصلاحيات وتوزيعها على المستخدمين.'
            : 'جرّب كلمة بحث أخرى.',
        actionLabel: _query.trim().isEmpty ? null : 'مسح البحث',
        onAction: _query.trim().isEmpty
            ? null
            : () {
                _searchController.clear();
                setState(() => _query = '');
              },
      );
    }
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(AppDimens.s3, AppDimens.s1, AppDimens.s3, AppDimens.s6),
        itemCount: roles.length,
        itemBuilder: (context, index) => _buildRoleCard(context, roles[index]),
      ),
    );
  }

  Widget _buildRoleCard(BuildContext context, Map<String, dynamic> role) {
    final isAdmin = role['is_admin'] == true;
    final perms = _permissionsOf(role);
    final accent = isAdmin ? AppColors.warningFor(context) : AppColors.secondaryFor(context);
    final accentContainer = isAdmin
        ? AppColors.warningContainerFor(context)
        : AppColors.secondaryContainerFor(context);
    final display = (role['display_name'] ?? role['name'] ?? '').toString();
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: accentContainer,
          child: Icon(
            isAdmin ? Icons.verified_user : Icons.security,
            color: accent,
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                display,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleMediumFor(context),
              ),
            ),
            if (isAdmin) ...[
              const SizedBox(width: AppDimens.s2),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: accentContainer,
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                  border: Border.all(color: accent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  'إداري',
                  style: AppTextStyles.chip.copyWith(color: accent, fontSize: 10),
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(
          '${role['name']} · ${isAdmin ? 'كل الصلاحيات' : '${perms.length} صلاحية'}',
          style: AppTextStyles.labelMediumFor(context),
        ),
        trailing: PopupMenuButton<String>(
          tooltip: 'إجراءات الدور',
          onSelected: (value) {
            switch (value) {
              case 'edit':
                _showRoleDialog(role: role);
              case 'duplicate':
                _showRoleDialog(role: role, duplicate: true);
              case 'copy_name':
                _copyToClipboard('اسم الدور', (role['name'] ?? '').toString());
              case 'delete':
                _deleteRole(role);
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
              value: 'duplicate',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.copy_all_outlined, size: 18),
                title: Text('نسخ الدور'),
              ),
            ),
            const PopupMenuItem(
              value: 'copy_name',
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.tag, size: 18),
                title: Text('نسخ الاسم البرمجي'),
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              enabled: !isAdmin,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.delete_outline, size: 18, color: AppColors.dangerFor(ctx)),
                title: Text('حذف', style: TextStyle(color: AppColors.dangerFor(ctx))),
              ),
            ),
          ],
        ),
        children: [
          if (isAdmin)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppDimens.s4,
                0,
                AppDimens.s4,
                AppDimens.s3,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'هذا الدور يملك كل الصلاحيات تلقائياً.',
                  style: AppTextStyles.bodySmallFor(context),
                ),
              ),
            )
          else if (perms.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppDimens.s4,
                0,
                AppDimens.s4,
                AppDimens.s3,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'لا توجد صلاحيات مرتبطة بهذا الدور.',
                  style: AppTextStyles.hintFor(context),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppDimens.s4,
                0,
                AppDimens.s4,
                AppDimens.s3,
              ),
              child: Wrap(
                spacing: AppDimens.s2,
                runSpacing: AppDimens.s1,
                children: perms
                    .map(
                      (permission) => Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.check_circle_outline,
                          size: 14,
                          color: AppColors.successFor(context),
                        ),
                        label: Text(
                          _permissionLabel(permission),
                          style: AppTextStyles.chip.copyWith(
                            color: AppColors.textMutedFor(context),
                          ),
                        ),
                        side: BorderSide(
                          color: AppColors.borderFor(context).withValues(alpha: 0.5),
                        ),
                        backgroundColor: AppColors.surfaceFor(context),
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _copyToClipboard(String label, String value) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    AppToast.info(context, 'تم نسخ $label');
  }
}
