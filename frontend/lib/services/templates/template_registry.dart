// ============================================================================
// TemplateRegistry — سجل القوالب الموحّد (Entitlement-Ready)
// ============================================================================
// تعريف واحد لكل قالب في التطبيق: قوالب المشاريع، تصاميم الفواتير، وقوالب
// التقارير. الغرض أن يكون **مصدر حقيقة واحد** يُقرأ منه:
//   * تعدد التصاميم (نفس البيانات، عرض مختلف)
//   * قابلية البيع لاحقاً: كل قالب يحمل `entitlement` يحدد هل هو مجاني
//     أم حزمة مدفوعة، وما وضع المعاينة عند القفل.
//
// ⚠️ حدود مقصودة:
//   * هذا الملف **بيانات وصفية فقط** — لا يبني PDF ولا يرسم واجهة.
//   * لا يقرأ ولا يكتب أي ملف، ولا يلمس `data\`.
//   * التحقق من الاستحقاق مفصول في `TemplateEntitlementService` كي يبقى
//     السجل ثابتاً قابلاً للاختبار بلا أي حالة.
//
// 🔒 البصمة: `version` لكل قالب يجب أن يتغيّر عند أي تعديل يغيّر المخرجات،
// لأن أي ترخيص مستقبلي يُربط بـ (id + version) لا بالاسم وحده.
// ============================================================================

// الاستيرادات هنا دائريّة ظاهرياً (الملفات الثلاثة تستورد هذا الملف)، وهي
// آمنة في Dart لأن متغيّرات المستوى الأعلى `final` تُهيّأ **كسولاً** عند أول
// قراءة، فلا يقع استهلال متبادل وقت التحميل.
import 'invoice_designs.dart';
import 'project_templates.dart';
import 'report_designs.dart';

/// نوع القالب — يحدد أين يُستهلك.
enum TemplateKind {
  /// قالب مشروع: يولّد مراكز كلفة وبنوداً ووحدات قياس.
  project,

  /// تصميم فاتورة: يُستهلك في مسار الطباعة الموحّد.
  invoice,

  /// قالب تقرير: نمط عرض للتقارير.
  report,
}

/// وضع المشاهدة عند غياب الاستحقاق.
enum PreviewMode {
  /// معاينة كاملة بعلامة مائية — الافتراضي لتشجيع الترقية.
  watermarked,

  /// أسماء وحقول فقط بلا محتوى، مع دعوة للترقية.
  structureOnly,

  /// ممنوع العرض إطلاقاً قبل الشراء (نادر الاستخدام).
  none,
}

/// استحقاق القالب — أساس البيع لاحقاً.
///
/// `access: paid_addon` لا يعني «معطّل» بل «مقفل قبل الشراء»، ويعرض حوار
/// ترقية باسم `packTitle`. التحقق الفعلي في `TemplateEntitlementService`.
class TemplateEntitlement {
  const TemplateEntitlement({
    this.access = TemplateAccess.free,
    this.packId = '',
    this.packTitle = '',
    this.previewMode = PreviewMode.watermarked,
  });

  /// قالب مجاني متاح دائماً.
  static const TemplateEntitlement free = TemplateEntitlement();

  final TemplateAccess access;

  /// معرّف الحزمة المدفوعة، مثل `agri_pack`.
  final String packId;

  /// اسم الحزمة بالعربية كما يظهر في حوار الترقية.
  final String packTitle;

  final PreviewMode previewMode;

  bool get isPaid => access == TemplateAccess.paidAddon;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'access': access.name == 'paidAddon' ? 'paid_addon' : 'free',
        'pack_id': packId,
        'pack_title': packTitle,
        'preview_mode': previewMode.name,
      };

  /// يقرأ من JSON بصيغة `access: free | paid_addon` كما في العقد الموثّق.
  static TemplateEntitlement fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return TemplateEntitlement.free;
    final access = '${json['access'] ?? 'free'}'.trim();
    final mode = '${json['preview_mode'] ?? 'watermarked'}'.trim();
    return TemplateEntitlement(
      access:
          access == 'paid_addon' ? TemplateAccess.paidAddon : TemplateAccess.free,
      packId: '${json['pack_id'] ?? ''}'.trim(),
      packTitle: '${json['pack_title'] ?? ''}'.trim(),
      previewMode: PreviewMode.values.firstWhere(
        (m) => m.name == mode,
        orElse: () => PreviewMode.watermarked,
      ),
    );
  }
}

/// نوع الوصول.
enum TemplateAccess { free, paidAddon }

