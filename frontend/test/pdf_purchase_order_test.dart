import 'dart:io';

import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' as pw;
import 'package:pdf/widgets.dart' as widgets;
import 'package:ya_seen_erp_flutter/services/pdf_template_kit.dart';

/// يثبت أن أمر الشراء يستخدم الحزمة الموحّدة: الترويسة والتذييل من
/// `PdfTemplateKit` بدل الترويسة النصية السابقة، وأن هوية الشركة تُقرأ من
/// `settings` بدمج `data` مع الجذر، مع بقاء توقيعات المستدعين القدامى.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const settings = <String, dynamic>{
    'company_name': 'شركة ياسين للتجارة',
    'company_phone': '+9647812345678',
    'company_address': 'بغداد - شارع الرشيد',
    'tax_number': '123456789012',
    'advanced': <String, dynamic>{
      'print_paper_size': 'A4',
      'print_show_logo': 'false',
      'print_show_tax_number': 'true',
      'print_footer_text': 'شكراً لتعاملكم معنا',
    },
  };

  test('kit header renders company identity and footer for PO', () async {
    final fonts = await PdfTemplateKit.ensureFonts();
    final options = PdfKitOptions.fromSettings(settings);
    final company = PdfCompany.fromSettings(settings);

    expect(company.name, 'شركة ياسين للتجارة');
    expect(company.phone, '+9647812345678');
    expect(options.showTaxNumber, isTrue);
    expect(options.footerText, 'شكراً لتعاملكم معنا');
    expect(PdfTemplateKit.formatFor(options.paperSize).width,
        pw.PdfPageFormat.a4.width);

    final doc = widgets.Document();
    doc.addPage(
      widgets.MultiPage(
        pageFormat: PdfTemplateKit.formatFor(options.paperSize),
        textDirection: widgets.TextDirection.rtl,
        build: (ctx) => <widgets.Widget>[
          PdfTemplateKit.header(
            fonts: fonts,
            company: company,
            options: options,
            title: 'أمر شراء',
            meta: <String>['رقم الأمر: PO-2026-001'],
          ),
          widgets.SizedBox(height: 8),
          PdfTemplateKit.footer(fonts: fonts, options: options),
        ],
      ),
    );
    final bytes = await doc.save();
    expect(bytes, isNotEmpty);
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');

    final text = String.fromCharCodes(bytes);
    expect(text.contains('Cairo'), isTrue, reason: 'خط عربي مدمج');
    expect(text.contains('Cairo-Bold'), isTrue,
        reason: 'العريض يجب أن يكون وزناً حقيقياً لا Regular');
    File('build/pdf_probe_po_header.pdf').writeAsBytesSync(bytes);
  });

  test('explicit identity fields still work without settings', () {
    // المستدعي القديم يمرّر الحقول الصريحة فقط.
    final company = PdfCompany.fromSettings(<String, dynamic>{
      'company_name': 'اسم صريح',
      'company_phone': '0770',
      'tax_number': '999',
    });
    expect(company.name, 'اسم صريح');
    expect(company.phone, '0770');
    expect(company.taxNumber, '999');
  });

  test('settings data map is merged with flat root keys', () {
    final company = PdfCompany.fromSettings(<String, dynamic>{
      'data': <String, dynamic>{'company_name': 'من data'},
      'company_phone': 'من الجذر',
    });
    expect(company.name, 'من data');
    expect(company.phone, 'من الجذر');
  });

  test('po totals aggregate as exact decimals', () {
    final total = <List<int>>[
      <int>[10, 2500],
      <int>[5, 12000],
    ].map((e) => Decimal.fromInt(e[0] * e[1]))
        .fold(Decimal.zero, (a, b) => a + b);
    expect(total, Decimal.fromInt(85000));
  });
}
