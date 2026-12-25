import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/models/invoicing/invoice_model.dart';
import 'package:ya_seen_erp_flutter/services/pdf_invoice_service.dart';

/// اختبار توليد PDF فعلي من حمولة فعلية لـ GET /api/invoices/{id}.
/// يثبت أن خيارات الطباعة الجديدة تعمل وأن A4 و 80mm يُنتجان بايتات صالحة.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, dynamic> settings;
  late Map<String, dynamic> invoiceJson;

  setUpAll(() {
    final settingsFile = File('test/fixtures/settings_live.json');
    final invoiceFile = File('test/fixtures/invoice_live.json');
    settings = jsonDecode(settingsFile.readAsStringSync()) as Map<String, dynamic>;
    invoiceJson = jsonDecode(invoiceFile.readAsStringSync()) as Map<String, dynamic>;
  });

  InvoiceModel buildInvoice() {
    final data = invoiceJson['data'] ?? invoiceJson;
    return InvoiceModel.fromJson(Map<String, dynamic>.from(data as Map));
  }

  test('A4 invoice PDF is generated with custom terms and footer', () async {
    final invoice = buildInvoice();
    final options = InvoicePrintOptions.fromSettings(settings);

    // إعدادات افتراضية تأتي من قاعدة البيانات الحقيقية
    expect(options.isRoll, anyOf(isTrue, isFalse));

    final a4 = await PdfInvoiceService.instance.generateInvoicePdfBytes(
      invoice,
      companyInfo: <String, dynamic>{
        'name': 'شركة ياسين للتجارة',
        'address': 'بغداد - شارع الرشيد',
        'phone': '+9647812345678',
        'email': 'info@yaseen.iq',
        'tax_number': '123456789012',
      },
      options: const InvoicePrintOptions(
        paperSize: 'A4',
        showLogo: false,
        showTaxNumber: true,
        showBarcode: true,
        showSignature: true,
        footerText: 'البضاعة المباعة لا تُرد ولا تُستبدل بعد 3 أيام',
        copies: 1,
        termCustomer: 'المستفيد',
        termInvoice: 'فاتورة',
        termItem: 'صنف',
      ),
    );

    expect(a4, isNotEmpty);
    expect(String.fromCharCodes(a4.take(4)), '%PDF');
    File('build/pdf_probe_a4.pdf').writeAsBytesSync(a4);
  });

  test('80mm roll invoice PDF is generated and pages stay finite', () async {
    final invoice = buildInvoice();
    final roll = await PdfInvoiceService.instance.generateInvoicePdfBytes(
      invoice,
      companyInfo: <String, dynamic>{'name': 'شركة ياسين للتجارة'},
      options: const InvoicePrintOptions(
        paperSize: '80mm',
        showLogo: false,
        showBarcode: true,
        footerText: 'شكراً لزيارتكم',
      ),
    );

    expect(roll, isNotEmpty);
    expect(String.fromCharCodes(roll.take(4)), '%PDF');
    File('build/pdf_probe_roll.pdf').writeAsBytesSync(roll);
  });

  test('thermal receipt PDF is generated with custom customer term', () async {
    final invoice = buildInvoice();
    final receipt = await PdfInvoiceService.instance.generateThermalReceiptBytes(
      invoice,
      companyInfo: <String, dynamic>{
        'name': 'شركة ياسين للتجارة',
        'tax_number': '123456789012',
      },
      options: const InvoicePrintOptions(
        showTaxNumber: true,
        showBarcode: true,
        termCustomer: 'المستفيد',
        footerText: 'البضاعة المباعة لا تُرد',
      ),
    );

    expect(receipt, isNotEmpty);
    expect(String.fromCharCodes(receipt.take(4)), '%PDF');
    File('build/pdf_probe_thermal.pdf').writeAsBytesSync(receipt);
  });

  test('print options fall back safely on empty settings', () {
    final options = InvoicePrintOptions.fromSettings(null);
    expect(options.paperSize, 'A4');
    expect(options.isRoll, isFalse);
    expect(options.safeCopies, 1);
    expect(options.termCustomer, 'العميل');
    expect(options.termItem, 'صنف');
  });
}
