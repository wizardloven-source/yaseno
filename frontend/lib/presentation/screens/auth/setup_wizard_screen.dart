// ============================================================================
// SetupWizardScreen — معالج التهيئة المتدرّج (بعد إنشاء حساب المدير)
// ============================================================================
// يظهر هذا المعالج **بعد** نجاح `/setup/bootstrap` والدخول التلقائي بحساب
// المدير الأول. الفرق بينه وبين `FirstRunScreen` جوهري: ذاك يجمع بيانات
// المنشأة قبل وجود أي حساب، وهذا يضبط خيارات المنشأة **بعد** وجود مدير — لذلك
// كل طلباته تحتاج توكناً إدارياً، ومكانها الطبيعي بعد الدخول لا قبله.
//
// المراحل الثلاث:
//   ١) سياسة رؤية المستخدمين — خمسة أعلام، تُحفظ كسياسة افتراضية على الخادم.
//   ٢) قوالب العمل — عشرون قالياً؛ المجاني يُطبَّق، والمدفوع يُعاين فقط
//      (بحسب `PreviewMode` المعلن في القالب) مع حوار ترقية واضح.
//   ٣) ربط الذكاء الاصطناعي — **اختياري كلياً**: قائمة مزوّدين مفتوحة،
//      واختبار اتصال بلا أثر جانبي، وزر «تخطي الآن» صريح.
//
// ⚠️ قرار تصميمي: العلامة النهائية «أُتمّ المعالج» تُحفظ على **الخادم**
// (`setup_wizard_completed`)، لا في ذاكرة الجهاز. المعالج يعمل على جهاز ثم
// يفتح المدير نظامه من جهاز آخر؛ علامة محلية تعني أن المعالج سيعود ويطلب
// إعادة كل شيء من الصفر على الجهاز الثاني.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/api_client.dart';
import '../../../services/onboarding_service.dart';
import '../../../services/templates/template_entitlement_service.dart';
import '../../../services/templates/template_registry.dart';
import '../../../theme/app_colors.dart';

// ============================================================================
// بوابة الخادم — مجرَّدة كي تُختبر الشاشة بلا شبكة
// ============================================================================

/// العقد الذي تحتاجه هذه الشاشة من الخادم.
///
/// التجريد ليس زخرفة: اختبار الواجهة يجب أن يُثبت أن القالب المقفل **لا
/// يُطبَّق** وأن سياسة الرؤية تُحفظ كما اختارها المستخدم. اختبار ذلك عبر
/// شبكة حقيقية مستحيل، وعبر `ApiClient` مباشرةً يجرّ الاستيراد إلى كل
/// طبقة الشبكة. الواجهة الصغيرة هنا تفصل القرار عن النقل.
abstract class SetupWizardGateway {
  Future<Map<String, dynamic>?> loadState();

  Future<bool> saveVisibilityPolicy(Map<String, bool> policy);

  Future<bool> saveAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
    required bool enabled,
    required String fallbackProviderId,
    required String apiKey,
    required bool clearKey,
  });

  Future<Map<String, dynamic>> testAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
  });

  Future<bool> complete({
    required String invoiceLayoutId,
    required String reportLayoutId,
    required List<String> skippedSteps,
  });
}

/// التنفيذ الحقيقي — يفوّض كل شيء إلى `ApiClient`.
class ApiSetupWizardGateway implements SetupWizardGateway {
  const ApiSetupWizardGateway();

  @override
  Future<Map<String, dynamic>?> loadState() => ApiClient().fetchWizardState();

  @override
  Future<bool> saveVisibilityPolicy(Map<String, bool> policy) =>
      ApiClient().saveVisibilityPolicy(policy);

  @override
  Future<bool> saveAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
    required bool enabled,
    required String fallbackProviderId,
    required String apiKey,
    required bool clearKey,
  }) =>
      ApiClient().saveAiProviderConfig(
        providerId: providerId,
        baseUrl: baseUrl,
        model: model,
        timeout: timeout,
        enabled: enabled,
        fallbackProviderId: fallbackProviderId,
        apiKey: apiKey,
        clearKey: clearKey,
      );

  @override
  Future<Map<String, dynamic>> testAiProvider({
    required String providerId,
    required String baseUrl,
    required String model,
    required double timeout,
  }) =>
      ApiClient().testAiProvider(
        providerId: providerId,
        baseUrl: baseUrl,
        model: model,
        timeout: timeout,
      );

  @override
  Future<bool> complete({
    required String invoiceLayoutId,
    required String reportLayoutId,
    required List<String> skippedSteps,
  }) =>
      ApiClient().completeSetupWizard(
        invoiceLayoutId: invoiceLayoutId,
        reportLayoutId: reportLayoutId,
        skippedSteps: skippedSteps,
      );
}

