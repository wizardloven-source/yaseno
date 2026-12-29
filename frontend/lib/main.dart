import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:ya_seen_erp_flutter/routes/app_router.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/onboarding_service.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/auth_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/accounting_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/funds_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/invoicing_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/purchasing_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/theme_provider.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_theme.dart';
import 'utils/error_logger.dart';

void _handleError(Object error, StackTrace stack) {
  ErrorLogger.log('UncaughtError', error, stack);
}

/// يستورد `ui_theme` من الخادم حين لا يوجد تفضيل محلي على هذا الجهاز.
///
/// لا يفشل الإقلاع إن تعذّر الاتصال: يبقى الوضع الافتراضي (داكن).
Future<void> _adoptServerTheme(ThemeProvider themeProvider) async {
  // لا نعود مبكراً إن كان الوضع محلياً فقط: تفضيل التباين العالي يُستورد
  // مستقلاً، وقد لا يكون محفوظاً على هذا الجهاز بعد.
  if (themeProvider.hasLocalModePreference &&
      themeProvider.hasLocalHighContrastPreference &&
      themeProvider.hasLocalLanguagePreference) {
    return;
  }
  try {
    final res = await ApiService().getSettings();
    final data = res['data'] is Map
        ? Map<String, dynamic>.from(res['data'] as Map)
        : res;
    // مفاتيح الواجهة (`ui_*`) تُحفظ في قسم `advanced` لا في جذر الاستجابة
    // (settings_screen يرسلها ضمن `request.advanced`، والخادم يعيد كل مفتاح
    // محفوظ غير معروف في القائمة الافتراضية داخل `data.advanced`).
    final advanced = data['advanced'] is Map
        ? Map<String, dynamic>.from(data['advanced'] as Map)
        : const <String, dynamic>{};
    String pick(String key) {
      final v = data[key] ?? advanced[key];
      return v == null ? '' : '$v';
    }

    final value = pick('ui_theme').trim();
    if (value.isNotEmpty) await themeProvider.adoptServerMode(value);
    final hc = pick('ui_high_contrast').trim();
    if (hc.isNotEmpty) await themeProvider.adoptServerHighContrast(hc);
    // لغة الواجهة قد تصل في `advanced.ui_language` (كما يرسلها settings_screen)
    // أو داخل كتلة `ui` (نقطة `/api/settings/ui`) — نقرأ الاثنين.
    final ui = data['ui'] is Map
        ? Map<String, dynamic>.from(data['ui'] as Map)
        : const <String, dynamic>{};
    final lang = (pick('ui_language').trim().isNotEmpty
            ? pick('ui_language')
            : '${ui['language'] ?? ''}')
        .trim();
    if (lang.isNotEmpty) await themeProvider.adoptServerLanguage(lang);
  } catch (e) {
    ErrorLogger.log('ThemeSync', e, StackTrace.current);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    final Object exception = details.exception;
    ErrorLogger.log('BuildError', exception, details.stack);
    FlutterError.presentError(details);
  };
  ErrorWidget.builder = (details) => Material(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 48),
          const SizedBox(height: 12),
          Text(details.exception.toString(), textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );
  runZonedGuarded(() async {
    await ApiClient().init();
    await OnboardingService.instance.load();
    final authProvider = AuthProvider();
    final themeProvider = ThemeProvider();
    await themeProvider.load();
    // اللغة المحفوظة على الخادم تُجلب قبل أول إطار إن لم يكن على الجهاز
    // تفضيل محلي، فلا تومض الواجهة بلغة ثم تُبدَّل.
    if (!themeProvider.hasLocalLanguagePreference &&
        ApiClient().isAuthenticated) {
      final lang = await OnboardingService.instance.fetchLanguage();
      await themeProvider.adoptServerLanguage(lang);
    }
    if (ApiClient().isAuthenticated) {
      await authProvider.loadCurrentUser();
      await _adoptServerTheme(themeProvider);
    }
    runApp(MyApp(authProvider: authProvider, themeProvider: themeProvider));
  }, _handleError);
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, required this.authProvider, required this.themeProvider});

  final AuthProvider authProvider;
  final ThemeProvider themeProvider;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: authProvider),
        ChangeNotifierProvider.value(value: themeProvider),
        ChangeNotifierProvider(create: (_) => AccountingProvider()),
        ChangeNotifierProvider(create: (_) => FundsProvider()),
        ChangeNotifierProvider(create: (_) => InvoicingProvider()),
        ChangeNotifierProvider(create: (_) => PurchasingProvider()),
      ],
      child: Consumer<ThemeProvider>(
        builder: (context, themeProvider, _) => MaterialApp.router(
          title: 'YAseen ERP',
          // اللغة مصدرها `ThemeProvider` (محفوظة محلياً ومتزامنة عبر
          // `settings.ui.language`) لا ثابتاً في الشيفرة، فيكفي تبديلها من
          // الإعدادات ليُعاد بناء التطبيق باللغة والاتجاه الجديدين.
          locale: themeProvider.locale,
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: themeProvider.mode,
          // يطبّق تفضيلات المظهر المحلية (حجم الخط، عائلة الخط، الحركات)
          // على كل الشجرة دون إعادة بناء الـ Router.
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            final baseTheme = Theme.of(context);
            final hc = themeProvider.highContrast
                ? HighContrast.on
                : HighContrast.off;
            final themed = themeProvider.highContrast
                ? AppTheme.withHighContrast(baseTheme)
                : baseTheme;
            // ندمج مع أي امتداد قائم كي لا نُسقطه (القائمة اليوم فارغة،
            // لكن الدمج يجعل الإضافة المستقبلية آمنة).
            // `ThemeData.extensions` خريطة وليست قائمة، لذلك نأخذ قيمها.
            final List<ThemeExtension<dynamic>> extensions =
                <ThemeExtension<dynamic>>[];
            for (final existing in themed.extensions.values) {
              extensions.add(existing);
            }
            extensions.add(hc);
            // اتجاه الشجرة يُثبَّت هنا مرة واحدة بدل تغليف كل شاشة على حدة
            // بـ`Directionality`؛ اللغة العربية وحدها مدعومة حالياً فالاتجاه
            // rtl دائماً، والاشتقاق من `locale` يبقي الباب مفتوحاً للغات LTR.
            final rtl = themeProvider.language == 'ar';
            return Directionality(
              textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
              child: MediaQuery(
                data: mq.copyWith(
                  textScaler: TextScaler.linear(themeProvider.fontScale),
                  disableAnimations: !themeProvider.animationsEnabled,
                ),
                child: Theme(
                  data: themed
                      .copyWith(
                        textTheme: themed.textTheme
                            .apply(fontFamily: themeProvider.fontFamily),
                        primaryTextTheme: themed.primaryTextTheme
                            .apply(fontFamily: themeProvider.fontFamily),
                      )
                      // يُحقَن هنا لا في AppTheme لأن السمتين ثابتتان؛ كل
                      // مساعدات AppColors.*For(context) تقرأه من Theme.of.
                      .copyWith(extensions: extensions),
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            );
          },
          routerConfig: AppRouter.router,
          debugShowCheckedModeBanner: false,
        ),
      ),
    );
  }
}
