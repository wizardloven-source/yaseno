// lib/models/invoice_model.dart
import 'package:decimal/decimal.dart';
import '../../utils/money_utils.dart';

class InvoiceModel {
  final String id;
  final String? number;
  final DateTime date;
  final String customerId;
  final String customerName;
  final String? siteId;
  final String? siteName;
  final String currency;
  final String paymentCurrency;
  final String paymentType;
  final String? fundId;
  final String status;
  final Decimal subtotal;
  final Decimal taxAmount;
  final Decimal total;
  final Decimal? totalWithTax;
  final bool isTaxInclusive;
  final Map<String, Decimal> taxBreakdown;
  final List<String> taxRatesApplied;
  final String? notes;
  final String? journalEntryId;
  final DateTime? postedAt;
  final String? postedBy;
  final DateTime createdAt;
  final String createdBy;
  final List<InvoiceLineModel> lines;

  InvoiceModel({
    required this.id,
    this.number,
    required this.date,
    required this.customerId,
    required this.customerName,
    this.siteId,
    this.siteName,
    required this.currency,
    required this.paymentCurrency,
    required this.paymentType,
    this.fundId,
    required this.status,
    required this.subtotal,
    required this.taxAmount,
    required this.total,
    this.totalWithTax,
    this.isTaxInclusive = false,
    this.taxBreakdown = const {},
    this.taxRatesApplied = const [],
    this.notes,
    this.journalEntryId,
    this.postedAt,
    this.postedBy,
    required this.createdAt,
    required this.createdBy,
    this.lines = const [],
  });

  /// قراءة آمنة لأي حقل نصي: تعيد نصاً فارغاً بدل null.
  static String _str(Object? value) => value?.toString() ?? '';