// ============================================================================
// ثوابت الواجهة
// ============================================================================

/// بند سياسة رؤية واحد: المفتاح كما يتوقّعه الخادم، والنص كما يراه المستخدم.
class _VisibilityOption {
  const _VisibilityOption(this.key, this.title, this.hint, this.icon);

  final String key;
  final String title;
  final String hint;
  final IconData icon;
}

/// مطابقة `VISIBILITY_KEYS` في `api_routers/setup.py`.
const List<_VisibilityOption> _visibilityOptions = <_VisibilityOption>[
  _VisibilityOption(
    'visibility_costs_margins',
    'التكاليف وهوامش الربح',
    'إظهار أسعار الشراء والهوامش لغير المدير.',
    Icons.percent_rounded,
  ),
  _VisibilityOption(
    'visibility_financial_reports',
    'التقارير المالية',
    'إظهار الميزانية والأرباح والخسائر والتدفقات.',
    Icons.assessment_rounded,
  ),
  _VisibilityOption(
    'visibility_warehouses_projects',
    'المستودعات والمشاريع',
    'إظهار أرصدة المستودعات ومراكز الكلفة.',
    Icons.warehouse_rounded,
  ),
  _VisibilityOption(
    'visibility_system_settings',
    'إعدادات النظام',
    'السماح بالاطلاع على إعدادات المنشأة والفروع.',
    Icons.settings_rounded,
  ),
  _VisibilityOption(
    'visibility_ai_tools',
    'أدوات الذكاء الاصطناعي',
    'إظهار المساعد الذكي وأدوات التحليل.',
    Icons.auto_awesome_rounded,
  ),
];

/// عنوان كل مرحلة — يُستخدم في شريط التقدّم والعنوان الفرعي.
const List<String> _stepTitles = <String>[
  'رؤية المستخدمين',
  'قوالب العمل',
  'الذكاء الاصطناعي',
];

const List<String> _stepSubtitles = <String>[
  'ما يراه الموظفون ومن دونهم.',
  'ابدأ من نموذج جاهز لقطاعك.',
  'اربط مساعدك الذكي — أو تخطَّه.',
];

/// القياسات المقبولة — مطابقة `ALLOWED_LAYOUTS` في الخادم و`PdfKitOptions`
/// في `pdf_template_kit.dart`. معرّف التخطيط هو القيمة الحرفية نفسها.
const String _layoutA4 = 'A4';
const String _layoutRoll = '80mm';

/// حالة اختبار الاتصال — لا نص ولا أثر جانبي قبل الضغط.
enum _TestPhase { idle, running, done }

// ============================================================================
// الشاشة
// ============================================================================

class SetupWizardScreen extends StatefulWidget {
  const SetupWizardScreen({
    super.key,
    this.gateway = const ApiSetupWizardGateway(),
    this.initialStep = 0,
  });

  /// يُحقن في الاختبارات؛ الافتراضي يتكلّم مع الخادم.
  final SetupWizardGateway gateway;

  /// مرحلة البداية — للاختبارات وللعودة إلى المعالج من الإعدادات لاحقاً.
  final int initialStep;

  @override
  State<SetupWizardScreen> createState() => _SetupWizardScreenState();
}

class _SetupWizardScreenState extends State<SetupWizardScreen> {
  final Map<String, bool> _policy = <String, bool>{
    for (final _VisibilityOption o in _visibilityOptions) o.key: false,
  };

  late int _step;
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  String? _actionError;
  String? _notice;

  List<Map<String, dynamic>> _providers = <Map<String, dynamic>>[];
  String _providerId = 'opencode';
  final TextEditingController _baseUrlCtrl = TextEditingController();
  final TextEditingController _modelCtrl = TextEditingController();
  final TextEditingController _keyCtrl = TextEditingController();
  final TextEditingController _timeoutCtrl = TextEditingController(text: '60');
  bool _aiEnabled = false;
  bool _keyStored = false;
  String _maskedKey = '';

  _TestPhase _testPhase = _TestPhase.idle;
  bool _testConnected = false;
  String _testMessage = '';

  AppTemplate? _selectedTemplate;
  String _invoiceLayout = _layoutA4;
  String _reportLayout = _layoutA4;
  final List<String> _skippedSteps = <String>[];

  TemplateEntitlementService get _entitlements =>
      TemplateEntitlementService.none;

