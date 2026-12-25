// ============================================================================
// AppColors — لوحة الألوان الموحّدة للمشروع
// ============================================================================
// قاعدة الألوان 60-30-10:
//   60%  الخلفيات/السطوح المحايدة (background, surface, surfaceContainer)
//   30%  الألوان الثانوية والثلاثية والمؤكّدات (secondary, tertiary, success,
//        warning, danger)
//   10%  اللون الأساسي (primary) للإجراءات والارتباطات والتركيز
//
// الأساسي   Primary   : #164B6E (كحلي احترافي)
// الثانوي   Secondary : #1976A8
// الخلفية   Background: #F5F6FA
// النصوص    Text      : #000000 (أسود نقي — تباين أقصى)
// الثانوية  Muted     : #1E293B
// النجاح    Success   : #1FA85B
// التحذير   Warning   : #E07B1F
// الخطر     Danger    : #D64545
// الحقول    Input     : خلفية اللون الأساسي للثيم، حدود #C3CAD4
// القائمة   Sidebar   : #090D16 (أسود عميق) بنصوص وأيقونات بيضاء
// الإجماليات Totals   : #1E3A8A / #0F296E (أزرق داكن غامق)
//
// كل الألوان المشتقة (light/dark/container) مبنية على اللوحة أعلاه.
// في الوضع الداكن تُقرأ السطوح من Theme.of(context).colorScheme.
// ============================================================================

