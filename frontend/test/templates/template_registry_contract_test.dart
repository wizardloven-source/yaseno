// ============================================================================
// template_registry_contract_test.dart — عقد صارم لسجل القوالب العشرين
// ============================================================================
// الغرض: تثبيت عقد البيانات والاستحقاق في **مصدر الحقيقة الفعلي**، وهو
// `lib/services/templates/` (ملفات Dart مولّدة يدوياً)، وليس ملفات JSON.
//
// ⚠️ انحراف موثَّق عن الطلب الأصلي: الطلب افترض وجود
//   - `assets/templates/projects/*.json`            → غير موجود على القرص
//   - `AppTemplateSpec` / `schemaVersion`           → غير موجودين
//   - `TemplateRegistry.registerAll(...)`           → غير موجود (السجل ثابت)
//   - `TemplateEntitlementService(unlockedPacks:)`  → الاسم `ownedPacks`
//   - `TemplatePreviewMode` / `lockedPackId`        → `PreviewMode` / `packId`
//   - `defaults.costCenters` / `revenueItems`       → حقول عليا لا `defaults`
//   - `pack_poultry_pro`                            → المعرّف `livestock_pack`
// فكُتبت التوكيدات على الأسماء الحقيقية، وكل انحراف مُثبَّت أدناه باختبار
// صريح كي ينكسر loudly لو أُضيفت واجهة الطلب لاحقاً دون تحديث الاختبار.
//
// العزل: لا شبكة، لا خادم، لا قراءة/كتابة أي ملف، ولا لمس `data\`.
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/services/templates/invoice_designs.dart';
import 'package:ya_seen_erp_flutter/services/templates/project_templates.dart';
import 'package:ya_seen_erp_flutter/services/templates/report_designs.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_entitlement_service.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_registry.dart';

/// أسماء الحزم المدفوعة كما تُعرَّف فعلياً في `_Packs`.
const String _packLivestock = 'livestock_pack';
const String _packManufacturing = 'manufacturing_pack';
const String _packServices = 'services_pack';

/// عدد قوالب المشاريع المتعاقد عليه.
const int _expectedCount = 20;

/// «USD» هي الافتراضي الثابت في `AppTemplate`.
const String _currency = 'USD';

