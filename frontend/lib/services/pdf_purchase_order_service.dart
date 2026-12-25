// ============================================================================
// PdfPurchaseOrderService — طباعة أوامر الشراء (قائمة / أمر واحد) بالعربية RTL
// ============================================================================
// يتبع النمط القائم في النظام: `pw.Document` + خط Cairo من الأصول +
// `pw.MultiPage(textDirection: rtl)` + `Printing.layoutPdf`، مع معلومات
// الشركة اختيارية من `GET /api/settings`.
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'pdf_template_kit.dart';
import 'print_dispatch.dart';
import '../utils/money_utils.dart';

class PurchaseOrderPdf {
  PurchaseOrderPdf._();

  /// الخطوط من الحزمة الموحّدة (تحميل واحد مشترك لكل المستندات).
  static PdfKitFonts? _fonts;

  static Future<PdfKitFonts> _ensureFonts() async =>
      _fonts ??= await PdfTemplateKit.ensureFonts();

  static String _money(dynamic value, String currency) =>
      formatMoneyCurrency(parseMoneyOrZero(value), currency: currency);

  static String _date(dynamic raw) {
    final text = (raw ?? '').toString().trim();
    if (text.isEmpty) return '—';
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return text;
    return DateFormat('yyyy-MM-dd').format(parsed);
  }