/// بند إيراد أو مصروف افتراضي يولّده قالب المشروع.
///
/// الحقول مقصودة لتكون مكتفية ذاتياً: القالب يولّد «بنوداً مقترحة» لا قيوداً
/// محاسبية. لا يُنشئ أي قيد محاسبي تلقائياً كي لا يفسد دفاتر قائمة.
class TemplateLineItem {
  const TemplateLineItem({
    required this.name,
    this.kind = TemplateLineKind.expense,
    this.suggestedAccount = '',
    this.unit = '',
    this.note = '',
  });

  final String name;
  final TemplateLineKind kind;

  /// رمز حساب مقترح إن عُرف؛ فارغ يعني «يُحدد لاحقاً».
  final String suggestedAccount;

  /// وحدة القياس المقترحة لهذا البند.
  final String unit;

  final String note;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'kind': kind.name,
        'suggested_account': suggestedAccount,
        'unit': unit,
        'note': note,
      };

  static TemplateLineItem fromJson(Map<String, dynamic> json) =>
      TemplateLineItem(
        name: '${json['name'] ?? ''}'.trim(),
        kind: '${json['kind'] ?? 'expense'}' == 'revenue'
            ? TemplateLineKind.revenue
            : TemplateLineKind.expense,
        suggestedAccount: '${json['suggested_account'] ?? ''}'.trim(),
        unit: '${json['unit'] ?? ''}'.trim(),
        note: '${json['note'] ?? ''}'.trim(),
      );
}

enum TemplateLineKind { revenue, expense }

/// مركز كلفة مقترح من القالب.
class TemplateCostCenter {
  const TemplateCostCenter({
    required this.code,
    required this.name,
    this.isProfit = false,
    this.note = '',
  });

  final String code;
  final String name;

  /// `true` لمركز ربح (إيراد)، `false` لمركز كلفة.
  final bool isProfit;

  final String note;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'code': code,
        'name': name,
        'is_profit': isProfit,
        'note': note,
      };

  static TemplateCostCenter fromJson(Map<String, dynamic> json) =>
      TemplateCostCenter(
        code: '${json['code'] ?? ''}'.trim(),
        name: '${json['name'] ?? ''}'.trim(),
        isProfit: json['is_profit'] == true,
        note: '${json['note'] ?? ''}'.trim(),
      );
}

/// تعريف قالب واحد.
class AppTemplate {
  const AppTemplate({
    required this.id,
    required this.kind,
    required this.version,
    required this.titleAr,
    required this.category,
    this.defaultCurrency = 'USD',
    this.entitlement = TemplateEntitlement.free,
    this.descriptionAr = '',
    this.iconKey = '',
    this.costCenters = const <TemplateCostCenter>[],
    this.lineItems = const <TemplateLineItem>[],
    this.units = const <String>[],
    this.suggestedInvoiceDesign = '',
    this.suggestedReportDesign = '',
    this.defaults = const <String, dynamic>{},
  });

  /// معرّف فريد ثابت لا يتغيّر (مفتاح الترخيص).
  final String id;

  final TemplateKind kind;

  /// نسخة المخرجات؛ تزيد عند أي تغيير يؤثر على الناتج.
  final int version;

  final String titleAr;

  /// التصنيف القطاعي للفلترة والتبويبات.
  final String category;

  final String defaultCurrency;

  final TemplateEntitlement entitlement;

  final String descriptionAr;

  /// مفتاح أيقونة منطقي (لا يعتمد على `IconData` كي يبقى السجل نقيّاً).
  final String iconKey;

  // --- خاص بقوالب المشاريع ---
  final List<TemplateCostCenter> costCenters;
  final List<TemplateLineItem> lineItems;
  final List<String> units;

  // --- خاص بالفواتير والتقارير: القالب المقترح المرافق ---
  final String suggestedInvoiceDesign;
  final String suggestedReportDesign;

  /// إعدادات افتراضية حرة (تُمرَّر كما هي للواجهة).
  final Map<String, dynamic> defaults;

  bool get isPaid => entitlement.isPaid;

