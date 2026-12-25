import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../services/onboarding_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';

/// معالج الإعداد الأولي (First-Run Setup).
///
/// يظهر مرة واحدة في عمر التثبيت: حين لا يوجد أي مستخدم نشط. يجمع كل ما
/// يحتاجه النظام لينطلق من أول يوم — بيانات المنشأة، العملة الافتراضية،
/// وتسمية المستفيد — ثم بيانات المدير الأول.
///
/// شاشة مستقلة تماماً عن معالج البداية الذي يظهر بعد الدخول: هذا يعمل
/// **قبل** وجود أي حساب، وذاك يحسّن إعدادات منشأة قائمة.
///
/// كل المدخلات تبقى في الذاكرة أثناء التجهيز، فإن فشل التجهيز عاد
/// المستخدم إلى الشاشة بمدخلاته كما هي ولم يكتب شيئاً مرتين.
class FirstRunScreen extends StatefulWidget {
  const FirstRunScreen({super.key, this.initial});

  /// مدخلات سابقة تُعاد تعبئتها (بعد فشل التجهيز مثلاً) فلا يُكتب شيء مرتين.
  final FirstRunPayload? initial;

  @override
  State<FirstRunScreen> createState() => _FirstRunScreenState();
}

class _FirstRunScreenState extends State<FirstRunScreen> {
  static const int _lastStep = 2;

  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  final TextEditingController _companyCtrl = TextEditingController();
  final TextEditingController _beneficiaryCtrl = TextEditingController();
  final TextEditingController _addressCtrl = TextEditingController();
  final TextEditingController _cityCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _adminNameCtrl = TextEditingController();
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();

  int _step = 0;
  String _currency = 'USD';
  bool _obscure = true;
  bool _obscureConfirm = true;
  String? _error;

  /// يعيد تعبئة الحقول من مدخلات سابقة ثم يفتح خطوة المراجعة مباشرة.
  @override
  void initState() {
    super.initState();
    final FirstRunPayload? seed = widget.initial;
    if (seed == null) return;
    _companyCtrl.text = seed.companyName;
    _beneficiaryCtrl.text = seed.beneficiaryLabel;
    _addressCtrl.text = seed.address;
    _cityCtrl.text = seed.city;
    _phoneCtrl.text = seed.phone;
    _adminNameCtrl.text = seed.adminFullName;
    _usernameCtrl.text = seed.adminUsername;
    _passwordCtrl.text = seed.adminPassword;
    _confirmCtrl.text = seed.adminPassword;
    _currency = seed.baseCurrency;
    _step = _lastStep;
  }

  /// قائمة العملات — الدولار أولاً لأنه الافتراضي المقترح.
  static const List<Map<String, String>> _currencies = <Map<String, String>>[
    <String, String>{'code': 'USD', 'label': 'دولار أمريكي', 'symbol': r'$'},
    <String, String>{'code': 'EUR', 'label': 'يورو', 'symbol': '€'},
    <String, String>{'code': 'GBP', 'label': 'جنيه إسترليني', 'symbol': '£'},
    <String, String>{'code': 'LBP', 'label': 'ليرة لبنانية', 'symbol': 'ل.ل'},
    <String, String>{'code': 'SAR', 'label': 'ريال سعودي', 'symbol': 'ر.س'},
    <String, String>{'code': 'AED', 'label': 'درهم إماراتي', 'symbol': 'د.إ'},
    <String, String>{'code': 'TRY', 'label': 'ليرة تركية', 'symbol': '₺'},
    <String, String>{'code': 'JOD', 'label': 'دينار أردني', 'symbol': 'د.أ'},
  ];

  /// تسميات شائعة للمستفيد حسب طبيعة النشاط.
  static const List<String> _beneficiaryPresets = <String>[
    'عميل',
    'مستفيد',
    'مشترك',
    'طالب',
    'مريض',
    'مورد',
  ];

