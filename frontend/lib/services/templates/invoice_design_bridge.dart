// ============================================================================
// InvoiceDesignBridge — جسر بين سجل القوالب ومسار الطباعة القائم
// ============================================================================
// يحوّل `AppTemplate` (وصف بيانات) إلى `PdfKitOptions` (خيارات الرسم الفعلية)
// التي يستهلكها `PdfTemplateKit` و`PdfInvoiceService` و`PdfPosReceiptService`.
//
// ⚠️ **لا مسار طباعة جديد**: هذا الملف لا يرسم ولا ينشئ PDF. وظيفته الوحيدة
// ترجمة بيانات التصميم إلى الحقول التي يفهمها المسار الموجود أصلاً. لو حُذف
// هذا الملف لبقي كل شيء يعمل بالقيم الافتراضية في `PdfKitOptions`.
//
// 🔒 الأولوية عند الدمج: إعدادات المنشأة (settings) تتقدّم دائماً على افتراضات
// القالب، لأنها اختيار صريح من المستخدم. القالب يملأ الفراغ فقط.
// ============================================================================

import '../pdf_template_kit.dart';
import 'template_registry.dart';

/// نتيجة الدمج: خيارات جاهزة + التصميم الذي اشتُقّت منه.
class InvoiceDesignResolution {
  const InvoiceDesignResolution({
    required this.options,
    required this.design,
  });

  final PdfKitOptions options;

  /// قد يكون `null` إن مرّر المستدعي معرّفاً غير معروف.
  final AppTemplate? design;

  String get paperSize => options.paperSize;
  bool get isRoll => options.isRoll;
}

class InvoiceDesignBridge {
  InvoiceDesignBridge._();

  /// يقرأ الإعدادات من المستوى الأعلى مع `advanced` المدموج، بنفس ترتيب
  /// `PdfKitOptions.fromSettings` (المستوى الأعلى يتقدّم). بدون هذا الدمج
  /// نُهمل ورقةً اختارها المستخدم تحت `advanced` ونرجع لافتراض القالب.
  static Map<String, dynamic> _flatSettings(Map<String, dynamic>? settings) {
    if (settings == null || settings.isEmpty) return <String, dynamic>{};
    final advanced = settings['advanced'];
    if (advanced is Map) {
      return <String, dynamic>{
        ...Map<String, dynamic>.from(advanced),
        ...settings,
      };
    }
    return <String, dynamic>{...settings};
  }

  /// معرّف التصميم الفعّال: من الإعدادات إن وُجد، وإلا الافتراضي للمنشأة.
  static String resolveDesignId(Map<String, dynamic>? settings) {
    final src = _flatSettings(settings);
    final raw = '${src['invoice_design'] ?? src['print_invoice_design'] ?? ''}'.trim();
    if (raw.isNotEmpty && TemplateRegistry.byId(raw) != null) return raw;
    return 'invoice_classic';
  }

  /// يبني خيارات PDF من إعدادات المنشأة + تصميم مختار.
  ///
  /// [designId] فارغ ⇒ يُستنتج من الإعدادات.
  static InvoiceDesignResolution resolve({
    Map<String, dynamic>? settings,
    String? designId,
  }) {
    final id = (designId ?? '').trim().isNotEmpty
        ? designId!.trim()
        : resolveDesignId(settings);
    final design = TemplateRegistry.byId(id);

    // الأساس من الإعدادات (اختيار المستخدم الصريح).
    final base = PdfKitOptions.fromSettings(settings);

    // بلا تصميم معروف: لا نغيّر شيئاً.
    if (design == null || design.kind != TemplateKind.invoice) {
      return InvoiceDesignResolution(options: base, design: design);
    }

    final d = design.defaults;
    // ⚠️ الأعلام النهائية = إعداد المستخدم `||` افتراضي القالب.
    // لا نستخدم AND ولا «تجاوز»: إعداد المنشأة لا يُلغى بالقالب أبداً،
    // لكن القالب يستطيع **إضافة** عنصر (مثل رمز QR) لم يفعّله المستخدم.
    bool templateFlag(String key) {
      final v = d[key];
      if (v == null) return false;
      return v == true || '$v'.trim().toLowerCase() == 'true';
    }

    // الورق: القالب يحدد الورق فقط إن لم يحدده المستخدم صراحة.
    final settingsPaper = '${_flatSettings(settings)['print_paper_size'] ?? ''}'.trim();
    final templatePaper = '${d['paper'] ?? ''}'.trim();
    final paper = settingsPaper.isNotEmpty
        ? settingsPaper
        : (templatePaper.isNotEmpty ? templatePaper : base.paperSize);

    return InvoiceDesignResolution(
      design: design,
      options: PdfKitOptions(
        paperSize: paper,
        showLogo: base.showLogo,
        showTaxNumber: base.showTaxNumber || templateFlag('show_tax_box'),
        showBarcode: base.showBarcode || templateFlag('show_qr'),
        showSignature: base.showSignature || templateFlag('show_signature'),
        footerText: base.footerText,
        copies: base.copies,
      ),
    );
  }

  /// خيارات جاهزة للاستخدام المباشر في مسار الطباعة.
  static PdfKitOptions optionsFor({
    Map<String, dynamic>? settings,
    String? designId,
  }) =>
      resolve(settings: settings, designId: designId).options;

  /// هل التصميم حراري؟ تستخدمه الواجهة لإخفاء خيارات A4 غير المنطقية.
  static bool isThermal(String designId) {
    final t = TemplateRegistry.byId(designId.trim());
    return '${t?.defaults['paper'] ?? ''}'.trim().toLowerCase() == '80mm';
  }

  /// التصاميم التي تدعم ورقاً معيّناً — لفلترة قائمة الاختيار.
  static List<AppTemplate> designsForPaper(String paperSize) {
    final target = paperSize.trim().toLowerCase();
    return TemplateRegistry.invoices.where((t) {
      final p = '${t.defaults['paper'] ?? 'A4'}'.trim().toLowerCase();
      if (target == '80mm') return p == '80mm';
      // A4/A5: التصاميم الحرارية لا تصلح.
      return p != '80mm';
    }).toList();
  }

  /// ملخّص عربي لسطر الإعدادات.
  static String describe(String designId) {
    final t = TemplateRegistry.byId(designId.trim());
    if (t == null) return 'تصميم غير معروف';
    final paper = '${t.defaults['paper'] ?? 'A4'}';
    return '${t.titleAr} · $paper';
  }
}
