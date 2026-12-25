// ============================================================================
// AppDialog — حوارات تأكيد وتأكيدات خطر موحّدة
// ============================================================================
// الاستخدام:
//   final ok = await AppDialog.confirm(
//     context,
//     title: 'حذف القيد',
//     message: 'سيتم حذف القيد رقم 1042 نهائياً. لا يمكن التراجع.',
//     confirmLabel: 'حذف',
//     danger: true,
//   );
//   if (ok == true) { ... }
// ============================================================================

import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';

class AppDialog {
  AppDialog._();

  /// حوار تأكيد. يُرجع `true` عند التأكيد، و`null` عند الإلغاء أو الإغلاق.
  static Future<bool?> confirm(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = 'تأكيد',
    String cancelLabel = 'إلغاء',
    IconData? icon,
    bool danger = false,
    String? detail,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _AppConfirmDialog(
        title: title,
        message: message,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        icon: icon,
        danger: danger,
        detail: detail,
      ),
    );
  }

  /// حوار حذف جاهز — نمط أحمر + نص تحذيري افتراضي.
  static Future<bool?> confirmDelete(
    BuildContext context, {
    required String title,
    String? message,
    String confirmLabel = 'حذف نهائي',
  }) {
    return confirm(
      context,
      title: title,
      message: message ?? 'سيتم حذف هذا السجل نهائياً ولا يمكن استرجاعه.',
      confirmLabel: confirmLabel,
      danger: true,
      icon: Icons.delete_outline,
    );
  }

  /// حوار ترحيل/اعتماد محاسبي — نمط أساسي + أيقونة اعتماد.
  static Future<bool?> confirmPost(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = 'ترحيل',
  }) {
    return confirm(
      context,
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      icon: Icons.check_circle_outline,
    );
  }
}

class _AppConfirmDialog extends StatefulWidget {
  final String title;
  final String message;
  final String confirmLabel;
  final String cancelLabel;
  final IconData? icon;
  final bool danger;
  final String? detail;

  const _AppConfirmDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.cancelLabel,
    this.icon,
    this.danger = false,
    this.detail,
  });

  @override
  State<_AppConfirmDialog> createState() => _AppConfirmDialogState();
}

class _AppConfirmDialogState extends State<_AppConfirmDialog> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final accent = widget.danger ? AppColors.danger : AppColors.primary;
    final accentContainer = widget.danger
        ? AppColors.dangerContainerFor(context)
        : (isDark ? AppColors.darkPrimaryContainer : AppColors.primaryContainer);

    return Dialog(
      insetPadding: const EdgeInsets.all(AppDimens.s5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: accentContainer,
                      borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                    ),
                    child: Icon(
                      widget.icon ??
                          (widget.danger
                              ? Icons.warning_amber_rounded
                              : Icons.help_outline),
                      color: accent,
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: AppDimens.s3),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        widget.title,
                        style: AppTextStyles.titleMediumFor(context)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppDimens.s4),
              Text(
                widget.message,
                style: AppTextStyles.bodyMediumFor(context).copyWith(height: 1.65),
              ),
              if (widget.detail != null && widget.detail!.isNotEmpty) ...[
                const SizedBox(height: AppDimens.s3),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppDimens.s3),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.darkSurfaceSunken
                        : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                    border: Border.all(color: AppColors.borderFor(context)),
                  ),
                  child: Text(
                    widget.detail!,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontFeatures: kTabularFigures,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppDimens.s5),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed:
                        _busy ? null : () => Navigator.of(context).pop(false),
                    child: Text(widget.cancelLabel),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  SizedBox(
                    height: AppDimens.inputHeight,
                    child: ElevatedButton(
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() => _busy = true);
                              Navigator.of(context).pop(true);
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(110, AppDimens.inputHeight),
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppDimens.s4),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusInput),
                        ),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(Colors.white),
                              ),
                            )
                          : Text(widget.confirmLabel),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
