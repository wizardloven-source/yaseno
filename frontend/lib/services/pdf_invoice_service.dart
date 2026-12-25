import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'print_dispatch.dart';
import 'package:intl/intl.dart';
import 'package:decimal/decimal.dart';
import '../models/invoicing/invoice_model.dart';
import 'pdf_template_kit.dart';
import '../utils/money_utils.dart';
import '../utils/error_logger.dart';

/// خيارات الطباعة — تُبنى من إعدادات «الطباعة والقوالب والتسميات».
class InvoicePrintOptions {
  const InvoicePrintOptions({
    this.paperSize = 'A4',
    this.showLogo = true,
    this.showTaxNumber = true,
    this.showBarcode = false,
    this.showSignature = false,
    this.footerText = '',
    this.copies = 1,
    this.termCustomer = 'العميل',
    this.termSupplier = 'المورد',
    this.termInvoice = 'فاتورة',
    this.termItem = 'صنف',
    this.logoPath = '',
  });

  final String paperSize;
  final bool showLogo;
  final bool showTaxNumber;
  final bool showBarcode;
  final bool showSignature;
  final String footerText;
  final int copies;
  final String termCustomer;
  final String termSupplier;
  final String termInvoice;
  final String termItem;
  final String logoPath;

  bool get isRoll => paperSize.trim().toLowerCase() == '80mm';
  double get scale => isRoll ? 0.62 : 1.0;
  int get safeCopies => copies < 1 ? 1 : (copies > 5 ? 5 : copies);

  static bool _flag(dynamic value, {bool fallback = false}) {
    if (value == null) return fallback;
    if (value is bool) return value;
    final text = value.toString().trim().toLowerCase();
    if (text.isEmpty) return fallback;
    return text == 'true' || text == '1' || text == 'yes' || text == 'on';
  }

  static String _text(dynamic value, String fallback) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  /// بناء الخيارات من استجابة `GET /api/settings` (مفاتيح `advanced`).
  factory InvoicePrintOptions.fromSettings(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return const InvoicePrintOptions();
    final advanced = raw['advanced'];
    final src = advanced is Map
        ? <String, dynamic>{...Map<String, dynamic>.from(advanced), ...raw}
        : raw;
    return InvoicePrintOptions(
      paperSize: _text(src['print_paper_size'], 'A4'),
      showLogo: _flag(src['print_show_logo'], fallback: true),
      showTaxNumber: _flag(src['print_show_tax_number'], fallback: true),
      showBarcode: _flag(src['print_show_barcode']),
      showSignature: _flag(src['print_show_signature']),
      footerText: (src['print_footer_text'] ?? '').toString(),
      copies: int.tryParse('${src['print_copies'] ?? 1}') ?? 1,
      termCustomer: _text(src['term_customer'], 'العميل'),
      termSupplier: _text(src['term_supplier'], 'المورد'),
      termInvoice: _text(src['term_invoice'], 'فاتورة'),
      termItem: _text(src['term_item'], 'صنف'),
      logoPath: _text(raw['company_logo'], ''),
    );
  }
}

/// خدمة توليد وطباعة فواتير PDF باللغة العربية (RTL)
class PdfInvoiceService {
  PdfInvoiceService._internal();
  static PdfInvoiceService get instance => PdfInvoiceService._internal();

  // ── الخطوط العربية (Cairo) — تُحمَّل مرة واحدة من الحزمة الموحّدة ────
  static pw.Font? _fontRegular;
  static pw.Font? _fontBold;

  static Future<void> _ensureFonts() async {
    if (_fontRegular != null) return;
    final fonts = await PdfTemplateKit.ensureFonts();
    _fontRegular = fonts.regular;
    _fontBold = fonts.bold;
  }

  /// سمة الطباعة العربية الموحّدة (RTL + خط Cairo)
  static pw.ThemeData get _theme => pw.ThemeData.withFont(
        base: _fontRegular,
        bold: _fontBold,
      );

  /// صورة الشعار — تُقرأ من المسار المحلي المحفوظ في الإعدادات.
  ///
  /// القيمة المحفوظة قد تكون معرّفاً محكومًا (`logo_ab12cd34.png`) أو مساراً
  /// مطلقاً قديماً؛ `PdfTemplateKit.loadLogo` يعالج الحالتين ويخزّن مؤقتاً.
  static Future<pw.ImageProvider?> _loadLogo(String path) =>
      PdfTemplateKit.loadLogo(path);

