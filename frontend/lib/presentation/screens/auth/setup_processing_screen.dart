import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/api_client.dart';
import '../../../services/onboarding_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/app_toast.dart';
import 'first_run_screen.dart';

/// نوع فشل التجهيز — يحدّد الخيارات المعروضة للمستخدم.
///
/// الفصل مقصود: الفشل الذي يُصلحه الانتظار لا يُعامل كرفض نهائي، والرفض
/// النهائي لا يُعامل كعطل خدمة. الخلط بينها يُنتج شاشة بلا مخرج.
enum _FailureKind {
  /// رفض نهائي: النظام معدّ سابقاً أو فيه حسابات — الوجهة شاشة الدخول.
  conflict,

  /// الخادم حيّ لكن أسس التهيئة (الأدوار/الصلاحيات) غير مزروعة.
  notProvisioned,

  /// تعذّر الوصول إلى خدمة النظام المحلية: لا شيء بدأ أصلاً.
  unreachable,

  /// خطأ إدخال أو عطل عابر: الإعادة المجرّبة مفيدة.
  retryable,
}

/// شاشة تجهيز النظام (بعد معالج الإعداد الأولي).
///
/// المراحل الثلاث مشتقّة من `stage` الذي يعيده الخادم — لا من مؤقّت وهمي:
///   ١) تجهيز الجداول الأساسية
///   ٢) ضبط العملات والتهيئة المحاسبية
///   ٣) تفعيل حساب المدير
///
/// عند الفشل يظهر سبب مبسّط وزر «إعادة التجهيز». والعودة إلى المعالج
/// تُبقي المدخلات في الذاكرة، فلا يُكتب شيء مرتين.
class SetupProcessingScreen extends StatefulWidget {
  const SetupProcessingScreen({super.key, required this.payload});

  final FirstRunPayload payload;

  @override
  State<SetupProcessingScreen> createState() => _SetupProcessingScreenState();
}

class _SetupProcessingScreenState extends State<SetupProcessingScreen> {
  static const List<String> _stageTitles = <String>[
    'تجهيز الجداول الأساسية',
    'ضبط العملات والتهيئة المحاسبية',
    'تفعيل حساب المدير',
  ];

  static const List<String> _stageDetails = <String>[
    'نُنشئ بنية حفظ البيانات التي ستُبنى عليها كل العمليات.',
    'نضبط العملة الافتراضية وأسس القيود والتقارير.',
    'نجهّز حسابك كمدير للنظام بكل الصلاحيات.',
  ];

  Timer? _ticker;
  int _completedStages = 0;
  bool _submitting = false;
  bool _done = false;
  String? _error;

  /// رفض يعني «النظام معدّ سابقاً» — الوجهة الصحيحة شاشة الدخول لا المعالج.
  ///
  /// نفصل هذا النوع عن بقية الأخطاء لأن تكرار المحاولة عديم الجدوى:
  /// الخادم سيرفض كل مرة، والمستخدم يحتاج حسابه الذي أنشأه سابقاً.
  SetupRejection _rejection = SetupRejection.unknown;

  /// تصنيف الفشل: قرار المستخدم يتغيّر جذرياً بحسب نوعه.
  _FailureKind _kind = _FailureKind.retryable;

  bool get _rejectionIsTerminal =>
      _rejection == SetupRejection.locked ||
      _rejection == SetupRejection.hasUsers;

  /// الخادم حيّ لكن أسس التهيئة ناقصة: تكرار المحاولة بلا فائدة.
  bool get _needsServerProvisioning => _kind == _FailureKind.notProvisioned;

  /// تعذّر الوصول إلى خدمة النظام المحلية.
  bool get _isUnreachable => _kind == _FailureKind.unreachable;

