import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:ya_seen_erp_flutter/services/pdf_pos_receipt_service.dart';
import 'package:ya_seen_erp_flutter/services/pdf_template_kit.dart';

/// اختبارات الحزمة الموحّدة لمستندات PDF.
///
/// الهدف: منع التراجع (regression) في ثلاثة أمور كانت مبعثرة قبل التوحيد:
///   1. مقاس الصفحة لكل نوع ورق.
///   2. قراءة خيارات الطباعة من `advanced` أو من الجذر.
///   3. بناء هوية المنشأة من الشكلين (مسطّح / متداخل تحت `data`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PdfKitOptions', () {
    test('defaults when settings are missing', () {
      const d = PdfKitOptions();
      expect(d.paperSize, 'A4');
      expect(d.isRoll, isFalse);
      expect(d.showLogo, isTrue);
      expect(d.showTaxNumber, isTrue);
      expect(d.showBarcode, isFalse);
      expect(d.copies, 1);

      expect(PdfKitOptions.fromSettings(null).paperSize, 'A4');
      expect(PdfKitOptions.fromSettings(<String, dynamic>{}).isRoll, isFalse);
    });

    test('reads nested advanced flags, root wins on conflict', () {
      final nested = PdfKitOptions.fromSettings(<String, dynamic>{
        'advanced': <String, dynamic>{
          'print_paper_size': '80mm',
          'print_show_logo': 'false',
          'print_show_tax_number': '0',
          'print_show_barcode': 'true',
          'print_footer_text': 'شكراً',
          'print_copies': '3',
        },
      });
      expect(nested.paperSize, '80mm');
      expect(nested.isRoll, isTrue);
      expect(nested.showLogo, isFalse);
      expect(nested.showTaxNumber, isFalse);
      expect(nested.showBarcode, isTrue);
      expect(nested.footerText, 'شكراً');
      expect(nested.copies, 3);

      // الجذر يتفوّق على advanced عند التعارض.
      final flat = PdfKitOptions.fromSettings(<String, dynamic>{
        'print_paper_size': 'A5',
        'advanced': <String, dynamic>{'print_paper_size': '80mm'},
      });
      expect(flat.paperSize, 'A5');
      expect(flat.isRoll, isFalse);
    });

    test('case-insensitive and padded paper size', () {
      expect(PdfKitOptions.fromSettings(<String, dynamic>{
        'print_paper_size': '  80MM ',
      }).isRoll, isTrue);
      expect(PdfKitOptions.fromSettings(<String, dynamic>{
        'print_paper_size': 'a4',
      }).isRoll, isFalse);
    });
  });

  group('PdfPageFormat', () {
    test('A4 is standard A4', () {
      final f = PdfTemplateKit.formatFor('A4');
      expect(f.width, closeTo(595.28, 1));
      expect(f.height, closeTo(841.89, 1));
    });

    test('80mm keeps finite height for MultiPage', () {
      final f = PdfTemplateKit.formatFor('80mm');
      expect(f.width, closeTo(226.77, 1)); // 80mm
      expect(f.height.isFinite, isTrue);
      expect(f.height, greaterThan(f.width));
    });

    test('A5 is half A4 and unknown falls back to A4', () {
      final f = PdfTemplateKit.formatFor('A5');
      expect(f.width, closeTo(419.53, 1));
      expect(f.height, closeTo(595.28, 1));
      expect(PdfTemplateKit.formatFor('legal').width,
          closeTo(PdfTemplateKit.formatFor('A4').width, 0.01));
    });
  });

  group('PdfCompany', () {
    test('reads flat settings', () {
      final c = PdfCompany.fromSettings(<String, dynamic>{
        'company_name': 'شركة ياسين',
        'company_phone': '+9647000000000',
        'company_phone2': '+9647111111111',
        'company_address': 'بغداد',
        'company_city': 'الكرادة',
        'tax_number': '123',
        'company_logo': 'logo_ab12cd34.png',
        'company_email': 'a@b.c',
      });
      expect(c.name, 'شركة ياسين');
      expect(c.taxNumber, '123');
      expect(c.logoRef, 'logo_ab12cd34.png');
      expect(c.phones, contains('+9647'));
      expect(c.fullAddress, contains('بغداد'));
      expect(c.email, 'a@b.c');
    });

    test('merges nested data and falls back to default name', () {
      final c = PdfCompany.fromSettings(<String, dynamic>{
        'data': <String, dynamic>{'company_name': 'من الداخل'},
        'company_phone': '111',
      });
      expect(c.name, 'من الداخل');
      expect(c.phone, '111');

      final empty = PdfCompany.fromSettings(<String, dynamic>{});
      expect(empty.name, 'YAseen ERP');
      expect(empty.isEmpty, isTrue);
    });
  });

  group('PdfTemplateKit.ensureFonts', () {
    test('returns a reusable font pair with a theme', () async {
      final a = await PdfTemplateKit.ensureFonts();
      final b = await PdfTemplateKit.ensureFonts();
      expect(identical(a, b), isTrue, reason: 'الخطوط تُحمَّل مرة واحدة');
      expect(a.regular, isNotNull);
      expect(a.bold, isNotNull);
      expect(a.theme, isNotNull);
    });
  });

  group('POS receipt', () {
    test('80mm receipt is a valid PDF with company identity', () async {
      final bytes = await PdfPosReceiptService.instance.generateReceipt(
        receipt: <String, dynamic>{
          'receipt_number': 'POS-0001',
          'total': 1500,
        },
        lines: <Map<String, dynamic>>[
          <String, dynamic>{
            'product_name': 'صنف تجريبي',
            'quantity': 2,
            'price': 750,
            'line_total': 1500,
          },
        ],
        company: <String, String>{
          'name': 'شركة ياسين للتجارة',
          'phone': '+9647812345678',
          'address': 'بغداد - شارع الرشيد',
          'tax_number': '123456789012',
        },
        footerText: 'البضاعة المباعة لا تُرد',
      );

      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');

      final text = String.fromCharCodes(bytes);
      expect(text.contains('Cairo'), isTrue, reason: 'خط عربي مدمج');
      expect(text.contains('Helvetica'), isFalse, reason: 'لا خط لاتيني بديل');

      final out = File('build/pdf_probe_pos.pdf');
      out.writeAsBytesSync(bytes);
      expect(out.existsSync(), isTrue);
    });
  });

  group('header/footer widgets build', () {
    test('compact and wide headers plus footer render into a PDF', () async {
      final fonts = await PdfTemplateKit.ensureFonts();
      const company = PdfCompany(
        name: 'شركة ياسين للتجارة',
        address: 'بغداد',
        phone: '0770',
        taxNumber: '999',
      );
      const options = PdfKitOptions(
        showTaxNumber: true,
        showBarcode: true,
        footerText: 'تذييل مخصص',
      );

      final doc = pw.Document();
      doc.addPage(
        pw.Page(
          pageFormat: PdfTemplateKit.formatFor('A4'),
          textDirection: pw.TextDirection.rtl,
          theme: fonts.theme,
          build: (_) => pw.Column(
            children: <pw.Widget>[
              PdfTemplateKit.header(
                fonts: fonts,
                company: company,
                options: options,
                title: 'فاتورة',
                meta: const <String>['رقم: 1', 'التاريخ: 2026/01/01'],
              ),
              pw.SizedBox(height: 10),
              PdfTemplateKit.header(
                fonts: fonts,
                company: company,
                options: options,
                compact: true,
                title: 'إيصال',
              ),
              pw.SizedBox(height: 10),
              PdfTemplateKit.footer(
                fonts: fonts,
                options: options,
                barcodeData: 'INV-1',
              ),
            ],
          ),
        ),
      );

      final bytes = await doc.save();
      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });
  });
}
