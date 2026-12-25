// ============================================================================
// AppToast — إشعارات موحّدة (SnackBar عائم) بأربعة أنماط دلالية
// ============================================================================
// الاستخدام:
//   AppToast.success(context, 'تم حفظ الفاتورة بنجاح');
//   AppToast.error(context, 'فشل ترحيل القيد', details: e.toString());
//   AppToast.warning(context, 'الشيك يستحق خلال 3 أيام');
//   AppToast.info(context, 'تم نسخ رقم المستند');
//
// المزايا:
//   - لون دلالي + أيقونة + حدّ جانبي، عائم أسفل يسار الشاشة.
//   - إغلاق يدوي (زر إغلاق) وليس انتظاراً أعمى.
//   - إجراء اختياري (مثل "تراجع").
//   - يعمل في الوضعين النهاري والداكن.
// ============================================================================

import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';

enum ToastKind { success, error, warning, info }

class AppToast {
  AppToast._();

  static void success(
    BuildContext context,
    String message, {
    String? details,
    String? actionLabel,
    VoidCallback? onAction,
  }) =>
      _show(context, ToastKind.success, message,
          details: details,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: actionLabel == null
              ? const Duration(seconds: 4)
              : const Duration(seconds: 7));

  static void error(
    BuildContext context,
    String message, {
    String? details,
    String? actionLabel,
    VoidCallback? onAction,
  }) =>
      _show(context, ToastKind.error, message,
          details: details,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: actionLabel == null
              ? const Duration(seconds: 4)
              : const Duration(seconds: 7));

  static void warning(
    BuildContext context,
    String message, {
    String? details,
    String? actionLabel,
    VoidCallback? onAction,
  }) =>
      _show(context, ToastKind.warning, message,
          details: details,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: actionLabel == null
              ? const Duration(seconds: 4)
              : const Duration(seconds: 7));

  static void info(
    BuildContext context,
    String message, {
    String? details,
    String? actionLabel,
    VoidCallback? onAction,
  }) =>
      _show(context, ToastKind.info, message,
          details: details,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: actionLabel == null
              ? const Duration(seconds: 4)
              : const Duration(seconds: 7));

  /// إشعار مع إجراء اختياري (مثل «تراجع»).
  static void action(
    BuildContext context,
    String message, {
    required String actionLabel,
    required VoidCallback onAction,
    ToastKind kind = ToastKind.info,
  }) {
    _show(
      context,
      kind,
      message,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: const Duration(seconds: 6),
    );
  }

  static void _show(
    BuildContext context,
    ToastKind kind,
    String message, {
    String? details,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 4),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final (Color accent, IconData icon, String label) = switch (kind) {
      ToastKind.success => (AppColors.success, Icons.check_circle_outline, 'نجاح'),
      ToastKind.error => (AppColors.danger, Icons.error_outline, 'خطأ'),
      ToastKind.warning => (AppColors.warning, Icons.warning_amber_outlined, 'تنبيه'),
      ToastKind.info => (AppColors.primary, Icons.info_outline, 'معلومة'),
    };

    final isDark = AppColors.isDark(context);
    final surface = AppColors.surfaceFor(context);
    final border = AppColors.borderFor(context);

    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: duration,
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.transparent,
          elevation: 0,
          padding: EdgeInsets.zero,
          margin: const EdgeInsets.only(left: 24, right: 24, bottom: 20),
          width: null,
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Container(
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                border: Border.all(color: border),
                boxShadow: AppDimens.floatingShadow,
              ),
              clipBehavior: Clip.antiAlias,
              child: IntrinsicHeight(
                child: Row(
                  children: [
                    // حدّ لوني دلالي على الحافة
                    Container(width: 4, color: accent),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppDimens.s3,
                        vertical: AppDimens.s3,
                      ),
                      child: Icon(icon, color: accent, size: 20),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: AppDimens.s3),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              label,
                              style: AppTextStyles.labelMedium.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              message,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodySmallFor(context),
                            ),
                            if (details != null && details.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                details,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.labelSmall.copyWith(
                                  color: AppColors.textMutedFor(context),
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (actionLabel != null && onAction != null)
                      TextButton(
                        onPressed: () {
                          messenger.hideCurrentSnackBar();
                          onAction();
                        },
                        child: Text(actionLabel),
                      ),
                    IconButton(
                      iconSize: 18,
                      tooltip: 'إغلاق',
                      color: AppColors.textMutedFor(context),
                      onPressed: messenger.hideCurrentSnackBar,
                      icon: const Icon(Icons.close),
                    ),
                    SizedBox(width: isDark ? 4 : 0),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
  }
}
