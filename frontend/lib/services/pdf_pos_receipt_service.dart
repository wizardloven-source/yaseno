// ============================================================================
// PdfPosReceiptService — إيصال نقطة بيع حراري (RTL)
// ============================================================================
// يُصدر إيصالاً بحجم 80mm ليُطبع على طابعة حرارية أو A6، بخط Cairo العربي.
// يُستخدم مباشرة بعد نجاح createPosReceipt عبر PrintDispatch.send.
// ============================================================================

import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/widgets.dart' as pw;

import 'pdf_template_kit.dart';
import '../utils/money_utils.dart';

class PdfPosReceiptService {
  PdfPosReceiptService._internal();
  static final PdfPosReceiptService instance = PdfPosReceiptService._internal();

  /// يبني إيصالاً حرارياً 80 مم من بيانات الإيصال والسلة.
  ///
  /// [company] هوية المنشأة كما تصل من `GET /api/settings`
  /// (`name`/`phone`/`address`/`tax_number`/`logo`).
  Future<Uint8List> generateReceipt({
    required Map<String, dynamic> receipt,
    required List<Map<String, dynamic>> lines,
    Map<String, String> company = const {},
    String? tenderType,
    String? footerText,
  }) async {
    // الخطوط والمقاس من الحزمة الموحّدة — لا تكرار لتحميل Cairo هنا.
    final fonts = await PdfTemplateKit.ensureFonts();
    final doc = pw.Document();
    final regular = fonts.regular;
    final bold = fonts.bold;

    final logo = await PdfTemplateKit.loadLogo(company['logo'] ?? '');

    final number = (receipt['receipt_number'] ??
            receipt['number'] ??
            receipt['data']?['receipt_number'] ??
            '—')
        .toString();
    final total = _totalOf(receipt, lines);
    final applied = _appliedCash(receipt, tenderType, total);
    final change = applied - total;

    String fmt(dynamic v) => formatMoney(v ?? 0, decimals: 2);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfTemplateKit.formatFor('80mm'),
        textDirection: pw.TextDirection.rtl,
        theme: fonts.theme,
        build: (ctx) => [
          PdfTemplateKit.header(
            fonts: fonts,
            company: PdfCompany.fromSettings(<String, dynamic>{
              'company_name': company['name'] ?? '',
              'company_phone': company['phone'] ?? '',
              'company_address': company['address'] ?? '',
              'tax_number': company['tax_number'] ?? '',
              'company_logo': company['logo'] ?? '',
            }),
            options: const PdfKitOptions(paperSize: '80mm'),
            logo: logo,
            compact: true,
          ),
          pw.SizedBox(height: 4),
          pw.Divider(thickness: 1, borderStyle: pw.BorderStyle.dashed),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('رقم الإيصال: $number',
                  style: pw.TextStyle(font: regular, fontSize: 8)),
              pw.Text(
                DateFormat('yyyy/MM/dd HH:mm').format(DateTime.now()),
                style: pw.TextStyle(font: regular, fontSize: 8),
              ),
            ],
          ),
          pw.Divider(thickness: 1, borderStyle: pw.BorderStyle.dashed),
          pw.Table(
            columnWidths: const {
              0: pw.FlexColumnWidth(3.2),
              1: pw.FlexColumnWidth(1),
              2: pw.FlexColumnWidth(1.4),
            },
            children: [
              pw.TableRow(children: [
                _cell('الصنف', bold, 8, align: pw.TextAlign.right),
                _cell('الكمية', bold, 8),
                _cell('المبلغ', bold, 8),
              ]),
              ...lines.map((l) {
                final qty = parseMoney(l['quantity']) ?? Decimal.one;
                final price = parseMoneyOrZero(l['price'] ?? l['unit_price']);
                final lineTotal = parseMoney(l['line_total']) ?? (price * qty);
                return pw.TableRow(children: [
                  _cell(
                    (l['product_name'] ?? l['name'] ?? '—').toString(),
                    regular,
                    8,
                    align: pw.TextAlign.right,
                  ),
                  _cell(formatMoney(qty, decimals: 2), regular, 8),
                  _cell(fmt(lineTotal), regular, 8),
                ]);
              }),
            ],
          ),
          pw.Divider(thickness: 1, borderStyle: pw.BorderStyle.dashed),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('الإجمالي',
                  style: pw.TextStyle(font: bold, fontSize: 11)),
              pw.Text(fmt(total),
                  style: pw.TextStyle(font: bold, fontSize: 11)),
            ],
          ),
          if (applied > 0) ...[
            pw.SizedBox(height: 2),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('المدفوع',
                    style: pw.TextStyle(font: regular, fontSize: 8)),
                pw.Text(fmt(applied),
                    style: pw.TextStyle(font: regular, fontSize: 8)),
              ],
            ),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('الباقي',
                    style: pw.TextStyle(font: bold, fontSize: 9)),
                pw.Text(fmt(change < 0 ? 0 : change),
                    style: pw.TextStyle(font: bold, fontSize: 9)),
              ],
            ),
          ],
          pw.SizedBox(height: 6),
          if ((footerText ?? '').trim().isNotEmpty) ...[
            pw.Center(
              child: pw.Text(
                footerText!.trim(),
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: regular, fontSize: 8),
              ),
            ),
            pw.SizedBox(height: 2),
          ],
          pw.Center(
            child: pw.Text(
              'شكراً لتسوقكم معنا',
              style: pw.TextStyle(font: bold, fontSize: 9),
            ),
          ),
          pw.SizedBox(height: 2),
          pw.Center(
            child: pw.Text(
              'YAseen ERP',
              style: pw.TextStyle(font: regular, fontSize: 7),
            ),
          ),
        ],
      ),
    );

    return doc.save();
  }

  pw.Widget _cell(String text, pw.Font font, double size,
      {pw.TextAlign align = pw.TextAlign.center}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Text(
        text,
        style: pw.TextStyle(font: font, fontSize: size),
        textAlign: align,
      ),
    );
  }

  double _totalOf(Map<String, dynamic> receipt, List<Map<String, dynamic>> lines) {
    final d = receipt['data'] is Map ? receipt['data'] as Map : receipt;
    for (final k in ['total', 'grand_total', 'net_total', 'total_amount']) {
      final v = d[k];
      if (v != null) return parseMoneyOrZero(v).toDouble();
    }
    var sum = 0.0;
    for (final l in lines) {
      final qty = parseMoney(l['quantity']) ?? Decimal.one;
      final price = parseMoneyOrZero(l['price'] ?? l['unit_price']);
      sum += (parseMoney(l['line_total']) ?? (price * qty)).toDouble();
    }
    return sum;
  }

  double _appliedCash(
      Map<String, dynamic> receipt, String? tenderType, double total) {
    final d = (receipt['data'] is Map ? receipt['data'] as Map : receipt)
        as Map<String, dynamic>;
    final tenders = d['tenders'];
    if (tenders is Map && tenders['cash'] != null) {
      return parseMoneyOrZero(tenders['cash']).toDouble();
    }
    return tenderType == 'cash' ? total : total;
  }
}