import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  // ─── اللوحة الأساسية (المعايير الإلزامية) ──────────────────
  static const Color primary = Color(0xFF164B6E); // الأساسي (كحلي احترافي أعمق)
  static const Color secondary = Color(0xFF1976A8); // الثانوي
  static const Color background = Color(0xFFF5F6FA); // الخلفية
  static const Color textPrimary = Color(0xFF000000); // أسود نقي — أعلى تباين
  static const Color textStrong = Color(0xFF0F172A); // أسود مائل للأزرق (بديل)
  static const Color textMuted = Color(0xFF334155); // رمادي داكن مقروء
  // مُعتَّمة عمداً لتباين ≥ 4.5:1 على البطاقة البيضاء (نصوص الجداول والشارات):
  //   success 6.35:1 — warning 5.43:1 — danger/error 5.77:1
  static const Color success = Color(0xFF0B6E3B); // النجاح
  static const Color warning = Color(0xFF9A5B00); // التحذير
  static const Color danger = Color(0xFFBE2F2F); // الخطر
  static const Color inputBorder = Color(0xFF7D8B9D); // حدود الحقول — 3.47:1 على الأبيض (≥3:1 UI)

  // ─── الإجماليات (Grand Totals) ─────────────────────────────
  // أزرق داكن غامق يُبرز صف الإجمالي دون أن يتحول إلى نص عادي.
  static const Color totalAccent = Color(0xFF1E3A8A);
  static const Color totalAccentDeep = Color(0xFF0F296E);
  static const Color totalAccentContainer = Color(0xFFE8EDF9);

  // ─── مشتقات الأساسي ────────────────────────────────────────
  static const Color primaryLight = Color(0xFF2E7FB0);
  static const Color primaryDark = Color(0xFF0E3B59);
  static const Color primaryContainer = Color(0xFFE2EDF5);
  static const Color onPrimaryContainer = Color(0xFF0B2A3F);

  // ─── مشتقات الثانوي ────────────────────────────────────────
  static const Color secondaryLight = Color(0xFF55A6CF);
  static const Color secondaryDark = Color(0xFF155E84);
  static const Color secondaryContainer = Color(0xFFDCECF5);
  static const Color onSecondaryContainer = Color(0xFF0B2A3F);
  static const Color edit = secondary; // زر التعديل

  // ─── الثلاثي (لون خامس مكمّل) ──────────────────────────────
  static const Color tertiary = Color(0xFF1ABC9C);
  static const Color tertiaryContainer = Color(0xFFD4F0EA);
  static const Color onTertiaryContainer = Color(0xFF05443A);

  // ─── السطوح/الطبقات المحايدة ───────────────────────────────
  static const Color surface = Color(0xFFF5F6FA);
  static const Color surfaceVariant = Color(0xFFF1F3F7); // صفوف الجداول المتناوبة
  static const Color surfaceContainer = Color(0xFFFFFFFF);
  static const Color surfaceContainerLow = Color(0xFFF5F6FA);
  static const Color surfaceContainerHigh = Color(0xFFE8ECF2);
  static const Color outline = Color(0xFF8593A5); // حدود الجداول — 3.13:1 على الأبيض
  static const Color outlineVariant = Color(0xFFE6EAEF);

  // ─── دلالية ────────────────────────────────────────────────
  static const Color successLight = Color(0xFF27C06A);
  static const Color successContainer = Color(0xFFE8F8EE);
  static const Color warningLight = Color(0xFFF09A3C);
  static const Color warningContainer = Color(0xFFFDF2E3);
  static const Color error = Color(0xFFBE2F2F); // الخطر — 5.77:1 على الأبيض
  static const Color errorLight = Color(0xFFEB6B5F);
  static const Color errorContainer = Color(0xFFFDEAEA);
  static const Color info = Color(0xFF15658F); // المعلومات — 5.38:1 على أغمق سطح
  static const Color infoContainer = Color(0xFFE3F0F8);

  // ─── القائمة الجانبية (Sidebar) — أسود عالي التباين ─────────
  // خلفية سوداء عميقة بنصوص وأيقونات بيضاء صريحة، وحالة نشاط واضحة
  // (شريط أزرق + خلفية داكنة مضيئة) حتى يسهل تمييز العنصر الحالي.
  static const Color sidebarBackground = Color(0xFF090D16); // أسود عميق
  static const Color sidebarBackgroundSolid = Color(0xFF000000); // أسود نقي
  static const Color sidebarSelected = Color(0xFF1E3A8A); // نشاط: أزرق داكن
  static const Color sidebarHover = Color(0xFF161E2E); // مرور الفأرة
  static const Color sidebarText = Color(0xFFFFFFFF); // نص أبيض صريح
  static const Color sidebarTextSelected = Color(0xFFFFFFFF);
  static const Color sidebarTextMuted = Color(0xFFCBD5E1); // عنوان مجموعة
  static const Color sidebarIcon = Color(0xFFE2E8F0); // أيقونة شبه بيضاء
  static const Color sidebarIconSelected = Color(0xFFFFFFFF);
  static const Color sidebarDivider = Color(0xFF1E293B);
  static const Color sidebarSectionHeader = Color(0xFF94A3B8);
  static const Color sidebarAccent = Color(0xFF3B82F6); // شريط النشاط

  // ─── البطاقات (Cards) ──────────────────────────────────────
  static const Color cardBackground = Color(0xFFFFFFFF); // خلفية بيضاء
  static const Color cardShadow = Color(0x0F000000); // 0 2px 12px rgba(0,0,0,0.06)
  static const Color cardBorder = Color(0xFFC8D2DE); // حدّ البطاقة — واضح بهدوء (1.53:1، زخرفي)

  // ─── النصوص (محدّثة للوضع النهاري: تباين أقصى) ───────
  static const Color textSecondary = Color(0xFF334155); // رمادي داكن مقروء 8:1
  static const Color textHint = Color(0xFF475569); // تلميحات مقروءة
  static const Color textOnPrimary = Color(0xFFFFFFFF);

  // ─── الخلفيات ──────────────────────────────────────────────
  static const Color backgroundLight = Color(0xFFFFFFFF);

  // ─── ألوان أزرار الإجراءات (الموحدة) ───────────────────────
  static const Color buttonCancel = Color(0xFF95A5A6); // زر الإلغاء

  // ─── التدرّجات (Gradients) ─────────────────────────────────
  static const LinearGradient primaryGradient = LinearGradient(
    colors: [primary, primaryLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient headerGradient = LinearGradient(
    colors: [primaryDark, primary, primaryLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient successGradient = LinearGradient(
    colors: [success, successLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient warningGradient = LinearGradient(
    colors: [warning, warningLight],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // ─── ألوان بطاقات لوحة التحكم (Dashboard) ──────────────────
  static const Color dashboardBlue = Color(0xFF1A5276);
  static const Color dashboardGreen = Color(0xFF27AE60);
  static const Color dashboardOrange = Color(0xFFE67E22);
  static const Color dashboardPurple = Color(0xFF8E44AD);
  static const Color dashboardTeal = Color(0xFF16A085);
  static const Color dashboardRed = Color(0xFFE74C3C);

  // ═══════════════════════════════════════════════════════════════════════
  // لوحة الوضع الداكن — Slate الاحترافية (مريحة للعين للعمل المحاسبي الطويل)
  // ═══════════════════════════════════════════════════════════════════════
  // تدرّج Slate من Tailwind، معدّل لتباين WCAG AA على النصوص:
  //   الخلفية العميقة  #0F172A (Slate 900)
  //   البطاقات         #1E293B (Slate 800)
  //   السطوح المرتفعة  #273449 (بين 800 و700)
  //   الحدود الناعمة   #334155 (Slate 700)
  //   الأساسي          #2563EB (أزرق احترافي، تباين 5.17:1 مع النص الأبيض فوقه)
  //   الأساسي للنصوص   #7CB3FC (أزرق فاتح، 6.76:1 على Slate 800)
  //   النص الأساسي     #F8FAFC (Slate 50)
  //   النص الثانوي     #94A3B8 (Slate 400)
  //   النص الخافت      #8B9AB0 (5.12:1 على Slate 800 بدل 3.07:1 السابق)
  // ─────────────────────────────────────────────────────────────────────
  static const Color darkBackground = Color(0xFF0F172A); // Slate 900
  static const Color darkSurface = Color(0xFF1E293B); // Slate 800 — البطاقات
  static const Color darkSurfaceElevated = Color(0xFF273449); // سطوح مرتفعة
  static const Color darkSurfaceSunken = Color(0xFF0B1220); // خلفية أعمق (جداول)
  static const Color darkBorder = Color(0xFF6B7E9C); // 3.55:1 على البطاقة، 3.04:1 على المرتفع
  static const Color darkBorderSubtle = Color(0xFF1E293B); // حدود داخلية خفيفة
  static const Color darkTextPrimary = Color(0xFFF8FAFC); // Slate 50
  static const Color darkTextSecondary = Color(0xFF94A3B8); // Slate 400
  static const Color darkTextHint = Color(0xFF94A3B8); // 4.89:1 على elevated — 5.71:1 على البطاقة
  static const Color darkPrimary = Color(0xFF2563EB); // Blue 600 — خلفية الأزرار مع نص أبيض
  static const Color darkPrimaryHover = Color(0xFF60A5FA); // Blue 400
  /// أزرق فاتح مخصّص للنصوص والأيقونات على السطوح الداكنة (6.76:1).
  static const Color darkPrimaryText = Color(0xFF7CB3FC);
  static const Color darkPrimaryContainer = Color(0xFF1E3A5F);
  static const Color darkSidebar = Color(0xFF111C2E); // أغمق من البطاقات قليلاً
  static const Color darkSidebarSelected = Color(0xFF1E3A5F);
  static const Color darkSidebarHover = Color(0xFF1A2637);
  static const Color darkTableRowAlt = Color(0xFF16202F); // صفوف متناوبة
  static const Color darkTableHover = Color(0xFF22304A); // تمييز صف عند المرور
  static const Color darkTotalAccent = Color(0xFF93C5FD); // أزرق فاتح للإجماليات
  static const Color darkTotalContainer = Color(0xFF1E3A5F); // خلفية صف الإجمالي

  // ─── الدلالية في الوضع الداكن (مشرقة لتباين كافٍ) ──────────
  static const Color darkSuccess = Color(0xFF10B981); // Emerald 500
  static const Color darkSuccessContainer = Color(0xFF064E3B);
  static const Color darkWarning = Color(0xFFF59E0B); // Amber 500
  static const Color darkWarningContainer = Color(0xFF78350F);
  static const Color darkDanger = Color(0xFFF87171); // Red 400 — 5.29:1 على Slate 800
  static const Color darkDangerContainer = Color(0xFF7F1D1D);
  static const Color darkInfo = Color(0xFF38BDF8); // Sky 400
  static const Color darkInfoContainer = Color(0xFF0C4A6E);
  /// الثانوي في الوضع الداكن — للنصوص والأيقونات (5.75:1 على Slate 800).
  /// مشتق من عائلة الثانوي النهاري (#1976A8) لا من الأساسي، ليبقى مميّزاً عن
  /// [darkPrimaryText] وعن [darkInfo].
  static const Color darkSecondary = Color(0xFF60A5FA); // Blue 400
  /// حاوية الثانوي في الوضع الداكن (خلفية شارة/صورة رمزية) — أزرق عميق
  /// بدل اللوحة الفاتحة #DCECF5 التي تُحدث وهجاً داخل الواجهة الليلية.
  static const Color darkSecondaryContainer = Color(0xFF1E3A5F);

  // ═══════════════════════════════════════════════════════════════════════
  // الدلالية الموحّدة (الوضع النهاري) — تُستخدم للتقارير والمؤشرات
  // ═══════════════════════════════════════════════════════════════════════
  static const Color semanticIncome = Color(0xFF10B981); // مقبوضات / أرباح
  static const Color semanticExpense = Color(0xFFEF4444); // مدفوعات / خسائر
  static const Color semanticDraft = Color(0xFFF59E0B); // مسودات / تنبيه
  static const Color semanticPosted = Color(0xFF10B981); // مُرحَّل
  static const Color semanticOverdue = Color(0xFFEF4444); // متأخر
  static const Color semanticPending = Color(0xFFF59E0B); // معلّق

  // ─── محتوى الحاويات الدلالية (نهاري) ───────────────────────
  static const Color semanticIncomeContainer = Color(0xFFD1FAE5);
  static const Color semanticExpenseContainer = Color(0xFFFEE2E2);
  static const Color semanticDraftContainer = Color(0xFFFEF3C7);

  // ═══════════════════════════════════════════════════════════════════════
  // لوحة التباين العالي (WCAG AAA حيثما أمكن: ≥ 7:1 للنص العادي)
  // ═══════════════════════════════════════════════════════════════════════
  // التباين العالي لا يغيّر الهوية بل يشدّها: خلفية بيضاء/سوداء شبه صريحة،
  // نص أسود/أبيض صريح، وحدود ≥ 3:1 تُرى بلا لون، وأزرق أساسي معتّم يبلغ
  // 8.6:1 نصّاً على الأبيض. الحدود الزخرفية (outlineVariant/cardBorder) هي
  // أوّل ما يضيع على شاشة رديئة أو لقارئ ضعيف البصر، وهي جوهر هذا الوضع.

  // ─── نهاري عالي التباين ───────────────────────────────────
  static const Color hcLightBackground = Color(0xFFFFFFFF); // خلفية بيضاء صريحة
  static const Color hcLightSurface = Color(0xFFFFFFFF);
  static const Color hcLightBorder = Color(0xFF000000); // حدّ أسود كامل (21:1)
  static const Color hcLightText = Color(0xFF000000); // أسود صريح (21:1)
  static const Color hcLightTextMuted = Color(0xFF1F2937); // 14.7:1 — لا رمادي فاتح
  static const Color hcLightPrimary = Color(0xFF0B3C5D); // 8.6:1 على الأبيض
  static const Color hcLightPrimaryText = Color(0xFF0B3C5D); // 8.6:1 كنص

  // ─── ليلي عالي التباين ────────────────────────────────────
  static const Color hcDarkBackground = Color(0xFF000000); // أسود صريح
  static const Color hcDarkSurface = Color(0xFF0A0A0A); // سطح بالكاد يفترق
  static const Color hcDarkBorder = Color(0xFFF8FAFC); // حدّ أبيض (19.9:1)
  static const Color hcDarkText = Color(0xFFFFFFFF); // أبيض صريح (21:1)
  static const Color hcDarkTextMuted = Color(0xFFE2E8F0); // 17.2:1
  static const Color hcDarkPrimary = Color(0xFF60A5FA); // خلفية زر (5.75:1 مع نص داكن)
  static const Color hcDarkPrimaryText = Color(0xFF93C5FD); // 9.1:1 نصّاً على الأسود

  // ═══════════════════════════════════════════════════════════════════════
  // مساعدات حسب السمة — للاستخدام داخل build() حين يلزم لون صريح
  // ═══════════════════════════════════════════════════════════════════════
  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  /// هل وضع التباين العالي مُفعّل على هذا الجهاز؟
  ///
  /// يُحقَن عبر [HighContrast] في `MaterialApp.builder` (main.dart) من
  /// `ThemeProvider.highContrast`، لأن `ThemeData` ثابت (`static get`) ولا
  /// يستطيع قراءة تفضيل المستخدم بنفسه.
  static bool isHighContrast(BuildContext context) =>
      Theme.of(context).extension<HighContrast>()?.enabled ?? false;

  /// خلفية الشاشة (Scaffold).
  static Color scaffoldFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkBackground : hcLightBackground;
    }
    return isDark(context) ? darkBackground : background;
  }

  /// سطح البطاقة.
  static Color surfaceFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkSurface : hcLightSurface;
    }
    return isDark(context) ? darkSurface : cardBackground;
  }

  /// حدود البطاقة.
  static Color borderFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkBorder : hcLightBorder;
    }
    return isDark(context) ? darkBorder : cardBorder;
  }

  /// النص الأساسي.
  static Color textFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkText : hcLightText;
    }
    return isDark(context) ? darkTextPrimary : textPrimary;
  }

  /// النص الثانوي.
  static Color textMutedFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkTextMuted : hcLightTextMuted;
    }
    return isDark(context) ? darkTextSecondary : textSecondary;
  }

  /// اللون الأساسي للعلامة.
  static Color primaryFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkPrimary : hcLightPrimary;
    }
    return isDark(context) ? darkPrimary : primary;
  }

  /// اللون الأساسي عند استخدامه **نصّاً أو أيقونة** على سطح الشاشة.
  /// الداكن يستخدم أزرق فاتحاً (6.76:1) لأن [darkPrimary] الخلفي لا يكفي كنص.
  static Color primaryTextFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkPrimaryText : hcLightPrimaryText;
    }
    return isDark(context) ? darkPrimaryText : primary;
  }

  /// النجاح.
  static Color successFor(BuildContext context) =>
      isDark(context) ? darkSuccess : success;

  /// التحذير.
  static Color warningFor(BuildContext context) =>
      isDark(context) ? darkWarning : warning;

  /// الخطر.
  static Color dangerFor(BuildContext context) =>
      isDark(context) ? darkDanger : danger;

  /// معلومات.
  static Color infoFor(BuildContext context) =>
      isDark(context) ? darkInfo : secondary;

  /// اللون الثانوي عند استخدامه **نصّاً أو أيقونة** على سطح الشاشة.
  /// الداكن يستخدم أزرق فاتحاً (7.55:1 على darkSurface) لأن [secondary] الأصلي
  /// يعطي 2.92:1 فقط على السطح الداكن.
  static Color secondaryFor(BuildContext context) =>
      isDark(context) ? darkSecondary : secondary;

  /// حاوية اللون الثانوي (خلفية شارة/صورة رمزية).
  /// الداكن يستخدم أزرق عميقاً لتفادي الوهج الأبيض داخل الواجهة الليلية.
  static Color secondaryContainerFor(BuildContext context) =>
      isDark(context) ? darkSecondaryContainer : secondaryContainer;

  /// حاوية دلالية (خلفية شارة) للنجاح.
  static Color successContainerFor(BuildContext context) =>
      isDark(context) ? darkSuccessContainer : semanticIncomeContainer;

  /// حاوية دلالية (خلفية شارة) للخطر.
  static Color dangerContainerFor(BuildContext context) =>
      isDark(context) ? darkDangerContainer : semanticExpenseContainer;

  /// حاوية دلالية (خلفية شارة) للتحذير.
  static Color warningContainerFor(BuildContext context) =>
      isDark(context) ? darkWarningContainer : semanticDraftContainer;

  // ─── مساعدات القائمة الجانبية السوداء ─────────────────────
  // القائمة سوداء في الوضعين، لذا لا تتغيّر قيمها حسب السمة.
  static Color get sidebarBg => sidebarBackground;
  static Color get sidebarSelectedBg => sidebarSelected;
  static Color get sidebarHoverBg => sidebarHover;

  // ─── مساعدات الإجماليات (Grand Totals) ────────────────────
  /// لون نص صف الإجمالي (أزرق داكن غامق).
  static Color totalAccentFor(BuildContext context) =>
      isDark(context) ? darkTotalAccent : totalAccent;

  /// لون خلفية صف الإجمالي.
  static Color totalContainerFor(BuildContext context) =>
      isDark(context) ? darkTotalContainer : totalAccentContainer;

  // ─── مساعدات صفوف الجداول (تظليل متبادل واضح) ──────────────
  /// خلفية الصف المتبادل (الزوجي) في الجداول — تباين كافٍ في الوضعين.
  static Color tableRowAltFor(BuildContext context) =>
      isDark(context) ? darkTableRowAlt : const Color(0xFFF1F5F9);

  /// خلفية الصف عند المرور عليه (Hover) في الجداول.
  static Color tableHoverFor(BuildContext context) =>
      isDark(context) ? darkTableHover : const Color(0xFFE2E8F0);

  // ─── مساعدات حقول الإدخال عالية التباين ───────────────────
  /// نص القيمة المُدخلة داخل الحقل — أسود نقي في الوضع النهاري.
  static Color fieldTextFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkText : hcLightText;
    }
    return isDark(context) ? darkTextPrimary : textPrimary;
  }

  /// عنوان الحقل (Label) — أسود نقي في الوضع النهاري.
  static Color fieldLabelFor(BuildContext context) {
    if (isHighContrast(context)) {
      return isDark(context) ? hcDarkTextMuted : hcLightTextMuted;
    }
    return isDark(context) ? darkTextSecondary : textStrong;
  }
}

