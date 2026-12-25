// ============================================================================
// PdfTemplateKit — أساس موحّد لكل مستندات PDF في YAseen ERP
// ============================================================================
// سبب الوجود: كانت الخطوط العربية والشعار ومقاسات الصفحة والترويسة/التذييل
// مكرّرة في أربع خدمات (فاتورة، إيصال POS، كشف راتب، أمر شراء) — فكان إصلاح
// الخط في خدمة يترك الأخرى بخط لاتيني، والشعار موجوداً في الفاتورة فقط.
//
// هذا الملف يوحّد:
//   • تحميل خطوط Cairo (مرة واحدة لكل عملية تشغيل).
//   • قراءة الشعار من `company_logo` (معرّف محكوم أو مسار قديم).
//   • مقاس الصفحة من `print_paper_size` (A4 / A5 / 80mm).
//   • ترويسة المنشأة وتذييلها (بما فيه `print_footer_text` و`print_show_barcode`).
//
// لا يكتب هذا الملف على القرص إطلاقاً، ولا يلمس قاعدة البيانات.
// ============================================================================

import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'branding_store.dart';

/// هوية المنشأة كما تُطبع على المستندات.
class PdfCompany {
  final String name;
  final String nameEn;
  final String address;
  final String city;
  final String country;
  final String phone;
  final String phone2;
  final String email;
  final String website;
  final String taxNumber;
  final String commercialRegistration;

  /// القيمة الخام لـ `company_logo` (معرّف محكوم أو مسار قديم).
  final String logoRef;

  const PdfCompany({
    this.name = 'YAseen ERP',
    this.nameEn = '',
    this.address = '',
    this.city = '',
    this.country = '',
    this.phone = '',
    this.phone2 = '',
    this.email = '',
    this.website = '',
    this.taxNumber = '',
    this.commercialRegistration = '',
    this.logoRef = '',
  });

  /// يبني الهوية من استجابة `GET /api/settings` (يدعم الشكل المسطّح
  /// والشكل المتداخل تحت `data`).
  factory PdfCompany.fromSettings(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return const PdfCompany();
    final flat = <String, dynamic>{
      if (raw['data'] is Map) ...Map<String, dynamic>.from(raw['data'] as Map),
      ...raw,
    };
    String t(String key) => '${flat[key] ?? ''}'.trim();
    final name = t('company_name');
    return PdfCompany(
      name: name.isEmpty ? 'YAseen ERP' : name,
      nameEn: t('company_name_en'),
      address: t('company_address'),
      city: t('company_city'),
      country: t('company_country'),
      phone: t('company_phone'),
      phone2: t('company_phone2'),
      email: t('company_email'),
      website: t('company_website'),
      taxNumber: t('tax_number'),
      commercialRegistration: t('commercial_registration'),
      logoRef: t('company_logo'),
    );
  }

  /// سطر العنوان الكامل (يحذف الفراغات الزائدة).
  String get fullAddress => <String>[address, city, country]
      .where((s) => s.isNotEmpty)
      .join(' — ');

  /// أرقام الهاتف مجمّعة.
  String get phones => <String>[phone, phone2]
      .where((s) => s.isNotEmpty)
      .join(' / ');

  bool get isEmpty =>
      name == 'YAseen ERP' &&
      address.isEmpty &&
      phone.isEmpty &&
      taxNumber.isEmpty;
}

/// خيارات مؤثّرة على شكل كل مستند.
class PdfKitOptions {
  /// `A4` | `A5` | `80mm` (أي قيمة أخرى تُعامل كـ A4).
  final String paperSize;
  final bool showLogo;
  final bool showTaxNumber;
  final bool showBarcode;
  final bool showSignature;
  final String footerText;
  final int copies;

  const PdfKitOptions({
    this.paperSize = 'A4',
    this.showLogo = true,
    this.showTaxNumber = true,
    this.showBarcode = false,
    this.showSignature = false,
    this.footerText = '',
    this.copies = 1,
  });

  /// `true` لبكرة 80 مم (إيصالات POS).
  bool get isRoll => paperSize.trim().toLowerCase() == '80mm';

  factory PdfKitOptions.fromSettings(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return const PdfKitOptions();
    final advanced = raw['advanced'];
    final src = advanced is Map
        ? <String, dynamic>{...Map<String, dynamic>.from(advanced), ...raw}
        : <String, dynamic>{...raw};
    bool flag(dynamic v, {bool fallback = false}) {
      if (v == null) return fallback;
      return v == true || '$v'.trim().toLowerCase() == 'true';
    }

    final paper = '${src['print_paper_size'] ?? 'A4'}'.trim();
    return PdfKitOptions(
      paperSize: paper.isEmpty ? 'A4' : paper,
      showLogo: flag(src['print_show_logo'], fallback: true),
      showTaxNumber: flag(src['print_show_tax_number'], fallback: true),
      showBarcode: flag(src['print_show_barcode']),
      showSignature: flag(src['print_show_signature']),
      footerText: '${src['print_footer_text'] ?? ''}',
      copies: int.tryParse('${src['print_copies'] ?? 1}') ?? 1,
    );
  }
}

