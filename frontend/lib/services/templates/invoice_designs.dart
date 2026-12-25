// ============================================================================
// invoice_designs.dart — تصاميم طباعة الفواتير (A4 و 80mm)
// ============================================================================
// ستة تصاميم تُستهلك في مسار الطباعة الموحّد عبر `PdfTemplateKit`، فتشترك
// جميعها في: الترويسة، التذييل، الشعار، وبيانات الكيان والعملة.
//
// ⚠️ التصميم هنا **وصف** (بيانات)، لا يرسم شيئاً. الرسم في `InvoiceDesignTheme`
// الذي يترجم `designKey` إلى خصائص بصرية ملموسة (ألوان، حدود، كثافة).
// هذا الفصل هو ما يجعل إضافة تصميم سابع لاحقاً بلا لمس أي شاشة.
//
// 🔒 `paper` يقيّد التصميم بورق معيّن: التصميم الحراري (80mm) لا يصلح A4،
// والعكس صحيح. الواجهة تستخدم `supportsPaper` للفلترة.
// ============================================================================

import 'template_registry.dart';

/// تصاميم الفواتير المتاحة.
final List<AppTemplate> invoiceDesigns = <AppTemplate>[
  // ==========================================================================
  // 1) كلاسيكي رسمي — التصميم الافتراضي للفواتير الرسمية
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_classic',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'كلاسيكي رسمي',
    category: 'رسمي',
    descriptionAr: 'ترويسة مؤسسية، جدول مؤطّر، وتذييل بالتوقيع — مناسب للمراسلات الرسمية',
    iconKey: 'classic',
    suggestedReportDesign: 'report_executive',
    defaults: <String, dynamic>{
      'paper': 'A4',
      'accent_color': '#164B6E',
      'show_borders': true,
      'dense_rows': false,
      'show_tax_box': false,
      'show_qr': false,
      'show_signature': true,
      'header_style': 'framed',
    },
  ),

  // ==========================================================================
  // 2) حديث نظيف — بلا حدود، مساحات بيضاء أوسع
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_modern',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'حديث نظيف',
    category: 'حديث',
    entitlement: TemplateEntitlement.free,
    descriptionAr: 'تصميم بلا حدود ثقيلة ومساحات بيضاء أوسع — مناسب للشركات العصرية',
    iconKey: 'modern',
    suggestedReportDesign: 'report_executive',
    defaults: <String, dynamic>{
      'paper': 'A4',
      'accent_color': '#1976A8',
      'show_borders': false,
      'dense_rows': false,
      'show_tax_box': false,
      'show_qr': false,
      'show_signature': false,
      'header_style': 'minimal',
    },
  ),

  // ==========================================================================
  // 3) ضريبي / امتثال — يُبرز الرقم الضريبي والإجماليات
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_tax',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'ضريبي وامتثال',
    category: 'ضريبي',
    entitlement: TemplateEntitlement.free,
    descriptionAr: 'يُبرز الرقم الضريبي ووعاء الضريبة والإجماليات — مناسب للمنشآت المسجّلة',
    iconKey: 'tax',
    suggestedReportDesign: 'report_audit',
    defaults: <String, dynamic>{
      'paper': 'A4',
      'accent_color': '#1B6E45',
      'show_borders': true,
      'dense_rows': false,
      'show_tax_box': true,
      'show_qr': true,
      'show_signature': true,
      'header_style': 'tax',
      'show_tax_number': true,
    },
  ),

  // ==========================================================================
  // 4) تشغيلي / مستودع — كثيف، بلا شعار كبير، للتسليم الداخلي
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_warehouse',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'تشغيلي ومستودع',
    category: 'تشغيلي',
    entitlement: TemplateEntitlement(
      access: TemplateAccess.paidAddon,
      packId: 'ops_pack',
      packTitle: 'باقة التشغيل والمستودع',
      previewMode: PreviewMode.watermarked,
    ),
    descriptionAr: 'صيغة تسليم/صرف مخزني — صفوف كثيفة وأعمدة كميات بارزة',
    iconKey: 'warehouse',
    suggestedReportDesign: 'report_audit',
    defaults: <String, dynamic>{
      'paper': 'A4',
      'accent_color': '#334155',
      'show_borders': true,
      'dense_rows': true,
      'show_tax_box': false,
      'show_qr': false,
      'show_signature': true,
      'header_style': 'slip',
      'emphasize_quantity': true,
    },
  ),

  // ==========================================================================
  // 5) حراري سريع — 80mm
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_pos80',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'حراري سريع (80mm)',
    category: 'حراري',
    entitlement: TemplateEntitlement.free,
    descriptionAr: 'إيصال نقاط بيع بعرض 80mm — مضغوط، بلا ترويسة كبيرة',
    iconKey: 'receipt',
    suggestedReportDesign: 'report_executive',
    defaults: <String, dynamic>{
      'paper': '80mm',
      'accent_color': '#000000',
      'show_borders': false,
      'dense_rows': true,
      'show_tax_box': false,
      'show_qr': false,
      'show_signature': false,
      'header_style': 'receipt',
      'monospace_numbers': true,
    },
  ),

  // ==========================================================================
  // 6) عرض سعر / عربون
  // ==========================================================================
  const AppTemplate(
    id: 'invoice_quote',
    kind: TemplateKind.invoice,
    version: 1,
    titleAr: 'عرض سعر وعربون',
    category: 'عرض سعر',
    entitlement: TemplateEntitlement(
      access: TemplateAccess.paidAddon,
      packId: 'sales_pack',
      packTitle: 'باقة المبيعات المتقدمة',
      previewMode: PreviewMode.watermarked,
    ),
    descriptionAr: 'عرض سعر مع مدة صلاحية وخانة عربون — لمرحلة ما قبل الفاتورة',
    iconKey: 'quote',
    suggestedReportDesign: 'report_project_sheet',
    defaults: <String, dynamic>{
      'paper': 'A4',
      'accent_color': '#5A4FCF',
      'show_borders': true,
      'dense_rows': false,
      'show_tax_box': false,
      'show_qr': false,
      'show_signature': true,
      'header_style': 'quote',
      'show_validity': true,
      'show_deposit_box': true,
    },
  ),
];
