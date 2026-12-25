// ============================================================================
// AppBreadcrumbs — مسار التنقّل (Breadcrumbs) + زر الرجوع
// ============================================================================
// يحوّل مسار go_router إلى سلسلة عربية مفهومة:
//   /sales/quotes/create  →  المبيعات / عروض الأسعار / عرض سعر جديد
// كل مقطع (ما عدا الأخير) قابل للنقر للعودة إلى مستواه.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';
import 'command_palette.dart';

/// مقطع واحد في مسار التنقّل.
class _Crumb {
  final String label;
  final String? route;
  const _Crumb(this.label, this.route);
}

/// خريطة مقاطع المسار إلى تسميات عربية.
const Map<String, String> _segmentLabels = {
  'journal-entries': 'قيود اليومية',
  'create': 'جديد',
  'invoices': 'الفواتير',
  'payments': 'المدفوعات',
  'customers': 'العملاء',
  'suppliers': 'الموردون',
  'statement': 'كشف الحساب',
  'edit': 'تعديل',
  'chart-of-accounts': 'دليل الحسابات',
  'general-ledger': 'دفتر الأستاذ',
  'opening-balances': 'الأرصدة الافتتاحية',
  'fiscal-periods': 'الفترات المالية',
  'recurring-entries': 'القيود المتكررة',
  'accounts': 'الحسابات',
  'funds': 'الصناديق',
  'transfer': 'تحويل',
  'detail': 'تفصيل',
  'cheques': 'الشيكات',
  'currencies': 'العملات',
  'products': 'المنتجات',
  'inventory': 'المخزون',
  'item-card': 'بطاقة صنف',
  'categories': 'التصنيفات',
  'sales': 'المبيعات',
  'quotes': 'عروض الأسعار',
  'orders': 'أوامر البيع',
  'deliveries': 'أذون التسليم',
  'picking': 'أوامر التحضير',
  'shipping': 'الشحن',
  'returns': 'المرتجعات',
  'purchases': 'مرتجعات المشتريات',
  'purchase': 'المشتريات',
  'purchase-orders': 'أوامر الشراء',
  'grn': 'استلام البضاعة',
  'matching': 'المطابقة',
  'pos': 'نقطة البيع',
  'receipts': 'الإيصالات',
  'reports': 'التقارير',
  'trial-balance': 'ميزان المراجعة',
  'balance-sheet': 'الميزانية العمومية',
  'income-statement': 'قائمة الدخل',
  'cash-flow': 'التدفق النقدي',
  'aging': 'أعمار الديون',
  'budgets': 'الموازنات',
  'reconciliation': 'المطابقة البنكية',
  'fixed-assets': 'الأصول الثابتة',
  'assets': 'الأصول',
  'payroll': 'الرواتب',
  'hr': 'الموارد البشرية',
  'leave-requests': 'طلبات الإجازة',
  'timesheets': 'سجلات الدوام',
  'projects': 'المشاريع',
  'accounting': 'المحاسبة',
  'manufacturing': 'التصنيع',
  'boms': 'قوائم المواد',
  'work-orders': 'أوامر التصنيع',
  'planning': 'تخطيط الإنتاج',
  'variance': 'الانحرافات',
  'users': 'المستخدمون',
  'roles': 'الأدوار والصلاحيات',
  'audit': 'سجل التدقيق',
  'settings': 'الإعدادات',
  'branches': 'الفروع',
  'centers': 'المراكز',
  'sites': 'المواقع',
  'approvals': 'الموافقات',
  'workflows': 'مسارات العمل',
  'import-center': 'مركز الاستيراد',
  'interop': 'التكامل',
  'api-console': 'وحدة التكامل',
  'import': 'الاستيراد',
  'profile': 'الملف الشخصي',
  'notifications': 'الإشعارات',
  'setup': 'التهيئة',
  'tour': 'الجولة التعريفية',
};