/// الخطوط العربية المشتركة.
class PdfKitFonts {
  final pw.Font regular;
  final pw.Font bold;

  const PdfKitFonts(this.regular, this.bold);

  pw.ThemeData get theme =>
      pw.ThemeData.withFont(base: regular, bold: bold);
}

class PdfTemplateKit {
  PdfTemplateKit._();

  static PdfKitFonts? _fonts;
  static pw.ImageProvider? _logoCache;
  static String? _logoCacheRef;

  // ── الألوان ─────────────────────────────────────────────────────────
  //
  // مجموعة صغيرة موحّدة كي لا تخترع كل خدمة تدرّجاتها الخاصة، فتصبح
  // المستندات متّسقة بصرياً بلا أن يعرف كل مُولّد تفاصيل لوحة الألوان.

  /// حدود الجداول والفواصل الخفيفة.
  static const PdfColor lineColor = PdfColor.fromInt(0xFFD5DDE5);

  /// نص ثانوي (تسميات، تواريخ، ملاحظات).
  static const PdfColor mutedColor = PdfColors.grey700;

  /// خلفية رؤوس الجداول.
  static const PdfColor headFill = PdfColor.fromInt(0xFFEDF3F8);

  /// خلفية الصفوف المتبادلة (تحسين قراءة الجداول الطويلة).
  static const PdfColor oddFill = PdfColor.fromInt(0xFFF8FAFC);

  /// مبلغ مستحق لصالح المنشأة (مدين للعميل).
  static const PdfColor positiveColor = PdfColor.fromInt(0xFF1B6E45);

  /// مبلغ مستحق على المنشأة أو رصيد سالب.
  static const PdfColor negativeColor = PdfColor.fromInt(0xFFB3261E);

  // ── الخطوط ──────────────────────────────────────────────────────────

  /// يحمّل خطوط Cairo مرة واحدة ويعيدها (يستخدم بديلاً لاتينياً عند الفشل
  /// حتى لا تفشل الطباعة كلها بسبب خط مفقود).
  static Future<PdfKitFonts> ensureFonts() async {
    final cached = _fonts;
    if (cached != null) return cached;

    pw.Font? regular;
    try {
      regular = pw.Font.ttf(
        await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
      );
    } catch (_) {
      regular = pw.Font.helvetica();
    }

    pw.Font bold;
    try {
      bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Cairo-Bold.ttf'));
    } catch (_) {
      bold = regular;
    }

    final fonts = PdfKitFonts(regular, bold);
    _fonts = fonts;
    return fonts;
  }

  // ── الشعار ──────────────────────────────────────────────────────────

  /// يحمّل صورة الشعار من `company_logo` (مع تخزين مؤقت للمرجع نفسه).
  static Future<pw.ImageProvider?> loadLogo(String ref) async {
    final key = ref.trim();
    if (key.isEmpty) return null;
    if (key == _logoCacheRef) return _logoCache;
    _logoCacheRef = key;
    _logoCache = null;
    try {
      final path = await BrandingStore.resolvePath(key);
      if (path == null) return null;
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final image = pw.MemoryImage(bytes);
      _logoCache = image;
      return image;
    } catch (_) {
      return null;
    }
  }

  // ── مقاس الصفحة ─────────────────────────────────────────────────────

  /// مقاس الصفحة وفق الخيارات.
  ///
  /// * `80mm`: بكرة حرارية بعرض 80 مم وارتفاع منتهٍ (297 مم) لأن
  ///   `MultiPage` يرفض الارتفاع اللانهائي.
  /// * `A5`: نصف A4.
  /// * غير ذلك: A4.
  static PdfPageFormat formatFor(String paperSize) {
    switch (paperSize.trim().toLowerCase()) {
      case '80mm':
        return const PdfPageFormat(
          80 * PdfPageFormat.mm,
          297 * PdfPageFormat.mm,
          marginLeft: 4 * PdfPageFormat.mm,
          marginRight: 4 * PdfPageFormat.mm,
          marginTop: 5 * PdfPageFormat.mm,
          marginBottom: 5 * PdfPageFormat.mm,
        );
      case 'a5':
        return const PdfPageFormat(
          148 * PdfPageFormat.mm,
          210 * PdfPageFormat.mm,
          marginAll: 10 * PdfPageFormat.mm,
        );
      default:
        return PdfPageFormat.a4;
    }
  }

  /// مقاس الصفحة من كائن الخيارات (اختصار).
  static PdfPageFormat formatOf(PdfKitOptions options) =>
      formatFor(options.paperSize);

  // ── الترويسة والتذييل ───────────────────────────────────────────────

