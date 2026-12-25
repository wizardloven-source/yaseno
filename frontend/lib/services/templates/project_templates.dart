// ============================================================================
// project_templates.dart — 20 قالب مشروع جاهز التجهيز
// ============================================================================
// كل قالب يصف: مراكز الكلفة والربح، بنود الإيراد والمصروف الافتراضية، وحدات
// القياس، والتصميم المقترح للفاتورة والتقرير.
//
// ⚠️ هذه **بيانات** لا منطق. التوليد الفعلي في `TemplateFactory`، والتحقق من
// الاستحقاق في `TemplateEntitlementService`. لا يقرأ هذا الملف أي حالة.
//
// 🔒 التصنيفات (`category`) تُستخدم للتبويبات في نافذة المشاريع، فحافظ على
// ثباتها كي لا تتبدّل التبويبات بين الإصدارات.
// ============================================================================

import 'template_registry.dart';

/// مجموعات الاستحقاق: تُبقي تعريفات الحزم في مكان واحد بدل تكرارها 20 مرة.
class _Packs {
  /// حزمة الثروة الحيوانية.
  static const TemplateEntitlement livestock = TemplateEntitlement(
    access: TemplateAccess.paidAddon,
    packId: 'livestock_pack',
    packTitle: 'باقة الثروة الحيوانية',
    previewMode: PreviewMode.watermarked,
  );

  /// حزمة التصنيع والإنتاج.
  static const TemplateEntitlement manufacturing = TemplateEntitlement(
    access: TemplateAccess.paidAddon,
    packId: 'manufacturing_pack',
    packTitle: 'باقة التصنيع والإنتاج',
    previewMode: PreviewMode.watermarked,
  );

  /// حزمة الخدمات والمهن.
  static const TemplateEntitlement services = TemplateEntitlement(
    access: TemplateAccess.paidAddon,
    packId: 'services_pack',
    packTitle: 'باقة الخدمات والمهن',
    previewMode: PreviewMode.structureOnly,
  );
}

// --- تصنيفات قطاعية موحّدة ---
const String _catAgri = 'الثروة الحيوانية والزراعة';
const String _catTrade = 'التجارة والتوزيع';
const String _catIndustry = 'التصنيع والإنتاج';
const String _catService = 'الخدمات والمهن';

