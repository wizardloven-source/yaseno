// اختبارات سجل القوالب — تثبّت عقد البيانات والاستحقاق.
//
// الغرض: منع الانحدار الصامت. لو حُذف قالب أو تغيّر معرّفه سهواً لاحقاً،
// يفشل الاختبار بدل أن ينكسر ترخيص مُباع أو يختفي قالب من الواجهة.

import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/services/templates/invoice_designs.dart';
import 'package:ya_seen_erp_flutter/services/templates/project_templates.dart';
import 'package:ya_seen_erp_flutter/services/templates/report_designs.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_entitlement_service.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_factory.dart';
import 'package:ya_seen_erp_flutter/services/templates/template_registry.dart';

void main() {
  group('TemplateRegistry — عقد البيانات', () {
    test('عدد قوالب المشاريع 20 بالضبط', () {
      expect(projectTemplates.length, 20);
      expect(TemplateRegistry.projects.length, 20);
    });

    test('عدد تصاميم الفواتير 6 وعدد قوالب التقارير 5', () {
      expect(invoiceDesigns.length, 6);
      expect(reportDesigns.length, 5);
      expect(TemplateRegistry.invoices.length, 6);
      expect(TemplateRegistry.reports.length, 5);
    });

    test('كل المعرّفات فريدة عبر كل الأنواع', () {
      final ids = TemplateRegistry.all.map((t) => t.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('كل معرّف يبدأ ببادئة نوعه', () {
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

    test('كل قالب له عنوان عربي وتصنيف ونسخة موجبة', () {
      for (final t in TemplateRegistry.all) {
        expect(t.titleAr.trim().isNotEmpty, isTrue, reason: t.id);
        expect(t.category.trim().isNotEmpty, isTrue, reason: t.id);
        expect(t.version, greaterThan(0), reason: t.id);
      }
    });

    test('العملة الافتراضية USD في كل القوالب', () {
      for (final t in TemplateRegistry.all) {
        expect(t.defaultCurrency, 'USD', reason: t.id);
      }
    });

    test('القالبان المطلوبان موجودان: بياض ولاحم', () {
      final layers = TemplateRegistry.byId('proj_poultry_layers');
      final broilers = TemplateRegistry.byId('proj_poultry_broilers');
      expect(layers, isNotNull);
      expect(broilers, isNotNull);
      expect(layers!.titleAr, contains('بياض'));
      expect(broilers!.titleAr, contains('لاحم'));
    });

    test('كل قالب مشروع يولّد مراكز وبنوداً ووحدات', () {
      for (final t in projectTemplates) {
        expect(t.costCenters, isNotEmpty, reason: '${t.id} بلا مراكز');
        expect(t.lineItems, isNotEmpty, reason: '${t.id} بلا بنود');
        expect(t.units, isNotEmpty, reason: '${t.id} بلا وحدات');
      }
    });

    test('كل قالب مشروع يشير إلى تصميم فاتورة وتقرير موجودين', () {
      for (final t in projectTemplates) {
        if (t.suggestedInvoiceDesign.isNotEmpty) {
          expect(TemplateRegistry.byId(t.suggestedInvoiceDesign), isNotNull,
              reason: '${t.id} ← ${t.suggestedInvoiceDesign}');
        }
        if (t.suggestedReportDesign.isNotEmpty) {
          expect(TemplateRegistry.byId(t.suggestedReportDesign), isNotNull,
              reason: '${t.id} ← ${t.suggestedReportDesign}');
        }
      }
    });

    test('البحث النصي يجد القوالب ويحترم النوع', () {
      expect(TemplateRegistry.search('بياض').length, 1);
      expect(
        TemplateRegistry.search('', kind: TemplateKind.invoice).length,
        6,
      );
      expect(TemplateRegistry.search('xxyyzz').isEmpty, isTrue);
    });

    test('التصنيفات تُرجع بلا تكرار', () {
      final cats = TemplateRegistry.categoriesFor(TemplateKind.project);
      expect(cats.toSet().length, cats.length);
      expect(cats.length, greaterThanOrEqualTo(3));
    });
  });

  group('TemplateEntitlementService — فصل المعاينة عن الاعتماد', () {
    const service = TemplateEntitlementService.none;

    test('القالب المجاني مسموح دائماً', () {
      final free = TemplateRegistry.projects
          .firstWhere((t) => !t.isPaid);
      final d = service.evaluate(free);
      expect(d.useCase, TemplateUseCase.allowed);
      expect(d.canApply, isTrue);
      expect(d.needsUpgrade, isFalse);
    });

    test('القالب المدفوع مقفل بلا حزمة — معاينة فقط', () {
      final paid = TemplateRegistry.byId('proj_poultry_layers')!;
      final d = service.evaluate(paid);
      expect(d.useCase, TemplateUseCase.previewOnly);
      expect(d.canApply, isFalse);
      expect(d.canPreview, isTrue);
      expect(d.packTitle, 'باقة الثروة الحيوانية');
    });

    test('قالب بمعاينة structureOnly يبقى previewOnly لا ممنوعاً', () {
      final paid = TemplateRegistry.byId('proj_contracting')!;
      final d = service.evaluate(paid);
      expect(d.useCase, TemplateUseCase.previewOnly);
    });

    test('امتلاك الحزمة يفتح كل قوالبها', () {
      final owned =
          service.withPacks(<String>['livestock_pack']);
      for (final t in projectTemplates) {
        if (t.entitlement.packId == 'livestock_pack') {
          expect(owned.evaluate(t).canApply, isTrue, reason: t.id);
        }
      }
      // وحزمة أخرى تبقى مقفلة.
      expect(
        owned.evaluate(TemplateRegistry.byId('proj_contracting')!).canApply,
        isFalse,
      );
    });

    test('حوار الترقية يذكر اسم الباقة', () {
      final d = service.evaluate(TemplateRegistry.byId('proj_bakery')!);
      final msg = TemplateEntitlementService.upgradeMessage(d);
      expect(msg, contains('باقة التصنيع والإنتاج'));
      expect(msg, contains('معاينة'));
    });
  });

  group('TemplateFactory — التوليد', () {
    test('يبني مسودة كاملة من قالب بياض', () {
      final t = TemplateRegistry.byId('proj_poultry_layers')!;
      final d = TemplateFactory.build(t);
      expect(d.costCenters.length, t.costCenters.length);
      expect(d.lineItems.length, t.lineItems.length);
      expect(d.units.length, t.units.length);
      expect(d.currency, 'USD');
      expect(d.invoiceDesignId, 'invoice_tax');
      expect(d.summaryAr, contains('مركز'));
    });

    test('يرفع تصادم الأكواد بلاحقة رقمية', () {
      final t = TemplateRegistry.byId('proj_poultry_layers')!;
      final first = TemplateFactory.build(t);
      final codes = first.costCenters.map((c) => c.code).toSet();
      final second = TemplateFactory.build(t, existingCodes: codes);
      for (final c in second.costCenters) {
        expect(codes.contains(c.code), isFalse, reason: c.code);
        expect(c.code, contains('-2'));
      }
    });

    test('يدعم تعديل الاختيار قبل الحفظ', () {
      final t = TemplateRegistry.byId('proj_supermarket')!;
      final d = TemplateFactory.build(t);
      final before = d.selectedCount;
      d.costCenters.first.selected = false;
      expect(d.selectedCount, before - 1);
      expect(d.selectedCostCenters.length, d.costCenters.length - 1);
    });

    test('الوسوم تحمل معرّف القالب والتصاميم', () {
      final t = TemplateRegistry.byId('proj_dairy')!;
      final tags = TemplateFactory.tagsFor(TemplateFactory.build(t));
      expect(tags.any((x) => x.startsWith('template:proj_dairy')), isTrue);
      expect(tags.any((x) => x.startsWith('invoice:')), isTrue);
      expect(tags.any((x) => x.startsWith('report:')), isTrue);
    });
  });

  group('JSON — قابلية التصدير والاستيراد', () {
    test('كل قالب ينجح في رحلة toJson/fromJson', () {
      for (final t in TemplateRegistry.all) {
        final back = AppTemplate.fromJson(t.toJson());
        expect(back.id, t.id);
        expect(back.titleAr, t.titleAr);
        expect(back.kind, t.kind);
        expect(back.version, t.version);
        expect(back.defaultCurrency, t.defaultCurrency);
        expect(back.entitlement.access, t.entitlement.access);
        expect(back.entitlement.packId, t.entitlement.packId);
        expect(back.costCenters.length, t.costCenters.length);
        expect(back.lineItems.length, t.lineItems.length);
      }
    });

    test('fromJson يتحمّل حقولاً ناقصة بلا انفجار', () {
      final t = AppTemplate.fromJson(<String, dynamic>{});
      expect(t.defaultCurrency, 'USD');
      expect(t.version, 1);
      expect(t.entitlement.access, TemplateAccess.free);
      expect(t.costCenters, isEmpty);
    });
  });
}
