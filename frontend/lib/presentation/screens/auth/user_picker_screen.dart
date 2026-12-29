// الخطوة الأولى من الدخول: اختيار المستخدم.
//
// سبب وجودها: في الأنظمة المحاسبية المكتبية (مثل هذا النظام) يعمل على الجهاز
// أكثر من شخص، وإجبار الجميع على كتابة اسم المستخدم حرفياً في كل مرة يخلق
// أخطاء إدخال ويجعل الحساب النشط لغزاً. الاختيار من بطاقات يجعل «مَن يدخل الآن»
// واضحاً على الشاشة قبل كتابة أي حرف.
//
// ملاحظات تصميمية:
// - الصلاحيات لا تُعرض هنا إطلاقاً: هذه الشاشة عامة قبل المصادقة، والخادم لا
//   يرسل سوى الاسم والدور. أي شيء آخر سيكون تسريباً.
// - عند تعذّر الاتصال نعرض آخر قائمة معروفة من هذا الجهاز (ذاكرة محلية)، لأن
//   الشاشة يجب أن تبقى صالحة للاستخدام على شبكة مكتب منقطعة.
// - المسار اليدوي (كتابة اسم المستخدم) يظل متاحاً دائماً، فلا يُحبَس مستخدم
//   جديد أو جهاز بلا ذاكرة خارج التطبيق.

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/user_directory_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/app_version.dart';
import '../../widgets/app_widgets.dart';

class UserPickerScreen extends StatefulWidget {
  const UserPickerScreen({super.key});

  @override
  State<UserPickerScreen> createState() => _UserPickerScreenState();
}

class _UserPickerScreenState extends State<UserPickerScreen> {
  final _searchController = TextEditingController();

  List<PickableUser> _users = const [];
  bool _loading = true;
  bool _offlineCache = false;
  String? _error;
  String? _lastPickedId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    final service = UserDirectoryService.instance;
    final lastPicked = await service.lastPickedUserId();
    final remote = await service.fetchFromServer();

    List<PickableUser> users;
    bool offline = false;
    String? error;

    if (remote != null) {
      users = remote;
    } else {
      users = await service.loadCache();
      offline = true;
      if (users.isEmpty) {
        error = 'تعذّر الوصول إلى قائمة المستخدمين ولا توجد نسخة محفوظة على هذا الجهاز.';
      }
    }