  /// مقاس الصفحة وفق الإعدادات (A4 افتراضياً، أو 80mm للإيصالات).
  /// يجب أن يكون الارتفاع منتهياً لأن `pw.MultiPage` يرفض القيم اللانهائية،
  /// لذلك نستخدم طول بكرة سخي (297mm) ويتولّى MultiPage الترقيم تلقائياً.
  static PdfPageFormat _pageFormat(InvoicePrintOptions options) =>
      PdfTemplateKit.formatFor(options.isRoll ? '80mm' : 'A4');

  /// تنسيق التاريخ — التنسيق الرقمي لا يعتمد على بيانات اللغة،
  /// مع احتياطي يدوي حتى لا ترمي الطباعة استثناءً إن لم تُهيّأ لغة intl.
  static String _formatDate(DateTime date) {
    try {
      return DateFormat('yyyy-MM-dd').format(date);
    } catch (_) {
      final y = date.year.toString().padLeft(4, '0');
      final m = date.month.toString().padLeft(2, '0');
      final d = date.day.toString().padLeft(2, '0');
      return '$y-$m-$d';
    }
  }

  /// تنسيق المبلغ
  static String _formatMoney(dynamic amount, {String currency = 'USD'}) {
    try {
      final d = amount is Decimal ? amount : Decimal.tryParse(amount.toString()) ?? Decimal.zero;
      return formatMoneyCurrency(d, currency: currency);
    } catch (_) {
      return '0.00 $currency';
    }
  }

