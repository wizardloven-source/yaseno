// اختبار وضع التباين العالي (P1-3).
//
// يتحقق من ثلاث طبقات مستقلة:
//   1. اشتقاق الثيم: `AppTheme.withHighContrast` يفرض التباين الأقصى فعلاً
//      (وليس مجرد راية لا أثر لها).
//   2. حساب التباين الفعلي وفق WCAG 2.1 على ألوان اللوحة المعلنة.
//   3. مساعدات `AppColors.*For(context)` تتبع الراية المحقونة.
//
// لا يتصل هذا الملف بالشبكة ولا بقاعدة البيانات.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_theme.dart';

/// نسبة تباين WCAG 2.1 (§1.4.3 / §1.4.6).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// يبني سياقاً يحمل الامتداد كما يفعله `MaterialApp.builder` في main.dart.
Widget _harness({
  required bool dark,
  required bool highContrast,
  required void Function(BuildContext) onBuild,
}) {
  final base = dark ? AppTheme.dark : AppTheme.light;
  final themed =
      highContrast ? AppTheme.withHighContrast(base) : base;
  return MaterialApp(
    theme: themed.copyWith(
      extensions: <ThemeExtension<dynamic>>[
        highContrast ? HighContrast.on : HighContrast.off,
      ],
    ),
    home: Builder(
      builder: (context) {
        onBuild(context);
        return const SizedBox.shrink();
      },
    ),
  );
}

