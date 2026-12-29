import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// إدارة المظهر: الوضع (فاتح/داكن/تلقائي) + حجم الخط + عائلة الخط +
/// سرعة الحركات — مع حفظ كل ذلك محلياً على الجهاز.
///
/// ملاحظة معمارية: هذه التفضيلات **محلية** (SharedPreferences) لأنها تخصّ
/// الجهاز/المستخدم الحالي، بينما تُحفظ نسخة منها في الخادم ضمن `ui_*`
/// لتبقى متزامنة عند تغيير الجهاز.
class ThemeProvider extends ChangeNotifier {
  static const String prefsModeKey = 'app_theme_mode';
  static const String prefsFontScaleKey = 'app_font_scale';
  static const String prefsFontFamilyKey = 'app_font_family';
  static const String prefsAnimationsKey = 'app_animations_enabled';
  static const String prefsAnimationSpeedKey = 'app_animation_speed';
  static const String prefsHighContrastKey = 'app_high_contrast';
  static const String prefsHighContrastStoredKey = 'app_high_contrast_stored';
  static const String prefsLanguageKey = 'app_ui_language';
  static const String prefsLanguageStoredKey = 'app_ui_language_stored';

  /// لغات الواجهة المدعومة فعلياً.
  ///
  /// نصوص الواجهة مكتوبة بالعربية مباشرةً ولا توجد ملفات ترجمة بعد، فالقائمة
  /// محصورة بالعربية: أي قيمة أخرى تُهمَل بدل عرض واجهة نصف مترجَمة. حين
  /// تُضاف ملفات `l10n` تُضاف `'en'` هنا فيعمل التبديل بلا تغيير في `main.dart`.
  static const List<String> availableLanguages = <String>['ar'];

  /// الخطوط المتاحة فعلياً في `pubspec.yaml` (assets/fonts/).
  /// إضافة عائلة جديدة تتطلب ملفّ خطوط + إعلانه في pubspec ثم إضافته هنا.
  static const List<String> availableFontFamilies = <String>['Cairo'];

  /// حدود حجم الخط المسموحة (نسبة إلى الحجم الافتراضي).
  static const double minFontScale = 0.85;
  static const double maxFontScale = 1.30;

  /// الوضع الافتراضي داكن: هوية YAseen ليلية، والوضع الفاتح خيار صريح
  /// للمستخدم. الافتراضي `system` كان يجعل التطبيق يفتح فاتحاً على أي
  /// جهاز إعداداته الفاتحة، فيخالف الهوية من أول إطار.
  ThemeMode _mode = ThemeMode.dark;
  double _fontScale = 1.0;
  String _fontFamily = 'Cairo';
  bool _animationsEnabled = true;
  int _animationSpeed = 1; // 0 = بطيء، 1 = عادي، 2 = سريع

  /// هل وُجد تفضيل مظهر محفوظ على هذا الجهاز؟
  ///
  /// عند `false` يجوز استيراد `ui_theme` من الخادم كافتراضي أول مرة؛
  /// وعند `true` يبقى اختيار المستخدم المحلي هو الحاكم ولا يُدهس.
  bool _modeStoredLocally = false;

  /// تباين عالٍ: يشدّ النصوص والحدود والخلفيات إلى أقصى تباين WCAG.
  ///
  /// مستقلّ عن [mode] كي يستطيع مستخدم ضعيف البصر تفعيله فوق الوضعين
  /// الفاتح والداكن دون فقد تفضيله الأصلي.
  bool _highContrast = false;

  /// هل حُفظ التفضيل محلياً؟ يمنع دهس اختيار المستخدم من الخادم لاحقاً.
  bool _highContrastStoredLocally = false;

  /// لغة الواجهة النشطة — تُشتقّ منها `Locale` في `MaterialApp`، ومنها يأتي
  /// اتجاه الشجرة (RTL للعربية). محلية على الجهاز مثلها مثل بقية تفضيلات
  /// المظهر، ونُسختها السحابية في `settings.ui.language`.
  String _language = 'ar';

  /// هل حُفظت اللغة محلياً؟ مثل [hasLocalModePreference]: يمنع دهس اختيار
  /// المستخدم المحلي بلغة الخادم عند الإقلاع.
  bool _languageStoredLocally = false;

  ThemeMode get mode => _mode;
  double get fontScale => _fontScale;
  String get fontFamily => _fontFamily;
  bool get animationsEnabled => _animationsEnabled;
  int get animationSpeed => _animationSpeed;
  bool get hasLocalModePreference => _modeStoredLocally;
  bool get highContrast => _highContrast;
  bool get hasLocalHighContrastPreference => _highContrastStoredLocally;

  /// لغة الواجهة الحالية (`ar` حالياً؛ انظر [availableLanguages]).
  String get language => _language;