  @override
  void dispose() {
    _companyCtrl.dispose();
    _beneficiaryCtrl.dispose();
    _addressCtrl.dispose();
    _cityCtrl.dispose();
    _phoneCtrl.dispose();
    _adminNameCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  // ---------------------------------------------------------------------------
  // التنقّل
  // ---------------------------------------------------------------------------

  void _next() {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);

    if (_step == 0) {
      final String name = _companyCtrl.text.trim();
      if (name.isEmpty) {
        setState(() => _error = 'اكتب اسم المنشأة للمتابعة.');
        return;
      }
      setState(() => _step = 1);
      return;
    }

    if (_step == 1) {
      final String adminName = _adminNameCtrl.text.trim();
      final String username = _usernameCtrl.text.trim();
      final String password = _passwordCtrl.text;
      final String confirm = _confirmCtrl.text;

      if (adminName.isEmpty) {
        setState(() => _error = 'اكتب اسمك الكامل للمتابعة.');
        return;
      }
      if (username.length < 3) {
        setState(() => _error = 'اسم المستخدم يجب أن يكون ٣ أحرف على الأقل.');
        return;
      }
      if (RegExp(r'\s').hasMatch(username)) {
        setState(() => _error = 'اسم المستخدم لا يحتوي على فراغات.');
        return;
      }
      if (password.length < 10) {
        setState(() => _error = 'كلمة المرور يجب أن تكون ١٠ أحرف على الأقل.');
        return;
      }
      if (password != confirm) {
        setState(() => _error = 'كلمتا المرور غير متطابقتين.');
        return;
      }
      setState(() => _step = 2);
      return;
    }

    _submit();
  }

