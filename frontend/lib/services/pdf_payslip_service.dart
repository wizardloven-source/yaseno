// ============================================================================
// PdfPayslipService — توليد قسيمة راتب PDF بالعربية (RTL)
// ============================================================================
// يستخدم خط Cairo من أصول التطبيق (موجود فعلياً على القرص) مع
// pw.ThemeData.withFont حتى تظهر الحروف العربية موصولةً بشكل صحيح.
// ============================================================================


import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'pdf_template_kit.dart';
import '../utils/money_utils.dart';

class PdfPayslipService {
  PdfPayslipService._internal();
  static PdfPayslipService get instance => PdfPayslipService._internal();

  /// توليد قسيمة راتب لموظف واحد داخل مسير.
  Future<Uint8List> generatePayslip({
    required Map<String, dynamic> run,
    required Map<String, dynamic> item,
    Map<String, String> company = const {},
  }) async {
    // الخطوط من الحزمة الموحّدة: تحميل واحد مشترك لكل المستندات.
    final fonts = await PdfTemplateKit.ensureFonts();
    final pdf = pw.Document();
    final regular = fonts.regular;
    final bold = fonts.bold;

    final currency = (company['currency'] ?? 'USD').toString();
    String money(dynamic v) => formatMoneyCurrency(v ?? 0, currency: currency);

    pw.Widget row(String label, String value, {bool strong = false}) {
      return pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
          ),
        ),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(label,
                  style: pw.TextStyle(font: regular, fontSize: 10)),
            ),
            pw.Text(value,
                style: pw.TextStyle(
                    font: strong ? bold : regular,
                    fontSize: strong ? 11 : 10)),
          ],
        ),
      );
    }

    final gross = item['gross_pay'] ?? 0;
    final net = item['net_pay'] ?? 0;
    final basic = item['basic_salary'] ?? 0;
    final allow = item['allowances_amount'] ?? 0;
    final bonus = item['bonus_amount'] ?? 0;
    final adv = item['advances_deducted'] ?? 0;
    final other = item['other_deductions'] ?? 0;

    // شعار المنشأة أعلى القسيمة (اختياري، يُتجاهل بهدوء عند غيابه).
    final logo = await PdfTemplateKit.loadLogo(company['logo'] ?? '');

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a5,
        textDirection: pw.TextDirection.rtl,
        theme: fonts.theme,
        build: (ctx) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              if (logo != null) ...<pw.Widget>[
                pw.Center(
                  child: pw.SizedBox(
                    height: 38,
                    child: pw.Image(logo, fit: pw.BoxFit.contain),
                  ),
                ),
                pw.SizedBox(height: 6),
              ],
              // ترويسة
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  color: const PdfColor.fromInt(0xFF164B6E),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      (company['name'] ?? 'YAseen ERP').toString(),
                      style: pw.TextStyle(
                          font: bold, fontSize: 14, color: PdfColors.white),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text('قسيمة راتب — ${run['payrun_number'] ?? ''}',
                        style: pw.TextStyle(
                            font: regular,
                            fontSize: 10,
                            color: PdfColors.white)),
                  ],
                ),
              ),
              pw.SizedBox(height: 12),

              // بيانات الموظف
              pw.Container(
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.grey100,
                  borderRadius: pw.BorderRadius.circular(4),
                ),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('الموظف',
                              style: pw.TextStyle(
                                  font: regular,
                                  fontSize: 8,
                                  color: PdfColors.grey700)),
                          pw.Text(
                              (item['employee_name'] ??
                                      item['employee_code'] ??
                                      '—')
                                  .toString(),
                              style: pw.TextStyle(font: bold, fontSize: 11)),
                        ],
                      ),
                    ),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('الفترة',
                              style: pw.TextStyle(
                                  font: regular,
                                  fontSize: 8,
                                  color: PdfColors.grey700)),
                          pw.Text((run['period'] ?? '—').toString(),
                              style: pw.TextStyle(font: bold, fontSize: 11)),
                        ],
                      ),
                    ),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('الرقم الوظيفي',
                              style: pw.TextStyle(
                                  font: regular,
                                  fontSize: 8,
                                  color: PdfColors.grey700)),
                          pw.Text((item['employee_code'] ?? '—').toString(),
                              style: pw.TextStyle(font: bold, fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 10),

              // الاستحقاقات
              pw.Text('الاستحقاقات',
                  style: pw.TextStyle(font: bold, fontSize: 11)),
              pw.SizedBox(height: 4),
              row('الأجر الأساسي', money(basic)),
              row('البدلات', money(allow)),
              row('المكافآت', money(bonus)),
              row('إجمالي الاستحقاق', money(gross), strong: true),
              pw.SizedBox(height: 8),

              // الاستقطاعات
              pw.Text('الاستقطاعات',
                  style: pw.TextStyle(font: bold, fontSize: 11)),
              pw.SizedBox(height: 4),
              row('السلف المستقطعة', money(adv)),
              row('خصومات أخرى', money(other)),
              row('إجمالي الاستقطاعات',
                  money(item['total_deductions'] ??
                      ((adv is num ? adv : 0) + (other is num ? other : 0))),
                  strong: true),
              pw.SizedBox(height: 12),

              // الصافي
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                    horizontal: 12, vertical: 10),
                decoration: pw.BoxDecoration(
                  color: const PdfColor.fromInt(0xFFD1FAE5),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      child: pw.Text('صافي الراتب المستحق',
                          style: pw.TextStyle(font: bold, fontSize: 12)),
                    ),
                    pw.Text(money(net),
                        style: pw.TextStyle(
                            font: bold,
                            fontSize: 14,
                            color: const PdfColor.fromInt(0xFF047857))),
                  ],
                ),
              ),
              pw.SizedBox(height: 18),

              // التوقيعات
              pw.Row(
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        pw.Container(
                            width: 110,
                            height: 1,
                            color: PdfColors.grey500),
                        pw.SizedBox(height: 4),
                        pw.Text('توقيع الموظف',
                            style:
                                pw.TextStyle(font: regular, fontSize: 9)),
                      ],
                    ),
                  ),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        pw.Container(
                            width: 110,
                            height: 1,
                            color: PdfColors.grey500),
                        pw.SizedBox(height: 4),
                        pw.Text('المدير المالي',
                            style:
                                pw.TextStyle(font: regular, fontSize: 9)),
                      ],
                    ),
                  ),
                ],
              ),
              pw.Spacer(),
              pw.Text(
                'طُبعت في ${DateFormat('yyyy/MM/dd HH:mm').format(DateTime.now())} — YAseen ERP',
                style: pw.TextStyle(
                    font: regular, fontSize: 7, color: PdfColors.grey600),
              ),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  /// توليد كشف مجمّع لكل موظفي المسير (صفحة واحدة، A4).
  ///
  /// لا تدعم حزمة `pdf` دمج مستندات، لذلك تُطبع القسائم الفردية عبر
  /// [generatePayslip] لكل موظف، وهذا الكشف يُستخدم للطباعة الدفعية.
  Future<Uint8List> generateAllPayslips({
    required Map<String, dynamic> run,
    required List<Map<String, dynamic>> items,
    Map<String, String> company = const {},
  }) async {
    final fonts = await PdfTemplateKit.ensureFonts();
    if (items.length == 1) {
      return generatePayslip(run: run, item: items.first, company: company);
    }
    final pdf = pw.Document();
    final regular = fonts.regular;
    final bold = fonts.bold;
    final currency = (company['currency'] ?? 'USD').toString();
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        textDirection: pw.TextDirection.rtl,
        theme: fonts.theme,
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Text('كشف رواتب — ${run['payrun_number'] ?? ''}',
                style: pw.TextStyle(font: bold, fontSize: 15)),
            pw.SizedBox(height: 8),
            pw.TableHelper.fromTextArray(
              headers: const [
                'الرقم الوظيفي',
                'الموظف',
                'الأساسي',
                'البدلات',
                'المكافآت',
                'السلف',
                'خصومات',
                'الصافي',
              ],
              data: items
                  .map((i) => [
                        (i['employee_code'] ?? '—').toString(),
                        (i['employee_name'] ?? '—').toString(),
                        formatMoney(i['basic_salary'] ?? 0),
                        formatMoney(i['allowances_amount'] ?? 0),
                        formatMoney(i['bonus_amount'] ?? 0),
                        formatMoney(i['advances_deducted'] ?? 0),
                        formatMoney(i['other_deductions'] ?? 0),
                        formatMoney(i['net_pay'] ?? 0),
                      ])
                  .toList(),
              headerStyle:
                  pw.TextStyle(font: bold, fontSize: 9, color: PdfColors.white),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColor.fromInt(0xFF164B6E)),
              cellStyle: pw.TextStyle(font: regular, fontSize: 8.5),
              cellAlignments: {
                0: pw.Alignment.centerRight,
                1: pw.Alignment.centerRight,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.centerLeft,
                4: pw.Alignment.centerLeft,
                5: pw.Alignment.centerLeft,
                6: pw.Alignment.centerLeft,
                7: pw.Alignment.centerLeft,
              },
            ),
            pw.SizedBox(height: 10),
            pw.Text(
              'إجمالي الصافي: ${formatMoneyCurrency(run['total_net'] ?? 0, currency: currency)}',
              style: pw.TextStyle(font: bold, fontSize: 11),
            ),
          ],
        ),
      ),
    );
    return pdf.save();
  }
}