    if (!mounted) return;
    setState(() {
      _users = users;
      _offlineCache = offline;
      _error = error;
      _lastPickedId = lastPicked;
      _loading = false;
    });
  }

  List<PickableUser> get _visibleUsers {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return _users;
    return _users
        .where((u) =>
            u.displayName.toLowerCase().contains(query) ||
            u.username.toLowerCase().contains(query) ||
            u.roleName.toLowerCase().contains(query))
        .toList(growable: false);
  }

  Future<void> _pick(PickableUser user) async {
    await UserDirectoryService.instance.rememberLastPicked(user.id);
    await UserDirectoryService.instance.rememberUser(user);
    if (!mounted) return;
    context.go(
      '/login/password'
      '?u=${Uri.encodeQueryComponent(user.username)}'
      '&n=${Uri.encodeQueryComponent(user.displayName)}'
      '&r=${Uri.encodeQueryComponent(user.roleName)}',
    );
  }

  void _manualEntry() {
    context.go('/login/password');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = AppColors.isDark(context);

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          color: AppColors.scaffoldFor(context),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              scheme.primary.withValues(alpha: isDark ? 0.10 : 0.06),
              AppColors.scaffoldFor(context),
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppDimens.s5),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildBrand(context),
                    const SizedBox(height: AppDimens.s6),
                    AppCard(
                      padding: const EdgeInsets.all(AppDimens.s5),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'اختر المستخدم',
                            style: AppTextStyles.headlineSmallFor(context).copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppDimens.s1),
                          Text(
                            'اضغط على اسمك للمتابعة إلى كلمة المرور',
                            style: AppTextStyles.bodyMediumFor(context).copyWith(
                              color: AppColors.textMutedFor(context),
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppDimens.s4),
                          if (_offlineCache && _error == null)
                            _buildOfflineNote(context),
                          _buildBody(context),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppDimens.s4),
                    TextButton.icon(
                      onPressed: _manualEntry,
                      icon: const Icon(Icons.keyboard_alt_outlined, size: 18),
                      label: const Text('الدخول بكتابة اسم المستخدم'),
                    ),
                    const SizedBox(height: AppDimens.s1),
                    Text(
                      AppVersion.label,
                      style: AppTextStyles.bodySmall.copyWith(
                        color: AppColors.textMutedFor(context),
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBrand(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Container(
          width: 84,
          height: 84,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.1),
            shape: BoxShape.circle,
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.25),
              width: 1.5,
            ),
          ),
          child: Icon(Icons.sync_alt, size: 44, color: scheme.primary),
        ),
        const SizedBox(height: AppDimens.s4),
        Text(
          'YAseen',
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: AppColors.textFor(context),
              ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          'ERP يفهم طريقة عمل شركتك',
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: AppColors.textMutedFor(context),
              ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildOfflineNote(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.s4),
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.s3,
        vertical: AppDimens.s2,
      ),
      decoration: BoxDecoration(
        color: AppColors.warningContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(
          color: AppColors.warningFor(context).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined,
              size: 18, color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              'لا يوجد اتصال الآن — تُعرض آخر قائمة محفوظة على هذا الجهاز.',
              style: AppTextStyles.bodySmall.copyWith(
                color: AppColors.textFor(context),
              ),
            ),
          ),
          TextButton(
            onPressed: _load,
            child: const Text('تحديث'),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppDimens.s7),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
      );
    }

    if (_error != null) {
      return _buildError(context);
    }

    if (_users.isEmpty) {
      return _buildEmpty(context);
    }

    final users = _visibleUsers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_users.length > 5) ...[
          TextField(
            controller: _searchController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'ابحث بالاسم أو الدور...',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _searchController.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                    ),
            ),
          ),
          const SizedBox(height: AppDimens.s3),
        ],
        if (users.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppDimens.s5),
            child: Text(
              'لا يوجد مستخدم مطابق لبحثك.',
              style: AppTextStyles.bodyMediumFor(context).copyWith(
                color: AppColors.textMutedFor(context),
              ),
              textAlign: TextAlign.center,
            ),
          )
        else
          Wrap(
            spacing: AppDimens.s3,
            runSpacing: AppDimens.s3,
            alignment: WrapAlignment.center,
            children: users
                .map((u) => _UserCard(
                      user: u,
                      isLastPicked: u.id == _lastPickedId,
                      onTap: () => _pick(u),
                    ))
                .toList(growable: false),
          ),
      ],
    );
  }

  Widget _buildError(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppDimens.s4),
        Icon(Icons.cloud_off_outlined,
            size: 40, color: AppColors.dangerFor(context)),
        const SizedBox(height: AppDimens.s3),
        Text(
          _error!,
          style: AppTextStyles.bodyMediumFor(context),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppDimens.s4),
        Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'إعادة المحاولة',
                icon: Icons.refresh,
                onPressed: _load,
                expanded: true,
              ),
            ),
            const SizedBox(width: AppDimens.s3),
            Expanded(
              child: AppButton(
                label: 'إدخال يدوي',
                variant: AppButtonVariant.cancel,
                onPressed: _manualEntry,
                expanded: true,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// حالة «لا مستخدمين»: ليست خطأً بل بداية حياة التثبيت.
  ///
  /// إن كانت القائمة وصلت من الخادم وفرغت فالنتيجة قاطعة: النظام لم يُعدّ
  /// بعد، فنعرض الإعداد الأولي مباشرة بدل مطالبة المستخدم بالاتصال بمدير
  /// غير موجود. وإن كنّا نقرأ من ذاكرة محلية (انقطاع اتصال) فالنقص قد يكون
  /// في البيانات لا في النظام، فنتيح الإعداد أيضاً لكن كخيار ثانوي.
  Widget _buildEmpty(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppDimens.s4),
        Icon(
          _offlineCache
              ? Icons.cloud_off_outlined
              : Icons.rocket_launch_outlined,
          size: 40,
          color: AppColors.textMutedFor(context),
        ),
        const SizedBox(height: AppDimens.s3),
        Text(
          _offlineCache
              ? 'لا توجد قائمة مستخدمين محفوظة على هذا الجهاز، وتعذّر الوصول إلى بقية النظام.'
              : 'لم يُعدّ هذا النظام بعد.\nبضع خطوات قصيرة ويمكنك البدء.',
          style: AppTextStyles.bodyMediumFor(context).copyWith(
            color: AppColors.textMutedFor(context),
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppDimens.s4),
        AppButton(
          label: 'إعداد النظام الآن',
          icon: Icons.rocket_launch_rounded,
          onPressed: _startSetup,
          expanded: true,
        ),
        const SizedBox(height: AppDimens.s3),
        AppButton(
          label: 'إعادة المحاولة',
          icon: Icons.refresh,
          variant: AppButtonVariant.cancel,
          onPressed: _load,
          expanded: true,
        ),
      ],
    );
  }

  /// الانتقال إلى معالج الإعداد الأولي.
  void _startSetup() {
    context.go('/first-run');
  }
}

/// بطاقة مستخدم واحدة: أحرف الاسم في دائرة، الاسم، والدور كشريحة صغيرة.
class _UserCard extends StatefulWidget {
  const _UserCard({
    required this.user,
    required this.isLastPicked,
    required this.onTap,
  });

  final PickableUser user;
  final bool isLastPicked;
  final VoidCallback onTap;

  @override
  State<_UserCard> createState() => _UserCardState();
}

class _UserCardState extends State<_UserCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final primary = AppColors.primaryFor(context);
    final isActive = _hovered;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 200,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s3,
              vertical: AppDimens.s4,
            ),
            decoration: BoxDecoration(
              color: isActive
                  ? primary.withValues(alpha: 0.07)
                  : AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusCard),
              border: Border.all(
                color: isActive ? primary : AppColors.borderFor(context),
                width: isActive ? 1.6 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: isActive ? 0.18 : 0.10),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        widget.user.initials,
                        style: AppTextStyles.titleMedium.copyWith(
                          color: primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (widget.isLastPicked)
                      Positioned(
                        bottom: -2,
                        left: -2,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceFor(context),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.check_circle,
                              size: 16, color: AppColors.successFor(context)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: AppDimens.s2),
                Text(
                  widget.user.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.titleSmallFor(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textFor(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.user.username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodySmall.copyWith(
                    color: AppColors.textMutedFor(context),
                  ),
                ),
                if (widget.user.roleName.isNotEmpty) ...[
                  const SizedBox(height: AppDimens.s2),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.s2,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.secondaryContainerFor(context),
                      borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                    ),
                    child: Text(
                      widget.user.roleName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelSmall.copyWith(
                        color: AppColors.textFor(context),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
