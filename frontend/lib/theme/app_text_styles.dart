import 'package:flutter/material.dart';
import 'app_colors.dart';

/// ألوان الوضع الداكن
class DarkText {
  DarkText._();
  static const Color text = Color(0xFFF8FAFC); // Slate 50
  static const Color textLight = Color(0xFF94A3B8); // Slate 400
  static const Color hint = Color(0xFF64748B); // Slate 500
  static const Color primary = Color(0xFF3B82F6); // Blue 500
  static const Color success = Color(0xFF10B981); // Emerald 500
  static const Color warning = Color(0xFFF59E0B); // Amber 500
  static const Color danger = Color(0xFFEF4444); // Red 500
}

/// أرقام جدولية (Tabular Figures) — تضمن محاذاة الفواصل العشرية عمودياً
/// في الجداول والتقارير المالية. تُستخدم مع كل نص رقمي/مالي.
const List<FontFeature> kTabularFigures = <FontFeature>[
  FontFeature.tabularFigures(),
];

class AppTextStyles {
  AppTextStyles._();

  static const String _fontFamily = 'Cairo';

  // ─── Display ────────────────────────────────────────────────
  static const TextStyle displayLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 32,
    fontWeight: FontWeight.w700,
    height: 1.2,
    color: AppColors.textPrimary,
  );

  static const TextStyle displayMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 28,
    fontWeight: FontWeight.w700,
    height: 1.25,
    color: AppColors.textPrimary,
  );

  static const TextStyle displaySmall = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 1.3,
    color: AppColors.textPrimary,
  );

  // ─── H2 عنوان قسم (20px SemiBold) ───────────────────────────
  static const TextStyle headlineLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 1.3,
    color: AppColors.textPrimary,
  );

  static const TextStyle headlineMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 1.35,
    color: AppColors.textPrimary,
  );

  static const TextStyle headlineSmall = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: AppColors.textPrimary,
  );

  // ─── Title ──────────────────────────────────────────────────
  static const TextStyle titleLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: AppColors.textPrimary,
  );

  static const TextStyle titleMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.5,
    color: AppColors.textPrimary,
  );

  static const TextStyle titleSmall = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.5,
    color: AppColors.textPrimary,
  );

  // ─── Body (P, TD, LI: 16px Regular) ─────────────────────────
  static const TextStyle bodyLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 16,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: AppColors.textPrimary,
  );

  static const TextStyle bodyMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: AppColors.textPrimary,
  );

  // ─── نص مساعد (مثل التواريخ: 13px Regular - كان w300 باهتاً) ─
  static const TextStyle bodySmall = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: AppColors.textSecondary,
  );

  // ─── Label ──────────────────────────────────────────────────
  static const TextStyle labelLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: AppColors.textPrimary,
  );

  static const TextStyle labelMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: AppColors.textSecondary,
  );

  static const TextStyle labelSmall = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: AppColors.textSecondary,
  );

  // ─── Stat/Card Specific ─────────────────────────────────────
  static const TextStyle statValue = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 1.2,
    color: AppColors.primary,
    fontFeatures: kTabularFigures,
  );

  static const TextStyle statLabel = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.3,
    color: AppColors.textSecondary,
  );

  // ─── Price/Money (22px Bold بلون الأساسي) — أرقام جدولية ────
  static const TextStyle moneyLarge = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 22,
    fontWeight: FontWeight.w700,
    height: 1.2,
    color: AppColors.primary,
    fontFeatures: kTabularFigures,
  );

  static const TextStyle moneyMedium = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.3,
    color: AppColors.textPrimary,
    fontFeatures: kTabularFigures,
  );

  /// نمط النصوص الرقمية داخل خلايا الجداول (كشف الحساب، ميزان المراجعة...).
  static const TextStyle moneyCell = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.3,
    color: AppColors.textPrimary,
    fontFeatures: kTabularFigures,
  );

  /// نمط رأس عمود في الجدول الموحّد.
  static const TextStyle tableHeader = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w700,
    height: 1.4,
    letterSpacing: 0.2,
    color: AppColors.textSecondary,
  );

  // ─── Chip/Badge ────────────────────────────────────────────
  static const TextStyle chip = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    height: 1.3,
  );

  // ─── Navigation ─────────────────────────────────────────────
  static const TextStyle navItem = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 1.4,
  );

  static const TextStyle navItemSelected = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.4,
  );

  static const TextStyle sectionHeader = TextStyle(
    fontFamily: _fontFamily,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.4,
    letterSpacing: 0.5,
  );

  // ═══════════════════════════════════════════════════════════════
  // أدوات مساعدة للوضع الداكن — تُرجع ألوان بيضاء/ملونة على خلفية سوداء
  // ═══════════════════════════════════════════════════════════════
  static bool _isDark(BuildContext context) => Theme.of(context).brightness == Brightness.dark;

  static TextStyle bodyLargeFor(BuildContext context) =>
      bodyLarge.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle bodyMediumFor(BuildContext context) =>
      bodyMedium.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle bodySmallFor(BuildContext context) =>
      bodySmall.copyWith(color: _isDark(context) ? DarkText.textLight : AppColors.textSecondary);

  static TextStyle titleLargeFor(BuildContext context) =>
      titleLarge.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle titleMediumFor(BuildContext context) =>
      titleMedium.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle labelLargeFor(BuildContext context) =>
      labelLarge.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle labelMediumFor(BuildContext context) =>
      labelMedium.copyWith(color: _isDark(context) ? DarkText.textLight : AppColors.textSecondary);

  static TextStyle statValueFor(BuildContext context) =>
      statValue.copyWith(color: _isDark(context) ? DarkText.primary : AppColors.primary);

  static TextStyle statLabelFor(BuildContext context) =>
      statLabel.copyWith(color: _isDark(context) ? DarkText.textLight : AppColors.textSecondary);

  static TextStyle moneyLargeFor(BuildContext context) =>
      moneyLarge.copyWith(color: _isDark(context) ? DarkText.primary : AppColors.primary);

  static TextStyle moneyMediumFor(BuildContext context) =>
      moneyMedium.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle moneyCellFor(BuildContext context) =>
      moneyCell.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle tableHeaderFor(BuildContext context) =>
      tableHeader.copyWith(color: _isDark(context) ? DarkText.textLight : AppColors.textSecondary);

  static TextStyle headlineSmallFor(BuildContext context) =>
      headlineSmall.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle titleSmallFor(BuildContext context) =>
      titleSmall.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle displaySmallFor(BuildContext context) =>
      displaySmall.copyWith(color: _isDark(context) ? DarkText.text : AppColors.textPrimary);

  static TextStyle hintFor(BuildContext context) =>
      bodyMedium.copyWith(color: _isDark(context) ? DarkText.hint : AppColors.textHint);
}