  /// ترويسة المنشأة: شعار + اسم + عنوان + هاتف + رقم ضريبي.
  ///
  /// [compact] للبكرة الحرارية: تكديس عمودي وخطوط أصغر.
  static pw.Widget header({
    required PdfKitFonts fonts,
    required PdfCompany company,
    required PdfKitOptions options,
    pw.ImageProvider? logo,
    bool compact = false,
    String? title,
    List<String> meta = const <String>[],
  }) {
    final showLogo = options.showLogo && logo != null;
    final taxLine = options.showTaxNumber && company.taxNumber.isNotEmpty
        ? 'الرقم الضريبي: ${company.taxNumber}'
        : null;

    if (compact) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: <pw.Widget>[
          if (showLogo) ...<pw.Widget>[
            pw.SizedBox(height: 34, child: pw.Image(logo, fit: pw.BoxFit.contain)),
            pw.SizedBox(height: 4),
          ],
          pw.Text(
            company.name,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(font: fonts.bold, fontSize: 13),
          ),
          if (company.fullAddress.isNotEmpty)
            pw.Text(
              company.fullAddress,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                font: fonts.regular,
                fontSize: 8,
                color: PdfColors.grey700,
              ),
            ),
          if (company.phones.isNotEmpty)
            pw.Text(
              company.phones,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                font: fonts.regular,
                fontSize: 8,
                color: PdfColors.grey700,
              ),
            ),
          if (taxLine != null)
            pw.Text(
              taxLine,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                font: fonts.regular,
                fontSize: 8,
                color: PdfColors.grey700,
              ),
            ),
          if (title != null) ...<pw.Widget>[
            pw.SizedBox(height: 4),
            pw.Text(
              title,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(font: fonts.bold, fontSize: 12),
            ),
          ],
          for (final line in meta)
            pw.Text(
              line,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(font: fonts.regular, fontSize: 9),
            ),
        ],
      );
    }

    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.Expanded(
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: <pw.Widget>[
              if (showLogo) ...<pw.Widget>[
                pw.SizedBox(
                  height: 46,
                  child: pw.Image(logo, fit: pw.BoxFit.contain),
                ),
                pw.SizedBox(height: 6),
              ],
              pw.Text(
                company.name,
                style: pw.TextStyle(font: fonts.bold, fontSize: 20),
              ),
              if (company.nameEn.isNotEmpty)
                pw.Text(
                  company.nameEn,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 10,
                    color: PdfColors.grey600,
                  ),
                ),
              if (company.fullAddress.isNotEmpty)
                pw.Text(
                  company.fullAddress,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 10,
                    color: PdfColors.grey600,
                  ),
                ),
              if (company.phones.isNotEmpty)
                pw.Text(
                  company.phones,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 10,
                    color: PdfColors.grey600,
                  ),
                ),
              if (company.email.isNotEmpty)
                pw.Text(
                  company.email,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 10,
                    color: PdfColors.grey600,
                  ),
                ),
              if (taxLine != null)
                pw.Text(
                  taxLine,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 10,
                    color: PdfColors.grey600,
                  ),
                ),
            ],
          ),
        ),
        pw.SizedBox(width: 12),
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: <pw.Widget>[
            if (title != null)
              pw.Text(
                title,
                style: pw.TextStyle(font: fonts.bold, fontSize: 18),
              ),
            for (final line in meta)
              pw.Text(
                line,
                style: pw.TextStyle(font: fonts.regular, fontSize: 11),
              ),
          ],
        ),
      ],
    );
  }

  /// تذييل موحّد: نص حر + باركود اختياري + سطر شكر.
  static pw.Widget footer({
    required PdfKitFonts fonts,
    required PdfKitOptions options,
    String? barcodeData,
    String thankYou = 'شكراً لتعاملكم معنا',
    String? note,
  }) {
    final custom = options.footerText.trim();
    final showBarcode =
        options.showBarcode && (barcodeData ?? '').trim().isNotEmpty;

    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.only(top: 8),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          top: pw.BorderSide(color: PdfColors.grey300, width: 0.5),
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: <pw.Widget>[
          if (showBarcode) ...<pw.Widget>[
            pw.BarcodeWidget(
              barcode: pw.Barcode.code128(),
              data: barcodeData!,
              width: 160,
              height: 42,
              drawText: true,
              textStyle: pw.TextStyle(font: fonts.regular, fontSize: 8),
            ),
            pw.SizedBox(height: 8),
          ],
          if (custom.isNotEmpty) ...<pw.Widget>[
            pw.Text(
              custom,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(font: fonts.bold, fontSize: 9),
            ),
            pw.SizedBox(height: 4),
          ],
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: <pw.Widget>[
              pw.Text(
                thankYou,
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 9,
                  color: PdfColors.grey600,
                ),
              ),
              pw.Text(
                note ?? 'مستند صادر إلكترونياً — YAseen ERP',
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8,
                  color: PdfColors.grey500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// تذييل صفحات لـ `MultiPage.footer` (رقم الصفحة).
  static pw.Widget pageNumber({
    required PdfKitFonts fonts,
    required pw.Context context,
  }) =>
      pw.Container(
        alignment: pw.Alignment.center,
        margin: const pw.EdgeInsets.only(top: 4),
        child: pw.Text(
          'صفحة ${context.pageNumber} من ${context.pagesCount}',
          style: pw.TextStyle(font: fonts.regular, fontSize: 8),
        ),
      );

  /// نص فارغ آمن (يعيد [fallback] بدل فراغ).
  static String text(dynamic value, String fallback) {
    final s = value?.toString().trim() ?? '';
    return s.isEmpty ? fallback : s;
  }
}
