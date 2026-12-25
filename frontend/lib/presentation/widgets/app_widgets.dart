// ============================================================================
// AppWidgets — مكونات واجهة موحّدة (بطاقات، أزرار، حقول) مبنية على المعايير
// ============================================================================
// طبّق المعايير الإلزامية للتصميم:
//   - الأزرار: الإضافة/الحفظ أخضر (#27AE60)، التعديل أزرق (#2E86C1)،
//     الحذف أحمر (#E74C3C)، الإلغاء رمادي (#95A5A6). الارتفاع 44،
//     هوامش 16/24، زوايا 6، نص أبيض.
//   - البطاقات: خلفية بيضاء، ظل 0 2px 12px rgba(0,0,0,0.06)، زوايا 8.
//   - الحقول: خلفية بيضاء، حد #D5D8DC، زوايا 6، ارتفاع 44.
// ============================================================================

import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';

/// أزرار موحّدة بدلالة اللون حسب الإجراء.
class AppButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  /// add/save → أخضر، edit → أزرق، delete → أحمر، cancel → رمادي، default → أساسي
  final AppButtonVariant variant;
  final bool loading;
  final bool expanded;

  /// ارتفاع زر مصغّر (36) للاستخدام داخل أشرطة الإجراءات المزدحمة.
  final bool compact;

  const AppButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.variant = AppButtonVariant.primary,
    this.loading = false,
    this.expanded = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = variant.resolve(context);
    final foreground =
        variant.usesLightLabel ? Colors.white : AppColors.textFor(context);
    final double height =
        compact ? 36 : AppDimens.inputHeight;
    final Widget child = loading
        ? SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: foreground,
            ),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: compact ? 18 : 20),
                const SizedBox(width: 8),
              ],
              // النص مرن مع حذف (…) حتى لا يُقتطع النص العربي أو يلتف
              // على الشاشات الضيقة (RTL).
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          );

    final style = ElevatedButton.styleFrom(
      backgroundColor: color,
      iconColor: foreground,
      foregroundColor: foreground,
      minimumSize: Size(expanded ? double.infinity : 0, height),
      maximumSize: Size.infinite,
      padding: EdgeInsets.symmetric(
          horizontal: compact ? AppDimens.s4 : 24, vertical: compact ? 8 : 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusInput),
      ),
      elevation: 0,
      shadowColor: Colors.transparent,
      disabledBackgroundColor: color.withValues(alpha: 0.5),
      disabledForegroundColor: foreground.withValues(alpha: 0.8),
    );

    final button = ElevatedButton(
      onPressed: loading ? null : onPressed,
      style: style,
      child: child,
    );

    return expanded ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// دلالات ألوان الأزرار الموحّدة.
enum AppButtonVariant {
  /// أخضر — إضافة/حفظ
  success(AppColors.success),

  /// أزرق — تعديل
  edit(AppColors.edit),

  /// أحمر — حذف
  danger(AppColors.danger),

  /// رمادي — إلغاء
  cancel(AppColors.buttonCancel),

  /// أساسي
  primary(AppColors.primary),

  /// ثانوي
  secondary(AppColors.secondary);

  final Color backgroundColor;
  const AppButtonVariant(this.backgroundColor);

  /// يُرجع لون الزر وفق الثيم الحالي (فاتح/داكن) بدل اللون الثابت.
  /// يُبقي `backgroundColor` للاستخدام خارج سياق البناء (تقارير، تصدير).
  Color resolve(BuildContext context) {
    switch (this) {
      case AppButtonVariant.success:
        return AppColors.successFor(context);
      case AppButtonVariant.edit:
      case AppButtonVariant.secondary:
        return AppColors.primaryFor(context);
      case AppButtonVariant.danger:
        return AppColors.dangerFor(context);
      case AppButtonVariant.cancel:
        return AppColors.isDark(context)
            ? AppColors.darkSurfaceElevated
            : AppColors.buttonCancel;
      case AppButtonVariant.primary:
        return AppColors.primaryFor(context);
    }
  }

  /// هل يحتاج نصّ الزر إلى لون فاتح فوق خلفية داكنة؟
  bool get usesLightLabel => this != AppButtonVariant.cancel;
}

/// بطاقة موحّدة: خلفية بيضاء/داكنة، ظل ناعم، زوايا 12، هامش داخلي 16.
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final bool withShadow;

  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppDimens.s4),
    this.withShadow = true,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context), width: 1),
        boxShadow: !isDark && withShadow ? AppDimens.cardShadow : null,
      ),
      padding: padding,
      child: child,
    );
  }
}

/// عنوان بطاقة موحّد: 15px Bold بلون الأساسي.
class AppCardTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;

  const AppCardTitle({super.key, required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: AppTextStyles.titleSmallFor(context).copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.primaryTextFor(context),
            ),
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}