  /// طباعة قائمة أوامر الشراء المعروضة (مع شريط الإجمالي).
  static Future<void> exportList({
    required List<Map<String, dynamic>> orders,
    required String Function(String?) statusLabel,
    required Decimal total,
    required String currency,
    Map<String, dynamic>? settings,
  }) async {
    final fonts = await _ensureFonts();
    final doc = pw.Document();
    final headerStyle = pw.TextStyle(
        font: fonts.bold, fontSize: 10, fontWeight: pw.FontWeight.bold);
    final cellStyle = pw.TextStyle(font: fonts.regular, fontSize: 9);
    final options = PdfKitOptions.fromSettings(settings ?? const {});
    final company = PdfCompany.fromSettings(settings ?? const {});
    final logo = await PdfTemplateKit.loadLogo(company.logoRef);

    final mixedCurrencies =
        orders.map((o) => (o['currency'] ?? '').toString()).toSet().length > 1;

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfTemplateKit.formatFor(options.paperSize),
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(24),
        build: (ctx) => [
          PdfTemplateKit.header(
            fonts: fonts,
            company: company,
            options: options,
            logo: logo,
            title: 'أوامر الشراء',
            meta: <String>[
              'تاريخ الطباعة: '
                  '${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}',
              'عدد الأوامر: ${orders.length}',
            ],
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            headerDecoration:
                const pw.BoxDecoration(color: PdfColors.grey200),
            headerStyle: headerStyle,
            cellStyle: cellStyle,
            headerHeight: 24,
            cellHeight: 22,
            cellAlignments: {
              0: pw.Alignment.centerRight,
              1: pw.Alignment.center,
              2: pw.Alignment.centerRight,
              3: pw.Alignment.center,
              4: pw.Alignment.center,
              5: pw.Alignment.centerLeft,
            },
            headers: const [
              'رقم الأمر',
              'التاريخ',
              'المورد',
              'الحالة',
              'العملة',
              'الإجمالي',
            ],
            data: orders.map((o) {
              final orderCurrency = (o['currency'] ?? '').toString();
              return <String>[
                (o['number'] ?? o['id'] ?? '—').toString(),
                _date(o['date']),
                (o['supplier_name'] ?? '—').toString(),
                statusLabel((o['status'] ?? '').toString()),
                orderCurrency,
                _money(o['total'], orderCurrency),
              ];
            }).toList(),
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('عدد الأوامر: ${orders.length}', style: headerStyle),
              pw.Text(
                mixedCurrencies
                    ? 'الإجمالي: عملات متعددة — لا يُجمع'
                    : 'الإجمالي: ${_money(total, currency)}',
                style: headerStyle,
              ),
            ],
          ),
          pw.SizedBox(height: 14),
          PdfTemplateKit.footer(fonts: fonts, options: options),
        ],
      ),
    );

    final bytes = await doc.save();
    await PrintDispatch.send(
      bytes: bytes,
      documentName: 'purchase-orders',
      preferredPrinter: PrintDispatch.preferredFrom(settings),
    );
  }

  /// طباعة أمر شراء واحد مع بنوده وأرقام الاستلام.
  static Future<void> exportOrder({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> lines,
    String? companyName,
    String? companyAddress,
    String? companyPhone,
    String? companyTaxNumber,
    String? companyLogo,
    Map<String, dynamic>? settings,
  }) async {
    final fonts = await _ensureFonts();
    final doc = pw.Document();
    final headerStyle = pw.TextStyle(
        font: fonts.bold, fontSize: 10, fontWeight: pw.FontWeight.bold);
    final cellStyle = pw.TextStyle(font: fonts.regular, fontSize: 9);
    final currency = (order['currency'] ?? '').toString();
    final logo = await PdfTemplateKit.loadLogo(companyLogo ?? '');

    // الهوية والإعدادات: نبدأ من `settings` الكامل إن مُرّر، ثم نُغطّي
    // الحقول الصريحة كي يبقى المستدعون القدامى يعملون بلا تغيير.
    final options = PdfKitOptions.fromSettings(settings ?? const {});
    final company = PdfCompany.fromSettings(<String, dynamic>{
      ...?settings,
      if ((companyName ?? '').trim().isNotEmpty) 'company_name': companyName,
      if ((companyAddress ?? '').trim().isNotEmpty)
        'company_address': companyAddress,
      if ((companyPhone ?? '').trim().isNotEmpty) 'company_phone': companyPhone,
      if ((companyTaxNumber ?? '').trim().isNotEmpty)
        'tax_number': companyTaxNumber,
      if ((companyLogo ?? '').trim().isNotEmpty) 'company_logo': companyLogo,
    });

    var subtotal = Decimal.zero;
    var totalQty = Decimal.zero;
    for (final l in lines) {
      final qty = parseMoneyOrZero(l['quantity']);
      final price = parseMoneyOrZero(l['unit_price']);
      final lineTotal = l['total'] != null ? parseMoneyOrZero(l['total']) : qty * price;
      subtotal += lineTotal;
      totalQty += qty;
    }

    pw.Widget infoRow(String label, String value) {
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2, horizontal: 4),
        child: pw.Row(
          children: [
            pw.SizedBox(
              width: 70,
              child: pw.Text(label, style: headerStyle),
            ),
            pw.Expanded(child: pw.Text(value, style: cellStyle)),
          ],
        ),
      );
    }

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfTemplateKit.formatFor(options.paperSize),
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(24),
        build: (ctx) => [
          PdfTemplateKit.header(
            fonts: fonts,
            company: company,
            options: options,
            logo: logo,
            title: 'أمر شراء',
            meta: <String>[
              'رقم الأمر: ${(order['number'] ?? '—')}',
              'تاريخ الطباعة: '
                  '${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}',
            ],
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
            ),
            padding: const pw.EdgeInsets.all(6),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  children: [
                    pw.Expanded(
                      child:
                          infoRow('رقم الأمر', (order['number'] ?? '—').toString()),
                    ),
                    pw.Expanded(
                        child: infoRow('التاريخ', _date(order['date']))),
                  ],
                ),
                pw.Row(
                  children: [
                    pw.Expanded(
                      child: infoRow(
                          'المورد', (order['supplier_name'] ?? '—').toString()),
                    ),
                    pw.Expanded(
                      child: infoRow('العملة', currency.isEmpty ? '—' : currency),
                    ),
                  ],
                ),
                pw.Row(
                  children: [
                    pw.Expanded(
                      child: infoRow('المرجع',
                          (order['reference'] ?? '—').toString())),
                    pw.Expanded(
                      child: infoRow('التسليم المتوقع',
                          _date(order['expected_delivery_date']))),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            headerDecoration:
                const pw.BoxDecoration(color: PdfColors.grey200),
            headerStyle: headerStyle,
            cellStyle: cellStyle,
            headerHeight: 22,
            cellHeight: 20,
            cellAlignments: {
              0: pw.Alignment.center,
              1: pw.Alignment.centerRight,
              2: pw.Alignment.center,
              3: pw.Alignment.center,
              4: pw.Alignment.center,
              5: pw.Alignment.centerLeft,
            },
            headers: const [
              '#',
              'المنتج',
              'الكمية',
              'السعر',
              'المستلم',
              'الإجمالي',
            ],
            data: lines.asMap().entries.map((e) {
              final index = e.key;
              final l = e.value;
              final qty = parseMoneyOrZero(l['quantity']);
              final price = parseMoneyOrZero(l['unit_price']);
              final lineTotal =
                  l['total'] != null ? parseMoneyOrZero(l['total']) : qty * price;
              return <String>[
                '${index + 1}',
                '${l['product_name'] ?? l['product_code'] ?? ''}',
                qty.toString(),
                _money(price, currency),
                parseMoneyOrZero(l['received_quantity']).toString(),
                _money(lineTotal, currency),
              ];
            }).toList(),
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('عدد البنود: ${lines.length}', style: headerStyle),
              pw.Text('إجمالي الكمية: $totalQty', style: headerStyle),
              pw.Text('الإجمالي: ${_money(subtotal, currency)}',
                  style: headerStyle),
            ],
          ),
          pw.SizedBox(height: 14),
          PdfTemplateKit.footer(
            fonts: fonts,
            options: options,
            barcodeData: '${order['number'] ?? ''}',
            thankYou: 'شكراً لتعاملكم معنا',
          ),
        ],
      ),
    );

    final bytes = await doc.save();
    await PrintDispatch.send(
      bytes: bytes,
      documentName: 'purchase-order-${order['number'] ?? ''}',
      preferredPrinter: PrintDispatch.preferredFrom(settings),
    );
  }
}
