import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_dimensions.dart';
import 'app_text_styles.dart';

class AppTheme {
  AppTheme._();

  // ═══════════════════════════════════════════════════════════════
  // مُعدِّل التباين العالي
  // ═══════════════════════════════════════════════════════════════
  /// يُشتق من الثيم الحالي بدل نسخه، فيبقى مصدر الحقيقة واحداً:
  /// أي تعديل مستقبلي على [light]/[dark] ينتقل تلقائياً إلى وضع التباين.
  ///
  /// يُطبَّق في `MaterialApp.builder` (main.dart) على الثيم الفعّال، ولذلك
  /// يعمل فوق الوضعين الفاتح والداكن بلا تكرار، ويصل إلى **كل** ما يُبنى من
  /// `ThemeData` — لا إلى مساعدات [AppColors] وحدها.
  static ThemeData withHighContrast(ThemeData base) {
    final dark = base.brightness == Brightness.dark;
    final background =
        dark ? AppColors.hcDarkBackground : AppColors.hcLightBackground;
    final surface = dark ? AppColors.hcDarkSurface : AppColors.hcLightSurface;
    final border = dark ? AppColors.hcDarkBorder : AppColors.hcLightBorder;
    final text = dark ? AppColors.hcDarkText : AppColors.hcLightText;
    final muted = dark ? AppColors.hcDarkTextMuted : AppColors.hcLightTextMuted;
    final primary = dark ? AppColors.hcDarkPrimary : AppColors.hcLightPrimary;
    final primaryText =
        dark ? AppColors.hcDarkPrimaryText : AppColors.hcLightPrimaryText;
    // زر بأزرق فاتح في الوضع الليلي يحتاج نصاً داكناً ليبلغ 5.75:1.
    final onPrimary = dark ? const Color(0xFF07131F) : Colors.white;
    final error = dark ? const Color(0xFFFF6B6B) : const Color(0xFF8B0000);

    final scheme = base.colorScheme.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer:
          dark ? const Color(0xFF0B2545) : const Color(0xFFDCE9F5),
      onPrimaryContainer: dark ? primaryText : primaryText,
      secondary: primaryText,
      onSecondary: dark ? const Color(0xFF07131F) : Colors.white,
      secondaryContainer:
          dark ? const Color(0xFF14283D) : const Color(0xFFE8F0F7),
      onSecondaryContainer: dark ? AppColors.hcDarkText : primaryText,
      tertiary: dark ? const Color(0xFF7DE2C3) : const Color(0xFF0A5346),
      onTertiary: dark ? const Color(0xFF07131F) : Colors.white,
      error: error,
      onError: dark ? const Color(0xFF07131F) : Colors.white,
      errorContainer: dark ? const Color(0xFF3A0A0A) : const Color(0xFFFFE0E0),
      onErrorContainer: dark ? const Color(0xFFFFC9C9) : const Color(0xFF6B0000),
      surface: surface,
      onSurface: text,
      onSurfaceVariant: muted,
      outline: border,
      outlineVariant: border,
      inverseSurface: text,
      onInverseSurface: background,
      surfaceTint: Colors.transparent,
      shadow: Colors.transparent,
      scrim: dark ? const Color(0xCC000000) : const Color(0x99000000),
    );

