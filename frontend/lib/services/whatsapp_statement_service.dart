/// YAseen ERP — خدمة كشف الحساب عبر واتساب
/// ======================================
///
/// تجلب نص كشف الحساب الجاهز من الخادم (أرقام دقيقة من قاعدة البيانات)
/// وتوفّر «نسخ النص» و«فتح واتساب».
///
/// القواعد الحاكمة:
///   • الأرقام تأتي من قاعدة البيانات فقط — لا حساب تقديري في الواجهة.
///   • تعمل بلا إنترنت وبلا المساعد الذكي: لا يُستدعى أي نموذج لغوي.
///   • لا تُظهر أي خطأ تقني للعميل: عند غياب الرقم أو فشل الرابط تظهر
///     رسالة عربية واضحة تشرح البديل (نسخ النص وإرساله يدوياً).
library;

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher_string.dart';

import 'api_client.dart';

// =============================================================================
// النماذج
// =============================================================================

/// قالب رسالة واحد.
class WhatsAppTemplate {
  const WhatsAppTemplate({
    this.key = '',
    this.labelAr = '',
    this.descriptionAr = '',
  });

  final String key;
  final String labelAr;
  final String descriptionAr;

  static WhatsAppTemplate fromJson(Map<String, dynamic> json) =>
      WhatsAppTemplate(
        key: '${json['key'] ?? ''}',
        labelAr: '${json['label_ar'] ?? ''}',
        descriptionAr: '${json['description_ar'] ?? ''}',
      );
}

/// حركة واحدة في الكشف.
class StatementMovement {
  const StatementMovement({
    this.dateText = '',
    this.kind = '',
    this.reference = '',
    this.description = '',
    this.amountText = '',
  });

  final String dateText;
  final String kind;
  final String reference;
  final String description;
  final String amountText;

  static StatementMovement fromJson(Map<String, dynamic> json) =>
      StatementMovement(
        dateText: '${json['date_text'] ?? ''}',
        kind: '${json['kind'] ?? ''}',
        reference: '${json['reference'] ?? ''}',
        description: '${json['description'] ?? ''}',
        amountText: '${json['amount_text'] ?? ''}',
      );
}

/// الأرقام الدقيقة كما حسبها الخادم.
class StatementFigures {
  const StatementFigures({
    this.customerName = '',
    this.customerCode = '',
    this.customerPhone = '',
    this.currency = '',
    this.invoicesTotalText = '',
    this.paymentsTotalText = '',
    this.returnsTotalText = '',
    this.openingBalanceText = '',
    this.closingBalanceText = '',
    this.invoicesCount = 0,
    this.paymentsCount = 0,
    this.movements = const <StatementMovement>[],
  });

  final String customerName;
  final String customerCode;
  final String customerPhone;
  final String currency;
  final String invoicesTotalText;
  final String paymentsTotalText;
  final String returnsTotalText;
  final String openingBalanceText;
  final String closingBalanceText;
  final int invoicesCount;
  final int paymentsCount;
  final List<StatementMovement> movements;

  bool get isEmpty => customerName.isEmpty && closingBalanceText.isEmpty;