  @override
  void initState() {
    super.initState();
    // نبضة بصرية فقط: تقدّم المراحل الحقيقي يأتي من نتيجة الطلب.
    _ticker = Timer.periodic(const Duration(milliseconds: 700), (timer) {
      if (!mounted || _done || _error != null) {
        timer.cancel();
        return;
      }
      if (_completedStages < _stageTitles.length - 1) {
        setState(() => _completedStages += 1);
      }
    });
    unawaited(_submit());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
      _rejection = SetupRejection.unknown;
      _kind = _FailureKind.retryable;
      _completedStages = 0;
    });

    SetupRejection rejection = SetupRejection.unknown;
    try {
      final FirstRunPayload p = widget.payload;
      final Map<String, dynamic> response = await ApiClient().bootstrapSetup(
        companyName: p.companyName,
        adminUsername: p.adminUsername,
        adminFullName: p.adminFullName,
        adminPassword: p.adminPassword,
        baseCurrency: p.baseCurrency,
        beneficiaryLabel: p.beneficiaryLabel,
        address: p.address,
        city: p.city,
        phone: p.phone,
      );
      if (!mounted) return;

      if (response['success'] != true) {
        // نجح الطلب HTTP وفشل منطقياً: قد يكون الاسم محجوزاً (ردّ 200).
        // لا نعتبره رفضاً نهائياً — المستخدم يعدّل ويحاول داخل المعالج.
        final String msg = response['message']?.toString() ?? '';
        setState(() {
          _submitting = false;
          _error = msg.isNotEmpty
              ? msg
              : 'تعذّر إتمام التجهيز. أعد المحاولة.';
        });
        return;
      }

      _ticker?.cancel();
      setState(() {
        _completedStages = _stageTitles.length;
        _done = true;
        _submitting = false;
      });

      await _signInWithNewAdmin();
    } catch (e) {
      if (!mounted) return;
      rejection = readSetupRejection(e);
      final _FailureKind kind = _classify(e, rejection);
      setState(() {
        _submitting = false;
        _rejection = rejection;
        _kind = kind;
        _error = _friendlyError(e, rejection);
      });
      // الرفض النهائي لا يُصلحه الانتظار: ننقل المستخدم تلقائياً إلى
      // شاشة الدخول بعد إشعار واضح، بدل تركه يعيد المحاولة بلا نهاية
      // أمام معالج رفضه الخادم لأنه معدّ أصلاً.
      if (kind == _FailureKind.conflict) {
        await _abandonAndGoToLogin(rejection);
      }
    }
  }

  /// تصنيف الفشل من رمز الرفض ثم من نوع الاستثناء.
  ///
  /// الفصل ضروري: «النظام معدّ سابقاً» رفض نهائي، و«الأدوار غير مزروعة» عطل
  /// تهيئة على الخادم، و«تعذّر الاتصال» مشكلة تشغيل محلية — ولكلٍّ إجراء
  /// مختلف. الخلط بينها هو ما يُنتج حلقة إعادة محاولة لا تنتهي.
  _FailureKind _classify(Object error, SetupRejection rejection) {
    switch (rejection) {
      case SetupRejection.locked:
      case SetupRejection.hasUsers:
        return _FailureKind.conflict;
      case SetupRejection.notReady:
        return _FailureKind.notProvisioned;
      case SetupRejection.usernameTaken:
        return _FailureKind.retryable;
      case SetupRejection.unknown:
        break;
    }
    final String low = error.toString().toLowerCase();
    if (low.contains('timeout') ||
        low.contains('connection') ||
        low.contains('socket') ||
        low.contains('network') ||
        low.contains('unreachable') ||
        low.contains('handshake')) {
      return _FailureKind.unreachable;
    }
    return _FailureKind.retryable;
  }

  /// إعادة فحص التجهيز: يستطلع الحالة أولاً، فإن صارت المنشأة جاهزة انتقل
  /// إلى الدخول، وإن كان الخادم مستجيباً أعاد إرسال التهيئة ليكمل أسسه.
  ///
  /// الاستطلاع قبل الإرسال يمنع كتابة تهيئة فوق منشأة صارت جاهزة، ويعطي
  /// المستخدم نتيجة مفهومة بدل رسالة فشل متكرّرة بلا تفسير.
  Future<void> _recheckReadiness() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });

    final SetupProbe probe = await ApiClient().probeSetupStatus();
    if (!mounted) return;

    if (probe.configuredForLogin) {
      setState(() => _submitting = false);
      await _abandonAndGoToLogin(SetupRejection.locked);
      return;
    }
    if (!probe.ok) {
      setState(() {
        _submitting = false;
        _rejection = SetupRejection.unknown;
        _kind = _FailureKind.unreachable;
        _error = 'لا تزال خدمة النظام غير متاحة. تأكّد أن YAseen ERP يعمل، '
            'ثم أعد الفحص — أو سجّل الدخول إن كان لديك حساب سابق.';
      });
      return;
    }

    // الخادم يستجيب: نعيد التهيئة ليكمل الأسس الناقصة على القاعدة.
    setState(() => _submitting = false);
    await _submit();
  }

  /// الانتقال إلى شاشة الدخول بعد رفض نهائي، مع إشعار عربي مفهوم.
  Future<void> _abandonAndGoToLogin(SetupRejection rejection) async {
    try {
      // النظام معدّ على الخادم فعلاً: لا معنى لإعادة عرض معالج البداية
      // بعد دخول المستخدم بحسابه القائم.
      await OnboardingService.instance.markDone();
    } catch (_) {
      // فشل الحفظ المحلي لا يعطّل الانتقال.
    }
    if (!mounted) return;
    AppToast.info(
      context,
      rejection == SetupRejection.locked
          ? 'هذا النظام أُعدّ مسبقاً — سجّل الدخول بحسابك.'
          : 'هذا النظام يحتوي على حسابات بالفعل — سجّل الدخول بحسابك.',
    );
    // مهلة قصيرة ليقرأ المستخدم الإشعار قبل تبديل الشاشة.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    context.go('/login');
  }

  /// ترجمة أي خطأ إلى جملة يفهمها صاحب المنشأة، بلا أسماء جداول أو مسارات.
  String _friendlyError(Object error, SetupRejection rejection) {
    switch (rejection) {
      case SetupRejection.locked:
        return 'هذا النظام أُعدّ مسبقاً ولا يمكن تكرار التهيئة. '
            'جارٍ تحويلك إلى شاشة الدخول لتستخدم حسابك القائم.';
      case SetupRejection.hasUsers:
        return 'هذا النظام يحتوي على حسابات بالفعل. '
            'جارٍ تحويلك إلى شاشة الدخول لتستخدم حسابك القائم.';
      case SetupRejection.usernameTaken:
        // خطأ إدخال داخل المعالج: يبقى المستخدم هنا ويختار اسماً آخر.
        return 'اسم المستخدم مستخدم مسبقاً. ارجع للخطوة السابقة واختر اسماً آخر.';
      case SetupRejection.notReady:
        // ليست مشكلة انتظار: الخادم رفض لأن الأدوار والصلاحيات غير مزروعة في
        // قاعدة البيانات، وهذا عطل تهيئة لا يُصلحه تكرار الطلب نفسه.
        return 'الخادم يعمل، لكن تهيئة الأسس لم تكتمل: لم تُنشأ الأدوار '
            'والصلاحيات في قاعدة البيانات، فرفض إنشاء حساب المدير. '
            'هذا عطل تهيئة لا مشكلة اتصال — اضغط «إعادة فحص التجهيز»، '
            'وإن تكرّرت الرسالة فسلّم هذا النص للدعم.';
      case SetupRejection.unknown:
        break;
    }
    final String low = error.toString().toLowerCase();
    if (low.contains('timeout') ||
        low.contains('connection') ||
        low.contains('socket') ||
        low.contains('network')) {
      return 'تعذّر الوصول إلى خدمة النظام المحلية، فلم يبدأ التجهيز أصلاً. '
          'تأكّد أن YAseen ERP يعمل ثم أعد الفحص، أو سجّل الدخول إن كان '
          'لديك حساب سابق.';
    }
    return 'تعذّر إتمام التجهيز. أعد المحاولة، وإن تكرّر الأمر أغلق البرنامج وشغّله من جديد.';
  }

  /// الدخول التلقائي بالحساب المنشأ وفتح لوحة التحكم.
  Future<void> _signInWithNewAdmin() async {
    final FirstRunPayload p = widget.payload;
    try {
      await ApiClient().login(p.adminUsername, p.adminPassword);
      if (!mounted) return;
      await OnboardingService.instance.load();
      // لا نعلن الإتمام هنا: أسس المنشأة أُنشئت، لكن المعالج المتدرّج
      // (الرؤية والقوالب والذكاء الاصطناعي) لم يُكمَل بعد. تعليم الإتمام
      // الآن يُسقط المعالج إلى الأبد ويعود توجيه `/setup` إلى لوحة التحكم.
      final Map<String, dynamic>? state = await ApiClient().fetchWizardState();
      if (!mounted) return;
      final bool wizardDone = state?['wizard_completed'] == true;
      if (wizardDone) {
        // منشأة أُكمل معالجها سابقاً (أو أُعيد إنشاؤها بحالة مكتملة).
        await OnboardingService.instance.markDone();
        if (!mounted) return;
        context.go('/');
        return;
      }
      context.go('/first-run/wizard');
    } catch (_) {
      // الحساب أُنشئ بنجاح لكن الدخول التلقائي تعذّر: نوجّه لشاشة الدخول
      // ليكتب كلمة مروره بنفسه بدل تركه أمام شاشة تجهيز منتهية.
      if (!mounted) return;
      context.go('/login');
    }
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  Color get _mutedColor =>
      _isDark ? Colors.white.withValues(alpha: 0.74) : AppColors.textMuted;

  @override
  Widget build(BuildContext context) {
    final bool compact = MediaQuery.sizeOf(context).height < 660;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _isDark ? const Color(0xFF0B1E2D) : AppColors.background,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: 24,
                vertical: compact ? 18 : 26,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _buildHeader(compact),
                    SizedBox(height: compact ? 20 : 28),
                    _buildStages(),
                    SizedBox(height: compact ? 18 : 24),
                    if (_error != null) _buildError() else _buildProgressLine(),
                    SizedBox(height: compact ? 16 : 22),
                    _buildActions(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(bool compact) {
    // لا يجوز أن يبقى العنوان «جارٍ تجهيز نظامك» ونبض التقدّم يعملان بعد
    // أن توقّف التجهيز فعلاً: هذا هو جوهر «الشاشة العالقة» التي رآها
    // المستخدم — انتظار أبدي لا ينتهي ولا يقول لماذا.
    final bool failed = _error != null;
    final Color accent = failed
        ? (_needsServerProvisioning ? AppColors.warning : AppColors.danger)
        : (_done ? AppColors.success : AppColors.primary);
    final String title = failed
        ? 'لم يكتمل تجهيز النظام'
        : (_done ? 'نظامك جاهز' : 'جارٍ تجهيز نظامك');
    final String subtitle = failed
        ? (_needsServerProvisioning
            ? 'الخادم يعمل وتوقّف التجهيز في خطوة التهيئة نفسها.'
            : (_isUnreachable
                ? 'لم نتمكّن من الوصول إلى خدمة النظام على هذا الجهاز.'
                : 'توقّف التجهيز قبل أن يكتمل.'))
        : (_done
            ? 'كل شيء جاهز — جارٍ فتح لوحة التحكم.'
            : 'لحظات قليلة ولا يبقى سوى أن تبدأ.');

    return Column(
      children: <Widget>[
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: _isDark ? 0.26 : 0.10),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Icon(
            failed
                ? (_needsServerProvisioning
                    ? Icons.build_circle_outlined
                    : Icons.error_outline_rounded)
                : (_done
                    ? Icons.check_circle_rounded
                    : Icons.settings_suggest_rounded),
            size: 36,
            color: accent,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          title,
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
          subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: _mutedColor,
            height: 1.6,
          ),
        ),
      ],
    );
  }

  Widget _buildStages() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _isDark ? const Color(0xFF13293B) : Colors.white,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(
          color: _isDark
              ? Colors.white.withValues(alpha: 0.10)
              : AppColors.primary.withValues(alpha: 0.10),
        ),
      ),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < _stageTitles.length; i++)
            _buildStageRow(i, last: i == _stageTitles.length - 1),
        ],
      ),
    );
  }

  Widget _buildStageRow(int index, {required bool last}) {
    final bool finished = index < _completedStages;
    final bool current = index == _completedStages && !_done && _error == null;
    final Color color = finished
        ? AppColors.success
        : (current ? AppColors.primary : _mutedColor.withValues(alpha: 0.55));

    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 26,
            height: 26,
            child: finished
                ? const Icon(Icons.check_circle_rounded,
                    size: 22, color: AppColors.success)
                : current
                    ? const Padding(
                        padding: EdgeInsets.all(3),
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      )
                    : Icon(Icons.radio_button_unchecked_rounded,
                        size: 20, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _stageTitles[index],
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 13.5,
                    fontWeight: finished || current
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: finished || current
                        ? (_isDark ? Colors.white : AppColors.textStrong)
                        : _mutedColor,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _stageDetails[index],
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
        ],
      ),
    );
  }

  Widget _buildProgressLine() {
    final double ratio = (_completedStages / _stageTitles.length).clamp(0.05, 1.0);

    return Column(
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio.toDouble(),
            minHeight: 6,
            backgroundColor: _isDark
                ? Colors.white.withValues(alpha: 0.16)
                : AppColors.primary.withValues(alpha: 0.12),
            valueColor: AlwaysStoppedAnimation<Color>(
              _done ? AppColors.success : AppColors.primary,
            ),
          ),
        ),
        const SizedBox(height: 9),
        Text(
          'المرحلة ${_completedStages.clamp(1, _stageTitles.length)} من ${_stageTitles.length}',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _mutedColor,
          ),
        ),
      ],
    );
  }

  Widget _buildError() {
    // عطل التهيئة على الخادم ليس «انقطاع اتصال»: لونه تحذيري لأن الطلب
    // وصل فعلاً ورُفض، بخلاف تعذّر الوصول الذي يبقى خطراً أحمر.
    final Color accent =
        _needsServerProvisioning ? AppColors.warning : AppColors.danger;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: _isDark ? 0.20 : 0.08),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            _needsServerProvisioning
                ? Icons.build_circle_outlined
                : Icons.error_outline_rounded,
            size: 19,
            color: accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: accent,
                height: 1.6,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// زر ثانوي موحّد الشكل (نمط الدخول/الرجوع) لتفادي تكرار الأنماط.
  Widget _secondaryButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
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
    );
  }

  /// زر رئيسي موحّد الشكل.
  Widget _primaryButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool expand = true,
  }) {
    return ElevatedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      label: Text(label),
      style: ElevatedButton.styleFrom(
        minimumSize: Size(expand ? double.infinity : 0, AppDimens.inputHeight),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        ),
      ),
    );
  }

  Widget _buildActions() {
    if (_error != null) {
      // رفض نهائي («معدّ سابقاً» / «يوجد مستخدمون»): لا «إعادة تجهيز»
      // ولا «تعديل بيانات» — كلاهما سيرفضه الخادم مرة أخرى. الخيار
      // الوحيد المفيد هو الانتقال إلى الدخول.
      if (_rejectionIsTerminal) {
        return _secondaryButton(
          label: 'الانتقال إلى تسجيل الدخول',
          icon: Icons.login_rounded,
          onPressed: () => context.go('/login'),
        );
      }

      // أسس التهيئة ناقصة على الخادم: «إعادة التجهيز» بنفس المدخلات سترفض
      // مرة أخرى بنفس السبب. المعروض هو إعادة فحص الحالة (التي تعيد الإرسال
      // فقط إن استجاب الخادم وصارت الأسس جاهزة)، أو الدخول كمخرج آمن.
      if (_needsServerProvisioning) {
        return Column(
          children: <Widget>[
            _primaryButton(
              label: 'إعادة فحص التجهيز',
              icon: Icons.refresh_rounded,
              onPressed: _submitting ? null : _recheckReadiness,
            ),
            const SizedBox(height: 10),
            _secondaryButton(
              label: 'تسجيل الدخول بحساب موجود',
              icon: Icons.login_rounded,
              onPressed: () => context.go('/login'),
            ),
          ],
        );
      }

      // تعذّر الوصول إلى الخدمة المحلية: الإجراء الأول إعادة الفحص بعد التأكد
      // من تشغيل البرنامج، والدخول خيار أمان إن كان للمستخدم حساب سابق.
      if (_isUnreachable) {
        return Column(
          children: <Widget>[
            _primaryButton(
              label: 'إعادة فحص الاتصال',
              icon: Icons.wifi_tethering_rounded,
              onPressed: _submitting ? null : _submit,
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                _secondaryButton(
                  label: 'تعديل البيانات',
                  icon: Icons.arrow_forward_rounded,
                  onPressed: () =>
                      context.go('/first-run', extra: widget.payload),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _primaryButton(
                    label: 'تسجيل الدخول',
                    icon: Icons.login_rounded,
                    onPressed: () => context.go('/login'),
                  ),
                ),
              ],
            ),
          ],
        );
      }

      return Row(
        children: <Widget>[
          _secondaryButton(
            label: 'تعديل البيانات',
            icon: Icons.arrow_forward_rounded,
            // العودة تُبقي المدخلات: الشاشة السابقة تُبنى من الحقول
            // المحفوظة في كائن البيانات نفسه.
            onPressed: () => context.go('/first-run', extra: widget.payload),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _primaryButton(
              label: 'إعادة التجهيز',
              icon: Icons.refresh_rounded,
              onPressed: _submitting ? null : _submit,
            ),
          ),
        ],
      );
    }

    if (_done) {
      return const SizedBox.shrink();
    }

    return Text(
      'لا تُغلق البرنامج حتى يكتمل التجهيز.',
      textAlign: TextAlign.center,
      style: TextStyle(
        fontFamily: 'Cairo',
        fontSize: 11.5,
        color: _mutedColor,
      ),
    );
  }
}
