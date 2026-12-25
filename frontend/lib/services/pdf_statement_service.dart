import 'package:decimal/decimal.dart';
import 'package:pdf/widgets.dart' as pw;

import '../utils/money_utils.dart';
import 'pdf_template_kit.dart';

/// مستند كشف حساب (عميل أو مورد) بصيغة PDF.
///
/// قبل هذا الملف لم يكن لكشوف الحساب أي مخرج مطبوع: شاشتا
/// `customer_statement_screen` و`supplier_statement_screen` كانتا تعرضان
/// الجدول وتصدّران Excel فقط، فكان على المحاسب إعادة كتابة الكشف يدوياً
/// لتسليمه للطرف الآخر. الخدمة تبني المستند من نفس حمولة الـAPI بلا أي
/// حساب مالي إضافي: كل مبلغ ورصيد يمر كما وصل من الخادم.
///
/// المقاسات المدعومة: A4 (افتراضي) و80mm لبكرة الطابعة الحرارية.
class PdfStatementService {
  PdfStatementService._internal();
  static final PdfStatementService instance = PdfStatementService._internal();

  /// أعمدة الكشف — تُستخدم في المستندين والمقاسين.
  static const List<String> _headers = <String>[
    'التاريخ',
    'البيان',
    'مدين',
    'دائن',
    'الرصيد',
  ];

