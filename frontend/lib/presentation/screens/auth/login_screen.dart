// الخطوة الثانية من الدخول: كلمة المرور.
//
// هذا الملف كان سابقاً «كل شاشة الدخول»، وكانت شاشة واحدة بحقلَي اسم مستخدم
// وكلمة مرور. الآن صار الخطوة الثانية بعد اختيار المستخدم في
// `user_picker_screen.dart`، ولذلك صنفان من الدخول:
//
//   1. دخول بعد الاختيار: يُمرَّر اسم المستخدم والاسم المعروض والدور عبر
//      مُعاملات المسار، فيُخفى حقل الاسم وتُعرض بطاقة صاحب الحساب بدلَه.
//   2. دخول يدوي: يُفتح من «الدخول بكتابة اسم المستخدم» أو من شاشة الاختيار
//      عند فشل جلب القائمة، فيبقى حقل الاسم ظاهراً كما كان.
//
// سبب الإبقاء على المسار اليدوي: مستخدم جديد لم يدخل هذا الجهاز قط، أو جهاز
// نُظِّف cache فيه، أو خادم يعمل وواجهته تتعذّر عليه لحظياً. حجبُ الباب هنا
// يجعل التطبيق غير قابل للاستخدام بدل أن يكون أبطأ خطوة واحدة.

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../services/api_client.dart';
import '../../../services/user_directory_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/app_version.dart';
import '../../../utils/error_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_widgets.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    this.username,
    this.fullName,
    this.roleName,
  });

  /// اسم المستخدم المختار في الخطوة الأولى. `null` يعني «الدخول اليدوي».
  final String? username;

  /// الاسم المعروض للبطاقة (اختياري؛ يُستَنتج من اسم المستخدم إن غاب).
  final String? fullName;

  /// الدور المعروض كشريحة صغيرة (اختياري).
  final String? roleName;

  /// هل هذه شاشة «الدخول اليدوي» (بلا مستخدم مختار)؟
  bool get isManualEntry => (username ?? '').trim().isEmpty;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();

  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _rememberMe = false;

  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeIn,
    );
    _animationController.forward();

    // في دخول الاختيار: اسم المستخدم معروف مسبقاً، فنملأه ولا نعرض حقلَه.
    if (!widget.isManualEntry) {
      _usernameController.text = widget.username!.trim();
    }

    // تحقق من وجود جلسة سابقة
    _checkExistingSession();
  }

  @override
  void dispose() {
    _animationController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _checkExistingSession() async {
    final apiClient = ApiClient();
    await apiClient.init();

    if (apiClient.isAuthenticated && mounted) {
      final user = await apiClient.getCurrentUser();
      if (user != null && mounted) {
        // قبل الانتقال للرئيسية: الصلاحيات تحدّد أي أزرار تظهر.
        // الفشل لا يمنع الدخول -- canPerform يبقي كل شيء ظاهراً.
        await apiClient.loadMyPermissions();
        if (!mounted) return;
        context.read<AuthProvider>().setUser(user);
        context.go('/');
      }
    }
  }

  Future<void> _login() async {
    // حرس ضد الضغط المزدوج: كان الضغط على Enter أثناء الطلب يُرسل طلبين،
    // فيصل الثاني بعد الأول وقد صار الرمز مُستخدَماً.
    if (_isLoading) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      final username = _usernameController.text.trim();
      final result = await ApiClient().login(
        username,
        _passwordController.text,
        rememberMe: _rememberMe,
      );

      if (mounted) {
        // الصلاحيات تحدّد أي أزرار تظهر في التطبيق كله.
        // الفشل لا يمنع الدخول -- canPerform يبقي كل شيء ظاهراً.
        await ApiClient().loadMyPermissions();
        if (!mounted) return;
        context.read<AuthProvider>().setUser(result['user']);

        // نُبقي اسم المستخدم في الذاكرة المحلية ليكون عالقاً في الأعلى
        // في المرة القادمة على هذا الجهاز.
        await UserDirectoryService.instance.rememberLastPickedUsername(username);

        if (!mounted) return;

        AppToast.success(
          context,
          (result['message'] ?? 'تم تسجيل الدخول بنجاح').toString(),
          details: 'جارٍ فتح لوحة القيادة...',
        );

        context.go('/');
      }
    } catch (e) {
      if (mounted) {
        final message = ErrorUtils.sanitize(e);
        AppToast.error(
          context,
          message,
          details: _failureHint(message),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// تلميح ثانوي مختلف حسب سبب الفشل، بدل نص ثابت في كل الحالات.
  String? _failureHint(String message) {
    if (message.contains('معطل') || message.contains('موقوف')) {
      return 'هذا الحساب معطّل. راجع مدير النظام لإعادة تفعيله.';
    }
    if (message.contains('صلاحية الجلسة')) {
      return null;
    }
    if (message.contains('الاتصال') || message.contains('تعذّر')) {
      return 'تحقّق من أن البرنامج يعمل ثم أعد المحاولة.';
    }
    return 'تأكد من كلمة المرور ثم أعد المحاولة.';
  }

  void _backToPicker() {
    context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          color: AppColors.scaffoldFor(context),
          // ظل خفيف جدًا (brand pattern) دون تدرّج مبالغ فيه (§61، §110، §132)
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
              child: FadeTransition(
                opacity: _fadeAnimation,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildBrand(context),
                        const SizedBox(height: AppDimens.s6),
                        AppCard(
                          padding: const EdgeInsets.all(AppDimens.s4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                widget.isManualEntry
                                    ? 'تسجيل الدخول'
                                    : 'أدخل كلمة المرور',
                                style: AppTextStyles.headlineSmallFor(context)
                                    .copyWith(fontWeight: FontWeight.w700),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: AppDimens.s4),
                              if (!widget.isManualEntry) ...[
                                _buildIdentityCard(context),
                                const SizedBox(height: AppDimens.s4),
                              ] else ...[
                                TextFormField(
                                  controller: _usernameController,
                                  autofocus: true,
                                  decoration: InputDecoration(
                                    labelText: 'اسم المستخدم',
                                    hintText: 'أدخل اسم المستخدم',
                                    prefixIcon:
                                        const Icon(Icons.person_outline),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(
                                          AppDimens.radiusInput),
                                    ),
                                  ),
                                  textInputAction: TextInputAction.next,
                                  validator: (value) {
                                    if (value == null || value.trim().isEmpty) {
                                      return 'الرجاء إدخال اسم المستخدم';
                                    }
                                    if (value.trim().length < 3) {
                                      return 'اسم المستخدم يجب أن يكون 3 أحرف على الأقل';
                                    }
                                    return null;
                                  },
                                  onFieldSubmitted: (_) =>
                                      _passwordFocus.requestFocus(),
                                ),
                                const SizedBox(height: AppDimens.s4),
                              ],
                              TextFormField(
                                controller: _passwordController,
                                focusNode: _passwordFocus,
                                obscureText: _obscurePassword,
                                autofocus: !widget.isManualEntry,
                                decoration: InputDecoration(
                                  labelText: 'كلمة المرور',
                                  hintText: 'أدخل كلمة المرور',
                                  prefixIcon: const Icon(Icons.lock_outline),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppDimens.radiusInput),
                                  ),
                                  suffixIcon: IconButton(
                                    tooltip: _obscurePassword
                                        ? 'إظهار كلمة المرور'
                                        : 'إخفاء كلمة المرور',
                                    icon: Icon(
                                      _obscurePassword
                                          ? Icons.visibility_off
                                          : Icons.visibility,
                                    ),
                                    onPressed: () {
                                      setState(() => _obscurePassword =
                                          !_obscurePassword);
                                    },
                                  ),
                                ),
                                textInputAction: TextInputAction.done,
                                // لا نفرض طولاً أدنى عند الدخول.
                                //
                                // كان هنا شرط «10 أحرف على الأقل»، وهو شرط
                                // يخصّ **إنشاء** كلمة المرور لا التحقّق منها.
                                // عند الدخول لا نعرف كلمة المرور الصحيحة، فلا
                                // يصحّ أن نرفض ما قد يكون صحيحاً؛ ومن يعرف
                                // كلمته القصيرة القديمة كان يُحبَس في الشاشة
                                // برسالة تخصّه بلا ذنب. الخادم هو من يقرّر
                                // قبولها أو رفضها، والواجهة تكتفي بأن تمنع
                                // الإرسال الفارغ.
                                validator: (value) {
                                  if (value == null || value.isEmpty) {
                                    return 'الرجاء إدخال كلمة المرور';
                                  }
                                  return null;
                                },
                                onFieldSubmitted: (_) => _login(),
                              ),
                              const SizedBox(height: AppDimens.s4),
                              Row(
                                children: [
                                  Checkbox(
                                    value: _rememberMe,
                                    onChanged: (value) {
                                      setState(
                                          () => _rememberMe = value ?? false);
                                    },
                                  ),
                                  const Text('تذكرني'),
                                  const Spacer(),
                                  TextButton(
                                    onPressed: _showForgotPasswordDialog,
                                    child: const Text('نسيت كلمة المرور؟'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: AppDimens.s4),
                              AppButton(
                                label: 'تسجيل الدخول',
                                onPressed: _isLoading ? null : _login,
                                loading: _isLoading,
                                expanded: true,
                                variant: AppButtonVariant.primary,
                              ),
                              if (!widget.isManualEntry) ...[
                                const SizedBox(height: AppDimens.s3),
                                TextButton.icon(
                                  onPressed: _isLoading ? null : _backToPicker,
                                  icon: const Icon(
                                      Icons.switch_account_outlined,
                                      size: 18),
                                  label: const Text('تغيير المستخدم'),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: AppDimens.s4),
                        Text(
                          AppVersion.label,
                          style: AppTextStyles.bodySmallFor(context).copyWith(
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
        ),
      ),
    );
  }

  Widget _buildBrand(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        // Logo — علامة هادئة بدل رموز حرفية (§61)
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

  /// بطاقة صاحب الحساب المختار: تُغني عن حقل اسم المستخدم وتُثبّت الهوية.
  Widget _buildIdentityCard(BuildContext context) {
    final primary = AppColors.primaryFor(context);
    final display =
        (widget.fullName ?? '').trim().isEmpty ? widget.username! : widget.fullName!;
    final initials = PickableUser(
      id: '',
      username: widget.username!,
      fullName: display,
      roleName: widget.roleName ?? '',
    ).initials;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.s3,
        vertical: AppDimens.s3,
      ),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: primary.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: Text(
              initials,
              style: AppTextStyles.titleMedium.copyWith(
                color: primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.titleSmallFor(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textFor(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.username!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ],
            ),
          ),
          if ((widget.roleName ?? '').trim().isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.s2,
                vertical: 3,
              ),
              decoration: BoxDecoration(
                color: AppColors.secondaryContainerFor(context),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Text(
                widget.roleName!,
                style: AppTextStyles.labelSmall.copyWith(
                  color: AppColors.textFor(context),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _showForgotPasswordDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('استرداد كلمة المرور'),
        content:
            const Text('يرجى التواصل مع المسؤول لإعادة تعيين كلمة المرور.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );
  }
}
