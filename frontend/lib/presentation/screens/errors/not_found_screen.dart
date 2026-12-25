import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';

/// شاشة «الصفحة غير موجودة» — بديل كامل عن صفحة 404 العارية.
///
/// تُستخدم من مسار `/:path` ومن `errorBuilder` في GoRouter، فتُغلق كل ثغرة
/// "Not Found" في التطبيق: أي رابط داخلي مكسور أو مسار غير معرّف يصل إلى هنا
/// بدل شاشة خطأ حمراء أو شاشة فارغة.
///
/// توفّر ثلاثة مخارج حتى لا يعلق المستخدم:
///   1. «العودة للوحة التحكم» → `/`
///   2. «رجوع»                → الصفحة السابقة (pop) إن وُجدت
///   3. «الرئيسية»            → `/`
class NotFoundScreen extends StatelessWidget {
  /// المسار الذي فشل حلّه (يُعرض للتشخيص).
  final String? attemptedLocation;

  /// عندما تكون الشاشة داخل [MainShell] (الذي يوفّر Scaffold و AppBar
  /// و الشريط الجانبي) نضع [embedded] = true كي لا يظهر شريطا عنوان
  /// متتاليان أو هيكلان متداخلان.
  final bool embedded;

  const NotFoundScreen({
    super.key,
    this.attemptedLocation,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final content = _buildContent(context);
    if (embedded) return content;

    final canPop = Navigator.of(context).canPop();
    return Scaffold(
      backgroundColor: AppColors.scaffoldFor(context),
      appBar: AppBar(
        title: const Text('الصفحة غير موجودة'),
        centerTitle: true,
        leading: canPop
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: 'رجوع',
                onPressed: () => context.pop(),
              )
            : null,
        actions: [
          IconButton(
            icon: const Icon(Icons.dashboard_outlined),
            tooltip: 'لوحة التحكم',
            onPressed: () => context.go('/'),
          ),
        ],
      ),
      body: content,
    );
  }

  Widget _buildContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canPop = Navigator.of(context).canPop();

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppDimens.s6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                Icons.travel_explore,
                size: 72,
                color: scheme.primary.withValues(alpha: 0.55),
              ),
              const SizedBox(height: AppDimens.s4),
              Text(
                'الصفحة غير موجودة',
                textAlign: TextAlign.center,
                style: AppTextStyles.headlineSmallFor(context).copyWith(
                  color: AppColors.textStrong,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppDimens.s2),
              Text(
                'الرابط الذي طلبته غير معرّف في النظام أو تم نقله.',
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMediumFor(context),
              ),
              if (attemptedLocation != null && attemptedLocation!.isNotEmpty) ...[
                const SizedBox(height: AppDimens.s3),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.s3,
                    vertical: AppDimens.s2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceFor(context),
                    borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                    border: Border.all(color: AppColors.borderFor(context)),
                  ),
                  child: Text(
                    attemptedLocation!,
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontFamily: 'monospace',
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppDimens.s5),
              ElevatedButton.icon(
                onPressed: () => context.go('/'),
                icon: const Icon(Icons.dashboard, size: 20),
                label: const Text('العودة للوحة التحكم'),
              ),
              const SizedBox(height: AppDimens.s2),
              Row(
                children: [
                  if (canPop) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => context.pop(),
                        icon: const Icon(Icons.arrow_back, size: 20),
                        label: const Text('رجوع'),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s2),
                  ],
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.go('/'),
                      icon: const Icon(Icons.refresh, size: 20),
                      label: const Text('الرئيسية'),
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