  /// توليد فاتورة PDF وتقديمها كمجموعة بايت
  Future<Uint8List> generateInvoicePdfBytes(
    InvoiceModel invoice, {
    Map<String, dynamic>? companyInfo,
    InvoicePrintOptions options = const InvoicePrintOptions(),
  }) async {
    await _ensureFonts();
    final logo = options.showLogo ? await _loadLogo(options.logoPath) : null;
    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: _pageFormat(options),
        textDirection: pw.TextDirection.rtl,
        theme: _theme,
        build: (context) {
          return [
            // ترويسة الفاتورة مع بيانات الشركة
            _buildHeader(invoice, companyInfo ?? {}, options, logo),

            pw.SizedBox(height: 16),

            // معلومات الفاتورة والعميل
            _buildInfoSection(invoice, options),

            pw.SizedBox(height: 16),

            // جدول البنود
            _buildItemsTable(invoice, options),

            pw.SizedBox(height: 16),

            // الإجماليات
            _buildTotalsSection(invoice),

            pw.SizedBox(height: 20),

            // ملاحظات وشروط
            _buildNotesSection(invoice),

            if (options.showSignature) ...<pw.Widget>[
              pw.SizedBox(height: 26),
              _buildSignatureBlock(invoice, options),
            ],

            pw.SizedBox(height: 26),

            // شعار/باركود/تذييل
            _buildFooter(options, invoice),
          ];
        },
      ),
    );

    return pdf.save();
  }

  /// كتلة التوقيع (اختيارية)
  pw.Widget _buildSignatureBlock(
    InvoiceModel invoice,
    InvoicePrintOptions options,
  ) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.SizedBox(height: 24),
            pw.Container(
              width: 120,
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  top: pw.BorderSide(color: PdfColors.grey500, width: 0.6),
                ),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              'توقيع ${options.termCustomer}',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          ],
        ),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.SizedBox(height: 24),
            pw.Container(
              width: 120,
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  top: pw.BorderSide(color: PdfColors.grey500, width: 0.6),
                ),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              'توقيع المستلم',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          ],
        ),
      ],
    );
  }

  /// ترويسة الفاتورة
  pw.Widget _buildHeader(
    InvoiceModel invoice,
    Map<String, dynamic> company,
    InvoicePrintOptions options,
    pw.ImageProvider? logo,
  ) {
    // الإيصال الحراري (80mm) أضيق من أن يحتمل عمودين — نكدّس المعلومات.
    if (options.isRoll) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          if (logo != null) ...<pw.Widget>[
            pw.SizedBox(
              height: 34,
              child: pw.Image(logo, fit: pw.BoxFit.contain),
            ),
            pw.SizedBox(height: 4),
          ],
          pw.Text(
            company['name'] ?? 'YAseen ERP',
            style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
            textAlign: pw.TextAlign.center,
          ),
          if ('${company['address'] ?? ''}'.trim().isNotEmpty)
            pw.Text(
              '${company['address']}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              textAlign: pw.TextAlign.center,
            ),
          if ('${company['phone'] ?? ''}'.trim().isNotEmpty)
            pw.Text(
              '${company['phone']}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              textAlign: pw.TextAlign.center,
            ),
          if (options.showTaxNumber)
            pw.Text(
              'الرقم الضريبي: ${company['tax_number'] ?? 'غير محدد'}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              textAlign: pw.TextAlign.center,
            ),
          pw.SizedBox(height: 4),
          pw.Text(
            options.termInvoice,
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
            textAlign: pw.TextAlign.center,
          ),
          pw.Text(
            'رقم ${options.termInvoice}: ${invoice.number ?? 'غير محدد'}',
            style: const pw.TextStyle(fontSize: 9),
            textAlign: pw.TextAlign.center,
          ),
          pw.Text(
            'التاريخ: ${_formatDate(invoice.date)}',
            style: const pw.TextStyle(fontSize: 9),
            textAlign: pw.TextAlign.center,
          ),
          pw.Text(
            'الحالة: ${_statusText(invoice.status)}',
            style: const pw.TextStyle(fontSize: 9),
            textAlign: pw.TextAlign.center,
          ),
        ],
      );
    }

    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (logo != null) ...<pw.Widget>[
              pw.SizedBox(
                height: 46,
                child: pw.Image(logo, fit: pw.BoxFit.contain),
              ),
              pw.SizedBox(height: 6),
            ],
            pw.Text(
              company['name'] ?? 'YAseen ERP',
              style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              company['address'] ?? '',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
            ),
            pw.Text(
              '${company['phone'] ?? ''}  ${company['email'] ?? ''}',
              style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
            ),
            if (options.showTaxNumber)
              pw.Text(
                'الرقم الضريبي: ${company['tax_number'] ?? 'غير محدد'}',
                style:
                    const pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
              ),
          ],
        ),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              options.termInvoice,
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
            pw.Text(
              'رقم ${options.termInvoice}: ${invoice.number ?? 'غير محدد'}',
              style: const pw.TextStyle(fontSize: 12),
            ),
            pw.Text(
              'التاريخ: ${_formatDate(invoice.date)}',
              style: const pw.TextStyle(fontSize: 12),
            ),
            pw.Text(
              'الحالة: ${_statusText(invoice.status)}',
              style: const pw.TextStyle(fontSize: 10),
            ),
          ],
        ),
      ],
    );
  }

  /// قسم معلومات الفاتورة والعميل
  pw.Widget _buildInfoSection(
    InvoiceModel invoice,
    InvoicePrintOptions options,
  ) {
    if (options.isRoll) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Text(
            '${options.termCustomer}: ${invoice.customerName.isEmpty ? 'غير محدد' : invoice.customerName}',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
            textAlign: pw.TextAlign.center,
          ),
          pw.Text(
            'نوع الدفع: ${invoice.paymentType}  |  العملة: ${invoice.currency}',
            style: const pw.TextStyle(fontSize: 8),
            textAlign: pw.TextAlign.center,
          ),
        ],
      );
    }
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              '${options.termCustomer}:',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
            ),
            pw.Text(invoice.customerName.isEmpty
                ? 'غير محدد'
                : invoice.customerName),
            pw.Text('الموقع: ${invoice.siteName ?? 'غير محدد'}'),
          ],
        ),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              'نوع الدفع: ${invoice.paymentType}',
              style: const pw.TextStyle(fontSize: 10),
            ),
            pw.Text(
              'العملة: ${invoice.currency}',
              style: const pw.TextStyle(fontSize: 10),
            ),
            pw.Text(
              'رقم المرجع: ${invoice.number ?? '–'}',
              style: const pw.TextStyle(fontSize: 10),
            ),
          ],
        ),
      ],
    );
  }

  /// جدول بنود الفاتورة
  pw.Widget _buildItemsTable(
    InvoiceModel invoice,
    InvoicePrintOptions options,
  ) {
    final items = invoice.lines;

    // الإيصال الحراري: ٣ أعمدة فقط لأن عرض البكرة ٧٢mm لا يحتمل ستة.
    if (options.isRoll) {
      return pw.TableHelper.fromTextArray(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.4),
        cellAlignment: pw.Alignment.centerRight,
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 7),
        cellStyle: const pw.TextStyle(fontSize: 7),
        headerHeight: 14,
        cellHeight: 16,
        cellAlignments: {
          0: pw.Alignment.centerRight,
          1: pw.Alignment.center,
          2: pw.Alignment.centerLeft,
        },
        columnWidths: {
          0: const pw.FlexColumnWidth(4),
          1: const pw.FlexColumnWidth(2),
          2: const pw.FlexColumnWidth(3),
        },
        data: <List<String>>[
          [options.termItem, 'كمية', 'إجمالي'],
          ...items.map((line) {
            return [
              line.productName.isEmpty ? '-' : line.productName,
              line.quantity.toString(),
              _formatMoney(line.total, currency: invoice.currency),
            ];
          }),
        ],
      );
    }

    return pw.TableHelper.fromTextArray(
      border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
      cellAlignment: pw.Alignment.centerRight,
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
      cellStyle: const pw.TextStyle(fontSize: 9),
      headerHeight: 25,
      cellHeight: 30,
      cellAlignments: {
        0: pw.Alignment.centerLeft,
        1: pw.Alignment.center,
        2: pw.Alignment.center,
        3: pw.Alignment.centerRight,
        4: pw.Alignment.centerRight,
        5: pw.Alignment.centerRight,
      },
      columnWidths: {
        0: const pw.FlexColumnWidth(3),
        1: const pw.FlexColumnWidth(1),
        2: const pw.FlexColumnWidth(1),
        3: const pw.FlexColumnWidth(1),
        4: const pw.FlexColumnWidth(1),
        5: const pw.FlexColumnWidth(1),
      },
      data: <List<String>>[
        [
          options.termItem,
          'الكمية',
          'الوحدة',
          'السعر',
          'الضريبة',
          'الإجمالي',
        ],
        ...items.map((line) {
          return [
            line.productName.isEmpty ? '-' : line.productName,
            line.quantity.toString(),
            '',
            _formatMoney(line.unitPrice, currency: invoice.currency),
            _formatMoney(line.taxAmount, currency: invoice.currency),
            _formatMoney(line.total, currency: invoice.currency),
          ];
        }),
      ],
    );
  }

  /// قسم الإجماليات
  pw.Widget _buildTotalsSection(InvoiceModel invoice) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey100,
        border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          _totalRow('المجموع الفرعي', _formatMoney(invoice.subtotal, currency: invoice.currency)),
          _totalRow('الضريبة المضافة', _formatMoney(invoice.taxAmount, currency: invoice.currency)),
          pw.Divider(),
          _totalRow(
            'الإجمالي النهائي',
            _formatMoney(invoice.total, currency: invoice.currency),
            isBold: true,
            fontSize: 12,
          ),
          _totalRow(
            'بالحروف: ${_amountToWords(invoice.total)}',
            '',
            fontSize: 10,
          ),
        ],
      ),
    );
  }

  pw.Widget _totalRow(String label, String value, {bool isBold = false, double fontSize = 10}) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          label,
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
      ],
    );
  }

  /// قسم الملاحظات
  pw.Widget _buildNotesSection(InvoiceModel invoice) {
    final notes = (invoice.notes?.isNotEmpty ?? false)
        ? invoice.notes!
        : 'لا توجد ملاحظات';
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: PdfColors.blue50,
        border: pw.Border.all(color: PdfColors.blue200, width: 0.5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'ملاحظات الفاتورة:',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
          ),
          pw.Text(notes, style: const pw.TextStyle(fontSize: 10)),
        ],
      ),
    );
  }

  /// تذييل الفاتورة
  pw.Widget _buildFooter(InvoicePrintOptions options, InvoiceModel invoice) {
    final custom = options.footerText.trim();
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(vertical: 10),
      decoration: const pw.BoxDecoration(
        border: pw.Border(top: pw.BorderSide(color: PdfColors.grey300, width: 0.5)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          if (options.showBarcode) ...<pw.Widget>[
            pw.BarcodeWidget(
              barcode: pw.Barcode.code128(),
              data: invoice.number ?? invoice.id,
              width: 160,
              height: 42,
              drawText: true,
              textStyle: pw.TextStyle(font: _fontRegular, fontSize: 8),
            ),
            pw.SizedBox(height: 8),
          ],
          if (custom.isNotEmpty) ...<pw.Widget>[
            pw.Text(
              custom,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey800,
              ),
            ),
            pw.SizedBox(height: 4),
          ],
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'شكراً لتعاملكم معنا',
                style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
              ),
              pw.Text(
                'مستند صادر إلكترونياً — YAseen ERP',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey500),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// تحويل المبلغ إلى حروف (بشكل مبسط)
  String _amountToWords(Decimal amount) {
    try {
      final intPart = amount.toBigInt().toInt();
      final decPart = ((amount - Decimal.fromInt(intPart)) * Decimal.fromInt(100))
          .toBigInt()
          .toInt();
      return '$intPart${decPart > 0 ? ' و $decPart هللة' : ''} فقط لا غير';
    } catch (_) {
      return 'مبلغ غير محدد';
    }
  }

  String _statusText(dynamic status) {
    final s = status?.toString() ?? '';
    switch (s) {
      case 'draft': return 'مسودة';
      case 'posted': return 'مرحلة';
      case 'cancelled': return 'ملغاة';
      case 'active': return 'نشطة';
      default: return s;
    }
  }

  /// حفظ PDF في الملفات وتعود بمسار الملف
  Future<String> saveInvoicePdf(
    InvoiceModel invoice, {
    Map<String, dynamic>? companyInfo,
    InvoicePrintOptions options = const InvoicePrintOptions(),
  }) async {
    try {
      final bytes = await generateInvoicePdfBytes(
        invoice,
        companyInfo: companyInfo,
        options: options,
      );
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory('${dir.path}/invoices');
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final fileName = 'invoice_${invoice.number ?? invoice.id}_${DateTime.now().millisecondsSinceEpoch}.pdf';
      final file = File('${folder.path}/$fileName');
      await file.writeAsBytes(bytes);
      return file.path;
    } catch (e, s) {
      ErrorLogger.log('PdfInvoiceService.saveInvoicePdf', e, s);
      rethrow;
    }
  }

  /// طباعة الفاتورة مباشرة (send to printer)
  Future<void> printInvoice(
    BuildContext context,
    InvoiceModel invoice, {
    Map<String, dynamic>? companyInfo,
    InvoicePrintOptions options = const InvoicePrintOptions(),
  }) async {
    try {
      final bytes = await generateInvoicePdfBytes(
        invoice,
        companyInfo: companyInfo,
        options: options,
      );
      // الطابعة الافتراضية المحفوظة في الإعدادات تُحترم إن كانت متاحة.
      await PrintDispatch.send(
        bytes: bytes,
        documentName: 'invoice-${invoice.number ?? invoice.id}',
        preferredPrinter: PrintDispatch.preferredFrom(companyInfo),
      );
    } catch (e, s) {
      ErrorLogger.log('PdfInvoiceService.printInvoice', e, s);
      rethrow;
    }
  }

  /// إيصال حراري (80mm) لفاتورة مبيعات.
  ///
  /// كان هذا المسار نسخة ثانية كاملة من مولّد الفاتورة (~100 سطر مكرّرة تفترق
  /// عن الأصل عند أول تعديل). صار غلافاً يفرض مقاس البكرة على المسار الموحّد،
  /// فترث الترويسة والتذييل والخطوط والتوقيع تلقائياً.
  Future<Uint8List> generateThermalReceiptBytes(
    InvoiceModel invoice, {
    Map<String, dynamic>? companyInfo,
    InvoicePrintOptions options = const InvoicePrintOptions(),
  }) {
    return generateInvoicePdfBytes(
      invoice,
      companyInfo: companyInfo,
      options: InvoicePrintOptions(
        paperSize: '80mm',
        showLogo: options.showLogo,
        showTaxNumber: options.showTaxNumber,
        showBarcode: options.showBarcode,
        showSignature: options.showSignature,
        footerText: options.footerText,
        copies: options.copies,
        logoPath: options.logoPath,
        termCustomer: options.termCustomer,
        termSupplier: options.termSupplier,
        termInvoice: options.termInvoice,
        termItem: options.termItem,
      ),
    );
  }
}

/// دالة مساعدة سهلة الاستخدام
Future<Uint8List> generateInvoicePdf(
  InvoiceModel invoice, {
  Map<String, dynamic>? companyInfo,
  InvoicePrintOptions options = const InvoicePrintOptions(),
}) async {
  return PdfInvoiceService.instance.generateInvoicePdfBytes(
    invoice,
    companyInfo: companyInfo,
    options: options,
  );
}

Future<String> saveInvoicePdf(
  InvoiceModel invoice, {
  Map<String, dynamic>? companyInfo,
  InvoicePrintOptions options = const InvoicePrintOptions(),
}) async {
  return PdfInvoiceService.instance.saveInvoicePdf(
    invoice,
    companyInfo: companyInfo,
    options: options,
  );
}
