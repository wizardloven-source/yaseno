// lib/services/pdf_journal_entry_service.dart
// توليد PDF لسند القيد المحاسبي (بنود + إجماليات + حالة الترحيل).
//
// الغرض: تفاصيل القيد كانت للقراءة على الشاشة فقط، فلا يستطيع المحاسب
// طباعة السند أو حفظه PDF. الخدمة هنا تبني المستند من بيانات القيد
// المحمَّلة أصلاً في الشاشة (بلا أي طلب شبكة إضافي)، ثم تُسلِّمه إلى
// `PrintDispatch` الذي يحترم الطابعة المفضّلة المحفوظة في الإعدادات.
//
// لماذا لا نستخدم `Printing.layoutPdf` مباشرة؟ لأن مسار الطباعة موحَّد في
// `print_dispatch.dart`؛ أي استدعاء مباشر يتجاهل إعداد «الطابعة الافتراضية».
//
// الخطوط: الأصول المتاحة هي Cairo فقط (Regular/Bold/SemiBold).

import 'package:decimal/decimal.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../utils/money_utils.dart';

/// خدمة توليد PDF لسند قيد اليومية.
class PdfJournalEntryService {
  PdfJournalEntryService._();

  /// بناء مستند القيد وإرجاع بايتات PDF جاهزة للطباعة.
  ///
  /// [entry] هو الكائن الخام القادم من `GET /api/journal-entries/{id}`.
  static Future<List<int>> buildJournalEntryPdf({
    required Map<String, dynamic> entry,
    required String currencySymbol,
  }) async {
    final fontData = await rootBundle
        .load('assets/fonts/Cairo-Regular.ttf')
        .catchError((_) => rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
    final ttf = pw.Font.ttf(fontData.buffer.asByteData());
    final boldData = await rootBundle
        .load('assets/fonts/Cairo-Bold.ttf')
        .catchError((_) => fontData);
    final ttfBold = pw.Font.ttf(boldData.buffer.asByteData());

    final titleStyle = pw.TextStyle(
      font: ttfBold,
      fontSize: 16,
      fontWeight: pw.FontWeight.bold,
    );
    final headerStyle = pw.TextStyle(
      font: ttfBold,
      fontSize: 10,
      fontWeight: pw.FontWeight.bold,
    );
    final cellStyle = pw.TextStyle(font: ttf, fontSize: 9);

    final lines = (entry['lines'] as List? ?? const []);
    final debit = parseMoney(entry['total_debit']) ?? Decimal.zero;
    final credit = parseMoney(entry['total_credit']) ?? Decimal.zero;
    final difference = debit - credit;

    final rows = <List<String>>[
      for (final raw in lines)
        _lineRow(raw, currencySymbol),
    ];

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        textDirection: pw.TextDirection.rtl,
        margin: const pw.EdgeInsets.all(24),
        build: (ctx) => [
          pw.Center(
            child: pw.Text('سند قيد محاسبي', style: titleStyle),
          ),
          pw.SizedBox(height: 6),
          pw.Center(
            child: pw.Text(
              'رقم القيد: ${entry['number'] ?? ''}   •   '
              'التاريخ: ${entry['date'] ?? ''}   •   '
              'الحالة: ${entry['is_posted'] == true ? 'مُرحّل' : 'مسودة'}',
              style: cellStyle,
            ),
          ),
          if (('${entry['description'] ?? ''}').trim().isNotEmpty)
            pw.Center(
              child: pw.Text(
                'الوصف: ${entry['description']}',
                style: cellStyle,
              ),
            ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            headerStyle: headerStyle,
            cellStyle: cellStyle,
            headerHeight: 24,
            cellHeight: 22,
            cellAlignments: {
              0: pw.Alignment.centerRight,
              1: pw.Alignment.center,
              2: pw.Alignment.center,
              3: pw.Alignment.center,
              4: pw.Alignment.centerRight,
            },
            headers: const ['الحساب', 'الوصف', 'مدين', 'دائن', 'العملة'],
            data: rows,
          ),
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'إجمالي المدين: ${formatMoneyCurrency(debit, currency: currencySymbol)}',
                style: headerStyle,
              ),
              pw.Text(
                'إجمالي الدائن: ${formatMoneyCurrency(credit, currency: currencySymbol)}',
                style: headerStyle,
              ),
              pw.Text(
                'الفرق: ${formatMoneyCurrency(difference, currency: currencySymbol)}',
                style: headerStyle,
              ),
            ],
          ),
        ],
      ),
    );

    return doc.save();
  }

  /// تحويل سطر واحد من القيد إلى صف جدول نصي.
  static List<String> _lineRow(Object? raw, String currencySymbol) {
    final line = raw is Map ? raw : const <String, dynamic>{};
    final code = '${line['account_code'] ?? ''}';
    final name = '${line['account_name'] ?? ''}';
    final debit = parseMoney(line['debit']) ?? Decimal.zero;
    final credit = parseMoney(line['credit']) ?? Decimal.zero;
    return <String>[
      name.isEmpty ? code : '$code - $name',
      '${line['description'] ?? ''}',
      debit > Decimal.zero
          ? formatMoneyCurrency(debit, currency: currencySymbol)
          : '-',
      credit > Decimal.zero
          ? formatMoneyCurrency(credit, currency: currencySymbol)
          : '-',
      '${line['currency'] ?? ''}',
    ];
  }
}
