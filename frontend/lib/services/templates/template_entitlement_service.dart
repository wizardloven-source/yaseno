// ============================================================================
// TemplateEntitlementService — فصل المعاينة عن الاعتماد
// ============================================================================
// السؤال الذي يجيب عنه هذا الملف: «هل يُسمح لهذا المستخدم باستخدام هذا
// القالب فعلياً، أم يعاينه فقط؟»
//
// يعمل **أوفلاين بالكامل** ولا يلمس الشبكة ولا الملفات: القرار يُشتق من
// بيانات القالب + لائحة الحزم المملوكة التي تُمرَّر إليه.
//
// ⚠️ التصميم الحالي: كل القوالب المدفوعة **مقفلة** لأن قائمة الحزم المملوكة
// فارغة افتراضياً. لا يوجد أي مسار «فتح مجاني» أو تجاوز.
//
// 🔓 نقطة التوسعة المستقبلية (مفاتيح تفعيل / توقيع رقمي): تُستبدل
// `_ownedPacks` بمصدر موقّع دون لمس أي واجهة، لأن كل الواجهات تسأل هذا
// الكائن فقط. هذا هو سبب وجوده منفصلاً عن السجل.
// ============================================================================

import 'template_registry.dart';

/// القرار النهائي لقالب واحد.
enum TemplateUseCase {
  /// متاح بالكامل: تطبيق وحفظ واستخدام في المخرجات.
  allowed,

  /// معاينة فقط: يُعرض النموذج بخريطة معاينة، ولا يُطبَّق/يُحفظ.
  previewOnly,

  /// ممنوع كلياً.
  denied,
}

/// نتيجة تقييم الاستحقاق.
class TemplateAccessDecision {
  const TemplateAccessDecision({
    required this.template,
    required this.useCase,
    this.packTitle = '',
    this.reasonAr = '',
  });

  final AppTemplate template;
  final TemplateUseCase useCase;

  /// اسم الباقة المطلوبة — يظهر في حوار الترقية.
  final String packTitle;

  /// سبب عربي مختصر جاهز للعرض.
  final String reasonAr;

  /// هل يمكن تطبيق القالب (حفظ/اعتماد)؟
  bool get canApply => useCase == TemplateUseCase.allowed;

  /// هل يمكن عرضه للمستخدم ولو كمعاينة؟
  bool get canPreview => useCase != TemplateUseCase.denied;

  /// هل يحتاج ترقية؟
  bool get needsUpgrade => useCase != TemplateUseCase.allowed;

  /// عنوان الحوار عند الحاجة لترقية.
  String get upgradeTitle =>
      packTitle.isNotEmpty ? packTitle : 'باقة إضافية';
}

/// خدمة الاستحقاق — بلا حالة مخزّنة، قابلة للاختبار مباشرة.
class TemplateEntitlementService {
  const TemplateEntitlementService({Set<String> ownedPacks = const <String>{}})
      : _ownedPacks = ownedPacks;

  /// معرّفات الحزم المملوكة لهذا التثبيت.
  ///
  /// فارغة = كل القوالب المدفوعة مقفلة. هذا هو الوضع الصحيح قبل البيع.
  final Set<String> _ownedPacks;

  /// نسخة افتراضية: لا شيء مملوك.
  static const TemplateEntitlementService none =
      TemplateEntitlementService();

  /// يقيّم قالباً واحداً.
  TemplateAccessDecision evaluate(AppTemplate template) {
    final ent = template.entitlement;

    // قالب مجاني: مسموح دائماً بلا شروط.
    if (!ent.isPaid) {
      return TemplateAccessDecision(
        template: template,
        useCase: TemplateUseCase.allowed,
        reasonAr: 'قالب مجاني',
      );
    }

    // مدفوع + الحزمة مملوكة: مسموح.
    if (ent.packId.isNotEmpty && _ownedPacks.contains(ent.packId)) {
      return TemplateAccessDecision(
        template: template,
        useCase: TemplateUseCase.allowed,
        packTitle: ent.packTitle,
        reasonAr: 'الحزمة مفعّلة',
      );
    }

    // مدفوع + غير مملوك: حسب وضع المعاينة المعلن في القالب.
    // لا نُرقّي أبداً `none` إلى معاينة: هذا قرار المالك لا قرار الخدمة.
    final useCase = switch (ent.previewMode) {
      PreviewMode.none => TemplateUseCase.denied,
      PreviewMode.structureOnly => TemplateUseCase.previewOnly,
      PreviewMode.watermarked => TemplateUseCase.previewOnly,
    };

    return TemplateAccessDecision(
      template: template,
      useCase: useCase,
      packTitle: ent.packTitle,
      reasonAr: useCase == TemplateUseCase.denied
          ? 'يتطلب تفعيل ${ent.packTitle.isEmpty ? "باقة" : ent.packTitle}'
          : 'معاينة فقط — يتطلب ${ent.packTitle.isEmpty ? "ترقية" : ent.packTitle}',
    );
  }

  /// يقيّم مجموعة ويُبقي ما يمكن معاينته على الأقل.
  List<TemplateAccessDecision> evaluateAll(List<AppTemplate> templates) =>
      templates.map(evaluate).toList();

  /// هل الحزمة مملوكة؟
  bool ownsPack(String packId) => _ownedPacks.contains(packId.trim());

  /// نسخة بحزم إضافية — تُستخدم عند تفعيل ترخيص لاحقاً.
  TemplateEntitlementService withPacks(Iterable<String> packIds) =>
      TemplateEntitlementService(
        ownedPacks: <String>{..._ownedPacks, ...packIds.map((p) => p.trim())},
      );

  /// نص حوار الترقية — موحّد كي لا تختلف الرسالة بين الشاشات.
  static String upgradeMessage(TemplateAccessDecision decision) {
    final t = decision.template;
    if (!decision.needsUpgrade) return '';
    final pack = decision.packTitle.isEmpty ? 'باقة إضافية' : decision.packTitle;
    return '«${t.titleAr}» جزء من $pack.\n'
        'يمكنك معاينة القالب الآن، أما حفظه واستخدامه في المخرجات '
        'فيتطلبان تفعيل الباقة.';
  }
}