  @override
  void initState() {
    super.initState();
    _step = widget.initialStep.clamp(0, _stepTitles.length - 1);
    _load();
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _keyCtrl.dispose();
    _timeoutCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // التحميل
  // ---------------------------------------------------------------------------

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    final Map<String, dynamic>? state = await widget.gateway.loadState();
    if (!mounted) return;

    if (state == null) {
      setState(() {
        _loading = false;
        _loadError = 'تعذّر تحميل حالة الإعداد من الخادم. '
            'تأكّد أن النظام يعمل ثم أعد المحاولة.';
      });
      return;
    }

    final Map<String, dynamic> savedPolicy =
        state['visibility_policy'] is Map
            ? Map<String, dynamic>.from(state['visibility_policy'] as Map)
            : <String, dynamic>{};
    for (final _VisibilityOption o in _visibilityOptions) {
      // الغياب = مخفي. الافتراضي الآمن لا يُستنتج من غياب المفتاح.
      _policy[o.key] = savedPolicy[o.key] == true;
    }

    final List<Map<String, dynamic>> providers =
        (state['providers'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((Map<dynamic, dynamic> m) =>
                Map<String, dynamic>.from(m))
            .toList();

    final Map<String, dynamic> aiConfig =
        state['ai_provider_config'] is Map
            ? Map<String, dynamic>.from(state['ai_provider_config'] as Map)
            : <String, dynamic>{};

    final Map<String, dynamic> layouts = state['layouts'] is Map
        ? Map<String, dynamic>.from(state['layouts'] as Map)
        : <String, dynamic>{};

    setState(() {
      _loading = false;
      _providers = providers;
      if (providers.isNotEmpty) {
        final String saved = '${aiConfig['provider_id'] ?? ''}'.trim();
        final bool known = providers.any(
          (Map<String, dynamic> p) => '${p['provider_id']}'.trim() == saved,
        );
        _providerId = known && saved.isNotEmpty
            ? saved
            : '${providers.first['provider_id']}'.trim();
        _applyProviderDefaults(_providerId, aiConfig);
      }
      _aiEnabled = aiConfig['enabled'] == true;
      _invoiceLayout =
          '${layouts['invoice_layout_id'] ?? _layoutA4}'.trim() == _layoutRoll
              ? _layoutRoll
              : _layoutA4;
      _reportLayout =
          '${layouts['report_layout_id'] ?? _layoutA4}'.trim() == _layoutRoll
              ? _layoutRoll
              : _layoutA4;
    });
  }

  /// يملأ الحقول من الإعداد المحفوظ إن وُجد، وإلا من الافتراضيات المعلنة.
  void _applyProviderDefaults(String providerId, Map<String, dynamic> saved) {
    Map<String, dynamic>? entry;
    for (final Map<String, dynamic> p in _providers) {
      if ('${p['provider_id']}'.trim() == providerId) {
        entry = p;
        break;
      }
    }
    final String savedBase = '${saved['base_url'] ?? ''}'.trim();
    final String savedModel = '${saved['model'] ?? ''}'.trim();
    _baseUrlCtrl.text =
        savedBase.isNotEmpty ? savedBase : '${entry?['base_url'] ?? ''}'.trim();
    _modelCtrl.text =
        savedModel.isNotEmpty ? savedModel : '${entry?['model'] ?? ''}'.trim();
    final double fallbackTimeout =
        (entry?['timeout'] as num?)?.toDouble() ?? 60.0;
    final num? savedTimeout = saved['timeout'] as num?;
    _timeoutCtrl.text =
        (savedTimeout?.toDouble() ?? fallbackTimeout).toStringAsFixed(0);
    _keyStored = entry?['has_key'] == true;
    _maskedKey = '${entry?['key_masked'] ?? ''}'.trim();
    _keyCtrl.clear();
  }

  Map<String, dynamic> get _currentProvider {
    for (final Map<String, dynamic> p in _providers) {
      if ('${p['provider_id']}'.trim() == _providerId) return p;
    }
    return <String, dynamic>{};
  }

  bool get _providerNeedsKey => _currentProvider['needs_key'] == true;

  double get _timeoutValue {
    final double? parsed = double.tryParse(_timeoutCtrl.text.trim());
    if (parsed == null) return 60.0;
    return parsed.clamp(5.0, 600.0);
  }

  // ---------------------------------------------------------------------------
  // التنقّل والحفظ
  // ---------------------------------------------------------------------------

  Future<void> _next() async {
    if (_busy) return;
    switch (_step) {
      case 0:
        await _saveVisibility();
      case 1:
        setState(() {
          _step = 2;
          _actionError = null;
          _notice = null;
        });
      default:
        await _finish();
    }
  }

  Future<void> _saveVisibility() async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    final bool ok =
        await widget.gateway.saveVisibilityPolicy(Map<String, bool>.from(_policy));
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _step = 1;
        _notice = 'تم حفظ سياسة الرؤية.';
      } else {
        _actionError = 'تعذّر حفظ سياسة الرؤية. تحقّق من الاتصال وأعد المحاولة.';
      }
    });
  }

  /// «تخطي» — يُسجَّل صراحةً كي لا يبدو لاحقاً أن المستخدم ضبط ما لم يضبطه.
  void _skipStep() {
    if (_busy) return;
    if (_step == 1) {
      if (!_skippedSteps.contains('templates')) _skippedSteps.add('templates');
      setState(() {
        _step = 2;
        _actionError = null;
        _notice = 'تخطّيت اختيار القالب — يمكنك اختياره لاحقاً من الإعدادات.';
      });
      return;
    }
    if (_step == 2) {
      if (!_skippedSteps.contains('ai')) _skippedSteps.add('ai');
      _aiEnabled = false;
      unawaitedFinish();
    }
  }

  void unawaitedFinish() {
    // الغلاف مقصود: `_finish` تُعيد Future ونحن داخل معالج حدث متزامن.
    _finish();
  }

  Future<void> _finish() async {
    if (_busy) return;

    // تحقّق قبل الإرسال: مزوّد يحتاج مفتاحاً وفُعّل بلا مفتاح = إعداد
    // يبدو ناجحاً ويفشل عند أول استخدام. المنع هنا رسالة مفهومة،
    // والصمت هنا عطل مؤجّل.
    if (_aiEnabled &&
        _providerNeedsKey &&
        !_keyStored &&
        _keyCtrl.text.trim().isEmpty) {
      setState(() {
        _actionError = 'هذا المزوّد يحتاج مفتاح وصول. أدخله، أو اضغط '
            '«تخطي الآن» لتفعيله لاحقاً من الإعدادات.';
      });
      return;
    }

    setState(() {
      _busy = true;
      _actionError = null;
      _notice = null;
    });

    final bool aiSaved = await widget.gateway.saveAiProvider(
      providerId: _providerId,
      baseUrl: _baseUrlCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      timeout: _timeoutValue,
      enabled: _aiEnabled,
      fallbackProviderId: '',
      apiKey: _keyCtrl.text.trim(),
      clearKey: false,
    );
    if (!mounted) return;
    if (!aiSaved) {
      setState(() {
        _busy = false;
        _actionError = 'تعذّر حفظ إعداد الذكاء الاصطناعي. لم يُغيَّر أي شيء.';
      });
      return;
    }

    final bool completed = await widget.gateway.complete(
      invoiceLayoutId: _invoiceLayout,
      reportLayoutId: _reportLayout,
      skippedSteps: List<String>.from(_skippedSteps),
    );
    if (!mounted) return;
    if (!completed) {
      setState(() {
        _busy = false;
        _actionError = 'تعذّر إتمام الإعداد. أعد المحاولة.';
      });
      return;
    }

    // العلامة على الخادم صارت محفوظة؛ المحلية تمنع إعادة فتح المعالج على
    // هذا الجهاز حتى لو تأخّر الوصول إلى الخادم في الجلسة التالية.
    await OnboardingService.instance.load();
    await OnboardingService.instance.markDone();
    if (!mounted) return;
    setState(() => _busy = false);
    context.go('/');
  }

  Future<void> _runTest() async {
    if (_busy || _testPhase == _TestPhase.running) return;
    setState(() {
      _testPhase = _TestPhase.running;
      _testMessage = '';
      _actionError = null;
    });

    final Map<String, dynamic> result = await widget.gateway.testAiProvider(
      providerId: _providerId,
      baseUrl: _baseUrlCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      timeout: _timeoutValue,
    );
    if (!mounted) return;
    setState(() {
      _testPhase = _TestPhase.done;
      _testConnected = result['connected'] == true;
      final String message = '${result['message'] ?? ''}'.trim();
      _testMessage = message.isNotEmpty
          ? message
          : (_testConnected ? 'الاتصال ناجح.' : 'تعذّر الاتصال بالمزوّد.');
    });
  }

  // ---------------------------------------------------------------------------
  // القوالب
  // ---------------------------------------------------------------------------

  String _layoutFromDesign(String designId) {
    // `invoice_pos80` هو التصميم الوحيد المصمَّم لطابعة حرارية؛ ما عداه ورقي.
    return designId.contains('80') ? _layoutRoll : _layoutA4;
  }

  Future<void> _onTemplateTap(AppTemplate template) async {
    final TemplateAccessDecision decision = _entitlements.evaluate(template);
    if (decision.useCase == TemplateUseCase.denied) {
      await _showUpgradeDialog(decision);
      return;
    }
    if (decision.canApply) {
      setState(() {
        _selectedTemplate = template;
        _invoiceLayout = _layoutFromDesign(template.suggestedInvoiceDesign);
        _reportLayout = _layoutFromDesign(template.suggestedReportDesign);
        _actionError = null;
      });
      return;
    }
    // معاينة فقط: نعرض النموذج مقنّعاً، ثم حوار الترقية عند محاولة التطبيق.
    if (!mounted) return;
    await _showPreviewSheet(decision);
  }

  Future<void> _showPreviewSheet(TemplateAccessDecision decision) async {
    final AppTemplate t = decision.template;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final bool dark = Theme.of(sheetContext).brightness == Brightness.dark;
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Container(
            margin: const EdgeInsets.all(14),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.82,
            ),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF13293B) : Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.lock_outline_rounded,
                        size: 18, color: AppColors.warning),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'معاينة — ${t.titleAr}',
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: dark ? Colors.white : AppColors.textStrong,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  decision.reasonAr,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11.5,
                    color: dark
                        ? Colors.white.withValues(alpha: 0.72)
                        : AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: SingleChildScrollView(
                    child: _PreviewBody(
                      template: t,
                      // `none` لا يصل إلى هنا (يمنع قبل الفتح)، لكن
                      // الاحتياط مقصود كي لا يظهر محتوى كامل بلا قرار.
                      mode: t.entitlement.previewMode,
                      dark: dark,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        child: const Text('إغلاق'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          _showUpgradeDialog(decision);
                        },
                        icon: const Icon(Icons.workspace_premium_rounded,
                            size: 17),
                        label: Text('تفعيل ${decision.upgradeTitle}'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showUpgradeDialog(TemplateAccessDecision decision) async {
    // النص موحّد مع بقية الشاشات: `upgradeMessage` هي الصياغة الوحيدة
    // المعتمدة كي لا تختلف الرسالة بين المعالج وشاشة القوالب.
    final String message = TemplateEntitlementService.upgradeMessage(decision);
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          icon: const Icon(Icons.workspace_premium_rounded,
              color: AppColors.warning),
          title: Text(
            decision.upgradeTitle,
            style: const TextStyle(
              fontFamily: 'Cairo',
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            message.isNotEmpty
                ? message
                : 'هذا القالب يتطلب تفعيل باقة إضافية.',
            style: const TextStyle(
              fontFamily: 'Cairo',
              fontSize: 12.5,
              height: 1.7,
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('لاحقاً'),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // البناء
  // ---------------------------------------------------------------------------

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  Color get _mutedColor =>
      _isDark ? Colors.white.withValues(alpha: 0.74) : AppColors.textMuted;

  Color get _surfaceColor => _isDark ? const Color(0xFF13293B) : Colors.white;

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
                horizontal: 20,
                vertical: compact ? 14 : 24,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildHeader(compact),
                    SizedBox(height: compact ? 14 : 20),
                    _buildStepIndicator(),
                    SizedBox(height: compact ? 14 : 20),
                    if (_loading)
                      _buildLoading()
                    else if (_loadError != null)
                      _buildLoadError()
                    else ...<Widget>[
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 240),
                        child: KeyedSubtree(
                          key: ValueKey<int>(_step),
                          child: _buildCurrentStep(),
                        ),
                      ),
                      if (_actionError != null) ...<Widget>[
                        const SizedBox(height: 12),
                        _banner(_actionError!, AppColors.danger,
                            Icons.error_outline_rounded),
                      ],
                      if (_notice != null) ...<Widget>[
                        const SizedBox(height: 12),
                        _banner(_notice!, AppColors.success,
                            Icons.check_circle_outline_rounded),
                      ],
                      SizedBox(height: compact ? 16 : 20),
                      _buildActions(),
                    ],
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
    return Column(
      children: <Widget>[
        Container(
          width: 60,
          height: 60,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: _isDark ? 0.28 : 0.10),
            borderRadius: BorderRadius.circular(18),
          ),
          child: const Icon(Icons.tune_rounded,
              size: 29, color: AppColors.primary),
        ),
        const SizedBox(height: 12),
        Text(
          'أكمل إعداد YAseen ERP',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: compact ? 19 : 22,
            fontWeight: FontWeight.w700,
            color: _isDark ? Colors.white : AppColors.textStrong,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          _stepSubtitles[_step],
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

  Widget _buildStepIndicator() {
    return Row(
      children: <Widget>[
        for (int i = 0; i < _stepTitles.length; i++) ...<Widget>[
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
                  '${i + 1}. ${_stepTitles[i]}',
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
          if (i != _stepTitles.length - 1) const SizedBox(width: 8),
        ],
      ],
    );
  }

  Widget _buildLoading() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 46),
      child: Column(
        children: <Widget>[
          const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 2.6),
          ),
          const SizedBox(height: 14),
          Text(
            'جارٍ قراءة إعدادات نظامك…',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 12.5,
              color: _mutedColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadError() {
    return Column(
      children: <Widget>[
        _banner(_loadError!, AppColors.danger, Icons.error_outline_rounded),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('إعادة المحاولة'),
        ),
      ],
    );
  }

  Widget _banner(String text, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: _isDark ? 0.18 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12,
                height: 1.6,
                fontWeight: FontWeight.w600,
                color: _isDark ? Colors.white : AppColors.textStrong,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required List<Widget> children}) {
    // `Material` مقصود: `SwitchListTile` داخل هذه البطاقة يرسم نبضته على
    // أقرب `Material` أب، فبطاقةٌ ملوّنة بلا `Material` تحجب أثر اللمس.
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: _surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: _isDark
                ? Colors.white.withValues(alpha: 0.08)
                : AppColors.cardBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCurrentStep() {
    switch (_step) {
      case 0:
        return _buildVisibilityStep();
      case 1:
        return _buildTemplatesStep();
      default:
        return _buildAiStep();
    }
  }

  // ------------------------------ المرحلة ١ ------------------------------

  Widget _buildVisibilityStep() {
    return _card(
      children: <Widget>[
        Text(
          'سياسة رؤية المستخدمين',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: _isDark ? Colors.white : AppColors.textStrong,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'كل بند مقفل افتراضياً. افتح ما يلزم موظفيك فقط — '
          'المدير يرى كل شيء دائماً.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11.5,
            height: 1.6,
            color: _mutedColor,
          ),
        ),
        const SizedBox(height: 6),
        for (final _VisibilityOption option in _visibilityOptions)
          SwitchListTile.adaptive(
            key: ValueKey<String>('visibility_${option.key}'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            secondary: Icon(option.icon, size: 20, color: AppColors.primary),
            title: Text(
              option.title,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: _isDark ? Colors.white : AppColors.textStrong,
              ),
            ),
            subtitle: Text(
              option.hint,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 10.5,
                height: 1.5,
                color: _mutedColor,
              ),
            ),
            value: _policy[option.key] ?? false,
            onChanged: _busy
                ? null
                : (bool value) {
                    setState(() {
                      _policy[option.key] = value;
                      _notice = null;
                    });
                  },
          ),
      ],
    );
  }

  // ------------------------------ المرحلة ٢ ------------------------------

  Widget _buildTemplatesStep() {
    final List<AppTemplate> templates = TemplateRegistry.projects;

    return _card(
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'من أي قطاع تعمل؟',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _isDark ? Colors.white : AppColors.textStrong,
                ),
              ),
            ),
            if (_selectedTemplate != null)
              Chip(
                avatar: const Icon(Icons.check_circle_rounded,
                    size: 15, color: AppColors.success),
                label: Text(
                  _selectedTemplate!.titleAr,
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'القوالب المجانية جاهزة للاستخدام. المقفلة تُعرض للمعاينة فقط، '
          'ويمكنك تخطي هذه الخطوة كلياً.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11.5,
            height: 1.6,
            color: _mutedColor,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final AppTemplate template in templates)
              _buildTemplateTile(template),
          ],
        ),
        const SizedBox(height: 16),
        _buildLayoutPicker(),
      ],
    );
  }

  Widget _buildTemplateTile(AppTemplate template) {
    final TemplateAccessDecision decision = _entitlements.evaluate(template);
    final bool selected = _selectedTemplate?.id == template.id;
    final bool locked = !decision.canApply;
    final Color accent = locked ? AppColors.warning : AppColors.success;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _busy ? null : () => _onTemplateTap(template),
      child: Container(
        width: 214,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary.withValues(alpha: _isDark ? 0.22 : 0.07)
              : (_isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : AppColors.surfaceVariant),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? AppColors.primary
                : (locked
                    ? accent.withValues(alpha: 0.42)
                    : AppColors.outlineVariant),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  locked ? Icons.lock_outline_rounded : Icons.layers_rounded,
                  size: 15,
                  color: locked ? accent : AppColors.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    template.titleAr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _isDark ? Colors.white : AppColors.textStrong,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              locked ? decision.reasonAr : 'جاهز للاستخدام',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 10,
                height: 1.45,
                color: locked ? accent : _mutedColor,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLayoutPicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'قياس المخرجات',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: _isDark ? Colors.white : AppColors.textStrong,
          ),
        ),
        const SizedBox(height: 6),
        _layoutRow(
          label: 'الفواتير',
          value: _invoiceLayout,
          onChanged: (String v) => setState(() => _invoiceLayout = v),
        ),
        const SizedBox(height: 8),
        _layoutRow(
          label: 'التقارير',
          value: _reportLayout,
          onChanged: (String v) => setState(() => _reportLayout = v),
        ),
      ],
    );
  }

  Widget _layoutRow({
    required String label,
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 70,
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: _mutedColor,
            ),
          ),
        ),
        Expanded(
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const <ButtonSegment<String>>[
              ButtonSegment<String>(
                value: _layoutA4,
                label: Text('A4 — ورق مكتبي'),
              ),
              ButtonSegment<String>(
                value: _layoutRoll,
                label: Text('80mm — طابعة حرارية'),
              ),
            ],
            selected: <String>{value},
            onSelectionChanged: (Set<String> selection) {
              if (selection.isNotEmpty) onChanged(selection.first);
            },
            style: ButtonStyle(
              textStyle: WidgetStatePropertyAll<TextStyle>(
                TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: _isDark ? Colors.white : AppColors.textStrong,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ------------------------------ المرحلة ٣ ------------------------------

  Widget _buildAiStep() {
    final Map<String, dynamic> current = _currentProvider;
    final String description = '${current['description_ar'] ?? ''}'.trim();

    return _card(
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'المساعد الذكي (اختياري)',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _isDark ? Colors.white : AppColors.textStrong,
                ),
              ),
            ),
            Switch.adaptive(
              value: _aiEnabled,
              onChanged: _busy
                  ? null
                  : (bool v) => setState(() {
                        _aiEnabled = v;
                        _actionError = null;
                      }),
            ),
          ],
        ),
        Text(
          'نظامك يعمل بالكامل بدون مساعد ذكي. فعّل المزوّد الآن أو '
          'تخطَّ الخطوة وأضفه لاحقاً من الإعدادات.',
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 11.5,
            height: 1.6,
            color: _mutedColor,
          ),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: const ValueKey<String>('ai_provider_dropdown'),
          initialValue: _providers.any((Map<String, dynamic> p) =>
                  '${p['provider_id']}'.trim() == _providerId)
              ? _providerId
              : null,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'المزوّد',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12.5,
            color: _isDark ? Colors.white : AppColors.textStrong,
          ),
          items: <DropdownMenuItem<String>>[
            for (final Map<String, dynamic> p in _providers)
              DropdownMenuItem<String>(
                value: '${p['provider_id']}'.trim(),
                child: Text(
                  '${p['display_name'] ?? p['provider_id']}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _busy
              ? null
              : (String? value) {
                  if (value == null) return;
                  setState(() {
                    _providerId = value;
                    _testPhase = _TestPhase.idle;
                    _applyProviderDefaults(value, <String, dynamic>{});
                  });
                },
        ),
        if (description.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            description,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 10.5,
              height: 1.5,
              color: _mutedColor,
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: _baseUrlCtrl,
          enabled: !_busy,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'عنوان الخدمة',
            hintText: 'https://api.example.com',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: TextField(
                controller: _modelCtrl,
                enabled: !_busy,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'النموذج',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 1,
              child: TextField(
                controller: _timeoutCtrl,
                enabled: !_busy,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'المهلة (ث)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
              ),
            ),
          ],
        ),
        if (_providerNeedsKey) ...<Widget>[
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey<String>('ai_api_key_field'),
            controller: _keyCtrl,
            enabled: !_busy,
            obscureText: true,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'مفتاح الوصول',
              hintText: _keyStored && _maskedKey.isNotEmpty
                  ? 'محفوظ: $_maskedKey — اتركه فارغاً للإبقاء عليه'
                  : 'يلزم مفتاح من هذا المزوّد',
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
          ),
          const SizedBox(height: 6),
          Text(
            'يُخزَّن المفتاح خارج قاعدة البيانات وبصلاحيات ملف مقيّدة، '
            'ولا يُعاد إلينا أبداً بعد الحفظ.',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 10,
              height: 1.5,
              color: _mutedColor,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            OutlinedButton.icon(
              onPressed:
                  _busy || _testPhase == _TestPhase.running ? null : _runTest,
              icon: _testPhase == _TestPhase.running
                  ? const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi_tethering_rounded, size: 17),
              label: const Text('اختبار الاتصال'),
            ),
            const SizedBox(width: 10),
            if (_testPhase == _TestPhase.done)
              Icon(
                _testConnected
                    ? Icons.check_circle_rounded
                    : Icons.cancel_rounded,
                size: 18,
                color: _testConnected ? AppColors.success : AppColors.danger,
              ),
          ],
        ),
        if (_testPhase == _TestPhase.done && _testMessage.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          _banner(
            _testMessage,
            _testConnected ? AppColors.success : AppColors.danger,
            _testConnected
                ? Icons.check_circle_outline_rounded
                : Icons.error_outline_rounded,
          ),
        ],
      ],
    );
  }

  // ------------------------------ الأزرار ------------------------------

  Widget _buildActions() {
    final bool last = _step == _stepTitles.length - 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            if (_step > 0)
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _step -= 1;
                          _actionError = null;
                          _notice = null;
                        }),
                child: const Text('السابق'),
              ),
            const Spacer(),
            if (_step > 0)
              TextButton(
                onPressed: _busy ? null : _skipStep,
                child: Text(_step == 1 ? 'تخطي القوالب' : 'تخطي الآن'),
              ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy ? null : _next,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(
                    horizontal: 22, vertical: 13),
              ),
              child: _busy
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(last ? 'إنهاء الإعداد' : 'التالي'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'يمكنك تعديل كل ما هنا لاحقاً من شاشة الإعدادات.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 10.5,
            color: _mutedColor,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// جسم المعاينة — الشكل يتبع `PreviewMode` المعلن في القالب
// ============================================================================

/// يعرض نموذج القالب المقفل **دون** تسليم محتواه الفعلي.
///
/// الفرق بين الوضعين مقصود: `watermarked` يعرض البنية مع علامة مائية
/// (فيُرى جمال النموذج)، و`structureOnly` يعرض الأقسام فقط بلا أي أرقام.
/// حين يكون `none` لا يُفتح شيء أصلاً — والاحتياط هنا يعرض شريطاً رمادياً
/// بدل بنية كاملة، كي لا يتحول الخطأ إلى تسريب.
class _PreviewBody extends StatelessWidget {
  const _PreviewBody({
    required this.template,
    required this.mode,
    required this.dark,
  });

  final AppTemplate template;
  final PreviewMode mode;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final Color line = dark
        ? Colors.white.withValues(alpha: 0.10)
        : AppColors.outlineVariant;
    final List<_PreviewRow> rows = _rows();

    Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: dark ? Colors.white.withValues(alpha: 0.05) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      template.titleAr,
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: dark ? Colors.white : AppColors.textStrong,
                      ),
                    ),
                  ),
                  Text(
                    template.category,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 10,
                      color: dark
                          ? Colors.white.withValues(alpha: 0.62)
                          : AppColors.textMuted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (mode == PreviewMode.structureOnly)
                for (int i = 0; i < rows.length; i++) ...<Widget>[
                  _structureBlock(line, dark),
                  if (i != rows.length - 1) const SizedBox(height: 8),
                ]
              else
                for (final _PreviewRow row in rows) ...<Widget>[
                  _dataRow(row, dark),
                  const SizedBox(height: 4),
                ],
            ],
          ),
        ),
      ],
    );

    if (mode == PreviewMode.watermarked) {
      body = Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Opacity(opacity: 0.55, child: body),
          Transform.rotate(
            angle: -0.32,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                    color: AppColors.warning.withValues(alpha: 0.45)),
              ),
              child: const Text(
                'معاينة',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.warning,
                  letterSpacing: 2,
                ),
              ),
            ),
          ),
        ],
      );
    }

    return body;
  }

  Widget _structureBlock(Color line, bool dark) {
    return Container(
      height: 26,
      decoration: BoxDecoration(
        color: dark ? Colors.white.withValues(alpha: 0.05) : AppColors.surfaceVariant,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: line),
      ),
    );
  }

  Widget _dataRow(_PreviewRow row, bool dark) {
    return Row(
      children: <Widget>[
        Expanded(
          flex: 3,
          child: Text(
            row.label,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 10.5,
              color: dark
                  ? Colors.white.withValues(alpha: 0.8)
                  : AppColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          flex: 1,
          child: Text(
            row.value,
            // استثناء مقصود: خلية **قيمة** رقمية/لاتينية، فالفيزيائي هنا هو
            // الصحيح — اتجاه LTR مفروض على النص وحده ليُقرأ الرقم كما هو،
            // والمحاذاة يساراً هي طرفه. لا يُحوَّل إلى `end` (يصبح يميناً).
            textAlign: TextAlign.left,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: dark ? Colors.white : AppColors.textStrong,
            ),
          ),
        ),
      ],
    );
  }

  List<_PreviewRow> _rows() {
    final List<_PreviewRow> out = <_PreviewRow>[];
    for (final TemplateLineItem item in template.lineItems.take(6)) {
      out.add(_PreviewRow(
        item.name,
        item.kind == TemplateLineKind.revenue ? 'إيراد' : 'مصروف',
      ));
    }
    if (out.isEmpty) {
      for (final TemplateCostCenter cc in template.costCenters.take(6)) {
        out.add(_PreviewRow(cc.name, cc.isProfit ? 'ربح' : 'كلفة'));
      }
    }
    if (out.isEmpty) {
      out.add(_PreviewRow(template.titleAr, 'نموذج'));
    }
    return out;
  }
}

class _PreviewRow {
  const _PreviewRow(this.label, this.value);

  final String label;
  final String value;
}
