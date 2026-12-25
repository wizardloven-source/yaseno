// ============================================================================
// AppDimensions — نظام الأبعاد الموحّد (مقياس المسافات مضاعفات 4/8)
// ============================================================================
// المعايير الإلزامية (نظام التصميم الموحّد):
//   - الارتفاعات: الحقول 44، الصفوف 48، الشريط العلوي 64، القائمة الجانبية 250.
//   - مقياس المسافات: 4 / 8 / 12 / 16 / 24 / 32 / 48.
//   - الزوايا: 12 للكروت، 10 للحقول، 8 للعناصر الصغيرة، 6 للشرائح الدقيقة.
// ============================================================================

import 'package:flutter/material.dart';

class AppDimens {
  AppDimens._();

  // ─── الارتفاعات القياسية ───────────────────────────────────
  static const double inputHeight = 44; // الحقول والأزرار
  static const double rowHeight = 48; // الصفوف
  static const double tableHeaderHeight = 44; // رأس الجدول المثبّت
  static const double navbarHeight = 64; // الشريط العلوي
  static const double sidebarWidth = 250; // القائمة الجانبية
  static const double sidebarCollapsedWidth = 72; // القائمة المطويّة (أيقونات)
  static const double minTouchTarget = 44; // أصغر هدف نقر مريح

  // ─── مقياس المسافات ────────────────────────────────────────
  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12; // 12 — محاذاة داخلية للجداول والبطاقات
  static const double s4 = 16; // 16 — الهامش القياسي
  static const double s5 = 24; // 24 — هامش الشاشات الكبيرة
  static const double s6 = 32;
  static const double s7 = 48;

  // ─── مقياس متوافق مع الاستخدامات القديمة (s2=8, s3=16, s4=24, s5=32) ─
  static const double gap4 = 4;
  static const double gap8 = 8;
  static const double gap12 = 12;
  static const double gap16 = 16;
  static const double gap24 = 24;
  static const double gap32 = 32;

  // ─── الزوايا المدوّرة ──────────────────────────────────────
  static const double radiusCard = 12; // الكروت
  static const double radiusInput = 10; // الحقول
  static const double radiusSmall = 8; // العناصر الصغيرة
  static const double radiusChip = 6; // الشرائح والشارات
  static const double radiusButtonSmall = 6; // الأزرار الصغيرة (توافق قديم)

  // ─── ظل البطاقات (خفيف جداً — الحدود تحمل الفصل البصري) ────
  static const List<BoxShadow> cardShadow = [
    BoxShadow(
      color: Color(0x0A0F172A),
      blurRadius: 12,
      offset: Offset(0, 2),
    ),
  ];

  /// ظل مرتفع للعناصر العائمة (قوائم، حوارات، لوحة الأوامر).
  static const List<BoxShadow> floatingShadow = [
    BoxShadow(color: Color(0x1A0F172A), blurRadius: 24, offset: Offset(0, 10)),
    BoxShadow(color: Color(0x0A0F172A), blurRadius: 6, offset: Offset(0, 2)),
  ];

  // ─── طريقة هامش المحتوى حسب عرض الشاشة (تجاوب) ─────────────
  //   كبيرة (>1200) : 24
  //   متوسطة (768–1200): 16
  //   صغيرة (<768) : 12
  static double contentPaddingByWidth(double width) {
    if (width > 1200) return s5;
    if (width >= 768) return s4;
    return s3;
  }

  /// عدد أعمدة شبكة النماذج حسب عرض الشاشة (2–3 أعمدة).
  static int formColumns(double width) {
    if (width >= 1280) return 3;
    if (width >= 820) return 2;
    return 1;
  }
}
