// ============================================================================
// TemplateFactory — توليد مسودة التجهيز من قالب
// ============================================================================
// يحوّل قالب مشروع إلى **مسودة قابلة للتعديل**: مراكز كلفة، بنود إيراد
// ومصروف، وحدات قياس. المستخدم يرى المسودة ويعدّلها قبل الحفظ.
//
// ⚠️ حدود صريحة:
//   * لا يُرسل أي طلب شبكي هنا. التطبيق الفعلي مسؤولية الشاشة.
//   * لا يُنشئ أي قيد محاسبي — بنود مقترحة فقط كي لا تختلّ الدفاتر.
//   * لا يكتب أي ملف. لا يلمس `data\`.
//
// 🔒 بادئة الأكواد: مراكز الكلفة المولّدة تحمل بادئة القالب ثم لاحقة رقمية
// عند التصادم، كي يبقى الرمز فريداً في جدول المراكز.
// ============================================================================

import 'template_registry.dart';

/// مركز كلفة مقترح بعد التوليد — قابل للتعديل والحذف.
class CostCenterDraft {
  CostCenterDraft({
    required this.code,
    required this.name,
    required this.isProfit,
    this.selected = true,
    this.note = '',
  });

  String code;
  String name;
  final bool isProfit;
  bool selected;
  String note;
}

/// بند مقترح — قابل للتعديل والحذف.
class LineItemDraft {
  LineItemDraft({
    required this.name,
    required this.isRevenue,
    this.suggestedAccount = '',
    this.unit = '',
    this.selected = true,
    this.note = '',
  });

  String name;
  final bool isRevenue;
  String suggestedAccount;
  String unit;
  bool selected;
  String note;
}

/// وحدة قياس مقترحة.
class UnitDraft {
  UnitDraft({required this.name, this.selected = true});

  String name;
  bool selected;
}

/// مسودة تجهيز كاملة لقالب واحد.
class TemplateDraft {
  TemplateDraft({
    required this.template,
    required this.costCenters,
    required this.lineItems,
    required this.units,
    required this.invoiceDesignId,
    required this.reportDesignId,
    required this.currency,
  });

  final AppTemplate template;
  final List<CostCenterDraft> costCenters;
  final List<LineItemDraft> lineItems;
  final List<UnitDraft> units;

  /// التصميم المقترح — يبقى معرّفاً لا `AppTemplate` كي يسهل تعديله.
  String invoiceDesignId;
  String reportDesignId;
  final String currency;

  List<CostCenterDraft> get selectedCostCenters =>
      costCenters.where((c) => c.selected).toList();

  List<LineItemDraft> get selectedLineItems =>
      lineItems.where((l) => l.selected).toList();

  List<UnitDraft> get selectedUnits => units.where((u) => u.selected).toList();

  int get selectedCount =>
      selectedCostCenters.length + selectedLineItems.length + selectedUnits.length;

  /// ملخّص عربي للعرض قبل الحفظ.
  String get summaryAr =>
      '${selectedCostCenters.length} مركز · '
      '${selectedLineItems.length} بند · '
      '${selectedUnits.length} وحدة';
}

/// مصنع المسودات.
class TemplateFactory {
  TemplateFactory._();

  /// يبني مسودة من قالب.
  ///
  /// [existingCodes] أكواد المراكز الموجودة مسبقاً، لتجنّب التصادم عند الحفظ.
  static TemplateDraft build(
    AppTemplate template, {
    Set<String> existingCodes = const <String>{},
    String? currencyOverride,
  }) {
    final taken = <String>{...existingCodes.map((c) => c.toUpperCase())};

    final centers = <CostCenterDraft>[];
    for (final c in template.costCenters) {
      centers.add(CostCenterDraft(
        code: _uniqueCode(c.code, taken),
        name: c.name,
        isProfit: c.isProfit,
        note: c.note,
      ));
    }

    return TemplateDraft(
      template: template,
      costCenters: centers,
      lineItems: template.lineItems
          .map((l) => LineItemDraft(
                name: l.name,
                isRevenue: l.kind == TemplateLineKind.revenue,
                suggestedAccount: l.suggestedAccount,
                unit: l.unit,
                note: l.note,
              ))
          .toList(),
      units: template.units.map((u) => UnitDraft(name: u)).toList(),
      invoiceDesignId: template.suggestedInvoiceDesign,
      reportDesignId: template.suggestedReportDesign,
      // العملة الافتراضية للقالب هي USD ما لم يفرض المستخدم غيرها.
      currency: (currencyOverride ?? template.defaultCurrency).trim().isEmpty
          ? 'USD'
          : (currencyOverride ?? template.defaultCurrency).trim(),
    );
  }

  /// يضمن تفرد الرمز: يُضيف `-2`, `-3` … عند التصادم.
  static String _uniqueCode(String raw, Set<String> taken) {
    final base = raw.trim().isEmpty ? 'CC' : raw.trim().toUpperCase();
    if (!taken.contains(base)) {
      taken.add(base);
      return base;
    }
    for (var i = 2; i < 1000; i++) {
      final candidate = '$base-$i';
      if (!taken.contains(candidate)) {
        taken.add(candidate);
        return candidate;
      }
    }
    // احتياط نظري فقط: لن يُبلَغ عملياً.
    final fallback = '$base-${DateTime.now().microsecondsSinceEpoch}';
    taken.add(fallback);
    return fallback;
  }

  /// حمولة الإعدادات الإضافية التي تُرسل مع المشروع.
  ///
  /// تُوضع في `tags` لأن الخادم يقبل حقل `tags` نصياً ولا يقبل حقولاً مخصصة
  /// (`extra="forbid"` على نموذج الطلب)، فلا نُغيّر عقد الـ API.
  static List<String> tagsFor(TemplateDraft draft) => <String>[
        'template:${draft.template.id}',
        'template_v:${draft.template.version}',
        if (draft.invoiceDesignId.isNotEmpty) 'invoice:${draft.invoiceDesignId}',
        if (draft.reportDesignId.isNotEmpty) 'report:${draft.reportDesignId}',
        if (draft.currency.isNotEmpty) 'currency:${draft.currency}',
      ];
}