  static StatementFigures fromJson(Map<String, dynamic> json) =>
      StatementFigures(
        customerName: '${json['customer_name'] ?? ''}',
        customerCode: '${json['customer_code'] ?? ''}',
        customerPhone: '${json['customer_phone'] ?? ''}',
        currency: '${json['currency'] ?? ''}',
        invoicesTotalText: '${json['invoices_total_text'] ?? ''}',
        paymentsTotalText: '${json['payments_total_text'] ?? ''}',
        returnsTotalText: '${json['returns_total_text'] ?? ''}',
        openingBalanceText: '${json['opening_balance_text'] ?? ''}',
        closingBalanceText: '${json['closing_balance_text'] ?? ''}',
        invoicesCount: (json['invoices_count'] as num?)?.toInt() ?? 0,
        paymentsCount: (json['payments_count'] as num?)?.toInt() ?? 0,
        movements: (json['movements'] as List? ?? const <dynamic>[])
            .whereType<Map>()
            .map((e) => StatementMovement.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

/// نتيجة التوليد: نص جاهز + رابط + تحذيرات عربية.
class StatementResult {
  const StatementResult({
    this.ok = false,
    this.template = 'brief',
    this.templateLabelAr = '',
    this.text = '',
    this.whatsappUrl = '',
    this.figures,
    this.warningsAr = const <String>[],
    this.messageAr = '',
    this.templates = const <WhatsAppTemplate>[],
  });

  final bool ok;
  final String template;
  final String templateLabelAr;
  final String text;
  final String whatsappUrl;
  final StatementFigures? figures;
  final List<String> warningsAr;
  final String messageAr;
  final List<WhatsAppTemplate> templates;

  bool get hasText => text.trim().isNotEmpty;

  static StatementResult fromJson(Map<String, dynamic> json) {
    final figuresRaw = json['figures'];
    return StatementResult(
      ok: json['ok'] == true,
      template: '${json['template'] ?? 'brief'}',
      templateLabelAr: '${json['template_label_ar'] ?? ''}',
      text: '${json['text'] ?? ''}',
      whatsappUrl: '${json['whatsapp_url'] ?? ''}',
      figures: figuresRaw is Map
          ? StatementFigures.fromJson(Map<String, dynamic>.from(figuresRaw))
          : null,
      warningsAr: (json['warnings_ar'] as List? ?? const <dynamic>[])
          .map((e) => '$e')
          .toList(),
      messageAr: '${json['message_ar'] ?? ''}',
      templates: (json['templates'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => WhatsAppTemplate.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }

  /// نسخة مع تحذير إضافي (لاستخدام الواجهة عند فشل فتح الرابط).
  StatementResult withWarning(String warningAr) => StatementResult(
        ok: ok,
        template: template,
        templateLabelAr: templateLabelAr,
        text: text,
        whatsappUrl: whatsappUrl,
        figures: figures,
        warningsAr: <String>[...warningsAr, warningAr],
        messageAr: messageAr,
        templates: templates,
      );
}

// =============================================================================
// الخدمة
// =============================================================================

class WhatsAppStatementService {
  WhatsAppStatementService._();
  static final WhatsAppStatementService instance = WhatsAppStatementService._();

  static const List<String> templateKeys = <String>['brief', 'detail', 'reminder'];

  static const List<WhatsAppTemplate> _localTemplates = <WhatsAppTemplate>[
    WhatsAppTemplate(
      key: 'brief',
      labelAr: 'مختصر رسمي',
      descriptionAr: 'إجمالي الفواتير والدفعات والرصيد المستحق — رسالة رسمية قصيرة.',
    ),
    WhatsAppTemplate(
      key: 'detail',
      labelAr: 'تفصيلي',
      descriptionAr: 'الرصيد السابق، آخر الحركات بالتاريخ والمستند، والرصيد النهائي.',
    ),
    WhatsAppTemplate(
      key: 'reminder',
      labelAr: 'تذكير ودّي',
      descriptionAr:
          'تذكير مهذّب بالرصيد المستحق حتى تاريخ اليوم وطلب إشعار التحويل.',
    ),
  ];

  /// القوالب الثلاثة — متاحة دائماً حتى بلا اتصال.
  List<WhatsAppTemplate> get templates => _localTemplates;

  /// اسم القالب بالعربية من مفتاحه.
  String templateLabel(String key) {
    for (final t in _localTemplates) {
      if (t.key == key) return t.labelAr;
    }
    return _localTemplates.first.labelAr;
  }

  /// توليد كشف الحساب. لا يرفع استثناء أبداً.
  Future<StatementResult> statement({
    required String customerId,
    String template = 'brief',
    String? fromDate,
    String? toDate,
  }) async {
    if (customerId.trim().isEmpty) {
      return const StatementResult(
        messageAr: 'لم يتم تحديد العميل.',
      );
    }
    try {
      final res = await ApiClient().dio.get(
        '/ai/whatsapp/statement',
        queryParameters: <String, dynamic>{
          'customer_id': customerId,
          'template': template,
          if (fromDate != null && fromDate.isNotEmpty) 'from_date': fromDate,
          if (toDate != null && toDate.isNotEmpty) 'to_date': toDate,
        },
      );
      final body = res.data;
      if (body is Map) {
        final data = body['data'];
        if (data is Map) {
          return StatementResult.fromJson(Map<String, dynamic>.from(data));
        }
      }
      return const StatementResult(
        messageAr: 'لم تُرجع الخدمة نص كشف الحساب. حاول مرة أخرى.',
      );
    } catch (e) {
      debugPrint('WhatsAppStatementService.statement failed: $e');
      return const StatementResult(
        messageAr:
            'تعذّر توليد كشف الحساب. تحقّق من الاتصال ثم أعد المحاولة.',
      );
    }
  }

  /// فتح واتساب برسالة جاهزة.
  ///
  /// يعيد `null` عند النجاح، أو **رسالة عربية واضحة** عند تعذّر الفتح
  /// (لا استثناء ولا رسالة تقنية).
  Future<String?> openWhatsApp(String url) async {
    final target = url.trim();
    if (target.isEmpty) {
      return 'لا يوجد رابط واتساب لهذا الكشف. انسخ النص وأرسله يدوياً.';
    }
    try {
      final opened = await launchUrlString(
        target,
        mode: LaunchMode.externalApplication,
      );
      if (opened) return null;
      // محاولة ثانية: بعض البيئات لا تدعم التطبيق الخارجي.
      final retry = await launchUrlString(target);
      if (retry) return null;
      return 'تعذّر فتح واتساب على هذا الجهاز. انسخ النص وأرسله يدوياً.';
    } catch (e) {
      debugPrint('WhatsAppStatementService.openWhatsApp failed: $e');
      return 'تعذّر فتح واتساب على هذا الجهاز. انسخ النص وأرسله يدوياً.';
    }
  }

  /// رابط واتساب احتياطي يُبنى محلياً إن لم يعُد من الخادم.
  String fallbackUrl(String phone, String text) {
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    final body = Uri.encodeComponent(text);
    if (digits.length >= 8 && digits.length <= 15) {
      return 'https://wa.me/$digits?text=$body';
    }
    return 'https://wa.me/?text=$body';
  }
}