  /// قراءة آمنة لحقل نصي اختياري: تعيد null فقط إذا كان الحقل فارغاً فعلاً.
  static String? _strOrNull(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// قراءة آمنة لتاريخ إلزامي: تتقبّل النص أو كائن التاريخ، وتستخدم
  /// [fallback] عند غياب القيمة أو تعذّر تحليلها بدل رمي استثناء.
  static DateTime _date(Object? value, {DateTime? fallback}) {
    if (value is DateTime) return value;
    if (value is String && value.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
    return fallback ?? DateTime.now();
  }

  /// قراءة آمنة لتاريخ اختياري.
  static DateTime? _dateOrNull(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  factory InvoiceModel.fromJson(Map<String, dynamic> json) {
    final rawLines = json['lines'];
    final rawBreakdown = json['tax_breakdown'];
    final rawRates = json['tax_rates_applied'];
    return InvoiceModel(
      id: _str(json['id']),
      number: _strOrNull(json['number']),
      date: _date(json['date']),
      customerId: _str(json['customer_id']),
      customerName: _str(json['customer_name']),
      siteId: _strOrNull(json['site_id']),
      siteName: _strOrNull(json['site_name']),
      currency: _str(json['currency']).isEmpty ? 'USD' : _str(json['currency']),
      paymentCurrency: _str(json['payment_currency']).isEmpty
          ? (_str(json['currency']).isEmpty ? 'USD' : _str(json['currency']))
          : _str(json['payment_currency']),
      paymentType: _str(json['payment_type']).isEmpty ? 'cash' : _str(json['payment_type']),
      fundId: _strOrNull(json['fund_id']),
      status: _str(json['status']).isEmpty ? 'draft' : _str(json['status']),
      subtotal: parseMoneyOrZero(json['subtotal']),
      taxAmount: parseMoneyOrZero(json['tax_amount']),
      total: parseMoneyOrZero(json['total']),
      totalWithTax: parseMoney(json['total_with_tax']),
      isTaxInclusive: json['is_tax_inclusive'] == true,
      taxBreakdown: rawBreakdown is Map
          ? rawBreakdown.map(
              (k, v) => MapEntry(k.toString(), parseMoneyOrZero(v)))
          : const {},
      taxRatesApplied: rawRates is List
          ? rawRates.map((e) => e.toString()).toList()
          : const [],
      notes: _strOrNull(json['notes']),
      journalEntryId: _strOrNull(json['journal_entry_id']),
      postedAt: _dateOrNull(json['posted_at']),
      postedBy: _strOrNull(json['posted_by']),
      createdAt: _date(json['created_at'], fallback: _date(json['date'])),
      createdBy: _str(json['created_by']).isEmpty ? 'system' : _str(json['created_by']),
      lines: rawLines is List
          ? rawLines
              .whereType<Map>()
              .map((l) => InvoiceLineModel.fromJson(
                  l.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'number': number,
      'date': date.toIso8601String(),
      'customer_id': customerId,
      'customer_name': customerName,
      'site_id': siteId,
      'site_name': siteName,
      'currency': currency,
      'payment_currency': paymentCurrency,
      'payment_type': paymentType,
      'fund_id': fundId,
      'status': status,
      'subtotal': subtotal.toString(),
      'tax_amount': taxAmount.toString(),
      'total': total.toString(),
      'total_with_tax': totalWithTax?.toString(),
            'tax_breakdown': taxBreakdown.map((k, v) => MapEntry(k, v.toString())),
      'tax_rates_applied': taxRatesApplied,
      'notes': notes,
      'journal_entry_id': journalEntryId,
      'posted_at': postedAt?.toIso8601String(),
      'posted_by': postedBy,
      'created_at': createdAt.toIso8601String(),
            'lines': lines.map((l) => l.toJson()).toList(),
    };
  }

  InvoiceModel copyWith({
    String? id,
    String? number,
    DateTime? date,
    String? customerId,
    String? customerName,
    String? siteId,
    String? siteName,
    String? currency,
    String? paymentCurrency,
    String? paymentType,
    String? fundId,
    String? status,
    Decimal? subtotal,
    Decimal? taxAmount,
    Decimal? total,
    Decimal? totalWithTax,
    bool? isTaxInclusive,
    Map<String, Decimal>? taxBreakdown,
    List<String>? taxRatesApplied,
    String? notes,
    String? journalEntryId,
    DateTime? postedAt,
    String? postedBy,
    DateTime? createdAt,
    String? createdBy,
    List<InvoiceLineModel>? lines,
  }) {
    return InvoiceModel(
      id: id ?? this.id,
      number: number ?? this.number,
      date: date ?? this.date,
      customerId: customerId ?? this.customerId,
      customerName: customerName ?? this.customerName,
      siteId: siteId ?? this.siteId,
      siteName: siteName ?? this.siteName,
      currency: currency ?? this.currency,
      paymentCurrency: paymentCurrency ?? this.paymentCurrency,
      paymentType: paymentType ?? this.paymentType,
      fundId: fundId ?? this.fundId,
      status: status ?? this.status,
      subtotal: subtotal ?? this.subtotal,
      taxAmount: taxAmount ?? this.taxAmount,
      total: total ?? this.total,
      totalWithTax: totalWithTax ?? this.totalWithTax,
      isTaxInclusive: isTaxInclusive ?? this.isTaxInclusive,
      taxBreakdown: taxBreakdown ?? this.taxBreakdown,
      taxRatesApplied: taxRatesApplied ?? this.taxRatesApplied,
      notes: notes ?? this.notes,
      journalEntryId: journalEntryId ?? this.journalEntryId,
      postedAt: postedAt ?? this.postedAt,
      postedBy: postedBy ?? this.postedBy,
      createdAt: createdAt ?? this.createdAt,
      createdBy: createdBy ?? this.createdBy,
      lines: lines ?? this.lines,
    );
  }

  bool get isPosted => status == 'posted';
  bool get isDraft => status == 'draft';
  bool get isCancelled => status == 'cancelled';
  String get statusDisplay {
    switch (status) {
      case 'draft': return 'مسودة';
      case 'posted': return 'مرحلة';
      case 'cancelled': return 'ملغاة';
      default: return status;
    }
  }
}

class InvoiceLineModel {
  final String lineId;
  final String productCode;
  final String productName;
  final Decimal quantity;
  final Decimal unitPrice;
  final Decimal total;
  final String currency;
  final String? notes;
  final Decimal? taxRate;
  final Decimal? taxAmount;
  final bool? isTaxInclusive;

  /// مرجع السطر (حقل تعريفي إداري: أمر شراء/إذن تسليم…) — لا أثر مالي له،
  /// ويبقى قابلاً للتعديل حتى بعد الترحيل.
  final String? reference;

  InvoiceLineModel({
    required this.lineId,
    required this.productCode,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.total,
    required this.currency,
    this.notes,
    this.taxRate,
    this.taxAmount,
    this.isTaxInclusive,
    this.reference,
  });

  factory InvoiceLineModel.fromJson(Map<String, dynamic> json) {
    return InvoiceLineModel(
      lineId: InvoiceModel._str(json['line_id']),
      productCode: InvoiceModel._str(json['product_code']),
      productName: InvoiceModel._str(json['product_name']),
      quantity: parseMoneyOrZero(json['quantity']),
      unitPrice: parseMoneyOrZero(json['unit_price']),
      total: parseMoneyOrZero(json['total']),
      currency: InvoiceModel._str(json['currency']).isEmpty
          ? 'USD'
          : InvoiceModel._str(json['currency']),
      notes: InvoiceModel._strOrNull(json['notes']),
      taxRate: parseMoney(json['tax_rate']),
      taxAmount: parseMoney(json['tax_amount']),
      isTaxInclusive: json['is_tax_inclusive'] == true,
      reference: InvoiceModel._strOrNull(json['reference']),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'line_id': lineId,
      'product_code': productCode,
      'product_name': productName,
      'quantity': quantity.toString(),
      'unit_price': unitPrice.toString(),
      'total': total.toString(),
      'currency': currency,
      'notes': notes,
      'tax_rate': taxRate?.toString(),
      'tax_amount': taxAmount?.toString(),
      'reference': reference,
    };
  }
}