/// علامة تفضيل التباين العالي داخل شجرة الـWidgets.
///
/// تُحقَن في `MaterialApp.builder` من `main.dart` لأن `AppTheme.light` /
/// `AppTheme.dark` ثابتتان (`static get`) ولا تصلان إلى `ThemeProvider`.
/// بفضل هذا التجسيد تستطيع كل مساعدات [AppColors] أن تقرأ التفضيل من
/// `Theme.of(context)` مباشرةً، فلا تعتمد على حالة عامة قابلة للتسرّب بين
/// الاختبارات ولا تحتاج أي شاشة إلى تمرير راية إضافية.
@immutable
class HighContrast extends ThemeExtension<HighContrast> {
  const HighContrast({required this.enabled});

  /// التفضيل الحالي للمستخدم.
  final bool enabled;

  /// نسخة مُطبَّقة على الوضع المطلوب — تُستخدم عند بناء السمتين معاً.
  static const HighContrast on = HighContrast(enabled: true);
  static const HighContrast off = HighContrast(enabled: false);

  @override
  HighContrast copyWith({bool? enabled}) =>
      HighContrast(enabled: enabled ?? this.enabled);

  @override
  HighContrast lerp(covariant ThemeExtension<HighContrast>? other, double t) {
    if (other is! HighContrast) return this;
    // التباين العالي تفضيل ثنائي لا متدرّج ولا يقبل الانتقال الناعم:
    // الانتقال النصفي بين «مفعّل» و«معطّل» يعني تبايناً أسوأ من الاثنين.
    return t < 0.5 ? this : other;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is HighContrast && other.enabled == enabled);

  @override
  int get hashCode => enabled.hashCode;
}