  /// نسخة مختصرة للعرض في القوائم.
  String get subtitle =>
      descriptionAr.isNotEmpty ? descriptionAr : '$category · v$version';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'kind': kind.name,
        'version': version,
        'title_ar': titleAr,
        'category': category,
        'default_currency': defaultCurrency,
        'entitlement': entitlement.toJson(),
        'description_ar': descriptionAr,
        'icon_key': iconKey,
        'cost_centers': costCenters.map((c) => c.toJson()).toList(),
        'line_items': lineItems.map((l) => l.toJson()).toList(),
        'units': units,
        'suggested_invoice_design': suggestedInvoiceDesign,
        'suggested_report_design': suggestedReportDesign,
        'defaults': defaults,
      };

  static AppTemplate fromJson(Map<String, dynamic> json) {
    final kindText = '${json['kind'] ?? 'project'}'.trim();
    final kind = TemplateKind.values.firstWhere(
      (k) => k.name == kindText,
      orElse: () => TemplateKind.project,
    );
    // ⚠️ لا تُدمج هنا: `'${json['x'] ?? 'USD'}'.trim().isEmpty ? 'USD' : ...`
    // تُسقط إلى النص "null" عند غياب المفتاح، لأن الشرط يفحص النص البديل
    // بينما الفرع الثاني يعيد القيمة الخام. نقرأ مرة واحدة في متغير.
    final currencyRaw = '${json['default_currency'] ?? ''}'.trim();
    return AppTemplate(
      id: '${json['id'] ?? ''}'.trim(),
      kind: kind,
      version: (json['version'] as num?)?.toInt() ?? 1,
      titleAr: '${json['title_ar'] ?? ''}'.trim(),
      category: '${json['category'] ?? ''}'.trim(),
      defaultCurrency: currencyRaw.isEmpty ? 'USD' : currencyRaw,
      entitlement: TemplateEntitlement.fromJson(
        json['entitlement'] is Map
            ? Map<String, dynamic>.from(json['entitlement'] as Map)
            : null,
      ),
      descriptionAr: '${json['description_ar'] ?? ''}'.trim(),
      iconKey: '${json['icon_key'] ?? ''}'.trim(),
      costCenters: (json['cost_centers'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((m) => TemplateCostCenter.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      lineItems: (json['line_items'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((m) => TemplateLineItem.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      units: (json['units'] as List? ?? const <dynamic>[])
          .map((u) => '$u'.trim())
          .where((u) => u.isNotEmpty)
          .toList(),
      suggestedInvoiceDesign:
          '${json['suggested_invoice_design'] ?? ''}'.trim(),
      suggestedReportDesign: '${json['suggested_report_design'] ?? ''}'.trim(),
      defaults: json['defaults'] is Map
          ? Map<String, dynamic>.from(json['defaults'] as Map)
          : const <String, dynamic>{},
    );
  }
}

/// السجل الموحّد — قراءة فقط.
///
/// التسجيل مفصول عن الواجهة عمداً: الواجهة تستعلم فقط، ولا تعرف شيئاً عن
/// مصدر القوالب. هذا يجعل استبدال المصدر لاحقاً (ملف/خادم) بلا أثر على UI.
class TemplateRegistry {
  TemplateRegistry._();

  /// كل القوالب المسجّلة.
  static final List<AppTemplate> all = <AppTemplate>[
    ...projectTemplates,
    ...invoiceDesigns,
    ...reportDesigns,
  ];

  /// قوالب المشاريع فقط.
  static List<AppTemplate> get projects =>
      all.where((t) => t.kind == TemplateKind.project).toList();

  /// تصاميم الفواتير فقط.
  static List<AppTemplate> get invoices =>
      all.where((t) => t.kind == TemplateKind.invoice).toList();

  /// قوالب التقارير فقط.
  static List<AppTemplate> get reports =>
      all.where((t) => t.kind == TemplateKind.report).toList();

  /// بحث بالمُعرِّف.
  static AppTemplate? byId(String id) {
    final key = id.trim();
    if (key.isEmpty) return null;
    for (final t in all) {
      if (t.id == key) return t;
    }
    return null;
  }

  /// بحث نصّي عربي في العنوان والوصف والتصنيف.
  static List<AppTemplate> search(String query, {TemplateKind? kind}) {
    final q = query.trim();
    final pool = kind == null ? all : all.where((t) => t.kind == kind);
    if (q.isEmpty) return pool.toList();
    return pool
        .where((t) =>
            t.titleAr.contains(q) ||
            t.descriptionAr.contains(q) ||
            t.category.contains(q) ||
            t.id.contains(q))
        .toList();
  }

  /// التصنيفات المتاحة لنوع معيّن (مرتبة، بلا تكرار).
  static List<String> categoriesFor(TemplateKind kind) {
    final seen = <String>{};
    final out = <String>[];
    for (final t in all.where((t) => t.kind == kind)) {
      if (t.category.isNotEmpty && seen.add(t.category)) out.add(t.category);
    }
    out.sort();
    return out;
  }

  /// خريطة JSON كاملة — تُستخدم للتصدير أو لبناء حزمة قوالب.
  static List<Map<String, dynamic>> toJson() =>
      all.map((t) => t.toJson()).toList();
}
