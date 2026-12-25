// اختبارات الجسر بين القوالب ومسار الطباعة.
//
// الحاسم هنا: القالب لا يُلغي إعداد المستخدم، والورق الحراري لا يتسرّب
// إلى تصاميم A4 ولا العكس.

import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/services/templates/invoice_design_bridge.dart';

void main() {
  group('قالب التصميم الافتراضي', () {
    test('بلا إعدادات ⇒ كلاسيكي', () {
      expect(InvoiceDesignBridge.resolveDesignId(null), 'invoice_classic');
      expect(InvoiceDesignBridge.resolveDesignId(<String, dynamic>{}),
          'invoice_classic');
    });

    test('معرّف غير معروف في الإعدادات ⇒ يسقط للكلاسيكي', () {
      final s = <String, dynamic>{'invoice_design': 'nope_xyz'};
      expect(InvoiceDesignBridge.resolveDesignId(s), 'invoice_classic');
    });

    test('معرّف صحيح في الإعدادات يُحترم', () {
      final s = <String, dynamic>{'invoice_design': 'invoice_tax'};
      expect(InvoiceDesignBridge.resolveDesignId(s), 'invoice_tax');
    });
  });

  group('الورق — لا تسرّب بين A4 و80mm', () {
    test('تصميم حراري يفرض 80mm حين لا إعداد', () {
      final r = InvoiceDesignBridge.resolve(designId: 'invoice_pos80');
      expect(r.options.paperSize, '80mm');
      expect(r.isRoll, isTrue);
    });

    test('إعداد المستخدم A4 يتقدّم على افتراض القالب', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{'print_paper_size': 'A4'},
        designId: 'invoice_pos80',
      );
      expect(r.options.paperSize, 'A4');
    });

    test('تصميم A4 لا يصير 80mm من تلقاء نفسه', () {
      final r = InvoiceDesignBridge.resolve(designId: 'invoice_tax');
      expect(r.options.paperSize, 'A4');
      expect(r.isRoll, isFalse);
    });

    test('فلترة التصاميم حسب الورق', () {
      final roll = InvoiceDesignBridge.designsForPaper('80mm');
      expect(roll.length, 1);
      expect(roll.single.id, 'invoice_pos80');

      final a4 = InvoiceDesignBridge.designsForPaper('A4');
      expect(a4.length, 5);
      expect(a4.any((t) => t.id == 'invoice_pos80'), isFalse);
    });

    test('isThermal يطابق الورق الفعلي', () {
      expect(InvoiceDesignBridge.isThermal('invoice_pos80'), isTrue);
      expect(InvoiceDesignBridge.isThermal('invoice_modern'), isFalse);
      expect(InvoiceDesignBridge.isThermal('غير-موجود'), isFalse);
    });
  });

  group('الأعلام — القالب يضيف ولا يُلغي', () {
    test('قالب ضريبي يفعّل خانة الضريبة ولو كانت مطفأة', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{'print_show_tax_number': 'false'},
        designId: 'invoice_tax',
      );
      expect(r.options.showTaxNumber, isTrue);
    });

    test('إعداد مستخدم مفعّل لا يُطفأ بقالب لا يطلبها', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{
          'print_show_tax_number': 'true',
          'print_show_signature': 'true',
        },
        designId: 'invoice_modern',
      );
      expect(r.options.showTaxNumber, isTrue);
      expect(r.options.showSignature, isTrue);
    });

    test('خيارات المستخدم الأخرى تبقى كما هي', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{
          'print_show_logo': 'false',
          'print_copies': '3',
          'print_footer_text': 'شكراً لتعاملكم',
        },
        designId: 'invoice_classic',
      );
      expect(r.options.showLogo, isFalse);
      expect(r.options.copies, 3);
      expect(r.options.footerText, 'شكراً لتعاملكم');
    });
  });

  group('الوصف والمتانة', () {
    test('describe يذكر العنوان والورق', () {
      expect(InvoiceDesignBridge.describe('invoice_pos80'),
          allOf(contains('حراري'), contains('80mm')));
      expect(InvoiceDesignBridge.describe('zzz'), 'تصميم غير معروف');
    });

    test('معرّف غير معروف لا يغيّر الخيارات', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{'print_paper_size': 'A5'},
        designId: 'zzz_unknown',
      );
      expect(r.options.paperSize, 'A5');
      expect(r.design, isNull);
    });

    test('الإعدادات المتداخلة تحت advanced تُقرأ', () {
      final r = InvoiceDesignBridge.resolve(
        settings: <String, dynamic>{
          'advanced': <String, dynamic>{
            'print_paper_size': '80mm',
            'invoice_design': 'invoice_warehouse',
          },
        },
      );
      expect(r.options.paperSize, '80mm');
      expect(r.design?.id, 'invoice_warehouse');
    });

    test('optionsFor اختصار سليم', () {
      final o = InvoiceDesignBridge.optionsFor(designId: 'invoice_pos80');
      expect(o.isRoll, isTrue);
    });
  });
}