    final radius = BorderRadius.circular(AppDimens.radiusInput);

    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: surface,
      disabledColor: muted.withValues(alpha: 0.7),
      // الحدود هي أوّل ما يضيع على شاشة رديئة؛ نضاعف سمكها ونلغي الظلال
      // (الظل لا يُرى في وضع التباين العالي، والحدّ هو ما يفصل العناصر).
      dividerTheme: DividerThemeData(
        color: border,
        thickness: 2,
        space: 2,
      ),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: surface,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shadowColor: Colors.transparent,
        shape: Border(bottom: BorderSide(color: border, width: 2)),
      ),
      cardTheme: base.cardTheme.copyWith(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius:
              BorderRadius.circular(AppDimens.radiusCard),
          side: BorderSide(color: border, width: 2),
        ),
      ),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: border, width: 2),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: border, width: 2),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: primaryText, width: 3),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: error, width: 2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: error, width: 3),
        ),
        hintStyle:
            base.inputDecorationTheme.hintStyle?.copyWith(color: muted) ??
                TextStyle(color: muted),
        labelStyle:
            base.inputDecorationTheme.labelStyle?.copyWith(color: text) ??
                TextStyle(color: text),
        floatingLabelStyle: (base.inputDecorationTheme.floatingLabelStyle ??
                base.inputDecorationTheme.labelStyle ??
                const TextStyle())
            .copyWith(color: primaryText, fontWeight: FontWeight.w700),
        prefixIconColor: text,
        suffixIconColor: text,
      ),
      iconTheme: IconThemeData(color: text),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // Light Theme
  // ═══════════════════════════════════════════════════════════════
  static ThemeData get light {
    final colorScheme = ColorScheme(
      brightness: Brightness.light,
      primary: AppColors.primary,
      onPrimary: Colors.white,
      primaryContainer: AppColors.primaryContainer,
      onPrimaryContainer: AppColors.onPrimaryContainer,
      secondary: AppColors.secondary,
      onSecondary: Colors.white,
      secondaryContainer: AppColors.secondaryContainer,
      onSecondaryContainer: AppColors.onSecondaryContainer,
      tertiary: AppColors.tertiary,
      onTertiary: Colors.white,
      tertiaryContainer: AppColors.tertiaryContainer,
      onTertiaryContainer: AppColors.onTertiaryContainer,
      error: AppColors.error,
      onError: Colors.white,
      errorContainer: AppColors.errorContainer,
      onErrorContainer: AppColors.error,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      onSurfaceVariant: AppColors.textSecondary,
      outline: AppColors.outline,
      outlineVariant: AppColors.outlineVariant,
      shadow: AppColors.cardShadow,
      inverseSurface: AppColors.textPrimary,
      onInverseSurface: Colors.white,
      surfaceTint: AppColors.primary.withValues(alpha: 0.05),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      fontFamily: 'Cairo',
      brightness: Brightness.light,
      scaffoldBackgroundColor: AppColors.background,

      // ─── AppBar (الشريط العلوي: ارتفاع 64، خلفية بيضاء، ظل) ─
      appBarTheme: AppBarTheme(
        toolbarHeight: AppDimens.navbarHeight,
        elevation: 0,
        scrolledUnderElevation: 1,
        centerTitle: true,
        backgroundColor: AppColors.surfaceContainer,
        foregroundColor: AppColors.textPrimary,
        surfaceTintColor: Colors.transparent,
        shadowColor: const Color(0x14000000),
        titleTextStyle: AppTextStyles.titleLarge.copyWith(
          color: AppColors.textPrimary,
        ),
        iconTheme: const IconThemeData(
          color: AppColors.textSecondary,
          size: 22,
        ),
        actionsIconTheme: const IconThemeData(
          color: AppColors.textSecondary,
          size: 22,
        ),
      ),

      // ─── Card (خلفية بيضاء، ظل أوضح وحدود أدكن لتمييز النوافذ في النهاري) ─
      cardTheme: CardThemeData(
        color: AppColors.cardBackground,
        elevation: 2,
        shadowColor: const Color(0x14000000),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          side: const BorderSide(
            color: Color(0xFFE0E6ED),
            width: 1,
          ),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      ),

      // ─── ElevatedButton (أزرار: ارتفاع 44، زوايا 6) ─────────
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          shadowColor: Colors.transparent,
          minimumSize: const Size(0, AppDimens.inputHeight),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          ),
          textStyle: AppTextStyles.labelLarge.copyWith(color: Colors.white),
        ),
      ),

      // ─── OutlinedButton ────────────────────────────────────
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.primary,
          side: const BorderSide(color: AppColors.primary, width: 1.5),
          minimumSize: const Size(0, AppDimens.inputHeight),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          ),
          textStyle: AppTextStyles.labelLarge.copyWith(color: AppColors.primary),
        ),
      ),

      // ─── TextButton ────────────────────────────────────────
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primary,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: AppTextStyles.labelLarge.copyWith(color: AppColors.primary),
        ),
      ),

      // ─── InputDecoration (الحقول: خلفية بيضاء، حد #D5D8DC، زوايا 6، ارتفاع 44) ─
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: (44 - 20) / 2, // ارتفاع الحقل ~44 تقريباً
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.inputBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.inputBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.primary, width: 1),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.error, width: 1),
        ),
        hintStyle: AppTextStyles.bodyMedium.copyWith(color: AppColors.textHint),
        // عنوان الحقل أسود صريح (تباين أقصى) والقيمة المُدخلة سوداء أيضاً.
        labelStyle: AppTextStyles.bodyMedium.copyWith(
          color: AppColors.textStrong,
          fontWeight: FontWeight.w600,
        ),
        floatingLabelStyle: AppTextStyles.labelLarge.copyWith(
          color: AppColors.textStrong,
          fontWeight: FontWeight.w700,
        ),
        prefixIconColor: AppColors.textStrong,
        suffixIconColor: AppColors.textStrong,
      ),

      // ─── FloatingActionButton ──────────────────────────────
      // حجم مصغّر متناسق (48×48) وأيقونة 22px كي لا تحجب الجداول
      // أو أزرار الصفوف السفلية في الشاشات كثيفة البيانات.
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 2,
        focusElevation: 4,
        hoverElevation: 4,
        sizeConstraints: BoxConstraints.tightFor(width: 48, height: 48),
        iconSize: 22,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppDimens.radiusCard)),
        ),
      ),

      // ─── TabBar ────────────────────────────────────────────
      tabBarTheme: TabBarThemeData(
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textSecondary,
        indicatorColor: AppColors.primary,
        labelStyle: AppTextStyles.labelLarge.copyWith(color: AppColors.primary),
        unselectedLabelStyle: AppTextStyles.labelLarge.copyWith(color: AppColors.textSecondary),
        dividerColor: AppColors.outlineVariant,
        indicatorSize: TabBarIndicatorSize.label,
        labelPadding: const EdgeInsets.symmetric(horizontal: 20),
      ),

      // ─── Dialog ────────────────────────────────────────────
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surfaceContainer,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        titleTextStyle: AppTextStyles.headlineSmall,
        contentTextStyle: AppTextStyles.bodyMedium,
      ),

      // ─── BottomSheet ───────────────────────────────────────
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        showDragHandle: true,
        dragHandleColor: AppColors.outline,
      ),

      // ─── SnackBar ──────────────────────────────────────────
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: const Color(0xFF323232),
        contentTextStyle: AppTextStyles.bodyMedium.copyWith(color: Colors.white),
      ),

      // ─── Chip ──────────────────────────────────────────────
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceVariant,
        selectedColor: AppColors.primaryContainer,
        labelStyle: AppTextStyles.chip,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.outlineVariant),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),

      // ─── ListTile ──────────────────────────────────────────
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        titleTextStyle: AppTextStyles.bodyLarge.copyWith(color: AppColors.textPrimary),
        subtitleTextStyle: AppTextStyles.bodySmall.copyWith(color: AppColors.textSecondary),
        leadingAndTrailingTextStyle: AppTextStyles.bodyMedium.copyWith(color: AppColors.textSecondary),
      ),

      // ─── PopupMenu ─────────────────────────────────────────
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surfaceContainer,
        elevation: 4,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: AppTextStyles.bodyMedium.copyWith(color: AppColors.textPrimary),
      ),

      // ─── DataTable (رأس خلفية أساسي/نص أبيض، صفوف 48، صفوف متناوبة) ─
      dataTableTheme: DataTableThemeData(
        headingTextStyle: AppTextStyles.labelLarge.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
        // صفوف الجدول سوداء صريحة لتباين أقصى.
        dataTextStyle: AppTextStyles.bodyMedium.copyWith(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w500,
        ),
        headingRowColor: WidgetStateProperty.all(AppColors.primary),
        headingRowHeight: AppDimens.rowHeight,
        dataRowMinHeight: AppDimens.rowHeight,
        dataRowMaxHeight: AppDimens.rowHeight,
        dataRowColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.primaryContainer;
          }
          return null;
        }),
        dividerThickness: 0,
        horizontalMargin: 16,
        columnSpacing: 16,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(color: AppColors.outlineVariant),
        ),
      ),

      // ─── ExpansionTile ─────────────────────────────────────
      expansionTileTheme: ExpansionTileThemeData(
        backgroundColor: AppColors.surfaceContainer,
        collapsedBackgroundColor: AppColors.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        collapsedShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),

      // ─── MaterialBanner ────────────────────────────────────
      bannerTheme: const MaterialBannerThemeData(
        backgroundColor: AppColors.warningContainer,
        contentTextStyle: AppTextStyles.bodyMedium,
        padding: EdgeInsets.all(16),
      ),

      // ─── ProgressIndicator ─────────────────────────────────
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
        linearTrackColor: AppColors.primaryContainer,
      ),

      // ─── Divider ───────────────────────────────────────────
      dividerTheme: const DividerThemeData(
        color: AppColors.outlineVariant,
        thickness: 1,
        space: 1,
      ),

      // ─── Switch ────────────────────────────────────────────
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.primary;
          return AppColors.textHint;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.primaryContainer;
          return AppColors.surfaceContainerHigh;
        }),
      ),

      // ─── Checkbox ──────────────────────────────────────────
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.primary;
          return Colors.transparent;
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),

      // ─── Radio ─────────────────────────────────────────────
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.primary;
          return AppColors.textSecondary;
        }),
      ),

      // ─── DropdownMenu ──────────────────────────────────────
      dropdownMenuTheme: DropdownMenuThemeData(
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: AppColors.surfaceContainerLow,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
            borderSide: BorderSide(color: AppColors.outline),
          ),
        ),
        menuStyle: MenuStyle(
          elevation: WidgetStateProperty.all(4),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // Dark Theme — لوحة Slate الاحترافية (مريحة للعين للعمل المحاسبي الطويل)
  // ═══════════════════════════════════════════════════════════════
  static ThemeData get dark {
    const colorScheme = ColorScheme(
      brightness: Brightness.dark,
      // الأساسي: أزرق احترافي، تباين 4.6:1 على خلفية Slate 900
      primary: AppColors.darkPrimary,
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: AppColors.darkPrimaryContainer,
      onPrimaryContainer: Color(0xFFBFDBFE),
      secondary: Color(0xFF38BDF8), // Sky 400
      onSecondary: Color(0xFF082F49),
      secondaryContainer: Color(0xFF0C4A6E),
      onSecondaryContainer: Color(0xFFBAE6FD),
      tertiary: AppColors.darkWarning, // Amber — للتمييز التشغيلي
      onTertiary: Color(0xFF451A03),
      tertiaryContainer: AppColors.darkWarningContainer,
      onTertiaryContainer: Color(0xFFFDE68A),
      error: AppColors.darkDanger,
      onError: Color(0xFFFFFFFF),
      errorContainer: AppColors.darkDangerContainer,
      onErrorContainer: Color(0xFFFECACA),
      surface: AppColors.darkBackground,
      onSurface: AppColors.darkTextPrimary,
      onSurfaceVariant: AppColors.darkTextSecondary,
      outline: AppColors.darkBorder,
      outlineVariant: Color(0xFF263449),
      shadow: Color(0xFF000000),
      inverseSurface: AppColors.darkTextPrimary,
      onInverseSurface: AppColors.darkBackground,
      surfaceTint: AppColors.darkPrimary,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      fontFamily: 'Cairo',
      brightness: Brightness.dark,
      scaffoldBackgroundColor: AppColors.darkBackground,
      canvasColor: AppColors.darkBackground,
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,

      // ─── AppBar (ارتفاع 64، سطح مرتفع، حدّ سفلي ناعم) ─────────
      appBarTheme: const AppBarTheme(
        toolbarHeight: AppDimens.navbarHeight,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        backgroundColor: AppColors.darkSurface,
        foregroundColor: AppColors.darkTextPrimary,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        titleTextStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: AppColors.darkTextPrimary,
        ),
        iconTheme: IconThemeData(color: AppColors.darkTextSecondary, size: 20),
        actionsIconTheme:
            IconThemeData(color: AppColors.darkTextSecondary, size: 20),
      ),

      // ─── Card (Slate 800 + حدّ 700 + زوايا 12) ─────────────────
      cardTheme: CardThemeData(
        color: AppColors.darkSurface,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          side: const BorderSide(color: AppColors.darkBorder, width: 1),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.darkPrimary,
          foregroundColor: const Color(0xFFFFFFFF),
          disabledBackgroundColor: AppColors.darkPrimary.withValues(alpha: 0.35),
          disabledForegroundColor: AppColors.darkTextHint,
          elevation: 0,
          shadowColor: Colors.transparent,
          minimumSize: const Size(0, AppDimens.inputHeight),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.darkPrimaryHover,
          side: const BorderSide(color: AppColors.darkBorder, width: 1.2),
          minimumSize: const Size(0, AppDimens.inputHeight),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.darkPrimaryHover,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Cairo',
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),

      // ─── InputDecoration (Slate 900 مُغمَّق داخل البطاقة) ────────
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.darkSurfaceSunken,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: (AppDimens.inputHeight - 20) / 2,
        ),
        constraints: const BoxConstraints(minHeight: AppDimens.inputHeight),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.darkBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.darkBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.darkPrimaryText, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.darkDanger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: AppColors.darkDanger, width: 1.6),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
          borderSide: const BorderSide(color: Color(0xFF263449)),
        ),
        hintStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextHint,
        ),
        labelStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextSecondary,
        ),
        floatingLabelStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: AppColors.darkPrimaryHover,
        ),
        errorStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          color: AppColors.darkDanger,
        ),
        helperStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          color: AppColors.darkTextHint,
        ),
        prefixIconColor: AppColors.darkTextSecondary,
        suffixIconColor: AppColors.darkTextSecondary,
        isDense: true,
      ),

      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.darkPrimary,
        foregroundColor: Color(0xFFFFFFFF),
        elevation: 3,
        focusElevation: 4,
        hoverElevation: 4,
        sizeConstraints: BoxConstraints.tightFor(width: 48, height: 48),
        iconSize: 22,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),

      tabBarTheme: const TabBarThemeData(
        labelColor: AppColors.darkPrimaryHover,
        unselectedLabelColor: AppColors.darkTextSecondary,
        indicatorColor: AppColors.darkPrimaryText,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: AppColors.darkBorder,
        labelPadding: EdgeInsets.symmetric(horizontal: 18),
        labelStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: AppColors.darkPrimaryHover,
        ),
        unselectedLabelStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: AppColors.darkTextSecondary,
        ),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
        titleTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: AppColors.darkTextPrimary,
        ),
        contentTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 14,
          height: 1.6,
          color: AppColors.darkTextSecondary,
        ),
        barrierColor: const Color(0x99060B14),
      ),

      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: Color(0x99060B14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        showDragHandle: true,
        dragHandleColor: AppColors.darkBorder,
      ),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.darkSurfaceElevated,
        actionTextColor: AppColors.darkPrimaryHover,
        contentTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextPrimary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
        elevation: 8,
        insetPadding: const EdgeInsets.all(16),
      ),

      chipTheme: ChipThemeData(
        backgroundColor: AppColors.darkSurfaceSunken,
        selectedColor: AppColors.darkPrimaryContainer,
        disabledColor: AppColors.darkSurface,
        labelStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppColors.darkTextPrimary,
        ),
        secondaryLabelStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppColors.darkTextPrimary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      ),

      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        ),
        titleTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: AppColors.darkTextPrimary,
        ),
        subtitleTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          color: AppColors.darkTextSecondary,
        ),
        leadingAndTrailingTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextSecondary,
        ),
        iconColor: AppColors.darkTextSecondary,
      ),

      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.darkSurfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.darkBorder),
        ),
        textStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextPrimary,
        ),
      ),

      dividerTheme: const DividerThemeData(
        color: AppColors.darkBorder,
        thickness: 1,
        space: 1,
      ),

      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.darkPrimaryText,
        linearTrackColor: AppColors.darkSurfaceElevated,
        circularTrackColor: Colors.transparent,
      ),

      bannerTheme: const MaterialBannerThemeData(
        backgroundColor: AppColors.darkSurfaceElevated,
        contentTextStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextPrimary,
        ),
        padding: EdgeInsets.all(16),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return const Color(0xFFFFFFFF);
          }
          return AppColors.darkTextHint;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.darkPrimary;
          return AppColors.darkSurfaceSunken;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.darkPrimary;
          return AppColors.darkBorder;
        }),
      ),

      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.darkPrimary;
          return Colors.transparent;
        }),
        checkColor: const WidgetStatePropertyAll(Color(0xFFFFFFFF)),
        side: const BorderSide(color: AppColors.darkBorder, width: 1.4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),

      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return AppColors.darkPrimary;
          return AppColors.darkTextSecondary;
        }),
      ),

      dropdownMenuTheme: DropdownMenuThemeData(
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: AppColors.darkSurfaceSunken,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
            borderSide: const BorderSide(color: AppColors.darkBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
            borderSide: const BorderSide(color: AppColors.darkBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
            borderSide: const BorderSide(color: AppColors.darkPrimary, width: 1.6),
          ),
        ),
        menuStyle: MenuStyle(
          backgroundColor: const WidgetStatePropertyAll(AppColors.darkSurfaceElevated),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: WidgetStateProperty.all(8),
          padding: WidgetStateProperty.all(const EdgeInsets.symmetric(vertical: 6)),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.darkBorder),
            ),
          ),
        ),
      ),

      // ─── DataTable (صفوف متناوبة + رأس Slate 800 + تمرير واضح) ─
      dataTableTheme: DataTableThemeData(
        headingRowColor: const WidgetStatePropertyAll(AppColors.darkSurfaceElevated),
        headingTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.darkTextPrimary,
          fontFeatures: kTabularFigures,
        ),
        dataTextStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 13,
          color: AppColors.darkTextPrimary,
          fontFeatures: kTabularFigures,
        ),
        dataRowColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) return AppColors.darkTableHover;
          if (states.contains(WidgetState.selected)) return AppColors.darkPrimaryContainer;
          return AppColors.darkSurface;
        }),
        headingRowHeight: 44,
        dataRowMinHeight: 42,
        dataRowMaxHeight: 52,
        dividerThickness: 1,
        horizontalMargin: 16,
        columnSpacing: 24,
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.darkBorder),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        ),
      ),

      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: AppColors.darkSurfaceElevated,
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          border: Border.all(color: AppColors.darkBorder),
        ),
        textStyle: const TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          color: AppColors.darkTextPrimary,
        ),
        waitDuration: const Duration(milliseconds: 400),
      ),

      expansionTileTheme: const ExpansionTileThemeData(
        iconColor: AppColors.darkTextSecondary,
        collapsedIconColor: AppColors.darkTextHint,
        textColor: AppColors.darkTextPrimary,
        collapsedTextColor: AppColors.darkTextSecondary,
        backgroundColor: Colors.transparent,
        collapsedBackgroundColor: Colors.transparent,
        tilePadding: EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: EdgeInsets.zero,
      ),

      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return AppColors.darkTextSecondary.withValues(alpha: 0.65);
          }
          return AppColors.darkBorder.withValues(alpha: 0.9);
        }),
        trackColor: const WidgetStatePropertyAll(Colors.transparent),
        thickness: const WidgetStatePropertyAll(10),
        radius: const Radius.circular(6),
        crossAxisMargin: 2,
      ),

      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: AppColors.darkPrimaryText,
        selectionColor: AppColors.darkPrimaryContainer,
        selectionHandleColor: AppColors.darkPrimaryText,
      ),

      navigationRailTheme: const NavigationRailThemeData(
        backgroundColor: AppColors.darkSidebar,
        indicatorColor: AppColors.darkPrimaryContainer,
        selectedIconTheme: IconThemeData(color: AppColors.darkPrimaryHover, size: 22),
        unselectedIconTheme: IconThemeData(color: AppColors.darkTextHint, size: 22),
        selectedLabelTextStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppColors.darkPrimaryHover,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontFamily: 'Cairo',
          fontSize: 12,
          color: AppColors.darkTextSecondary,
        ),
      ),
    );
  }
}