/// مجموعات المستوى الأول: تسمية المجموعة التي ينتمي إليها المقطع.
const Map<String, String> _rootGroupFor = {
  'journal-entries': 'المحاسبة والمالية',
  'chart-of-accounts': 'المحاسبة والمالية',
  'general-ledger': 'المحاسبة والمالية',
  'opening-balances': 'المحاسبة والمالية',
  'fiscal-periods': 'المحاسبة والمالية',
  'recurring-entries': 'المحاسبة والمالية',
  'accounts': 'المحاسبة والمالية',
  'invoices': 'المبيعات ونقاط البيع',
  'sales': 'المبيعات ونقاط البيع',
  'pos': 'المبيعات ونقاط البيع',
  'returns': 'المبيعات ونقاط البيع',
  'purchase-orders': 'المشتريات والمخزون',
  'purchase': 'المشتريات والمخزون',
  'inventory': 'المشتريات والمخزون',
  'products': 'المشتريات والمخزون',
  'categories': 'المشتريات والمخزون',
  'customers': 'العملاء والموردون والخزينة',
  'suppliers': 'العملاء والموردون والخزينة',
  'funds': 'العملاء والموردون والخزينة',
  'cheques': 'العملاء والموردون والخزينة',
  'payments': 'العملاء والموردون والخزينة',
  'currencies': 'العملاء والموردون والخزينة',
  'fixed-assets': 'الأصول والرواتب والمشاريع',
  'assets': 'الأصول والرواتب والمشاريع',
  'payroll': 'الأصول والرواتب والمشاريع',
  'hr': 'الأصول والرواتب والمشاريع',
  'projects': 'الأصول والرواتب والمشاريع',
  'manufacturing': 'الأصول والرواتب والمشاريع',
  'reports': 'التقارير المالية',
  'users': 'الإدارة والإعدادات',
  'roles': 'الإدارة والإعدادات',
  'audit': 'الإدارة والإعدادات',
  'settings': 'الإدارة والإعدادات',
  'branches': 'الإدارة والإعدادات',
  'centers': 'الإدارة والإعدادات',
  'sites': 'الإدارة والإعدادات',
  'approvals': 'الإدارة والإعدادات',
  'workflows': 'الإدارة والإعدادات',
  'import-center': 'الإدارة والإعدادات',
  'interop': 'الإدارة والإعدادات',
  'profile': 'الإدارة والإعدادات',
};

/// يبني سلاسل المسار من المسار الفعلي.
List<_Crumb> _buildCrumbs(String location) {
  if (location == '/' || location.isEmpty) {
    return const [_Crumb('لوحة القيادة', '/')];
  }
  final parts = location.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return const [_Crumb('لوحة القيادة', '/')];

  final crumbs = <_Crumb>[const _Crumb('لوحة القيادة', '/')];

  // المجموعة المنطقية للمقطع الأول
  final group = _rootGroupFor[parts.first];
  if (group != null) crumbs.add(_Crumb(group, null));

  final buffer = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    final seg = parts[i];
    buffer.write('/$seg');
    final isUuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(seg);
    final label = _segmentLabels[seg] ?? (isUuid ? 'تفاصيل' : seg);
    final isLast = i == parts.length - 1;
    crumbs.add(_Crumb(label, isLast ? null : buffer.toString()));
  }
  return crumbs;
}

/// شريط المسار الموحّد أعلى كل شاشة.
class AppBreadcrumbs extends StatelessWidget {
  final String location;

  /// هل يُعرض زر الرجوع؟ (يُخفى في لوحة القيادة)
  final bool showBack;

  const AppBreadcrumbs({
    super.key,
    required this.location,
    this.showBack = true,
  });

  @override
  Widget build(BuildContext context) {
    final crumbs = _buildCrumbs(location);
    final canBack = showBack && location != '/';

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppColors.borderFor(context), width: 1),
        ),
      ),
      child: Row(
        children: [
          if (canBack)
            Tooltip(
              message: 'رجوع (Alt+←)',
              child: InkWell(
                onTap: () {
                  if (context.canPop()) {
                    context.pop();
                  } else {
                    context.go('/');
                  }
                },
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.arrow_forward,
                          size: 15, color: AppColors.textMutedFor(context)),
                      const SizedBox(width: 4),
                      Text(
                        'رجوع',
                        style: AppTextStyles.labelSmall.copyWith(
                          fontSize: 11,
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (canBack)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppDimens.s2),
              child: Text('|',
                  style: TextStyle(
                    color: AppColors.borderFor(context),
                    fontSize: 12,
                  )),
            ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < crumbs.length; i++) ...[
                    if (i > 0)
                      Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: AppDimens.s1),
                        child: Icon(
                          Icons.chevron_left,
                          size: 14,
                          color: AppColors.textMutedFor(context)
                              .withValues(alpha: 0.6),
                        ),
                      ),
                    _crumbText(context, crumbs[i], i == crumbs.length - 1),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s3),
          // اختصار لوحة الأوامر
          Tooltip(
            message: 'لوحة الأوامر (Ctrl+K)',
            child: InkWell(
              onTap: () => showCommandPalette(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                  border: Border.all(color: AppColors.borderFor(context)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.keyboard_command_key,
                        size: 13, color: AppColors.textMutedFor(context)),
                    const SizedBox(width: 3),
                    Text(
                      'K',
                      style: AppTextStyles.labelSmall.copyWith(
                        fontSize: 10,
                        color: AppColors.textMutedFor(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crumbText(BuildContext context, _Crumb crumb, bool isLast) {
    final style = AppTextStyles.labelSmall.copyWith(
      fontSize: 12,
      fontWeight: isLast ? FontWeight.w700 : FontWeight.w500,
      color: isLast
          ? AppColors.textFor(context)
          : AppColors.textMutedFor(context),
    );
    if (crumb.route == null || isLast) {
      return Text(crumb.label, style: style);
    }
    return InkWell(
      onTap: () => context.go(crumb.route!),
      borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
        child: Text(crumb.label, style: style),
      ),
    );
  }
}
