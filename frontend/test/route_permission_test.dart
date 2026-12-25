// اختبارات خريطة المسار ← الصلاحية.
//
// هذه الخريطة هي الحرس الوحيد بين مستخدم عادي وروابط لا تخصّه عندما يكتب
// العنوان بنفسه أو يضغط إشارة محفوظة. خطؤها صامت تماماً: لا استثناء، لا سجلّ،
// فقط شاشة تُفتح لمن لا يحق له. لذلك تُثبَّت هنا صراحةً.
//
// النصف الثاني من الاختبار هو الأهم: مسارات لوحة القيادة والملف الشخصي
// والإشعارات يجب أن تبقى `null` (متاحة للجميع)، وإلا حُبس المستخدم خارج
// تطبيقه بعد تسجيل الدخول.

import 'package:flutter_test/flutter_test.dart';

import 'package:ya_seen_erp_flutter/routes/app_router.dart';

void main() {
  group('مسارات مقيّدة', () {
    test('المحاسبة تحتاج صلاحية ترحيل أو إدارة حسابات', () {
      for (final route in [
        '/journal-entries',
        '/journal-entries/42',
        '/chart-of-accounts',
        '/general-ledger',
        '/fiscal-periods',
        '/recurring-entries',
        '/opening-balances',
        '/accounts/tree',
        '/reports/trial-balance',
      ]) {
        final required = AppRouter.requiredPermissionsFor(route);
        expect(required, isNotNull, reason: 'المسار $route يجب أن يُقيَّد');
        expect(required, contains('post_entry'));
      }
    });

    test('نقطة البيع والفواتير والمبيعات مقيّدة', () {
      expect(AppRouter.requiredPermissionsFor('/pos'), contains('pos.sell'));
      expect(AppRouter.requiredPermissionsFor('/pos/receipts'),
          contains('pos.view_sales'));
      expect(AppRouter.requiredPermissionsFor('/invoices'),
          contains('invoicing.view_invoice'));
      expect(AppRouter.requiredPermissionsFor('/sales/quotes'),
          contains('sales.view_quotation'));
      expect(AppRouter.requiredPermissionsFor('/returns/sales'),
          contains('invoicing.return_invoice'));
    });

    test('المشتريات والمخزون والمنتجات مقيّدة', () {
      expect(AppRouter.requiredPermissionsFor('/purchase-orders'),
          contains('purchasing.view_order'));
      expect(AppRouter.requiredPermissionsFor('/purchase/grn'),
          contains('purchasing.receive_order'));
      expect(AppRouter.requiredPermissionsFor('/returns/purchases'),
          contains('purchasing.return_order'));
      expect(AppRouter.requiredPermissionsFor('/inventory'),
          contains('inventory.create_movement'));
      expect(AppRouter.requiredPermissionsFor('/inventory/item-card'),
          contains('inventory.create_movement'));
      expect(AppRouter.requiredPermissionsFor('/products'),
          contains('products.view_product'));
      expect(AppRouter.requiredPermissionsFor('/categories'),
          contains('products.view_product'));
    });

    test('العملاء والموردون والخزينة مقيّدة', () {
      expect(AppRouter.requiredPermissionsFor('/customers'),
          contains('customers.view_customer'));
      expect(AppRouter.requiredPermissionsFor('/suppliers'),
          contains('suppliers.view_supplier'));
      expect(AppRouter.requiredPermissionsFor('/funds'),
          contains('funds.view_fund'));
      expect(AppRouter.requiredPermissionsFor('/payments'),
          contains('payments.view_payment'));
    });

    test('الإدارة والتقارير والرواتب تبقى مقيّدة كما كانت', () {
      expect(AppRouter.requiredPermissionsFor('/settings'),
          contains('system_config'));
      expect(AppRouter.requiredPermissionsFor('/users'),
          contains('manage_users'));
      expect(AppRouter.requiredPermissionsFor('/roles'),
          contains('manage_users'));
      expect(AppRouter.requiredPermissionsFor('/audit'),
          contains('manage_users'));
      expect(AppRouter.requiredPermissionsFor('/cheques'),
          contains('view_cheques'));
      expect(AppRouter.requiredPermissionsFor('/payroll'),
          contains('view_payroll'));
      expect(AppRouter.requiredPermissionsFor('/fixed-assets'),
          contains('assets.run_depreciation'));
    });

    test('الموارد البشرية والتصنيع والتشغيل البيني مقيّدة', () {
      expect(AppRouter.requiredPermissionsFor('/hr/payroll'),
          contains('view_payroll'));
      expect(AppRouter.requiredPermissionsFor('/hr/timesheets'),
          contains('view_payroll'));
      expect(AppRouter.requiredPermissionsFor('/manufacturing/orders'),
          contains('system_config'));
      expect(AppRouter.requiredPermissionsFor('/interop/sync'),
          contains('system_config'));
    });
  });

  group('مسارات أساسية متاحة لكل مصادق عليه', () {
    test('لوحة القيادة والملف الشخصي والإشعارات بلا قيد', () {
      for (final route in [
        '/',
        '/profile',
        '/notifications',
        '/ai-assistant',
        '/splash',
        '/login',
        '/login/password',
      ]) {
        expect(AppRouter.requiredPermissionsFor(route), isNull,
            reason: 'المسار $route يجب أن يبقى متاحاً للجميع');
      }
    });

    test('المسار المجهول لا يفشل مغلقاً على الشاشة 404', () {
      // الشاشات غير الموجودة تعرض NotFoundScreen يقرأ الصلاحيات بنفسه؛
      // إعادة توجيهها إلى '/' ستحجب رسالة "غير موجود" المفيدة.
      expect(AppRouter.requiredPermissionsFor('/a/b/c/d'), isNull);
    });
  });

  group('ثبات الخريطة على البادئات', () {
    test('البادئة الأطول تفوز: /purchase/grn ليس /pos', () {
      final grn = AppRouter.requiredPermissionsFor('/purchase/grn');
      expect(grn, contains('purchasing.receive_order'));
      expect(grn, isNot(contains('pos.sell')));
    });

    test('مرتجعات المبيعات لا تُقيَّد برموز المشتريات', () {
      final required = AppRouter.requiredPermissionsFor('/returns/sales');
      expect(required, contains('invoicing.return_invoice'));
      expect(required, isNot(contains('purchasing.return_order')));
    });
  });
}