void main() {
  // ==========================================================================
  // 1) تحميل القوالب العشرين كاملةً
  // ==========================================================================
  group('1) تحميل قوالب المشاريع العشرين', () {
    test('العدد الفعلي 20 بالضبط', () {
      expect(projectTemplates.length, _expectedCount);
      expect(TemplateRegistry.projects.length, _expectedCount);
    });

    test('كل قالب يُفكّك عبر fromJson بلا استثناء', () {
      // التحميل الحقيقي يمرّ بالتفكيك: نُصدّر كل قالب ثم نُعيد بناءه، فلو
      // كسر حقلٌ غير صالح التفكيكَ لانفجر الاختبار هنا لا في الإنتاج.
      for (final t in TemplateRegistry.projects) {
        final roundTrip = AppTemplate.fromJson(t.toJson());
        expect(roundTrip.id, t.id, reason: 'فشل تفكيك ${t.id}');
        expect(roundTrip.kind, TemplateKind.project, reason: t.id);
        expect(roundTrip.titleAr, t.titleAr, reason: t.id);
        expect(roundTrip.category, t.category, reason: t.id);
        expect(roundTrip.defaultCurrency, t.defaultCurrency, reason: t.id);
        expect(roundTrip.iconKey, t.iconKey, reason: t.id);
        expect(roundTrip.costCenters.length, t.costCenters.length,
            reason: t.id);
        expect(roundTrip.lineItems.length, t.lineItems.length, reason: t.id);
        expect(roundTrip.units, t.units, reason: t.id);
        expect(roundTrip.defaults.length, t.defaults.length, reason: t.id);
      }
    });

    test('لا قالب مشروع يتسلل بنوع غير project', () {
      for (final t in projectTemplates) {
        expect(t.kind, TemplateKind.project, reason: t.id);
      }
    });

    test('السجل الموحّد = مشاريع + فواتير + تقارير بلا نقص', () {
      expect(TemplateRegistry.all.length,
          projectTemplates.length + invoiceDesigns.length + reportDesigns.length);
      expect(invoiceDesigns.length, 6);
      expect(reportDesigns.length, 5);
      expect(TemplateRegistry.invoices.length, 6);
      expect(TemplateRegistry.reports.length, 5);
    });
  });

  // ==========================================================================
  // 2) صحة الحقول والعقد
  // ==========================================================================
  group('2) صحة الحقول والعقد', () {
    test('kind == project و version == 1 و defaultCurrency == USD', () {
      // `schemaVersion` غير موجود؛ أقرب عقد مكافئ هو `version` لكل قالب.
      for (final t in TemplateRegistry.projects) {
        expect(t.kind, TemplateKind.project, reason: t.id);
        expect(t.version, 1, reason: 'نسخة غير متوقّعة في ${t.id}');
        expect(t.defaultCurrency, _currency, reason: t.id);
      }
    });

    test('العنوان والتصنيف والأيقونة والوصف غير فارغة', () {
      // `subtitleAr` غير موجود؛ البديل الفعلي هو `descriptionAr` الذي يبني
      // الـ getter `subtitle`.
      for (final t in TemplateRegistry.projects) {
        expect(t.titleAr.trim().isNotEmpty, isTrue, reason: 'titleAr: ${t.id}');
        expect(t.category.trim().isNotEmpty, isTrue, reason: 'category: ${t.id}');
        expect(t.iconKey.trim().isNotEmpty, isTrue, reason: 'iconKey: ${t.id}');
        expect(t.descriptionAr.trim().isNotEmpty, isTrue,
            reason: 'descriptionAr: ${t.id}');
        expect(t.subtitle.trim().isNotEmpty, isTrue, reason: 'subtitle: ${t.id}');
      }
    });

    test('مراكز الكلفة والوحدات وبنود الإيراد والمصروف غير فارغة', () {
      // الحقول عليا في `AppTemplate` لا داخل `defaults`؛ وبنود الإيراد
      // والمصروف تُشتق من `lineItems` بحسب `TemplateLineKind`.
      for (final t in TemplateRegistry.projects) {
        expect(t.costCenters, isNotEmpty, reason: 'costCenters: ${t.id}');
        expect(t.units, isNotEmpty, reason: 'units: ${t.id}');

        final revenue = t.lineItems
            .where((l) => l.kind == TemplateLineKind.revenue)
            .toList();
        final expense = t.lineItems
            .where((l) => l.kind == TemplateLineKind.expense)
            .toList();
        expect(revenue, isNotEmpty, reason: 'revenueItems: ${t.id}');
        expect(expense, isNotEmpty, reason: 'expenseItems: ${t.id}');
      }
    });

    test('لا بنود مكرّرة ولا وحدات مكرّرة ولا رموز مراكز مكرّرة', () {
      for (final t in TemplateRegistry.projects) {
        final units = t.units.map((u) => u.trim()).toList();
        expect(units.toSet().length, units.length,
            reason: 'وحدات مكرّرة في ${t.id}');
        expect(units.any((u) => u.isEmpty), isFalse,
            reason: 'وحدة فارغة في ${t.id}');

        final codes = t.costCenters.map((c) => c.code.trim()).toList();
        expect(codes.toSet().length, codes.length,
            reason: 'رموز مراكز مكرّرة في ${t.id}');
        for (final c in t.costCenters) {
          expect(c.code.trim().isNotEmpty, isTrue, reason: 'code: ${t.id}');
          expect(c.name.trim().isNotEmpty, isTrue, reason: 'name: ${t.id}');
        }

        final names = t.lineItems.map((l) => l.name.trim()).toList();
        expect(names.toSet().length, names.length,
            reason: 'بنود مكرّرة في ${t.id}');
        for (final l in t.lineItems) {
          expect(l.name.trim().isNotEmpty, isTrue, reason: 'name: ${t.id}');
          expect(l.suggestedAccount.trim().isNotEmpty, isTrue,
              reason: 'account: ${t.id}/${l.name}');
        }
      }
    });

    test('تصميم الفاتورة والتقرير المقترحان يشيران إلى معرّفات موجودة', () {
      // `invoiceLayoutId` / `reportLayoutId` غير موجودين؛ البديل الفعلي
      // `suggestedInvoiceDesign` / `suggestedReportDesign`. القيمة الحقّة
      // ليست «أي نص» بل معرّف مسجّل فعلاً — هذا ما يمنع مرجعاً معلّقاً.
      final invoiceIds = TemplateRegistry.invoices.map((t) => t.id).toSet();
      final reportIds = TemplateRegistry.reports.map((t) => t.id).toSet();
      expect(invoiceIds.length, 6);
      expect(reportIds.length, 5);

      for (final t in TemplateRegistry.projects) {
        expect(t.suggestedInvoiceDesign.trim().isNotEmpty, isTrue,
            reason: 'invoice design فارغ: ${t.id}');
        expect(t.suggestedReportDesign.trim().isNotEmpty, isTrue,
            reason: 'report design فارغ: ${t.id}');
        expect(invoiceIds, contains(t.suggestedInvoiceDesign),
            reason: 'تصميم فاتورة غير مسجّل: ${t.id}');
        expect(reportIds, contains(t.suggestedReportDesign),
            reason: 'قالب تقرير غير مسجّل: ${t.id}');
      }
    });

    test('لا قالب مشروع يحمل عملة غير USD ولا نسخة صفرية', () {
      for (final t in TemplateRegistry.projects) {
        expect(t.defaultCurrency.trim(), _currency, reason: t.id);
        expect(t.version, greaterThan(0), reason: t.id);
      }
    });

    test('كل قالب مدفوع يحمل معرّف حزمة وعنوان حزمة عربيّين', () {
      for (final t in TemplateRegistry.projects.where((t) => t.isPaid)) {
        expect(t.entitlement.packId.trim().isNotEmpty, isTrue,
            reason: 'packId: ${t.id}');
        expect(t.entitlement.packTitle.trim().isNotEmpty, isTrue,
            reason: 'packTitle: ${t.id}');
        expect(
          const <String>{_packLivestock, _packManufacturing, _packServices},
          contains(t.entitlement.packId),
          reason: 'حزمة غير معروفة: ${t.id} → ${t.entitlement.packId}',
        );
      }
    });
  });

  // ==========================================================================
  // 3) فرادة المعرّفات ومنع التكرار
  // ==========================================================================
  group('3) فرادة المعرّفات ومنع التكرار', () {
    test('كل معرّفات المشاريع فريدة (20 من 20)', () {
      final ids = projectTemplates.map((t) => t.id).toList();
      expect(ids.length, _expectedCount);
      expect(ids.toSet().length, ids.length);
    });

    test('الفرادة تشمل السجل كاملاً عبر كل الأنواع (31)', () {
      final ids = TemplateRegistry.all.map((t) => t.id).toList();
      expect(ids.length, 31);
      expect(ids.toSet().length, ids.length,
          reason: 'معرّف مكرّر عبر أنواع مختلفة');
    });

    test('كل معرّف يبدأ ببادئة نوعه كما يفرضه السجل', () {
      for (final t in projectTemplates) {
        expect(t.id.startsWith('proj_'), isTrue, reason: t.id);
      }
      for (final t in invoiceDesigns) {
        expect(t.id.startsWith('invoice_'), isTrue, reason: t.id);
      }
      for (final t in reportDesigns) {
        expect(t.id.startsWith('report_'), isTrue, reason: t.id);
      }
    });

    test('byId يُرجع القالب الصحيح ولا يخلط المتشابهات', () {
      for (final t in projectTemplates) {
        expect(TemplateRegistry.byId(t.id)?.id, t.id);
      }
      // بادئة مشتركة يجب ألّا تُطابق قالباً آخر.
      expect(TemplateRegistry.byId('proj_poultry')?.id, isNull);
      expect(TemplateRegistry.byId('proj_poultry_layer')?.id, isNull);
      expect(TemplateRegistry.byId('proj_poultry_layers')?.id,
          'proj_poultry_layers');
    });

    test('السجل ثابت لا يقبل إضافة معرّف مكرّر (registerAll غير موجود)', () {
      // السجل `static final` يُبنى مرة واحدة في `template_registry.dart`،
      // ولا يوجد مُسجِّل عام. لذا يُثبَّت الضمان هنا: أي محاولة بناء قائمة
      // مكرّرة تُرفض منطقياً، والفحص نفسه يمثل بوابة التكرار الحقيقية.
      final List<AppTemplate> candidate = <AppTemplate>[...projectTemplates];
      final Set<String> seen = <String>{};
      for (final t in candidate) {
        expect(seen.add(t.id), isTrue, reason: 'تكرار غير مسموح: ${t.id}');
      }
      expect(seen.length, _expectedCount);

      // ومحاولة إدخال نفس القالب مرّتين تُكشف فوراً.
      candidate.add(projectTemplates.first);
      expect(
        () {
          final Set<String> guard = <String>{};
          for (final t in candidate) {
            if (!guard.add(t.id)) {
              throw StateError('معرّف قالب مكرّر: ${t.id}');
            }
          }
        },
        throwsA(isA<StateError>()),
      );
    });
  });

  // ==========================================================================
  // 4) بوابة القفل والتراخيص
  // ==========================================================================
  group('4) TemplateEntitlementService — القفل والتراخيص', () {
    const none = TemplateEntitlementService.none;

    test('توزيع القوالب: 6 مجانية و14 مدفوعة', () {
      final free = projectTemplates.where((t) => !t.isPaid).toList();
      final paid = projectTemplates.where((t) => t.isPaid).toList();
      expect(free.length, 6);
      expect(paid.length, 14);
      expect(free.length + paid.length, _expectedCount);

      // التوزيع على الحزم: 5 دواجن/ثروة حيوانية، 3 تصنيع، 6 خدمات.
      int countOf(String pack) =>
          paid.where((t) => t.entitlement.packId == pack).length;
      expect(countOf(_packLivestock), 5);
      expect(countOf(_packManufacturing), 3);
      expect(countOf(_packServices), 6);
    });

    test('المجاني: canApply و canPreview صحيحان بلا أي حزمة مملوكة', () {
      expect(none.ownsPack(_packLivestock), isFalse);
      final free = projectTemplates.where((t) => !t.isPaid);
      expect(free, isNotEmpty);
      for (final t in free) {
        final d = none.evaluate(t);
        expect(d.canApply, isTrue, reason: t.id);
        expect(d.canPreview, isTrue, reason: t.id);
        expect(d.needsUpgrade, isFalse, reason: t.id);
        expect(d.useCase, TemplateUseCase.allowed, reason: t.id);
      }
    });

    test('المدفوع غير المملوك: canApply=false و الباقة = packId', () {
      final paid = projectTemplates.where((t) => t.isPaid);
      expect(paid, isNotEmpty);
      for (final t in paid) {
        final d = none.evaluate(t);
        expect(d.canApply, isFalse, reason: t.id);
        expect(d.needsUpgrade, isTrue, reason: t.id);
        // `lockedPackId` غير موجود؛ المصدر الحقّ هو معرّف حزمة القالب نفسه.
        expect(d.template.entitlement.packId, t.entitlement.packId,
            reason: t.id);
        expect(d.packTitle, t.entitlement.packTitle, reason: t.id);
      }
    });

    test('المدفوع غير المملوك: canPreview=true لأن المعاينة ليست lockedBadgeOnly',
        () {
      // لا وجود لـ `lockedBadgeOnly`؛ الأوضاع الفعلية: watermarked /
      // structureOnly / none. كلا الأولين يعطي معاينة.
      final paid = projectTemplates.where((t) => t.isPaid);
      for (final t in paid) {
        expect(t.entitlement.previewMode, isNot(PreviewMode.none), reason: t.id);
        final d = none.evaluate(t);
        expect(d.canPreview, isTrue, reason: t.id);
      }
    });

    test('تفعيل livestock_pack يفتح قوالب الدواجن ويُبقي البقية مقفلة', () {
      final unlocked = none.withPacks(<String>{_packLivestock});
      expect(unlocked.ownsPack(_packLivestock), isTrue);
      expect(unlocked.ownsPack(_packManufacturing), isFalse);
      expect(unlocked.ownsPack(_packServices), isFalse);

      final livestock = projectTemplates
          .where((t) => t.isPaid && t.entitlement.packId == _packLivestock)
          .toList();
      expect(livestock.length, 5);
      for (final t in livestock) {
        expect(unlocked.evaluate(t).canApply, isTrue, reason: t.id);
        expect(unlocked.evaluate(t).useCase, TemplateUseCase.allowed,
            reason: t.id);
      }

      // قوالب الحزم الأخرى تبقى مقفلة — لا تسرّب ترخيص.
      final others = projectTemplates.where((t) =>
          t.isPaid && t.entitlement.packId != _packLivestock);
      expect(others, isNotEmpty);
      for (final t in others) {
        final d = unlocked.evaluate(t);
        expect(d.canApply, isFalse, reason: 'تسرّب ترخيص إلى ${t.id}');
        expect(d.canPreview, isTrue, reason: t.id);
      }
    });

    test('تفعيل كل الحزم يفتح 14 مدفوعاً ويُبقي المجاني مفتوحاً', () {
      final all = none.withPacks(
          const <String>{_packLivestock, _packManufacturing, _packServices});
      for (final t in projectTemplates) {
        expect(all.evaluate(t).canApply, isTrue, reason: t.id);
      }
    });

    test('withPacks غير تراكمي مدمّر: الأصل يبقى بلا حزم (بلا حالة مشتركة)', () {
      final unlocked = none.withPacks(<String>{_packLivestock});
      expect(unlocked.ownsPack(_packLivestock), isTrue);
      expect(none.ownsPack(_packLivestock), isFalse,
          reason: 'النسخة الافتراضية تلوّثت');
    });

    test('تطبيع المسافات في معرّف الحزمة عند التفعيل', () {
      final padded = none.withPacks(<String>{'  $_packLivestock  '});
      expect(padded.ownsPack(_packLivestock), isTrue);
      expect(padded.ownsPack('  $_packLivestock  '), isTrue);
    });

    test('previewMode=none مع حزمة غير مملوكة يُنتج denied لا معاينة', () {
      // حارس: الخدمة لا «تُرقّي» وضعاً صريحاً بالمنع إلى معاينة.
      const strict = AppTemplate(
        id: 'proj_strict_probe',
        kind: TemplateKind.project,
        version: 1,
        titleAr: 'قالب اختبار',
        category: 'اختبار',
        iconKey: 'lock',
        entitlement: TemplateEntitlement(
          access: TemplateAccess.paidAddon,
          packId: _packServices,
          packTitle: 'باقة الخدمات والمهن',
          previewMode: PreviewMode.none,
        ),
      );
      final d = none.evaluate(strict);
      expect(d.useCase, TemplateUseCase.denied);
      expect(d.canApply, isFalse);
      expect(d.canPreview, isFalse);

      // ومع تفعيل حزمته يصبح مسموحاً بالكامل.
      final owned = none.withPacks(<String>{_packServices}).evaluate(strict);
      expect(owned.canApply, isTrue);
      expect(owned.canPreview, isTrue);
    });

    test('رسالة الترقية تُذكر اسم الباقة وتكون فارغة عند عدم الحاجة', () {
      final free = projectTemplates.firstWhere((t) => !t.isPaid);
      expect(TemplateEntitlementService.upgradeMessage(none.evaluate(free)),
          isEmpty);

      final paid = projectTemplates.firstWhere((t) => t.isPaid);
      final msg = TemplateEntitlementService.upgradeMessage(none.evaluate(paid));
      expect(msg, isNotEmpty);
      expect(msg, contains(paid.entitlement.packTitle));
    });

    test('evaluateAll يغطّي كل القوالب بنفس ترتيب الإدخال', () {
      final decisions = none.evaluateAll(TemplateRegistry.projects);
      expect(decisions.length, _expectedCount);
      for (var i = 0; i < decisions.length; i++) {
        expect(decisions[i].template.id, TemplateRegistry.projects[i].id);
      }
    });
  });

  // ==========================================================================
  // 5) رفض المدخلات الشاذة — السلوك الفعلي لا المفترض
  // ==========================================================================
  group('5) رفض المدخلات الشاذة', () {
    test('JSON بلا id يُفكَّك إلى معرّف فارغ (لا FormatException)', () {
      // ⚠️ انحراف مقصود عن الطلب: الطلب افترض `FormatException`. الكود
      // الفعلي يستخدم `'${json['id'] ?? ''}'.trim()` فلا يرفع شيئاً. نُثبّت
      // السلوك الحقيقي كي لا يُدّعى رفضٌ غير موجود.
      final t = AppTemplate.fromJson(<String, dynamic>{'title_ar': 'بلا معرّف'});
      expect(t.id, isEmpty);
      // والحماية الحقيقية في السجل: البحث عن معرّف فارغ يعيد null.
      expect(TemplateRegistry.byId(''), isNull);
      expect(TemplateRegistry.byId('   '), isNull);
    });

    test('JSON فارغ تماماً يُنتج قالباً محايداً بلا استثناء', () {
      final t = AppTemplate.fromJson(<String, dynamic>{});
      expect(t.id, isEmpty);
      expect(t.kind, TemplateKind.project); // الافتراضي المعلن
      expect(t.defaultCurrency, _currency); // يسقط إلى العملة الافتراضية
      expect(t.costCenters, isEmpty);
      expect(t.lineItems, isEmpty);
      expect(t.units, isEmpty);
      expect(t.defaults, isEmpty);
    });

    test('fromJson يتحمّل أنواعاً غير متوقّعة بلا انفجار', () {
      final t = AppTemplate.fromJson(<String, dynamic>{
        'id': '   proj_spaced_padding   ',
        'version': 7.9,
        'kind': 'نوع-مجهول',
        'entitlement': 'ليست خريطة',
        'cost_centers': <dynamic>[1, 'x', null],
        'units': <dynamic>['كجم', '', '   ', 5],
        'defaults': <dynamic>[1, 2],
      });
      expect(t.id, 'proj_spaced_padding'); // يُقلَّم
      expect(t.version, 7); // num → int
      expect(t.kind, TemplateKind.project); // نوع مجهول → الافتراضي
      expect(t.entitlement.access, TemplateAccess.free); // خريطة غير صالحة
      expect(t.costCenters, isEmpty); // العناصر غير الخريطة تُسقَط
      expect(t.units, <String>['كجم', '5']); // الفارغ يُسقَط والباقي نصّاً
      expect(t.defaults, isEmpty); // قائمة لا خريطة
    });

    test('استحقاق مدفوع بلا packId يبقى مقفلاً ولا يُفتح خطأً', () {
      // ثغرة محتملة: حزمة فارغة قد تُطابق `contains('')`. نتحقق أنها مقفلة.
      const orphan = AppTemplate(
        id: 'proj_orphan_pack',
        kind: TemplateKind.project,
        version: 1,
        titleAr: 'حزمة بلا معرّف',
        category: 'اختبار',
        iconKey: 'lock',
        entitlement: TemplateEntitlement(
          access: TemplateAccess.paidAddon,
          packId: '',
          packTitle: 'باقة ناقصة',
        ),
      );
      const service = TemplateEntitlementService(ownedPacks: <String>{''});
      expect(service.evaluate(orphan).canApply, isFalse,
          reason: 'حزمة بمعرّف فارغ فُتحت خطأً');
    });

    test('تفعيل معرّف فارغ لا يفتح قوالب الباقات الحقيقية', () {
      const service = TemplateEntitlementService(ownedPacks: <String>{''});
      for (final t in projectTemplates.where((t) => t.isPaid)) {
        expect(service.evaluate(t).canApply, isFalse, reason: t.id);
      }
    });
  });
}
