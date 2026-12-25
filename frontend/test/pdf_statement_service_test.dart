import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/services/pdf_statement_service.dart';
import 'package:ya_seen_erp_flutter/services/pdf_template_kit.dart';

/// اختبارات كشف الحساب.
///
/// الحمولة هنا منسوخة من رد الخادم الفعلي
/// (`api_routers/customers.py::customer_statement`) — بما فيها سطر
/// `opening` الذي يحمل رصيداً في `balance` وأصفاراً في مدين/دائن.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final items = <Map<String, dynamic>>[
    <String, dynamic>{
      'date': '2026-01-01',
      'type': 'opening',
      'description': 'رصيد افتتاحي',
      'debit': 0.0,
      'credit': 0.0,
      'balance': 1000.0,
    },
    <String, dynamic>{
      'date': '2026-01-05',
      'type': 'invoice',
      'description': 'فاتورة INV-1',
      'debit': 500.0,
      'credit': 0.0,
      'balance': 1500.0,
      'reference': 'INV-1',
    },
    <String, dynamic>{
      'date': '2026-01-10',
      'type': 'payment',
      'description': 'دفعة PAY-1',
      'debit': 0.0,
      'credit': 300.0,
      'balance': 1200.0,
      'reference': 'PAY-1',
    },
  ];

  const company = <String, dynamic>{
    'company_name': 'شركة ياسين للتجارة',
    'company_phone': '+9647812345678',
    'company_address': 'بغداد - شارع الرشيد',
    'tax_number': '123456789012',
    'currency_code': 'IQD',
  };

  group('generateStatementBytes', () {
    test('A4 statement is a valid PDF with Cairo embedded', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'شركة النور',
        items: items,
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: company,
        settings: company,
        currency: 'IQD',
      );
      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');

      final text = String.fromCharCodes(bytes);
      expect(text.contains('Cairo'), isTrue, reason: 'خط عربي مدمج');
      expect(text.contains('Helvetica'), isFalse,
          reason: 'لا خط لاتيني بديل عند توفر Cairo');

      File('build/pdf_probe_statement_a4.pdf').writeAsBytesSync(bytes);
    });

    test('80mm statement uses roll format from settings', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'شركة النور',
        items: items,
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: company,
        settings: const <String, dynamic>{
          'advanced': <String, dynamic>{'print_paper_size': '80mm'},
        },
      );
      expect(bytes, isNotEmpty);
      File('build/pdf_probe_statement_roll.pdf').writeAsBytesSync(bytes);
    });

    test('empty items still produce a printable document', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'طرف بلا حركات',
        items: const <Map<String, dynamic>>[],
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: const <String, dynamic>{},
      );
      expect(bytes, isNotEmpty);
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    test('supplier polarity renders without throwing', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'مورد المواد',
        items: items,
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: company,
        isCustomer: false,
        partyCode: 'SUP-01',
        partyPhone: '0770',
        partyAddress: 'البصرة',
      );
      expect(bytes, isNotEmpty);
    });

    test('malformed money and dates fall back instead of crashing', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'بيانات مشوّهة',
        items: <Map<String, dynamic>>[
          <String, dynamic>{'date': 'not-a-date', 'debit': 'غير رقم'},
          <String, dynamic>{'date': null, 'balance': null},
        ],
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: company,
      );
      expect(bytes, isNotEmpty);
    });

    test('explicit optionsOverride wins over settings', () async {
      final bytes = await PdfStatementService.instance.generateStatementBytes(
        partyName: 'تجاوز صريح',
        items: items,
        fromDate: DateTime(2026, 1, 1),
        toDate: DateTime(2026, 1, 31),
        companyInfo: company,
        settings: const <String, dynamic>{
          'advanced': <String, dynamic>{'print_paper_size': '80mm'},
        },
        optionsOverride: const PdfKitOptions(paperSize: 'A4'),
      );
      expect(bytes, isNotEmpty);
    });
  });
}
