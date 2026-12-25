// ============================================================================
// report_designs.dart — أنماط عرض التقارير
// ============================================================================
// خمسة أنماط تُبدَّل من واجهة التقرير بلا تغيير أي شيفرة توليد: كل نمط يحدد
// كيف تُعرض نفس الأرقام (إجماليات أولاً؟ تفصيل؟ مقارنة؟ أعمار ديون؟).
//
// ⚠️ `report_project_sheet` هو الرابط المباشر مع نافذة المشاريع: يطبع
// بطاقة مشروع واحدة من بيانات `GET /api/projects/{id}/dashboard`.
//
// 🔒 كشف الحساب يدعم A4 و80mm عبر `supportsPaper`؛ بقية الأنماط A4 فقط
// لأن مصفوفات الأعمار والمقارنات لا تُقرأ على ورق حراري.
// ============================================================================

import 'template_registry.dart';

/// أنماط عرض التقارير.
final List<AppTemplate> reportDesigns = <AppTemplate>[
  // ==========================================================================
  // 1) تنفيذي — خلاصة ومؤشرات
  // ==========================================================================
  const AppTemplate(
    id: 'report_executive',
    kind: TemplateKind.report,
    version: 1,
    titleAr: 'تنفيذي (خلاصة)',
    category: 'تنفيذي',
    descriptionAr: 'مؤشرات وإجماليات أولاً، التفصيل في ملحق — لقراءة الإدارة السريعة',
    iconKey: 'executive',
    defaults: <String, dynamic>{
      'papers': <String>['A4'],
      'show_totals_first': true,
      'show_details': true,
      'show_trend_arrows': true,
      'max_detail_rows': 200,
    },
  ),

  // ==========================================================================
  // 2) تفصيلي للمراجعة
  // ==========================================================================
  const AppTemplate(
    id: 'report_audit',
    kind: TemplateKind.report,
    version: 1,
    titleAr: 'تفصيلي للمراجعة',
    category: 'محاسبي',
    descriptionAr: 'كل صف مع مرجعه وتاريخه وأرقام ترحيله — لمراجعة المدقق',
    iconKey: 'audit',
    defaults: <String, dynamic>{
      'papers': <String>['A4'],
      'show_totals_first': false,
      'show_details': true,
      'show_reference_column': true,
      'show_running_balance': true,
      'max_detail_rows': 5000,
    },
  ),

  // ==========================================================================
  // 3) مقارن — فترة مقابل فترة
  // ==========================================================================
  const AppTemplate(
    id: 'report_period',
    kind: TemplateKind.report,
    version: 1,
    titleAr: 'مقارن (فترة مقابل فترة)',
    category: 'تحليلي',
    descriptionAr: 'أرقام الفترة الحالية مقابل السابقة مع نسبة التغيّر',
    iconKey: 'compare',
    defaults: <String, dynamic>{
      'papers': <String>['A4'],
      'show_totals_first': true,
      'show_details': true,
      'compare_previous_period': true,
      'show_change_percent': true,
    },
  ),

  // ==========================================================================
  // 4) أعمار الديون
  // ==========================================================================
  const AppTemplate(
    id: 'report_aging',
    kind: TemplateKind.report,
    version: 1,
    titleAr: 'أعمار الديون (مصفوفة)',
    category: 'تحصيل',
    descriptionAr: 'توزيع الأرصدة على خانات 30/60/90/أكثر لمتابعة التحصيل',
    iconKey: 'aging',
    defaults: <String, dynamic>{
      'papers': <String>['A4'],
      'show_totals_first': false,
      'bucket_days': <int>[30, 60, 90],
      'show_last_activity': true,
    },
  ),

  // ==========================================================================
  // 5) بطاقة مشروع — مرتبطة بنافذة المشاريع
  // ==========================================================================
  const AppTemplate(
    id: 'report_project_sheet',
    kind: TemplateKind.report,
    version: 1,
    titleAr: 'بطاقة مشروع',
    category: 'مشاريع',
    descriptionAr: 'بطاقة مشروع واحدة: الميزانية، المنصرف، نسبة الإنجاز، والمراحل',
    iconKey: 'project',
    defaults: <String, dynamic>{
      'papers': <String>['A4'],
      'show_totals_first': true,
      'show_progress_bar': true,
      'show_milestones': true,
      'show_budget_vs_actual': true,
      'link_project_screen': true,
    },
  ),
];