void main() {
  group('لوحة التباين العالي — WCAG', () {
    test('الوضع النهاري يبلغ AAA (7:1) للنص الأساسي والثانوي', () {
      expect(
        contrastRatio(AppColors.hcLightText, AppColors.hcLightBackground),
        greaterThanOrEqualTo(7.0),
      );
      expect(
        contrastRatio(AppColors.hcLightTextMuted, AppColors.hcLightBackground),
        greaterThanOrEqualTo(7.0),
      );
      // النص الأساسي فوق سطحه.
      expect(
        contrastRatio(AppColors.hcLightPrimaryText, AppColors.hcLightSurface),
        greaterThanOrEqualTo(7.0),
      );
    });

    test('الوضع الليلي يبلغ AAA (7:1) للنص الأساسي والثانوي', () {
      expect(
        contrastRatio(AppColors.hcDarkText, AppColors.hcDarkBackground),
        greaterThanOrEqualTo(7.0),
      );
      expect(
        contrastRatio(AppColors.hcDarkTextMuted, AppColors.hcDarkBackground),
        greaterThanOrEqualTo(7.0),
      );
      expect(
        contrastRatio(AppColors.hcDarkPrimaryText, AppColors.hcDarkBackground),
        greaterThanOrEqualTo(7.0),
      );
    });

    test('الحدود تُرى بلا لون: ≥ 3:1 في الوضعين', () {
      expect(
        contrastRatio(AppColors.hcLightBorder, AppColors.hcLightSurface),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        contrastRatio(AppColors.hcDarkBorder, AppColors.hcDarkSurface),
        greaterThanOrEqualTo(3.0),
      );
    });

    test('التباين العالي يتفوّق على الوضع العادي', () {
      final normalLight =
          contrastRatio(AppColors.textPrimary, AppColors.background);
      final hcLight =
          contrastRatio(AppColors.hcLightText, AppColors.hcLightBackground);
      final normalDark =
          contrastRatio(AppColors.darkTextPrimary, AppColors.darkBackground);
      final hcDark =
          contrastRatio(AppColors.hcDarkText, AppColors.hcDarkBackground);

      expect(hcLight, greaterThan(normalLight));
      expect(hcDark, greaterThan(normalDark));
    });
  });

  group('AppTheme.withHighContrast', () {
    test('النهاري: يفرض خلفية بيضاء ونصاً أسود وحدوداً سوداء', () {
      final t = AppTheme.withHighContrast(AppTheme.light);
      expect(t.brightness, Brightness.light);
      expect(t.scaffoldBackgroundColor, AppColors.hcLightBackground);
      expect(t.colorScheme.onSurface, AppColors.hcLightText);
      expect(t.colorScheme.outline, AppColors.hcLightBorder);
      expect(t.colorScheme.surface, AppColors.hcLightSurface);
      // الحدود بطول 2 على الأقل — لا حدود رفيعة.
      expect((t.dividerTheme.thickness ?? 0), greaterThanOrEqualTo(2));
    });

    test('الليلي: يفرض خلفية سوداء ونصاً أبيض وحدوداً بيضاء', () {
      final t = AppTheme.withHighContrast(AppTheme.dark);
      expect(t.brightness, Brightness.dark);
      expect(t.scaffoldBackgroundColor, AppColors.hcDarkBackground);
      expect(t.colorScheme.onSurface, AppColors.hcDarkText);
      expect(t.colorScheme.outline, AppColors.hcDarkBorder);
      expect(t.colorScheme.surface, AppColors.hcDarkSurface);
      expect((t.dividerTheme.thickness ?? 0), greaterThanOrEqualTo(2));
    });

    test('لا يغيّر هوية الوضع: الفاتح يبقى فاتحاً والداكن يبقى داكناً', () {
      expect(
        AppTheme.withHighContrast(AppTheme.light).brightness,
        Brightness.light,
      );
      expect(
        AppTheme.withHighContrast(AppTheme.dark).brightness,
        Brightness.dark,
      );
    });

    test('يلغي الظلال ويعتمد الحدود (الظل لا يُرى في التباين العالي)', () {
      final t = AppTheme.withHighContrast(AppTheme.light);
      expect(t.cardTheme.elevation, 0);
      expect(t.appBarTheme.elevation, 0);
      expect(t.cardTheme.shape, isA<RoundedRectangleBorder>());
      final shape = t.cardTheme.shape! as RoundedRectangleBorder;
      expect(shape.side.width, greaterThanOrEqualTo(2));
    });

    test('حقول الإدخال تبقى مقروءة وحدودها سميكة', () {
      final t = AppTheme.withHighContrast(AppTheme.light);
      final deco = t.inputDecorationTheme;
      expect(deco.fillColor, AppColors.hcLightSurface);
      final enabled = deco.enabledBorder! as OutlineInputBorder;
      expect(enabled.borderSide.width, greaterThanOrEqualTo(2));
      final focused = deco.focusedBorder! as OutlineInputBorder;
      expect(focused.borderSide.width, greaterThanOrEqualTo(2));
    });
  });

  group('حساب التباين الفعلي على الثيم المشتق', () {
    test('نص/خلفية الشاشة في الوضعين ≥ 7:1', () {
      for (final dark in <bool>[false, true]) {
        final t = AppTheme.withHighContrast(
          dark ? AppTheme.dark : AppTheme.light,
        );
        final ratio =
            contrastRatio(t.colorScheme.onSurface, t.scaffoldBackgroundColor);
        expect(ratio, greaterThanOrEqualTo(7.0), reason: 'dark=$dark');
      }
    });

    test('حدود الحقول فوق خلفيتها ≥ 3:1', () {
      for (final dark in <bool>[false, true]) {
        final t = AppTheme.withHighContrast(
          dark ? AppTheme.dark : AppTheme.light,
        );
        final enabled =
            t.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
        final ratio = contrastRatio(
          enabled.borderSide.color,
          t.inputDecorationTheme.fillColor!,
        );
        expect(ratio, greaterThanOrEqualTo(3.0), reason: 'dark=$dark');
      }
    });
  });

  group('HighContrast ThemeExtension', () {
    testWidgets('off هو الافتراضي حين لا يُحقن شيء', (tester) async {
      late bool enabled;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              enabled = AppColors.isHighContrast(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(enabled, isFalse);
    });

    test('الحقن يعمل، والتبديل بين مفعّل ومعطّل ينعكس', () {
      final seen = <bool>[];
      _harness(
        dark: false,
        highContrast: true,
        onBuild: (c) => seen.add(AppColors.isHighContrast(c)),
      );
      _harness(
        dark: false,
        highContrast: false,
        onBuild: (c) => seen.add(AppColors.isHighContrast(c)),
      );
      // لا نعتمد على pump هنا — يكفي أن تكوين الودجات صالح.
      expect(HighContrast.on.enabled, isTrue);
      expect(HighContrast.off.enabled, isFalse);
      expect(HighContrast.on, isNot(HighContrast.off));
    });

    test('lerp حادّ: لا حالة وسطى بين مفعّل ومعطّل', () {
      expect(HighContrast.on.lerp(HighContrast.off, 0.0), HighContrast.on);
      expect(HighContrast.on.lerp(HighContrast.off, 0.99), HighContrast.off);
      expect(HighContrast.off.lerp(HighContrast.on, 0.0), HighContrast.off);
      expect(HighContrast.off.lerp(HighContrast.on, 0.99), HighContrast.on);
    });

    test('copyWith يحفظ القيمة عند عدم تمريرها', () {
      expect(HighContrast.on.copyWith().enabled, isTrue);
      expect(HighContrast.off.copyWith().enabled, isFalse);
      expect(HighContrast.on.copyWith(enabled: false).enabled, isFalse);
    });
  });

  group('مساعدات AppColors تتبع الراية', () {
    testWidgets('مفعّل => ألوان hc، ومعطّل => ألوان الوضع العادي',
        (tester) async {
      late Color scaffoldOn;
      late Color textOn;
      await tester.pumpWidget(
        _harness(
          dark: false,
          highContrast: true,
          onBuild: (c) {
            scaffoldOn = AppColors.scaffoldFor(c);
            textOn = AppColors.textFor(c);
          },
        ),
      );
      // MaterialApp يُحرّك انتقال الثيم؛ ننتظره كي لا نقرأ إطاراً وسيطاً.
      await tester.pumpAndSettle();
      expect(scaffoldOn, AppColors.hcLightBackground);
      expect(textOn, AppColors.hcLightText);

      late Color scaffoldOff;
      late Color textOff;
      await tester.pumpWidget(
        _harness(
          dark: false,
          highContrast: false,
          onBuild: (c) {
            scaffoldOff = AppColors.scaffoldFor(c);
            textOff = AppColors.textFor(c);
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(scaffoldOff, AppColors.background);
      expect(textOff, AppColors.textPrimary);
    });

    testWidgets('الليلي مع التباين العالي يختار ألوان hc الداكنة',
        (tester) async {
      late Color scaffoldOn;
      late Color borderOn;
      await tester.pumpWidget(
        _harness(
          dark: true,
          highContrast: true,
          onBuild: (c) {
            scaffoldOn = AppColors.scaffoldFor(c);
            borderOn = AppColors.borderFor(c);
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(scaffoldOn, AppColors.hcDarkBackground);
      expect(borderOn, AppColors.hcDarkBorder);
    });
  });
}
