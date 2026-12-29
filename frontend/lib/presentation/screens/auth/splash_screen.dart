import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/api_client.dart';
import '../../../services/logs_service.dart';
import '../../../services/onboarding_service.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/app_version.dart';

/// نوع بطاقة العرض في شاشة البداية.
enum _SplashKind { quote, tip }

/// عنصر واحد (حكمة محاسبية أو نصيحة عملية) يظهر أثناء فتح التطبيق.
class _SplashItem {
  const _SplashItem(this.kind, this.text);

  final _SplashKind kind;
  final String text;

  String get label => kind == _SplashKind.quote ? 'حكمة محاسبية' : 'نصيحة عملية';

  IconData get icon => kind == _SplashKind.quote
      ? Icons.format_quote_rounded
      : Icons.lightbulb_outline_rounded;
}

/// شاشة البداية (Splash).
///
/// المدّة **ليست رقماً ثابتاً**: الشاشة تبقى ما دام النظام يُجهّز نفسه،
/// ثم تنفتح فور تأكّد الجاهزية (بحدٍّ أدنى قصير حتى لا تومض، وبحدٍّ أقصى
/// تظهر بعده رسالة مبسّطة مع زر إعادة المحاولة بدل التعليق الصامت).
///
/// العبارات تتبدّل كل ٤ ثوانٍ من قائمة مركزية تشمل: العملة الافتراضية،
/// مطابقة الأرصدة، النسخ الاحتياطي، الفروع، وتسمية المستفيد — وهي أكثر ما
/// يُسأل عنه العميل في أول أسبوع.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  /// أقل مدة تبقى فيها الشاشة — مجرد ومضة بصرية لا انتظاراً.
  static const Duration _minimumVisible = Duration(milliseconds: 2600);

  /// أقصى انتظار للجاهزية قبل عرض زر إعادة المحاولة.
  static const Duration _readinessTimeout = Duration(seconds: 120);

  /// دورة تبديل العبارة (٤ ثوانٍ: داخل المجال المطلوب ٣–٥).
  static const Duration _slotDuration = Duration(seconds: 4);

  /// فاصل فحص الجاهزية.
  ///
  /// كان 400ms = 150 طلباً في الدقيقة، وهو أكثر من حدّ الخادم القديم (120)
  /// فيُرفض بعضها بـ 429 ويظهر تأخير وهمي. 900ms يعطي 67 طلباً في الدقيقة —
  /// تحت الحدّ بأمان، وما زال الانتقال يبدو فورياً بعد الجاهزية.
  static const Duration _pollInterval = Duration(milliseconds: 900);

  /// حِكَم محاسبية راقية.
  static const List<String> _quotes = <String>[
    'المحاسبة ليست مجرد أرقام؛ هي مرآة دقيقة لقراراتك وقوة استقرار عملك.',
    'دقة القيد اليومي تحمي القرار الكبير.',
    'من قرأ أرقامه بوعي، قرأ مستقبل تجارته قبل أن يكتبه.',
    'الميزان الذي تُغلق به يومك، هو الأمان الذي تنام عليه ليلتك.',
  ];

  /// نصائح عملية — تُستبدل دورياً فلا يرى المستخدم النص نفسه مرتين.
  static const List<String> _tips = <String>[
    'العملة الافتراضية في النظام هي الدولار الأمريكي، ويمكنك إضافة أي عملة أخرى وتحديد سعر صرفها.',
    'قبل إغلاق أي شهر، طابق أرصدة حساباتك البنكية مع كشف البنك لتكشف الفرق مبكراً لا متأخراً.',
    'خُذ نسخة احتياطية من بياناتك أسبوعياً واحفظها على قرص خارجي؛ إنها أرخص تأمين لعملك.',
    'إن كان لنشاطك أكثر من فرع، اربط كل عملية بفرعها ليظهر لك أداء كل فرع على حدة.',
    'تسمية المستفيد (عميل، مشترك، طالب…) تُضبط مرة واحدة وتظهر في كل الشاشات والتقارير.',
    'سجّل القيد بتاريخ المستند لا بتاريخ إدخاله؛ التقارير المالية تُبنى على تاريخ القيد.',
    'راجع كل شهر قائمة العملاء بأرصدة مدينة، فالتحصيل المبكر أرخص من المتابعة المتأخرة.',
    'افصل مصروفات المنشأة عن مصروفاتك الشخصية من أول يوم؛ الفصل يحمي القرار ويحمي الحساب.',
  ];

  /// حالة التجهيز الظاهرة للمستخدم — بلا أي مصطلح تقني.
  static const List<String> _stageLabels = <String>[
    'جارٍ تجهيز النظام',
    'جارٍ الاتصال ببيانات المنشأة',
    'جارٍ التحقق من الإعدادات المحاسبية',
    'جارٍ تجهيز لوحة التحكم',
  ];

  final List<_SplashItem> _queue = <_SplashItem>[];
  final Random _random = Random();

  Timer? _slotTimer;
  Timer? _minimumTimer;
  Timer? _pollTimer;
  double _progress = 0.0;
  int _slotIndex = 0;
  int _stage = 0;
  bool _ready = false;
  bool _timedOut = false;
  bool _minimumElapsed = false;
  bool _navigated = false;
  bool _needsSetup = false;

  /// حكم الخادم موثوق هذه الدورة: هل النظام جديد فعلاً؟
  ///
  /// لا يُفتح المعالج إلا بـ `true` صريحة من الخادم. أي شكّ (تعذّر العدّ،
  /// فشل جزئي، مهلة) يبقى `false` فيذهب المستخدم إلى شاشة الدخول.
  bool _serverSaysFresh = false;

  /// آخر سبب معروف للتأخّر — يُعرض للمستخدم عند تجاوز المهلة بدل جملة عامة.
  SetupProbeFailure? _failure;

  /// نصّ إرشادي إضافي (مثل مسار السجلات عند تعذّر فتحه).
  String? _hint;

  @override
  void initState() {
    super.initState();

    _refillQueue();

    _minimumTimer = Timer(_minimumVisible, () {
      if (!mounted) return;
      _minimumElapsed = true;
      _maybeNavigate();
    });

    _slotTimer = Timer.periodic(_slotDuration, (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _slotIndex += 1;
        if (_slotIndex >= _queue.length - 1) _refillQueue(keepCurrent: true);
      });
    });

    _startProbing();
  }

  /// يبني قائمة عبارات متبادلة (حكمة ← نصيحة ← …) عشوائية البداية.
  void _refillQueue({bool keepCurrent = false}) {
    final List<_SplashItem> fresh = <_SplashItem>[];
    final List<String> quotes = List<String>.of(_quotes)..shuffle(_random);
    final List<String> tips = List<String>.of(_tips)..shuffle(_random);
    // نبدأ بحكمة أو نصيحة بحسب الأطول، ثم نتبادل.
    final int startWithTip = _random.nextInt(2);
    final int length = max(quotes.length, tips.length);
    for (int i = 0; i < length; i++) {
      final bool tipTurn = (i % 2) == startWithTip;
      if (tipTurn && i < tips.length) {
        fresh.add(_SplashItem(_SplashKind.tip, tips[i]));
      } else if (i < quotes.length) {
        fresh.add(_SplashItem(_SplashKind.quote, quotes[i]));
      }
    }
    if (fresh.isEmpty) return;
    _queue
      ..clear()
      ..addAll(fresh);
    if (!keepCurrent) _slotIndex = 0;
  }

  _SplashItem get _current {
    if (_queue.isEmpty) _refillQueue();
    return _queue[_slotIndex.clamp(0, _queue.length - 1)];
  }

  /// يبدأ دورة فحص الجاهزية (وتُستدعى من زر إعادة المحاولة أيضاً).
  ///
  /// الفحص متسلسل لا متوازٍ: كل طلب ينتظر انتهاء سابقه. سبب ذلك أن
  /// `Timer.periodic` مع دالة غير متزامنة يطلق طلباً جديداً كل فاصل حتى
  /// لو لم يعد الأول — فتتراكم الطلبات على خادم ما زال يفتح قاعدته
  /// وتُرفض بـ 429، وهي أصل رسالة «تجاوز المهلة» الكاذبة.
  void _startProbing() {
    _pollTimer?.cancel();
    setState(() {
      _timedOut = false;
      _ready = false;
      _stage = 0;
      _progress = 0.0;
      _failure = null;
      _hint = null;
    });

    final DateTime startedAt = DateTime.now();
    bool inFlight = false;

    _pollTimer = Timer.periodic(_pollInterval, (timer) async {
      if (!mounted || _navigated) {
        timer.cancel();
        return;
      }
      // لا طلب جديد قبل انتهاء السابق: يمنع التراكم والـ 429.
      if (inFlight) return;
      inFlight = true;

      final DateTime now = DateTime.now();
      final double elapsedRatio =
          now.difference(startedAt).inMilliseconds / _readinessTimeout.inMilliseconds;
      // تقدّم تشاؤمي: يقترب من ٩٢٪ ولا يبلغ ١٠٠٪ إلا بجاهزية مؤكَّدة.
      final double tentative = min(0.92, elapsedRatio * 1.4);
      if (tentative > _progress) setState(() => _progress = tentative);

      SetupProbe probe;
      try {
        probe = await ApiClient().probeSetupStatus();
      } finally {
        inFlight = false;
      }
      if (!mounted || _navigated) return;

      if (probe.ready) {
        timer.cancel();
        // حكم الخادم يُسجَّل هنا قبل أي تنقّل، وهو المصدر الوحيد لقرار
        // فتح المعالج: `needs_setup` لا يُصدَّق إلا حين يكون عدّ المستخدمين
        // قد نجح فعلاً (users_known) — وهذا مضبوط في الخادم أصلاً، لكننا
        // نتحقّق هنا أيضاً لأن كلفة الخطأ غير متماثلة: معالج فوق نظام عامل
        // يحبس صاحبه خارج بياناته.
        _needsSetup = probe.needsSetup && probe.usersKnown;
        _serverSaysFresh = _needsSetup;
        OnboardingService.instance.applyServerVerdict(
          needsSetup: _needsSetup,
          trusted: true,
        );
        setState(() {
          _stage = probe.stage.clamp(0, _stageLabels.length - 1);
          _ready = true;
          _progress = 1.0;
          _failure = null;
        });
        // مهلة قصيرة ليقرأ المستخدم «جاهز» قبل الانتقال، ثم الانتقال
        // يمرّ بالفحص الموحّد (جاهزية + حدّ أدنى) فلا تومض الشاشة.
        await Future<void>.delayed(const Duration(milliseconds: 550));
        if (!mounted) return;
        _maybeNavigate();
        return;
      }

      // تتبّع سبب التأخّر لعرضه عند تجاوز المهلة. «قاعدة تُجهَّز» ليست
      // عطلاً، فلا نُخيف المستخدم بها ما دام الوقت متاحاً.
      if (probe.failure != null) {
        if (_failure != probe.failure) {
          setState(() => _failure = probe.failure);
        }
      } else if (probe.ok) {
        // الخادم أجاب وقاعدته ليست جاهزة بعد: نميّز «جداول» عن «بدء».
        final String reason = probe.reason;
        final SetupProbeFailure mapped = reason == 'database'
            ? SetupProbeFailure.unreachable
            : SetupProbeFailure.serverStarting;
        if (_failure != mapped) setState(() => _failure = mapped);
      }

      // الخادم لم يُجب بعد على حالة التهيئة: نكتفي بالإشارة إلى أننا
      // نتواصل، ولا نعتبر ذلك جاهزية.
      if (_stage < 1 && now.difference(startedAt).inSeconds >= 2) {
        setState(() => _stage = 1);
      }

      if (now.difference(startedAt) >= _readinessTimeout) {
        timer.cancel();
        setState(() => _timedOut = true);
      }
    });
  }

  /// يفتح مجلد السجلات ويُظهر مساره إن تعذّر الفتح.
  Future<void> _openLogs() async {
    final OpenLogsResult result = await LogsService.openLogsFolder();
    if (!mounted) return;
    setState(() {
      _hint = result.opened ? null : result.message;
    });
  }

  /// الانتقال فقط بعد تحقّق شرطي الجاهزية والحدّ الأدنى معاً.
  void _maybeNavigate() {
    if (!_ready || !_minimumElapsed || _navigated || !mounted) return;
    _navigated = true;
    _slotTimer?.cancel();
    _minimumTimer?.cancel();
    _pollTimer?.cancel();
    _goNext();
  }

  void _goNext() {
    if (!mounted) return;
    if (ApiClient().isAuthenticated) {
      // 🔴 هنا كان العيب: القرار كان من ذاكرة الجهاز المحلية وحدها
      // (`OnboardingService.requiresSetup`)، وهي `fresh` على أي تثبيت أو
      // جهاز جديد — فيُجبَر المستخدم على إنشاء منشأة ثانية فوق قاعدة
      // قائمة فيها مستخدمون وبيانات. القرار الآن للخادم وحده.
      final bool setupNeeded =
          _serverSaysFresh && OnboardingService.instance.requiresSetup;
      context.go(setupNeeded ? '/setup' : '/');
      return;
    }
    // لا مستخدمين مؤكَّد الصفر ⇒ معالج الإعداد الأولي قبل شاشة الدخول.
    // في أي حالة غموض (تعذّر العدّ أو فشل جزئي) النسخة الآمنة شاشة الدخول:
    // إن لم يوجد حساب فسيعرض منتقي المستخدمين خيار الإعداد.
    final bool goToSetup = _serverSaysFresh && _needsSetup;
    context.go(goToSetup ? '/first-run' : '/login');
  }

  @override
  void dispose() {
    _slotTimer?.cancel();
    _minimumTimer?.cancel();
    _pollTimer?.cancel();
    super.dispose();
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  Color get _textColor => _isDark ? Colors.white : AppColors.textStrong;
  Color get _mutedColor => _isDark
      ? Colors.white.withValues(alpha: 0.74)
      : AppColors.textMuted;
  Color get _accentColor => _isDark ? Colors.white : AppColors.primary;

  @override
  Widget build(BuildContext context) {
    final double width = MediaQuery.sizeOf(context).width;
    final bool compact = MediaQuery.sizeOf(context).height < 620;

    // لوحة الألوان تتغيّر مع وضع الواجهة: ليلي داكن، نهاري فاتح هادئ.
    final List<Color> gradientColors = _isDark
        ? const <Color>[
            Color(0xFF082A40),
            AppColors.primaryDark,
            AppColors.primary,
            Color(0xFF1B5E86),
          ]
        : const <Color>[
            Color(0xFFEAF3FA),
            Color(0xFFDCEBF7),
            Color(0xFFF7FAFD),
            Color(0xFFE4F0FA),
          ];

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _isDark ? AppColors.primaryDark : const Color(0xFFF2F7FC),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: gradientColors,
              stops: const <double>[0.0, 0.34, 0.72, 1.0],
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
            ),
          ),
          child: Stack(
            children: <Widget>[
              Positioned(
                top: -140,
                right: -100,
                child: _glow(
                  _isDark ? const Color(0x33FFFFFF) : const Color(0x3A7FB8DE),
                  380,
                ),
              ),
              Positioned(
                bottom: -160,
                left: -120,
                child: _glow(
                  _isDark ? const Color(0x2A62B8E8) : const Color(0x33BCE0F5),
                  420,
                ),
              ),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 660),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 28,
                                vertical: compact ? 16 : 26,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  _buildBrand(compact: compact),
                                  SizedBox(height: compact ? 20 : 30),
                                  _buildSlides(),
                                  SizedBox(height: compact ? 16 : 26),
                                  _buildProgress(width),
                                  SizedBox(height: compact ? 12 : 20),
                                  _buildFooter(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// هالة دائرية خفيفة في الخلفية.
  Widget _glow(Color color, double size) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: <Color>[color, color.withValues(alpha: 0.0)],
          ),
        ),
      ),
    );
  }

  /// الشعار واسم النظام.
  Widget _buildBrand({required bool compact}) {
    final double logoSize = compact ? 78 : 96;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: logoSize,
          height: logoSize,
          decoration: BoxDecoration(
            color: _isDark ? Colors.white : Colors.white,
            borderRadius: BorderRadius.circular(logoSize * 0.3),
            border: Border.all(
              color: _isDark
                  ? Colors.white.withValues(alpha: 0.55)
                  : AppColors.primary.withValues(alpha: 0.18),
              width: 1.5,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: _isDark ? 0.28 : 0.12),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Icon(
            Icons.account_balance_rounded,
            size: logoSize * 0.52,
            color: AppColors.primary,
          ),
        ),
        SizedBox(height: compact ? 14 : 20),
        Text(
          'YAseen ERP',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: compact ? 27 : 33,
            fontWeight: FontWeight.w700,
            color: _textColor,
            letterSpacing: 0.6,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'نظام إدارة الموارد والمحاسبة المتكامل',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: compact ? 13 : 14.5,
            fontWeight: FontWeight.w500,
            color: _mutedColor,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  /// بطاقة العبارة المتغيرة مع انتقال ناعم.
  Widget _buildSlides() {
    final _SplashItem item = _current;
    final Color accent = item.kind == _SplashKind.quote
        ? (_isDark ? const Color(0xFFFFD277) : const Color(0xFF9A5B00))
        : (_isDark ? const Color(0xFF8FE3B4) : const Color(0xFF0B6E3B));

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 152),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
      decoration: BoxDecoration(
        color: _isDark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.white.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: _isDark
              ? Colors.white.withValues(alpha: 0.18)
              : AppColors.primary.withValues(alpha: 0.14),
          width: 1,
        ),
      ),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 430),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final Animation<Offset> slide = Tween<Offset>(
            begin: const Offset(0, 0.14),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: slide, child: child),
          );
        },
        child: Column(
          key: ValueKey<int>(_slotIndex),
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(item.icon, size: 17, color: accent),
                const SizedBox(width: 7),
                Text(
                  item.label,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: accent,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 13),
            Text(
              item.text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 16.5,
                fontWeight: FontWeight.w600,
                color: _textColor,
                height: 1.75,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// شريط التقدم + نص الحالة (أو رسالة التأخير مع إعادة المحاولة).
  Widget _buildProgress(double screenWidth) {
    final double barWidth = min(340.0, screenWidth - 72);

    return SizedBox(
      width: barWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Stack(
              children: <Widget>[
                Container(
                  height: 6,
                  color: _isDark
                      ? Colors.white.withValues(alpha: 0.20)
                      : AppColors.primary.withValues(alpha: 0.14),
                ),
                FractionallySizedBox(
                  widthFactor: _progress.clamp(0.02, 1.0).toDouble(),
                  child: Container(
                    height: 6,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: _isDark
                            ? const <Color>[Color(0xFF8FE3B4), Colors.white]
                            : <Color>[
                                AppColors.primary,
                                AppColors.secondary,
                              ],
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 11),
          if (_timedOut)
            _buildTimeoutBlock()
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Expanded(
                  child: Text(
                    _statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _isDark
                          ? Colors.white.withValues(alpha: 0.86)
                          : AppColors.textMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '${(_progress * 100).round()}%',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _isDark
                        ? Colors.white.withValues(alpha: 0.70)
                        : AppColors.textMuted,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// جملة السبب المفهومة — بلا أي مصطلح تقني.
  String get _timeoutReason {
    switch (_failure) {
      case SetupProbeFailure.unreachable:
        return 'تعذّر الاتصال ببرنامج الخدمة.\n'
            'قد يكون مغلقاً أو مشغولاً ببرنامج آخر.';
      case SetupProbeFailure.serverStarting:
        return 'ما زال النظام يجهّز نفسه، والتجهيز لم يكتمل بعد.\n'
            'قد يكون الجهاز بطيئاً في أول تشغيل.';
      case SetupProbeFailure.throttled:
        return 'الطلبات تتقارب أسرع من قدرة النظام حالياً.\n'
            'انتظر قليلاً ثم أعد المحاولة.';
      case null:
        return 'يستغرق التجهيز وقتاً أطول من المعتاد.';
    }
  }

  /// التأخير غير المتوقَّع: سبب مبسّط + إعادة المحاولة + السجلات.
  ///
  /// ثلاثة أزرار لا بدّ منها: «إعادة المحاولة» تُنهي الانتظار الصامت،
  /// و«فتح مجلد السجلات» يعطي الدعم دليلاً حقيقياً، و«المتابعة على أي حال»
  /// تمنع أن يعلق المستخدم إلى ما لا نهاية إن كان الخلل في الفحص نفسه.
  Widget _buildTimeoutBlock() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          _timeoutReason,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Cairo',
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            height: 1.6,
            color: _isDark ? Colors.white.withValues(alpha: 0.90) : AppColors.textMuted,
          ),
        ),
        if (_hint != null) ...<Widget>[
          const SizedBox(height: 8),
          SelectableText(
            _hint!,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 11,
              height: 1.5,
              color: _isDark
                  ? Colors.white.withValues(alpha: 0.62)
                  : AppColors.textMuted.withValues(alpha: 0.85),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _startProbing,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('إعادة المحاولة'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _accentColor,
                side: BorderSide(
                  color: _accentColor.withValues(alpha: 0.55),
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _openLogs,
              icon: const Icon(Icons.folder_open_rounded, size: 18),
              label: const Text('فتح مجلد السجلات'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _accentColor,
                side: BorderSide(
                  color: _accentColor.withValues(alpha: 0.55),
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                if (_navigated) return;
                _navigated = true;
                _slotTimer?.cancel();
                _minimumTimer?.cancel();
                _pollTimer?.cancel();
                _goNext();
              },
              style: TextButton.styleFrom(foregroundColor: _accentColor),
              child: const Text('المتابعة على أي حال'),
            ),
          ],
        ),
      ],
    );
  }

  String get _statusText {
    if (_ready) return 'كل شيء جاهز — جارٍ فتح الشاشة';
    return _stageLabels[_stage.clamp(0, _stageLabels.length - 1)];
  }

  /// تذييل الشاشة.
  Widget _buildFooter() {
    return Text(
      // الرقم من ثابت واحد (AppVersion) بدل نصّ يدوي قد يتخلّف عن إصدار
      // الخادم والمثبّت.
      '${AppVersion.label}  •  جميع البيانات محفوظة على جهازك بأمان',
      textAlign: TextAlign.center,
      style: TextStyle(
        fontFamily: 'Cairo',
        fontSize: 11.5,
        fontWeight: FontWeight.w500,
        color: _isDark
            ? Colors.white.withValues(alpha: 0.55)
            : AppColors.textMuted.withValues(alpha: 0.85),
        height: 1.5,
      ),
    );
  }
}