  /// بناء كشف الحساب وإرجاع البايتات جاهزة للطباعة أو الحفظ.
  ///
  /// [items] هي `data['items']` كما يعيدها الخادم: كل عنصر يحمل
  /// `date` و`description` و`debit` و`credit` و`balance`، ونوعه في `type`
  /// (`opening` للرصيد الافتتاحي، وغيره حركات عادية).
  ///
  /// [isCustomer] يحدد المصطلحات فقط («عميل»/«مورد»، «مدين»/«دائن» في
  /// ترويسة الرصيد) ولا يغيّر أي رقم.
  Future<List<int>> generateStatementBytes({
    required String partyName,
    required List<Map<String, dynamic>> items,
    required DateTime fromDate,
    required DateTime toDate,
    Map<String, dynamic>? companyInfo,
    Map<String, dynamic>? settings,
    bool isCustomer = true,
    String currency = '',
    String? partyCode,
    String? partyPhone,
    String? partyAddress,
    PdfKitOptions? optionsOverride,
  }) async {
    final fonts = await PdfTemplateKit.ensureFonts();
    final company = PdfCompany.fromSettings(companyInfo);
    final options =
        optionsOverride ?? PdfKitOptions.fromSettings(settings ?? companyInfo);
    final logo = await PdfTemplateKit.loadLogo(company.logoRef);
    final currencyCode = _resolveCurrency(currency, settings, companyInfo);

    final opening = _openingBalance(items);
    final totals = _totals(items);
    final closing = items.isEmpty
        ? Decimal.zero
        : _money(items.last['balance']) ?? totals.balance;

    final partyKind = isCustomer ? 'عميل' : 'مورد';
    final partyLine = <String>[
      if ((partyCode ?? '').trim().isNotEmpty) 'الرمز: ${partyCode!.trim()}',
      if ((partyPhone ?? '').trim().isNotEmpty) 'الهاتف: ${partyPhone!.trim()}',
      if ((partyAddress ?? '').trim().isNotEmpty) 'العنوان: ${partyAddress!.trim()}',
    ];

    final title = 'كشف حساب $partyKind';
    final meta = <String>[
      'الفترة: ${_date(fromDate)} — ${_date(toDate)}',
      if (partyLine.isNotEmpty) partyLine.join('  •  '),
    ];

    final pdf = pw.Document();

    if (options.isRoll) {
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfTemplateKit.formatFor('80mm'),
          textDirection: pw.TextDirection.rtl,
          theme: fonts.theme,
          build: (context) => <pw.Widget>[
            PdfTemplateKit.header(
              fonts: fonts,
              company: company,
              options: options,
              logo: logo,
              compact: true,
              title: title,
              meta: meta,
            ),
            pw.SizedBox(height: 8),
            pw.Divider(thickness: 0.6),
            ..._rollItems(
              fonts: fonts,
              items: items,
              currency: currencyCode,
              fromDate: fromDate,
            ),
            pw.Divider(thickness: 0.6),
            _rollSummary(
              fonts: fonts,
              opening: opening,
              totals: totals,
              closing: closing,
              currency: currencyCode,
            ),
            pw.SizedBox(height: 10),
            PdfTemplateKit.footer(fonts: fonts, options: options),
          ],
        ),
      );
      return pdf.save();
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfTemplateKit.formatFor(options.paperSize),
        textDirection: pw.TextDirection.rtl,
        theme: fonts.theme,
        footer: (context) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 6),
          child: PdfTemplateKit.pageNumber(fonts: fonts, context: context),
        ),
        build: (context) => <pw.Widget>[
          PdfTemplateKit.header(
            fonts: fonts,
            company: company,
            options: options,
            logo: logo,
            title: title,
            meta: meta,
          ),
          pw.SizedBox(height: 12),
          _partyCard(
            fonts: fonts,
            partyName: partyName,
            partyKind: partyKind,
            lines: partyLine,
            closing: closing,
            currency: currencyCode,
            isCustomer: isCustomer,
          ),
          pw.SizedBox(height: 12),
          _itemsTable(
            fonts: fonts,
            items: items,
            currency: currencyCode,
            fromDate: fromDate,
          ),
          pw.SizedBox(height: 12),
          _summaryTable(
            fonts: fonts,
            opening: opening,
            totals: totals,
            closing: closing,
            currency: currencyCode,
          ),
          pw.SizedBox(height: 18),
          PdfTemplateKit.footer(fonts: fonts, options: options),
        ],
      ),
    );

    return pdf.save();
  }

  /// إغلاق مريح للشاشات: يطبع مباشرة عبر حوار النظام.
  static const String documentTitle = 'كشف حساب';

  // ───────────────────────────── البناء ─────────────────────────────

  pw.Widget _partyCard({
    required PdfKitFonts fonts,
    required String partyName,
    required String partyKind,
    required List<String> lines,
    required Decimal closing,
    required String currency,
    required bool isCustomer,
  }) {
    final balanceTone = isCustomer
        ? (closing >= Decimal.zero ? 'مدين (مستحق لنا)' : 'دائن (له عندنا)')
        : (closing >= Decimal.zero ? 'دائن (مستحق علينا)' : 'مدين (له عندنا)');
    return pw.Container(
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfTemplateKit.lineColor, width: 0.6),
        borderRadius: pw.BorderRadius.circular(4),
      ),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: <pw.Widget>[
          pw.Expanded(
            flex: 3,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: <pw.Widget>[
                pw.Text(
                  '$partyKind: $partyName',
                  style: pw.TextStyle(font: fonts.bold, fontSize: 11),
                ),
                if (lines.isNotEmpty) ...<pw.Widget>[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    lines.join('   •   '),
                    style: pw.TextStyle(
                      font: fonts.regular,
                      fontSize: 8,
                      color: PdfTemplateKit.mutedColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
          pw.Expanded(
            flex: 2,
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: <pw.Widget>[
                pw.Text(
                  'الرصيد الختامي',
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 8,
                    color: PdfTemplateKit.mutedColor,
                  ),
                ),
                pw.SizedBox(height: 2),
                pw.Text(
                  _amount(closing, currency),
                  style: pw.TextStyle(
                    font: fonts.bold,
                    fontSize: 13,
                    color: closing < Decimal.zero
                        ? PdfTemplateKit.negativeColor
                        : PdfTemplateKit.positiveColor,
                  ),
                ),
                pw.Text(
                  balanceTone,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 7.5,
                    color: PdfTemplateKit.mutedColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget _itemsTable({
    required PdfKitFonts fonts,
    required List<Map<String, dynamic>> items,
    required String currency,
    required DateTime fromDate,
  }) {
    final rows = <List<String>>[
      for (final item in items)
        <String>[
          _cellDate(item['date']),
          _description(item, fromDate),
          _plain(item['debit']),
          _plain(item['credit']),
          _plain(item['balance']),
        ],
    ];

    if (rows.isEmpty) {
      return pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 14),
        alignment: pw.Alignment.center,
        child: pw.Text(
          'لا توجد حركات في هذه الفترة',
          style: pw.TextStyle(
            font: fonts.regular,
            fontSize: 10,
            color: PdfTemplateKit.mutedColor,
          ),
        ),
      );
    }

    return pw.TableHelper.fromTextArray(
      headers: _headers,
      data: rows,
      border: pw.TableBorder.all(
        color: PdfTemplateKit.lineColor,
        width: 0.5,
      ),
      headerDecoration: const pw.BoxDecoration(color: PdfTemplateKit.headFill),
      headerStyle: pw.TextStyle(font: fonts.bold, fontSize: 8.5),
      cellStyle: pw.TextStyle(font: fonts.regular, fontSize: 8.5),
      headerAlignment: pw.Alignment.center,
      cellAlignments: <int, pw.Alignment>{
        0: pw.Alignment.centerRight,
        1: pw.Alignment.centerRight,
        2: pw.Alignment.centerLeft,
        3: pw.Alignment.centerLeft,
        4: pw.Alignment.centerLeft,
      },
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      oddRowDecoration: const pw.BoxDecoration(
        color: PdfTemplateKit.oddFill,
      ),
    );
  }

  pw.Widget _summaryTable({
    required PdfKitFonts fonts,
    required Decimal opening,
    required _Totals totals,
    required Decimal closing,
    required String currency,
  }) {
    final rows = <List<String>>[
      <String>['الرصيد الافتتاحي', _amount(opening, currency)],
      <String>['إجمالي المدين', _amount(totals.debit, currency)],
      <String>['إجمالي الدائن', _amount(totals.credit, currency)],
      <String>['عدد الحركات', '${totals.count}'],
      <String>['الرصيد الختامي', _amount(closing, currency)],
    ];

    return pw.Align(
      alignment: pw.Alignment.centerLeft,
      child: pw.SizedBox(
        width: 260,
        child: pw.Table(
          border: pw.TableBorder.all(
            color: PdfTemplateKit.lineColor,
            width: 0.5,
          ),
          columnWidths: const <int, pw.TableColumnWidth>{
            0: pw.FlexColumnWidth(3),
            1: pw.FlexColumnWidth(2),
          },
          children: <pw.TableRow>[
            for (var i = 0; i < rows.length; i++)
              pw.TableRow(
                decoration: i == rows.length - 1
                    ? const pw.BoxDecoration(color: PdfTemplateKit.headFill)
                    : null,
                children: <pw.Widget>[
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 4,
                    ),
                    child: pw.Text(
                      rows[i][0],
                      style: pw.TextStyle(
                        font: i == rows.length - 1 ? fonts.bold : fonts.regular,
                        fontSize: 9,
                      ),
                    ),
                  ),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 4,
                    ),
                    child: pw.Text(
                      rows[i][1],
                      textAlign: pw.TextAlign.left,
                      style: pw.TextStyle(
                        font: i == rows.length - 1 ? fonts.bold : fonts.regular,
                        fontSize: 9,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  List<pw.Widget> _rollItems({
    required PdfKitFonts fonts,
    required List<Map<String, dynamic>> items,
    required String currency,
    required DateTime fromDate,
  }) {
    if (items.isEmpty) {
      return <pw.Widget>[
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 8),
          child: pw.Text(
            'لا توجد حركات',
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(font: fonts.regular, fontSize: 9),
          ),
        ),
      ];
    }
    return <pw.Widget>[
      for (final item in items)
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 3),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: <pw.Widget>[
              pw.Text(
                _description(item, fromDate),
                style: pw.TextStyle(font: fonts.regular, fontSize: 8.5),
              ),
              pw.SizedBox(height: 1),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: <pw.Widget>[
                  pw.Text(
                    _cellDate(item['date']),
                    style: pw.TextStyle(
                      font: fonts.regular,
                      fontSize: 7.5,
                      color: PdfTemplateKit.mutedColor,
                    ),
                  ),
                  pw.Text(
                    '${_signed(item['debit'], item['credit'])}  '
                    '|  ${_signed(item['balance'], null)}',
                    style: pw.TextStyle(font: fonts.bold, fontSize: 8),
                  ),
                ],
              ),
            ],
          ),
        ),
    ];
  }

  pw.Widget _rollSummary({
    required PdfKitFonts fonts,
    required Decimal opening,
    required _Totals totals,
    required Decimal closing,
    required String currency,
  }) {
    pw.Widget line(String label, String value, {bool strong = false}) {
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: <pw.Widget>[
            pw.Text(
              label,
              style: pw.TextStyle(
                font: strong ? fonts.bold : fonts.regular,
                fontSize: strong ? 9 : 8,
              ),
            ),
            pw.Text(
              value,
              style: pw.TextStyle(
                font: strong ? fonts.bold : fonts.regular,
                fontSize: strong ? 9 : 8,
              ),
            ),
          ],
        ),
      );
    }

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: <pw.Widget>[
        line('افتتاحي', _amount(opening, currency)),
        line('مدين', _amount(totals.debit, currency)),
        line('دائن', _amount(totals.credit, currency)),
        pw.Divider(thickness: 0.4),
        line('ختامي', _amount(closing, currency), strong: true),
      ],
    );
  }

  // ───────────────────────────── الحساب ─────────────────────────────

  /// الرصيد الافتتاحي: أول عنصر من نوع `opening` إن وجد، وإلا صفر.
  ///
  /// الخادم يضيف هذا العنصر فقط عند تمرير `from_date`، ويمثّل مجموع كل ما
  /// سبق الفترة. لا نعيد حسابه من الحركات لأن الكشف قد يبدأ مقطوعاً.
  static Decimal _openingBalance(List<Map<String, dynamic>> items) {
    for (final item in items) {
      if ('${item['type'] ?? ''}'.toLowerCase() == 'opening') {
        return _money(item['balance']) ??
            _money(item['debit']) ??
            Decimal.zero;
      }
    }
    return Decimal.zero;
  }

  /// إجماليات المدين/الدائن مع تجاهل سطر الرصيد الافتتاحي (قيمه صفرية).
  static _Totals _totals(List<Map<String, dynamic>> items) {
    var debit = Decimal.zero;
    var credit = Decimal.zero;
    var count = 0;
    for (final item in items) {
      if ('${item['type'] ?? ''}'.toLowerCase() == 'opening') continue;
      debit += _money(item['debit']) ?? Decimal.zero;
      credit += _money(item['credit']) ?? Decimal.zero;
      count++;
    }
    return _Totals(debit: debit, credit: credit, count: count);
  }

  static Decimal? _money(dynamic value) {
    if (value == null) return null;
    if (value is Decimal) return value;
    return parseMoney(value);
  }

  static String _resolveCurrency(
    String explicit,
    Map<String, dynamic>? settings,
    Map<String, dynamic>? companyInfo,
  ) {
    if (explicit.trim().isNotEmpty) return explicit.trim();
    for (final source in <Map<String, dynamic>?>[settings, companyInfo]) {
      if (source == null) continue;
      final data = source['data'];
      final flat = <String, dynamic>{
        if (data is Map) ...Map<String, dynamic>.from(data),
        ...source,
      };
      for (final key in <String>['currency_code', 'currency', 'base_currency']) {
        final value = '${flat[key] ?? ''}'.trim();
        if (value.isNotEmpty) return value;
      }
    }
    return '';
  }

  static String _description(Map<String, dynamic> item, DateTime? fromDate) {
    final text = '${item['description'] ?? ''}'.trim();
    if (text.isNotEmpty) return text;
    final ref = '${item['reference'] ?? ''}'.trim();
    if (ref.isNotEmpty) return ref;
    // صف الرصيد الافتتاحي بلا وصف: نؤرّخه ببداية الفترة كي لا يظهر
    // كحركة مجهولة في الكشف.
    if (item['type'] == 'opening' && fromDate != null) {
      return 'رصيد افتتاحي حتى ${_date(fromDate)}';
    }
    return 'حركة';
  }

  static String _cellDate(dynamic value) => _date(_parse(value));

  static DateTime _parse(dynamic value) {
    if (value is DateTime) return value;
    return DateTime.tryParse('${value ?? ''}'.trim()) ?? DateTime.now();
  }

  static String _date(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y/$m/$d';
  }

  static String _plain(dynamic value) {
    final amount = _money(value);
    if (amount == null || amount == Decimal.zero) return '—';
    return _format(amount);
  }

  static String _amount(Decimal value, String currency) =>
      '${_format(value)}${currency.isEmpty ? '' : ' $currency'}';

  static String _format(Decimal value) {
    try {
      return formatMoney(value, decimals: 2);
    } catch (_) {
      return value.toString();
    }
  }

  /// دمج مدين/دائن في رقم واحد موقّع للبكرة الضيقة.
  static String _signed(dynamic a, dynamic b) {
    final debit = _money(a) ?? Decimal.zero;
    final credit = _money(b) ?? Decimal.zero;
    if (b == null) return _format(debit);
    if (debit != Decimal.zero) return '+${_format(debit)}';
    if (credit != Decimal.zero) return '-${_format(credit)}';
    return '0.00';
  }
}

/// إجماليات الكشف.
class _Totals {
  const _Totals({
    required this.debit,
    required this.credit,
    required this.count,
  });

  final Decimal debit;
  final Decimal credit;
  final int count;

  Decimal get balance => debit - credit;
}
