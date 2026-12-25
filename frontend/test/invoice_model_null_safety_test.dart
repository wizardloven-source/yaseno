import 'package:flutter_test/flutter_test.dart';
import 'package:ya_seen_erp_flutter/models/invoicing/invoice_model.dart';

/// حماية من انحدار انهيار `type 'Null' is not a subtype of type 'String'`:
/// كل حمولة ناقصة أو فارغة يجب أن تُنتج نموذجاً صالحاً بلا استثناء.
void main() {
  test('empty payload does not throw and fills defaults', () {
    final m = InvoiceModel.fromJson(<String, dynamic>{});
    expect(m.id, isA<String>());
    expect(m.customerId, isA<String>());
    expect(m.customerName, isA<String>());
    expect(m.currency, isA<String>());
    expect(m.paymentType, isA<String>());
    expect(m.status, isA<String>());
    expect(m.createdBy, isA<String>());
    expect(m.number, isNull); // number اختياري عمداً
    expect(m.lines, isEmpty);
  });

  test('all-null fields do not throw', () {
    final m = InvoiceModel.fromJson(<String, dynamic>{
      'id': null,
      'customer_id': null,
      'customer_name': null,
      'currency': null,
      'payment_type': null,
      'status': null,
      'created_by': null,
      'number': null,
      'lines': null,
      'subtotal': null,
      'tax_amount': null,
      'total': null,
      'date': null,
    });
    expect(m.id, isA<String>());
    expect(m.currency, isNotEmpty);
    expect(m.status, isNotEmpty);
    expect(m.lines, isEmpty);
  });

  test('numeric strings and nested maps are tolerated', () {
    final m = InvoiceModel.fromJson(<String, dynamic>{
      'id': 'abc-1',
      'number': 'INV-1',
      'customer_name': 'زبون',
      'currency': 'IQD',
      'status': 'posted',
      'subtotal': '150.75',
      'tax_amount': '22.61',
      'total': '173.36',
      'lines': [
        {
          'product_name': 'منتج',
          'quantity': '3',
          'unit_price': '50.25',
          'tax_amount': '7.53',
          'total': '150.75',
        },
      ],
    });
    expect(m.number, 'INV-1');
    expect(m.statusDisplay, 'مرحلة');
    expect(m.lines.length, 1);
    expect(m.lines.first.productName, 'منتج');
  });

  test('garbage line entries are skipped instead of crashing', () {
    final m = InvoiceModel.fromJson(<String, dynamic>{
      'id': 'abc-2',
      'lines': <dynamic>['نص غير صالح', 42, null, <String, dynamic>{'product_name': 'سليم'}],
    });
    // العناصر غير الخريطية تُتجاهل، وتبقى الخريطة الصالحة
    expect(m.lines.length, 1);
    expect(m.lines.first.productName, 'سليم');
  });

  test('status display covers draft/posted/cancelled', () {
    String label(String s) =>
        InvoiceModel.fromJson(<String, dynamic>{'id': 'x', 'status': s}).statusDisplay;
    expect(label('draft'), 'مسودة');
    expect(label('posted'), 'مرحلة');
    expect(label('cancelled'), 'ملغاة');
  });
}