  void _back() {
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      if (_step > 0) _step -= 1;
    });
  }

  /// الخروج من المعالج إلى شاشة الدخول.
  ///
  /// نُبلغ `OnboardingService` أن هذا الجهاز لم يعد مهتماً بالمعالج كي
  /// لا يعيد توجيه المستخدم إليه بعد دخوله: التخطي هنا قرار صريح منه.
  Future<void> _goToLogin() async {
    FocusScope.of(context).unfocus();
    try {
      await OnboardingService.instance.skip();
    } catch (_) {
      // تعذّر حفظ الحالة المحلية لا يمنع الانتقال: شاشة الدخول تعمل بلا
      // أي اعتماد على هذه القيمة، وإبقاء المستخدم محبوساً أسوأ بكثير.
    }
    if (!mounted) return;
    context.go('/login');
  }

  /// إرسال التهيئة إلى الخادم ثم الانتقال إلى شاشة التجهيز.
  void _submit() {
    final FirstRunPayload payload = FirstRunPayload(
      companyName: _companyCtrl.text.trim(),
      beneficiaryLabel: _beneficiaryCtrl.text.trim(),
      baseCurrency: _currency,
      address: _addressCtrl.text.trim(),
      city: _cityCtrl.text.trim(),
      phone: _phoneCtrl.text.trim(),
      adminUsername: _usernameCtrl.text.trim(),
      adminFullName: _adminNameCtrl.text.trim(),
      adminPassword: _passwordCtrl.text,
    );

    // الشاشة التالية تنفّذ الطلب وتعرض المراحل الثلاث. إن فشلت عادت
    // إلينا ومدخلاتنا كما هي (لا نمسح أي حقل هنا).
    context.go('/first-run/processing', extra: payload);
  }

  // ---------------------------------------------------------------------------
  // البناء
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final bool compact = MediaQuery.sizeOf(context).height < 700;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _isDark ? const Color(0xFF0B1E2D) : AppColors.background,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: 24,
                vertical: compact ? 16 : 28,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _buildHeader(compact),
                      SizedBox(height: compact ? 18 : 26),
                      _buildStepIndicator(),
                      SizedBox(height: compact ? 16 : 22),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        child: KeyedSubtree(
                          key: ValueKey<int>(_step),
                          child: _buildCurrentStep(),
                        ),
                      ),
                      if (_error != null) ...<Widget>[
                        const SizedBox(height: 14),
                        _buildError(),
                      ],
                      SizedBox(height: compact ? 18 : 24),
                      _buildActions(),
                      const SizedBox(height: 10),
                      // مخرج دائم إلى شاشة الدخول.
                      //
                      // ضروري وليس تجميلاً: المعالج يظهر فقط حين يؤكّد
                      // الخادم أنه لا يوجد أي مستخدم، لكن قد يكون الفحص
                      // مخطئاً في حالات حدّية نادرة (تأخّر ظهور المستخدم
                      // بعد استعادة نسخة احتياطية مثلاً). وجود هذا الزر
                      // يضبط ضرر أي خطأ مماثل: ينتقل المستخدم للدخول
                      // بدل أن يبقى محبوساً أمام معالج لا يريده.
                      TextButton.icon(
                        onPressed: _goToLogin,
                        icon: const Icon(Icons.login_rounded, size: 17),
                        label: const Text('لدي حساب بالفعل — تسجيل الدخول'),
                        style: TextButton.styleFrom(
                          foregroundColor: _isDark
                              ? Colors.white.withValues(alpha: 0.86)
                              : AppColors.primary,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'يمكنك تعديل هذه البيانات لاحقاً من شاشة الإعدادات.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 11.5,
                          color: _mutedColor,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color get _mutedColor =>
      _isDark ? Colors.white.withValues(alpha: 0.72) : AppColors.textMuted;

  Color get _cardColor => _isDark ? const Color(0xFF13293B) : Colors.white;

  Widget _buildHeader(bool compact) {
    return Column(
      children: <Widget>[
        Container(
          width: 66,
          height: 66,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: _isDark ? 0.28 : 0.10),
            borderRadius: BorderRadius.circular(20),
          ),
          child: const Icon(
            Icons.rocket_launch_rounded,
            size: 32,
            color: AppColors.primary,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'أهلاً بك في YAseen ERP',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: compact ? 20 : 23,
            fontWeight: FontWeight.w700,
            color: _isDark ? Colors.white : AppColors.textStrong,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'بضع خطوات قصيرة ونظامك جاهز للعمل.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            color: _mutedColor,
            height: 1.6,
          ),
        ),
      ],
    );
  }

  Widget _buildStepIndicator() {
    const List<String> titles = <String>[
      'بيانات المنشأة',
      'حساب المدير',
      'المراجعة',
    ];

    return Row(
      children: <Widget>[
        for (int i = 0; i < titles.length; i++) ...<Widget>[
          Expanded(
            child: Column(
              children: <Widget>[
                Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: i <= _step
                        ? AppColors.primary
                        : (_isDark
                            ? Colors.white.withValues(alpha: 0.16)
                            : AppColors.primary.withValues(alpha: 0.14)),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  titles[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11.5,
                    fontWeight: i == _step ? FontWeight.w700 : FontWeight.w500,
                    color: i <= _step ? AppColors.primary : _mutedColor,
                  ),
                ),
              ],
            ),
          ),
          if (i != titles.length - 1) const SizedBox(width: 8),
        ],
      ],
    );
  }

  Widget _buildCurrentStep() {
    switch (_step) {
      case 0:
        return _buildCompanyStep();
      case 1:
        return _buildAdminStep();
      default:
        return _buildReviewStep();
    }
  }

  // ------------------------------ الخطوة ١ ------------------------------

  Widget _buildCompanyStep() {
    return _card(
      children: <Widget>[
        _field(
          controller: _companyCtrl,
          label: 'اسم المنشأة',
          hint: 'مثال: مؤسسة النور للتجارة',
          icon: Icons.business_rounded,
          required: true,
          textInputAction: TextInputAction.next,
          autofocus: true,
        ),
        const SizedBox(height: 14),
        _field(
          controller: _beneficiaryCtrl,
          label: 'ماذا تسمّي الطرف الآخر في تعاملاتك؟',
          hint: 'اختر تسمية أو اكتب تسميتك',
          icon: Icons.people_alt_rounded,
          helper: 'تظهر هذه التسمية في كل الشاشات والتقارير.',
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final String preset in _beneficiaryPresets)
              ChoiceChip(
                label: Text(preset),
                selected: _beneficiaryCtrl.text.trim() == preset,
                onSelected: (bool selected) {
                  setState(() {
                    _beneficiaryCtrl.text = selected ? preset : '';
                  });
                },
                labelStyle: const TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          'العملة الافتراضية',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: _isDark ? Colors.white : AppColors.textStrong,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'الدولار الأمريكي هو الافتراضي. يمكنك إضافة عملات أخرى وأسعار صرفها لاحقاً.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11.5,
            color: _mutedColor,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final Map<String, String> c in _currencies)
              ChoiceChip(
                label: Text('${c['label']} (${c['code']})'),
                selected: _currency == c['code'],
                onSelected: (bool selected) {
                  if (!selected) return;
                  setState(() => _currency = c['code']!);
                },
                labelStyle: const TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: <Widget>[
            Expanded(
              child: _field(
                controller: _cityCtrl,
                label: 'المدينة',
                icon: Icons.location_city_rounded,
                textInputAction: TextInputAction.next,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _field(
                controller: _phoneCtrl,
                label: 'الهاتف',
                icon: Icons.phone_rounded,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _field(
          controller: _addressCtrl,
          label: 'العنوان',
          icon: Icons.place_rounded,
          textInputAction: TextInputAction.done,
        ),
      ],
    );
  }

  // ------------------------------ الخطوة ٢ ------------------------------

  Widget _buildAdminStep() {
    return _card(
      children: <Widget>[
        Text(
          'هذا الحساب هو مدير النظام: يملك كل الصلاحيات، ويُنشئ بقية الحسابات.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12.5,
            color: _mutedColor,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 16),
        _field(
          controller: _adminNameCtrl,
          label: 'الاسم الكامل',
          hint: 'مثال: أحمد محمد',
          icon: Icons.person_rounded,
          required: true,
          textInputAction: TextInputAction.next,
          autofocus: true,
        ),
        const SizedBox(height: 14),
        _field(
          controller: _usernameCtrl,
          label: 'اسم المستخدم',
          hint: 'أحرف إنجليزية وأرقام بلا فراغات',
          icon: Icons.badge_rounded,
          required: true,
          textInputAction: TextInputAction.next,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.deny(RegExp(r'\s')),
          ],
        ),
        const SizedBox(height: 14),
        _field(
          controller: _passwordCtrl,
          label: 'كلمة المرور',
          helper: '١٠ أحرف على الأقل. احفظها في مكان آمن.',
          icon: Icons.lock_rounded,
          required: true,
          obscure: _obscure,
          textInputAction: TextInputAction.next,
          onToggleObscure: () => setState(() => _obscure = !_obscure),
        ),
        const SizedBox(height: 14),
        _field(
          controller: _confirmCtrl,
          label: 'تأكيد كلمة المرور',
          icon: Icons.lock_outline_rounded,
          required: true,
          obscure: _obscureConfirm,
          textInputAction: TextInputAction.done,
          onToggleObscure: () =>
              setState(() => _obscureConfirm = !_obscureConfirm),
          onSubmitted: (_) => _next(),
        ),
      ],
    );
  }

  // ------------------------------ الخطوة ٣ ------------------------------

  Widget _buildReviewStep() {
    final String currencyLabel = _currencies.firstWhere(
      (Map<String, String> c) => c['code'] == _currency,
      orElse: () => <String, String>{'code': 'USD', 'label': 'دولار أمريكي'},
    )['label']!;

    return _card(
      children: <Widget>[
        Text(
          'راجع البيانات قبل البدء. الإعداد يتم مرة واحدة، ويمكن تعديل البيانات لاحقاً من الإعدادات.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12.5,
            color: _mutedColor,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 16),
        _reviewRow('المنشأة', _companyCtrl.text.trim()),
        _reviewRow(
          'تسمية المستفيد',
          _beneficiaryCtrl.text.trim().isEmpty
              ? 'عميل (الافتراضي)'
              : _beneficiaryCtrl.text.trim(),
        ),
        _reviewRow('العملة الافتراضية', '$currencyLabel ($_currency)'),
        if (_cityCtrl.text.trim().isNotEmpty)
          _reviewRow('المدينة', _cityCtrl.text.trim()),
        if (_phoneCtrl.text.trim().isNotEmpty)
          _reviewRow('الهاتف', _phoneCtrl.text.trim()),
        const Divider(height: 26),
        _reviewRow('المدير', _adminNameCtrl.text.trim()),
        _reviewRow('اسم المستخدم', _usernameCtrl.text.trim()),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: _isDark ? 0.16 : 0.06),
            borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(Icons.info_outline_rounded,
                  size: 17, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'بعد الضغط على «ابدأ التجهيز» يُجهَّز ملف بيانات منشأتك وحساب المدير، ثم تُفتح لوحة التحكم.',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11.5,
                    color: _mutedColor,
                    height: 1.6,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _reviewRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 118,
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: _mutedColor,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: _isDark ? Colors.white : AppColors.textStrong,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // عناصر مشتركة
  // ---------------------------------------------------------------------------

  Widget _card({required List<Widget> children}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(
          color: _isDark
              ? Colors.white.withValues(alpha: 0.10)
              : AppColors.primary.withValues(alpha: 0.10),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    String? helper,
    bool required = false,
    bool obscure = false,
    TextInputType? keyboardType,
    TextInputAction? textInputAction,
    List<TextInputFormatter>? inputFormatters,
    VoidCallback? onToggleObscure,
    void Function(String)? onSubmitted,
    bool autofocus = false,
  }) {
    return TextFormField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      inputFormatters: inputFormatters,
      autofocus: autofocus,
      onFieldSubmitted: onSubmitted,
      textDirection: TextDirection.rtl,
      style: TextStyle(
        fontFamily: 'Cairo',
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        color: _isDark ? Colors.white : AppColors.textStrong,
      ),
      decoration: InputDecoration(
        labelText: required ? '$label *' : label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 2,
        labelStyle: const TextStyle(fontFamily: 'Cairo', fontSize: 13),
        hintStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12.5,
          color: _mutedColor.withValues(alpha: 0.75),
        ),
        helperStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 11,
          color: _mutedColor,
        ),
        prefixIcon: Icon(icon, size: 19),
        suffixIcon: onToggleObscure == null
            ? null
            : IconButton(
                onPressed: onToggleObscure,
                icon: Icon(
                  obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                  size: 19,
                ),
                tooltip: obscure ? 'إظهار كلمة المرور' : 'إخفاء كلمة المرور',
              ),
        filled: true,
        fillColor: _isDark
            ? Colors.white.withValues(alpha: 0.05)
            : const Color(0xFFF7FAFC),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: BorderSide(
            color: _isDark
                ? Colors.white.withValues(alpha: 0.16)
                : AppColors.inputBorder.withValues(alpha: 0.55),
          ),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
      validator: required
          ? (String? value) =>
              (value == null || value.trim().isEmpty) ? 'هذا الحقل مطلوب' : null
          : null,
    );
  }

  Widget _buildError() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: _isDark ? 0.20 : 0.08),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.error_outline_rounded,
              size: 18, color: AppColors.danger),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.danger,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActions() {
    final bool isLast = _step == _lastStep;

    return Row(
      children: <Widget>[
        if (_step > 0) ...<Widget>[
          OutlinedButton.icon(
            onPressed: _back,
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            label: const Text('السابق'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, AppDimens.inputHeight),
              foregroundColor: _isDark ? Colors.white : AppColors.primary,
              side: BorderSide(
                color: _isDark
                    ? Colors.white.withValues(alpha: 0.30)
                    : AppColors.primary.withValues(alpha: 0.40),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _next,
            icon: Icon(
              isLast ? Icons.rocket_launch_rounded : Icons.arrow_back_rounded,
              size: 19,
            ),
            label: Text(isLast ? 'ابدأ التجهيز' : 'التالي'),
            style: ElevatedButton.styleFrom(
              minimumSize: const Size(double.infinity, AppDimens.inputHeight),
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// بيانات المعالج التي تُنقل إلى شاشة التجهيز.
///
/// كائن مستقل (لا Map) حتى يبقى العقد واضحاً بين الشاشتين: أي تعديل في
/// حقول المعالج يظهر كخطأ ترجمة لا كخطأ وقت تشغيل على جهاز العميل.
class FirstRunPayload {
  const FirstRunPayload({
    required this.companyName,
    required this.beneficiaryLabel,
    required this.baseCurrency,
    required this.address,
    required this.city,
    required this.phone,
    required this.adminUsername,
    required this.adminFullName,
    required this.adminPassword,
  });

  final String companyName;
  final String beneficiaryLabel;
  final String baseCurrency;
  final String address;
  final String city;
  final String phone;
  final String adminUsername;
  final String adminFullName;
  final String adminPassword;
}