  /// `Locale` الجاهز لتمريره إلى `MaterialApp.router`.
  Locale get locale => Locale(_language);

  bool get hasLocalLanguagePreference => _languageStoredLocally;

  /// معامل زمن الحركات: يُطبَّق عالمياً عبر [timeDilation].
  double get animationFactor {
    switch (_animationSpeed) {
      case 0:
        return 1.6;
      case 2:
        return 0.6;
      default:
        return 1.0;
    }
  }

  String get modeAsString {
    switch (_mode) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      default:
        return 'system';
    }
  }

  String get animationSpeedLabel {
    switch (_animationSpeed) {
      case 0:
        return 'بطيئة';
      case 2:
        return 'سريعة';
      default:
        return 'عادية';
    }
  }

  /// يقرأ كل التفضيلات المحفوظة عند بدء التشغيل.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefsModeKey);
      _modeStoredLocally = saved != null;
      switch (saved) {
        case 'light':
          _mode = ThemeMode.light;
          break;
        case 'dark':
          _mode = ThemeMode.dark;
          break;
        case 'system':
          _mode = ThemeMode.system;
          break;
        default:
          // لا تفضيل محفوظ (تثبيت جديد أو مستخدم لم يغيّر الوضع):
          // نبدأ داكنين بدل اتباع نظام التشغيل.
          _mode = ThemeMode.dark;
      }
      _fontScale = _clampScale(prefs.getDouble(prefsFontScaleKey) ?? 1.0);
      final family = prefs.getString(prefsFontFamilyKey);
      if (family != null && availableFontFamilies.contains(family)) {
        _fontFamily = family;
      }
      _animationsEnabled = prefs.getBool(prefsAnimationsKey) ?? true;
      final speed = prefs.getInt(prefsAnimationSpeedKey) ?? 1;
      _animationSpeed = speed.clamp(0, 2);
      _highContrast = prefs.getBool(prefsHighContrastKey) ?? false;
      _highContrastStoredLocally =
          prefs.getBool(prefsHighContrastStoredKey) ?? false;
      final language = prefs.getString(prefsLanguageKey);
      if (language != null && availableLanguages.contains(language)) {
        _language = language;
      }
      _languageStoredLocally = prefs.getBool(prefsLanguageStoredKey) ?? false;
      _applyDilation();
      notifyListeners();
    } catch (_) {}
  }

  /// يضبط الوضع من قيمة نصية ('system' / 'light' / 'dark') ويحفظه محلياً.
  Future<void> setMode(String value) async {
    switch (value) {
      case 'light':
        _mode = ThemeMode.light;
        break;
      case 'system':
        _mode = ThemeMode.system;
        break;
      default:
        // 'dark' وأي قيمة غير معروفة ⇒ الوضع الليلي (الافتراضي الآمن).
        _mode = ThemeMode.dark;
    }
    notifyListeners();
    await _persist((p) => p.setString(prefsModeKey, value));
    _modeStoredLocally = true;
  }

  /// يستورد المظهر من الخادم (`ui_theme` من `GET /api/settings`) **مرة واحدة**.
  ///
  /// يُستدعى بعد نجاح تسجيل الدخول/الاستعادة فقط: إن وُجد تفضيل محلي على هذا
  /// الجهاز فهو الحاكم ولا يُغيَّر شيء. الهدف أن يفتح مستخدم على جهاز جديد
  /// بالوضع الذي اختاره على جهازه السابق دون إعادة ضبط يدوية.
  Future<void> adoptServerMode(String? value) async {
    if (_modeStoredLocally) return;
    final normalized = value?.trim().toLowerCase();
    if (normalized == null) return;
    // `highContrast` ليس وضعاً في `ThemeMode` بل راية مستقلة ([highContrast])؛
    // نُقبله هنا كي لا يُسقَط تفضيل مستخدم استعمله على جهاز آخر: الوضع يبقى
    // داكن والتباين العالي يُفعَّل.
    const allowed = <String>{'light', 'dark', 'system', 'highContrast'};
    if (!allowed.contains(normalized)) return;
    if (normalized == 'highContrast') {
      _mode = ThemeMode.dark;
      _highContrast = true;
      _highContrastStoredLocally = true;
      _modeStoredLocally = true;
      notifyListeners();
      await _persist((p) async {
        await p.setString(prefsModeKey, 'dark');
        await p.setBool(prefsHighContrastKey, true);
        await p.setBool(prefsHighContrastStoredKey, true);
      });
      return;
    }
    switch (normalized) {
      case 'light':
        _mode = ThemeMode.light;
        break;
      case 'system':
        _mode = ThemeMode.system;
        break;
      default:
        _mode = ThemeMode.dark;
    }
    _modeStoredLocally = true;
    notifyListeners();
    await _persist((p) => p.setString(prefsModeKey, normalized));
  }

  /// حجم الخط نسبةً (0.85 – 1.30).
  Future<void> setFontScale(double value) async {
    final next = _clampScale(value);
    if (next == _fontScale) return;
    _fontScale = next;
    notifyListeners();
    await _persist((p) => p.setDouble(prefsFontScaleKey, next));
  }

  /// تفعيل/تعطيل التباين العالي — يُطبَّق فوراً على كل الشاشات.
  Future<void> setHighContrast(bool value) async {
    if (value == _highContrast) return;
    _highContrast = value;
    _highContrastStoredLocally = true;
    notifyListeners();
    await _persist((p) async {
      await p.setBool(prefsHighContrastKey, value);
      await p.setBool(prefsHighContrastStoredKey, true);
    });
  }

  /// يستورد تفضيل التباين العالي من الخادم (`ui_high_contrast`) مرة واحدة.
  ///
  /// كـ[adoptServerMode]: التفضيل المحلي الحاكم لا يُدهس، والقيم غير
  /// المفهومة تُهمَل بصمت بدل اعتماد حال غير معروفة.
  Future<void> adoptServerHighContrast(String? value) async {
    if (_highContrastStoredLocally) return;
    final normalized = value?.trim().toLowerCase();
    if (normalized == null) return;
    if (normalized != 'true' && normalized != 'false') return;
    final next = normalized == 'true';
    if (next == _highContrast) {
      _highContrastStoredLocally = true;
      return;
    }
    _highContrast = next;
    _highContrastStoredLocally = true;
    notifyListeners();
    await _persist((p) async {
      await p.setBool(prefsHighContrastKey, next);
      await p.setBool(prefsHighContrastStoredKey, true);
    });
  }

  /// عائلة الخط — تُقبل فقط إن كانت من [availableFontFamilies].
  Future<void> setFontFamily(String value) async {
    if (!availableFontFamilies.contains(value)) return;
    if (value == _fontFamily) return;
    _fontFamily = value;
    notifyListeners();
    await _persist((p) => p.setString(prefsFontFamilyKey, value));
  }

  /// تبديل لغة الواجهة — يُقبل فقط ما كان في [availableLanguages].
  ///
  /// يحفظ التفضيل محلياً ويُشعر المستمعين فيُعاد بناء `MaterialApp` باللغة
  /// الجديدة، ومنها يتغيّر اتجاه الشجرة كلها بلا إعادة تشغيل.
  Future<void> setLanguage(String value) async {
    final normalized = value.trim().toLowerCase();
    if (!availableLanguages.contains(normalized)) return;
    if (normalized == _language) return;
    _language = normalized;
    _languageStoredLocally = true;
    notifyListeners();
    await _persist((p) async {
      await p.setString(prefsLanguageKey, normalized);
      await p.setBool(prefsLanguageStoredKey, true);
    });
  }

  /// يستورد لغة الواجهة من الخادم (`ui_language`) مرة واحدة.
  ///
  /// كـ[adoptServerMode]: التفضيل المحلي الحاكم لا يُدهس، واللغة غير المدعومة
  /// تُهمَل بصمت فيبقى الافتراضي عربياً.
  Future<void> adoptServerLanguage(String? value) async {
    if (_languageStoredLocally) return;
    final normalized = value?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return;
    if (!availableLanguages.contains(normalized)) return;
    if (normalized == _language) {
      _languageStoredLocally = true;
      return;
    }
    _language = normalized;
    _languageStoredLocally = true;
    notifyListeners();
    await _persist((p) async {
      await p.setString(prefsLanguageKey, normalized);
      await p.setBool(prefsLanguageStoredKey, true);
    });
  }

  /// تفعيل/تعطيل الحركات والانتقالات.
  Future<void> setAnimationsEnabled(bool value) async {
    if (value == _animationsEnabled) return;
    _animationsEnabled = value;
    _applyDilation();
    notifyListeners();
    await _persist((p) => p.setBool(prefsAnimationsKey, value));
  }

  /// سرعة الحركات: 0 بطيئة، 1 عادية، 2 سريعة.
  Future<void> setAnimationSpeed(int value) async {
    final next = value.clamp(0, 2);
    if (next == _animationSpeed) return;
    _animationSpeed = next;
    _applyDilation();
    notifyListeners();
    await _persist((p) => p.setInt(prefsAnimationSpeedKey, next));
  }

  double _clampScale(double value) => value.clamp(minFontScale, maxFontScale);

  void _applyDilation() {
    // تعطيل الحركات يوقف الحركات الضمنية عبر MediaQuery.disableAnimations
    // (المُطبَّق في main.dart)، والسرعة تُطبَّق عالمياً على كل Ticker.
    timeDilation = _animationsEnabled ? animationFactor : 1.0;
  }

  Future<void> _persist(Future<void> Function(SharedPreferences) write) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await write(prefs);
    } catch (_) {}
  }
}