/// قوالب المشاريع العشرون.
///
/// الترتيب مقصود: الزراعة والثروة الحيوانية أولاً لأنها الأكثر طلباً في
/// السوق المستهدف، ثم التجارة، ثم التصنيع، ثم الخدمات.
final List<AppTemplate> projectTemplates = <AppTemplate>[
  // ==========================================================================
  // 1) مدجنة بياض — إنتاج بيض المائدة
  // ==========================================================================
  const AppTemplate(
    id: 'proj_poultry_layers',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مدجنة بياض',
    category: _catAgri,
    descriptionAr: 'إنتاج بيض المائدة — عنابر تربية، أعلاف، بيطري، وتجميع بيض',
    iconKey: 'egg',
    entitlement: _Packs.livestock,
    suggestedInvoiceDesign: 'invoice_tax',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'LAY-HEN', name: 'عنابر التربية', note: 'بيوت التربية'),
      TemplateCostCenter(code: 'LAY-FEED', name: 'الأعلاف', note: 'ختام + نامي'),
      TemplateCostCenter(code: 'LAY-VET', name: 'الرعاية البيطرية'),
      TemplateCostCenter(code: 'LAY-EGG', name: 'تجميع البيض وتعبئته', isProfit: true),
      TemplateCostCenter(code: 'LAY-SALE', name: 'بيع البيض', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع بيض مائدة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كرتونة'),
      TemplateLineItem(name: 'إيراد بيع سماد طبيعي', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'إيراد بيع دجاج مستبعد', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'علف ختام', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'علف نامي', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'كتاكيت (شراء)', suggestedAccount: '5100', unit: 'طير'),
      TemplateLineItem(name: 'أدوية ولقاحات', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'فرشة نشارة', suggestedAccount: '5100', unit: 'متر مكعب'),
      TemplateLineItem(name: 'كهرباء ومياه', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'أجور عمالة', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'كراتين تغليف', suggestedAccount: '5200', unit: 'كرتونة'),
    ],
    units: <String>['طير', 'كيس', 'كرتونة', 'كرتون بيض (30)', 'كجم', 'طن', 'عبوة', 'ليتر', 'متر مكعب'],
    defaults: <String, dynamic>{'bird_capacity': 10000, 'cycle_weeks': 78},
  ),

  // ==========================================================================
  // 2) مدجنة لاحم — تسمين
  // ==========================================================================
  const AppTemplate(
    id: 'proj_poultry_broilers',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مدجنة لاحم',
    category: _catAgri,
    descriptionAr: 'تسمين فروج — دورات 35 يوم، أعلاف بادئ/نامي/ختام',
    iconKey: 'chicken',
    entitlement: _Packs.livestock,
    suggestedInvoiceDesign: 'invoice_tax',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'BRO-HOUSE', name: 'عنابر التسمين'),
      TemplateCostCenter(code: 'BRO-FEED', name: 'أعلاف التسمين'),
      TemplateCostCenter(code: 'BRO-VET', name: 'الوقاية البيطرية'),
      TemplateCostCenter(code: 'BRO-SALE', name: 'بيع الدواجن', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع دجاج لاحم', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'إيراد بيع مخلفات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'كتاكيت لاحم', suggestedAccount: '5100', unit: 'طير'),
      TemplateLineItem(name: 'علف بادئ', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'علف نامي', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'علف ختام', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'تحصينات', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'غاز تدفئة', suggestedAccount: '5200', unit: 'أسطوانة'),
      TemplateLineItem(name: 'عمالة عنابر', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['طير', 'كيس', 'كجم', 'طن', 'عبوة', 'أسطوانة', 'ليتر'],
    defaults: <String, dynamic>{'bird_capacity': 5000, 'cycle_days': 35},
  ),

  // ==========================================================================
  // 3) معمل أعلاف وخلاطات
  // ==========================================================================
  const AppTemplate(
    id: 'proj_feed_mill',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'معمل أعلاف وخلاطات',
    category: _catIndustry,
    descriptionAr: 'خلط وتصنيع أعلاف — مواد خام، خلاطات، تعبئة وبيع',
    iconKey: 'mill',
    entitlement: _Packs.manufacturing,
    suggestedInvoiceDesign: 'invoice_warehouse',
    suggestedReportDesign: 'report_audit',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'FML-RAW', name: 'المواد الخام'),
      TemplateCostCenter(code: 'FML-MIX', name: 'الخلط والتشغيل'),
      TemplateCostCenter(code: 'FML-PACK', name: 'التعبئة والتغليف'),
      TemplateCostCenter(code: 'FML-SALE', name: 'بيع الأعلاف', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع أعلاف جاهزة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'إيراد خلط للغير', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'ذرة صفراء', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'كسب صويا', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'حجر جيري / مركزات', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'أكياس تعبئة', suggestedAccount: '5200', unit: 'كيس'),
      TemplateLineItem(name: 'كهرباء تشغيل', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'صيانة خلاطات', suggestedAccount: '5200', unit: 'مرة'),
    ],
    units: <String>['طن', 'كجم', 'كيس', 'شهر', 'مرة', 'ليتر'],
    defaults: <String, dynamic>{'capacity_ton_per_hour': 5},
  ),

  // ==========================================================================
  // 4) مكتب خدمات / أدوية بيطرية
  // ==========================================================================
  const AppTemplate(
    id: 'proj_vet_services',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مكتب خدمات وأدوية بيطرية',
    category: _catService,
    descriptionAr: 'عيادة بيطرية ومستودع أدوية — كشف، تحصين، وبيع مستلزمات',
    iconKey: 'vet',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_classic',
    suggestedReportDesign: 'report_executive',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'VET-CLINIC', name: 'العيادة والكشف'),
      TemplateCostCenter(code: 'VET-STORE', name: 'مستودع الأدوية'),
      TemplateCostCenter(code: 'VET-FIELD', name: 'زيارات ميدانية'),
      TemplateCostCenter(code: 'VET-SALE', name: 'إيراد الخدمات والبيع', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد كشف بيطري', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'زيارة'),
      TemplateLineItem(name: 'إيراد تحصين', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طير'),
      TemplateLineItem(name: 'إيراد بيع أدوية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'عبوة'),
      TemplateLineItem(name: 'شراء أدوية ولقاحات', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'مستلزمات طبية', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'وقود زيارات', suggestedAccount: '5200', unit: 'ليتر'),
      TemplateLineItem(name: 'إيجار العيادة', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'رواتب', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['زيارة', 'طير', 'عبوة', 'ليتر', 'شهر', 'ساعة'],
    defaults: <String, dynamic>{'house_call_fee': 0},
  ),

  // ==========================================================================
  // 5) مزرعة أبقار / ألبان
  // ==========================================================================
  const AppTemplate(
    id: 'proj_dairy',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مزرعة أبقار وألبان',
    category: _catAgri,
    descriptionAr: 'حلابة ألبان — تغذية، حلب، تبريد، وبيع حليب',
    iconKey: 'cow',
    entitlement: _Packs.livestock,
    suggestedInvoiceDesign: 'invoice_tax',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'DRY-HERD', name: 'قطيع الحلابة'),
      TemplateCostCenter(code: 'DRY-FEED', name: 'التغذية'),
      TemplateCostCenter(code: 'DRY-MILK', name: 'الحلب والتبريد'),
      TemplateCostCenter(code: 'DRY-VET', name: 'الصحة الحيوانية'),
      TemplateCostCenter(code: 'DRY-SALE', name: 'بيع الحليب', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع حليب', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'ليتر'),
      TemplateLineItem(name: 'إيراد بيع عجول', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'رأس'),
      TemplateLineItem(name: 'إيراد بيع روث', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'علف مركز', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'دريس وسيلاج', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'شراء أبقار', suggestedAccount: '5100', unit: 'رأس'),
      TemplateLineItem(name: 'تلقيح وأدوية', suggestedAccount: '5100', unit: 'مرة'),
      TemplateLineItem(name: 'كهرباء تبريد', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'عمالة حلابة', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['ليتر', 'رأس', 'كيس', 'طن', 'كجم', 'شهر', 'مرة'],
    defaults: <String, dynamic>{'herd_size': 50, 'milk_liters_day': 500},
  ),

  // ==========================================================================
  // 6) مزرعة أغنام / تسمين
  // ==========================================================================
  const AppTemplate(
    id: 'proj_sheep',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مزرعة أغنام وتسمين',
    category: _catAgri,
    descriptionAr: 'تسمين خراف ودورات إنتاج — علف، صحة، وبيع',
    iconKey: 'sheep',
    entitlement: _Packs.livestock,
    suggestedInvoiceDesign: 'invoice_classic',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'SHP-PEN', name: 'حظائر التسمين'),
      TemplateCostCenter(code: 'SHP-FEED', name: 'الأعلاف'),
      TemplateCostCenter(code: 'SHP-VET', name: 'الصحة الحيوانية'),
      TemplateCostCenter(code: 'SHP-SALE', name: 'بيع الخراف', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع خراف', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'رأس'),
      TemplateLineItem(name: 'إيراد بيع صوف', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'شراء خراف', suggestedAccount: '5100', unit: 'رأس'),
      TemplateLineItem(name: 'علف تسمين', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'تبن وقش', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'أدوية وتحصين', suggestedAccount: '5100', unit: 'مرة'),
      TemplateLineItem(name: 'عمالة حظائر', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['رأس', 'كيس', 'طن', 'كجم', 'شهر', 'مرة'],
    defaults: <String, dynamic>{'head_count': 200, 'fattening_days': 120},
  ),

  // ==========================================================================
  // 7) مشتل / إنتاج زراعي محمي
  // ==========================================================================
  const AppTemplate(
    id: 'proj_greenhouse',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مشتل وإنتاج زراعي محمي',
    category: _catAgri,
    descriptionAr: 'بيوت محمية ومشتل — شتلات، ري، أسمدة، وحصاد',
    iconKey: 'plant',
    entitlement: _Packs.livestock,
    suggestedInvoiceDesign: 'invoice_modern',
    suggestedReportDesign: 'report_period',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'GRN-HOUSE', name: 'البيوت المحمية'),
      TemplateCostCenter(code: 'GRN-NURSERY', name: 'المشتل'),
      TemplateCostCenter(code: 'GRN-IRR', name: 'الري والتسميد'),
      TemplateCostCenter(code: 'GRN-SALE', name: 'بيع الإنتاج', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع شتلات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'شتلة'),
      TemplateLineItem(name: 'إيراد بيع خضار', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'بذور وشتلات', suggestedAccount: '5100', unit: 'شتلة'),
      TemplateLineItem(name: 'أسمدة ومبيدات', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'أكياس وعلب زراعة', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'مياه وري', suggestedAccount: '5200', unit: 'متر مكعب'),
      TemplateLineItem(name: 'عمالة زراعية', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['شتلة', 'كجم', 'طن', 'عبوة', 'كيس', 'متر مكعب', 'شهر'],
    defaults: <String, dynamic>{'greenhouse_count': 3},
  ),

  // ==========================================================================
  // 8) تجارة جملة ومواد غذائية
  // ==========================================================================
  const AppTemplate(
    id: 'proj_wholesale_food',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'تجارة جملة ومواد غذائية',
    category: _catTrade,
    descriptionAr: 'توزيع جملة — مستودع، بضاعة، نقل، وبيع آجل',
    iconKey: 'warehouse',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_tax',
    suggestedReportDesign: 'report_aging',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'WSF-STORE', name: 'المستودع'),
      TemplateCostCenter(code: 'WSF-TRANS', name: 'النقل والتوزيع'),
      TemplateCostCenter(code: 'WSF-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع مواد غذائية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كرتونة'),
      TemplateLineItem(name: 'إيراد بيع جملة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كيس'),
      TemplateLineItem(name: 'شراء بضاعة', suggestedAccount: '5100', unit: 'كرتونة'),
      TemplateLineItem(name: 'نقل وشحن', suggestedAccount: '5200', unit: 'شحنة'),
      TemplateLineItem(name: 'إيجار مستودع', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'أجور عمالة', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['كرتونة', 'كيس', 'كجم', 'طن', 'شحنة', 'شهر'],
    defaults: <String, dynamic>{'credit_days': 30},
  ),

  // ==========================================================================
  // 9) سوبرماركت / بقالة (POS)
  // ==========================================================================
  const AppTemplate(
    id: 'proj_supermarket',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'سوبرماركت وبقالة (نقاط بيع)',
    category: _catTrade,
    descriptionAr: 'بيع تجزئة بنقاط بيع — ورديات، صندوق، ومخزون سريع الدوران',
    iconKey: 'store',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_pos80',
    suggestedReportDesign: 'report_executive',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'SMK-FLOOR', name: 'صالة البيع'),
      TemplateCostCenter(code: 'SMK-STORE', name: 'المخزن'),
      TemplateCostCenter(code: 'SMK-POS', name: 'نقاط البيع', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع تجزئة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'قطعة'),
      TemplateLineItem(name: 'شراء بضاعة', suggestedAccount: '5100', unit: 'قطعة'),
      TemplateLineItem(name: 'أكياس وتغليف', suggestedAccount: '5200', unit: 'كيس'),
      TemplateLineItem(name: 'كهرباء وتبريد', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'عمالة ورديات', suggestedAccount: '5200', unit: 'وردية'),
    ],
    units: <String>['قطعة', 'كيس', 'كجم', 'كرتونة', 'وردية', 'شهر'],
    defaults: <String, dynamic>{'pos_terminals': 2},
  ),

  // ==========================================================================
  // 10) معرض إلكترونيات وموبايلات
  // ==========================================================================
  const AppTemplate(
    id: 'proj_electronics',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'معرض إلكترونيات وموبايلات',
    category: _catTrade,
    descriptionAr: 'بيع أجهزة وملحقات — ضمان، صيانة، وتقسيط',
    iconKey: 'device',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_modern',
    suggestedReportDesign: 'report_executive',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'ELC-SHOW', name: 'صالة العرض'),
      TemplateCostCenter(code: 'ELC-WRANTY', name: 'الضمان والصيانة'),
      TemplateCostCenter(code: 'ELC-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع أجهزة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'قطعة'),
      TemplateLineItem(name: 'إيراد ملحقات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'قطعة'),
      TemplateLineItem(name: 'إيراد صيانة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'مرة'),
      TemplateLineItem(name: 'شراء أجهزة', suggestedAccount: '5100', unit: 'قطعة'),
      TemplateLineItem(name: 'قطع غيار', suggestedAccount: '5100', unit: 'قطعة'),
      TemplateLineItem(name: 'إيجار معرض', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'إعلانات', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['قطعة', 'مرة', 'شهر'],
    defaults: <String, dynamic>{'warranty_months': 12},
  ),

  // ==========================================================================
  // 11) مواد بناء وحديد
  // ==========================================================================
  const AppTemplate(
    id: 'proj_building_materials',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مواد بناء وحديد',
    category: _catTrade,
    descriptionAr: 'بيع بالوزن والكميات الكبيرة — حديد، إسمنت، رمل، ورديات تحميل',
    iconKey: 'bricks',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_warehouse',
    suggestedReportDesign: 'report_aging',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'BMY-YARD', name: 'الساحة والمخزون'),
      TemplateCostCenter(code: 'BMY-TRANS', name: 'النقل والتوصيل'),
      TemplateCostCenter(code: 'BMY-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع حديد', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'إيراد بيع إسمنت', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طن'),
      TemplateLineItem(name: 'إيراد بيع رمل وحصى', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'متر مكعب'),
      TemplateLineItem(name: 'شراء حديد', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'شراء إسمنت', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'نقل وتحميل', suggestedAccount: '5200', unit: 'شحنة'),
      TemplateLineItem(name: 'عمالة ساحة', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['طن', 'متر مكعب', 'كجم', 'شحنة', 'شهر'],
    defaults: <String, dynamic>{'credit_days': 45},
  ),

  // ==========================================================================
  // 12) مقاولات وتشطيبات
  // ==========================================================================
  const AppTemplate(
    id: 'proj_contracting',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مقاولات وتشطيبات',
    category: _catService,
    descriptionAr: 'مشاريع بعقود ومستخلصات — مراحل إنجاز وفواتير مرحلية',
    iconKey: 'crane',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_quote',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'CON-SITE', name: 'الموقع'),
      TemplateCostCenter(code: 'CON-MAT', name: 'المواد'),
      TemplateCostCenter(code: 'CON-LABOR', name: 'العمالة والمقاولون من الباطن'),
      TemplateCostCenter(code: 'CON-CONT', name: 'العقود والمستخلصات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد مستخلص مشروع', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'مستخلص'),
      TemplateLineItem(name: 'إيراد أعمال إضافية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'مرة'),
      TemplateLineItem(name: 'مواد بناء', suggestedAccount: '5100', unit: 'طن'),
      TemplateLineItem(name: 'أجور عمالة', suggestedAccount: '5100', unit: 'شهر'),
      TemplateLineItem(name: 'مقاولو باطن', suggestedAccount: '5100', unit: 'عقد'),
      TemplateLineItem(name: 'معدات وآليات', suggestedAccount: '5200', unit: 'يوم'),
      TemplateLineItem(name: 'تأمينات وتراخيص', suggestedAccount: '5200', unit: 'مرة'),
    ],
    units: <String>['مستخلص', 'طن', 'متر مربع', 'متر مكعب', 'يوم', 'شهر', 'عقد', 'مرة'],
    defaults: <String, dynamic>{'retention_percent': 5, 'progress_billing': true},
  ),

  // ==========================================================================
  // 13) ورشة صيانة / ميكانيك
  // ==========================================================================
  const AppTemplate(
    id: 'proj_workshop',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'ورشة صيانة وميكانيك',
    category: _catService,
    descriptionAr: 'أوامر شغل وصيانة — قطع غيار، أجور يد، وساعات عمل',
    iconKey: 'wrench',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_classic',
    suggestedReportDesign: 'report_executive',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'WSH-BAY', name: 'أقسام الصيانة'),
      TemplateCostCenter(code: 'WSH-PARTS', name: 'قطع الغيار'),
      TemplateCostCenter(code: 'WSH-LABOR', name: 'أجور اليد', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد أجور صيانة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'ساعة'),
      TemplateLineItem(name: 'إيراد بيع قطع غيار', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'قطعة'),
      TemplateLineItem(name: 'شراء قطع غيار', suggestedAccount: '5100', unit: 'قطعة'),
      TemplateLineItem(name: 'زيوت وشحوم', suggestedAccount: '5100', unit: 'ليتر'),
      TemplateLineItem(name: 'أجور فنيين', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'إيجار الورشة', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['ساعة', 'قطعة', 'ليتر', 'مرة', 'شهر'],
    defaults: <String, dynamic>{'labor_rate': 0},
  ),

  // ==========================================================================
  // 14) مطعم / مطبخ مركزي
  // ==========================================================================
  const AppTemplate(
    id: 'proj_restaurant',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مطعم ومطبخ مركزي',
    category: _catService,
    descriptionAr: 'بيع أصناف وتكاليف تشغيل — مواد أولية، مطبخ، وصالة',
    iconKey: 'food',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_pos80',
    suggestedReportDesign: 'report_period',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'RST-KITCHEN', name: 'المطبخ'),
      TemplateCostCenter(code: 'RST-HALL', name: 'الصالة والخدمة'),
      TemplateCostCenter(code: 'RST-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع أصناف', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طبق'),
      TemplateLineItem(name: 'إيراد توصيل', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'طلب'),
      TemplateLineItem(name: 'مواد أولية', suggestedAccount: '5100', unit: 'كجم'),
      TemplateLineItem(name: 'غاز ووقود', suggestedAccount: '5200', unit: 'أسطوانة'),
      TemplateLineItem(name: 'عمالة مطبخ', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'تغليف طلبات', suggestedAccount: '5200', unit: 'طلب'),
    ],
    units: <String>['طبق', 'طلب', 'كجم', 'أسطوانة', 'شهر'],
    defaults: <String, dynamic>{'tables': 10},
  ),

  // ==========================================================================
  // 15) مخبز وحلويات ومعجنات
  // ==========================================================================
  const AppTemplate(
    id: 'proj_bakery',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مخبز وحلويات ومعجنات',
    category: _catIndustry,
    descriptionAr: 'إنتاج مخبوزات — دقيق، عجين، أفران، وتوزيع',
    iconKey: 'bakery',
    entitlement: _Packs.manufacturing,
    suggestedInvoiceDesign: 'invoice_pos80',
    suggestedReportDesign: 'report_period',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'BAK-PROD', name: 'الإنتاج والعجين'),
      TemplateCostCenter(code: 'BAK-OVEN', name: 'الأفران'),
      TemplateCostCenter(code: 'BAK-DIST', name: 'التوزيع والبيع', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع مخبوزات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'إيراد بيع حلويات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'كجم'),
      TemplateLineItem(name: 'دقيق', suggestedAccount: '5100', unit: 'كيس'),
      TemplateLineItem(name: 'سكر ومواد تحلية', suggestedAccount: '5100', unit: 'كجم'),
      TemplateLineItem(name: 'خميرة ومحسّنات', suggestedAccount: '5100', unit: 'كجم'),
      TemplateLineItem(name: 'غاز أفران', suggestedAccount: '5200', unit: 'أسطوانة'),
      TemplateLineItem(name: 'علب وتغليف', suggestedAccount: '5200', unit: 'علبة'),
      TemplateLineItem(name: 'عمالة إنتاج', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['كجم', 'كيس', 'علبة', 'أسطوانة', 'قطعة', 'شهر'],
    defaults: <String, dynamic>{'daily_batches': 20},
  ),

  // ==========================================================================
  // 16) صيدلية ومستلزمات طبية
  // ==========================================================================
  const AppTemplate(
    id: 'proj_pharmacy',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'صيدلية ومستلزمات طبية',
    category: _catTrade,
    descriptionAr: 'بيع أدوية ومستلزمات — صلاحية، مخزون، ووصفات',
    iconKey: 'pharmacy',
    entitlement: TemplateEntitlement.free,
    suggestedInvoiceDesign: 'invoice_tax',
    suggestedReportDesign: 'report_aging',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'PHM-SHELF', name: 'الرفوف والمخزون'),
      TemplateCostCenter(code: 'PHM-COSM', name: 'مستحضرات وتجميل'),
      TemplateCostCenter(code: 'PHM-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد بيع أدوية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'عبوة'),
      TemplateLineItem(name: 'إيراد مستلزمات طبية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'قطعة'),
      TemplateLineItem(name: 'شراء أدوية', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'شراء مستلزمات', suggestedAccount: '5100', unit: 'قطعة'),
      TemplateLineItem(name: 'إيجار الصيدلية', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'رواتب صيادلة', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['عبوة', 'قطعة', 'علبة', 'شهر'],
    defaults: <String, dynamic>{'expiry_watch': true},
  ),

  // ==========================================================================
  // 17) مطبعة ودعاية وإعلان
  // ==========================================================================
  const AppTemplate(
    id: 'proj_printing',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مطبعة ودعاية وإعلان',
    category: _catIndustry,
    descriptionAr: 'أوامر طباعة — ورق، أحبار، تنفيذ، وتسليم',
    iconKey: 'print',
    entitlement: _Packs.manufacturing,
    suggestedInvoiceDesign: 'invoice_quote',
    suggestedReportDesign: 'report_audit',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'PRT-PREP', name: 'التجهيز والتصميم'),
      TemplateCostCenter(code: 'PRT-PRESS', name: 'الطباعة'),
      TemplateCostCenter(code: 'PRT-FINISH', name: 'التشطيب'),
      TemplateCostCenter(code: 'PRT-SALE', name: 'المبيعات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد أمر طباعة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'أمر'),
      TemplateLineItem(name: 'إيراد تصميم', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'تصميم'),
      TemplateLineItem(name: 'ورق ومطبوعات', suggestedAccount: '5100', unit: 'رزمة'),
      TemplateLineItem(name: 'أحبار ومواد كيميائية', suggestedAccount: '5100', unit: 'عبوة'),
      TemplateLineItem(name: 'صيانة ماكينات', suggestedAccount: '5200', unit: 'مرة'),
      TemplateLineItem(name: 'عمالة تشغيل', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['أمر', 'تصميم', 'رزمة', 'عبوة', 'متر مربع', 'مرة', 'شهر'],
    defaults: <String, dynamic>{'price_per_sqm': 0},
  ),

  // ==========================================================================
  // 18) شركة نقل وتخليص / شحن
  // ==========================================================================
  const AppTemplate(
    id: 'proj_logistics',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'شركة نقل وتخليص وشحن',
    category: _catService,
    descriptionAr: 'رحلات وشحنات — وقود، سائقون، وتخليص جمركي',
    iconKey: 'truck',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_modern',
    suggestedReportDesign: 'report_period',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'LOG-FLEET', name: 'الأسطول'),
      TemplateCostCenter(code: 'LOG-FUEL', name: 'الوقود والصيانة'),
      TemplateCostCenter(code: 'LOG-CUSTOMS', name: 'التخليص'),
      TemplateCostCenter(code: 'LOG-SALE', name: 'إيراد الشحنات', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد شحنة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'شحنة'),
      TemplateLineItem(name: 'إيراد تخليص', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'ملف'),
      TemplateLineItem(name: 'وقود', suggestedAccount: '5100', unit: 'ليتر'),
      TemplateLineItem(name: 'صيانة مركبات', suggestedAccount: '5100', unit: 'مرة'),
      TemplateLineItem(name: 'أجور سائقين', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'رسوم جمركية', suggestedAccount: '5200', unit: 'ملف'),
      TemplateLineItem(name: 'تأمين شحنات', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['شحنة', 'ملف', 'ليتر', 'كيلومتر', 'طن', 'مرة', 'شهر'],
    defaults: <String, dynamic>{'fleet_size': 3},
  ),

  // ==========================================================================
  // 19) مركز تدريبي / أكاديمية
  // ==========================================================================
  const AppTemplate(
    id: 'proj_training_center',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'مركز تدريبي وأكاديمية',
    category: _catService,
    descriptionAr: 'دورات وتسجيل — مدربون، قاعات، وشهادات',
    iconKey: 'academy',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_classic',
    suggestedReportDesign: 'report_executive',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'TRN-COURSE', name: 'الدورات'),
      TemplateCostCenter(code: 'TRN-HALL', name: 'القاعات والتجهيز'),
      TemplateCostCenter(code: 'TRN-TRAINER', name: 'المدربون'),
      TemplateCostCenter(code: 'TRN-SALE', name: 'رسوم التسجيل', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد رسوم دورة', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'متدرب'),
      TemplateLineItem(name: 'إيراد شهادات', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'شهادة'),
      TemplateLineItem(name: 'أجور مدربين', suggestedAccount: '5100', unit: 'دورة'),
      TemplateLineItem(name: 'مواد تدريبية', suggestedAccount: '5100', unit: 'متدرب'),
      TemplateLineItem(name: 'إيجار قاعة', suggestedAccount: '5200', unit: 'يوم'),
      TemplateLineItem(name: 'إعلانات تسويق', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['متدرب', 'شهادة', 'دورة', 'يوم', 'ساعة', 'شهر'],
    defaults: <String, dynamic>{'seats_per_course': 25},
  ),

  // ==========================================================================
  // 20) شركة خدمية / وكالة (عقد سنوي)
  // ==========================================================================
  const AppTemplate(
    id: 'proj_service_agency',
    kind: TemplateKind.project,
    version: 1,
    titleAr: 'شركة خدمية ووكالة (عقد سنوي)',
    category: _catService,
    descriptionAr: 'عقود خدمة سنوية — أتعاب، اشتراكات، ومهام فريق',
    iconKey: 'handshake',
    entitlement: _Packs.services,
    suggestedInvoiceDesign: 'invoice_quote',
    suggestedReportDesign: 'report_project_sheet',
    costCenters: <TemplateCostCenter>[
      TemplateCostCenter(code: 'AGY-RETAINER', name: 'عقود الأتعاب'),
      TemplateCostCenter(code: 'AGY-TEAM', name: 'فريق التنفيذ'),
      TemplateCostCenter(code: 'AGY-OPS', name: 'مصاريف تشغيل'),
      TemplateCostCenter(code: 'AGY-SALE', name: 'إيراد الأتعاب', isProfit: true),
    ],
    lineItems: <TemplateLineItem>[
      TemplateLineItem(name: 'إيراد أتعاب شهرية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'شهر'),
      TemplateLineItem(name: 'إيراد مشاريع إضافية', kind: TemplateLineKind.revenue, suggestedAccount: '4100', unit: 'مشروع'),
      TemplateLineItem(name: 'رواتب فريق', suggestedAccount: '5100', unit: 'شهر'),
      TemplateLineItem(name: 'مقاولون بالباطن', suggestedAccount: '5100', unit: 'مشروع'),
      TemplateLineItem(name: 'برامج واشتراكات', suggestedAccount: '5200', unit: 'شهر'),
      TemplateLineItem(name: 'مصاريف إدارية', suggestedAccount: '5200', unit: 'شهر'),
    ],
    units: <String>['شهر', 'مشروع', 'ساعة', 'عقد'],
    defaults: <String, dynamic>{'contract_months': 12, 'retainer_billing': true},
  ),
];
