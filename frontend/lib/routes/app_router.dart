import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:ya_seen_erp_flutter/services/api_client.dart';
import 'package:ya_seen_erp_flutter/services/onboarding_service.dart';
import 'package:ya_seen_erp_flutter/presentation/providers/auth_provider.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/splash_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/login_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/user_picker_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/first_run_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/setup_processing_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/auth/setup_wizard_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/setup/onboarding_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/setup/setup_tour_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/dashboard/dashboard_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/customers/customer_statement_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/suppliers/supplier_statement_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/funds/fund_detail_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/opening_balances_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/reports/aging_report_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/reports/reconciliation_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/reports/budgets_screen.dart';

// ============================================================
// المساعد الذكي (AI Assistant)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/ai/ai_chat_screen.dart';

// ============================================================
// المحاسبة (Accounting)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/journal_entry_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/journal_dashboard_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/create_journal_entry_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/journal_entry_detail_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/chart_of_accounts_screen.dart';

// ============================================================
// العملاء (Customers)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/customers/customers_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/customers/customer_form_screen.dart';

// ============================================================
// الموردين (Suppliers)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/suppliers/suppliers_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/suppliers/supplier_form_screen.dart';

// ============================================================
// المنتجات (Products)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/products/products_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/products/product_form_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/categories/categories_screen.dart';

// ============================================================
// الفواتير (Invoicing)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/invoicing/invoice_create_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/invoicing/invoice_detail_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/invoicing/invoice_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/invoicing/sales_grid_screen.dart';

// ============================================================
// الصناديق (Funds)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/funds/fund_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/funds/fund_form_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/funds/fund_transfer_screen.dart';

// ============================================================
// المشتريات (Purchasing)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/purchasing/purchase_order_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/purchasing/purchase_order_form_screen.dart';

// ============================================================
// دورة المبيعات (Sales Cycle)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/sales/quotation_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/quotation_form_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/order_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/order_form_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/delivery_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/delivery_detail_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/picking_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/picking_grid_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sales/shipping_board_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/pos/pos_cart_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/pos/pos_receipts_list_screen.dart';

// ============================================================
// المرتجعات (Returns)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/returns/sales_return_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/returns/purchase_return_screen.dart';

// ============================================================
// الدفعات (Payments)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/payments/payment_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/payments/payment_form_screen.dart';

// ============================================================
// المستخدمين (Users)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/users/users_list_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/users/user_form_screen.dart';

// ============================================================
// التقارير (Reports)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/reports/trial_balance_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/reports/income_statement_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/reports/balance_sheet_screen.dart';

// ============================================================
// سير العمل والاعتمادات (Workflows & Approvals)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/workflows/workflows_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/workflows/approvals_screen.dart';

// ============================================================
// الإشعارات (Notifications)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/notifications/notifications_screen.dart';

// ============================================================
// سجل التدقيق (Audit)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/audit/audit_screen.dart';

// ============================================================
// الإعدادات (Settings)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/settings/settings_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/settings/import_center_screen.dart';

// ============================================================
// العملات والمواقع (Currencies, Sites, Centers)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/currencies/currencies_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/sites/sites_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/centers/centers_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/projects/projects_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/projects/project_accounting_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/purchasing/grn_entry_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/purchasing/matching_grid_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/manufacturing/bom_editor_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/manufacturing/work_order_board_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/manufacturing/planning_grid_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/manufacturing/variance_report_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/hr/payroll_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/hr/timesheet_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/hr/leave_requests_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/interop/import_wizard_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/interop/api_console_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/branches/branches_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/roles/roles_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/widgets/main_shell.dart';

// ============================================================
// الأصول الثابتة والمخزون (Assets & Inventory)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/assets/assets_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/inventory/inventory_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/inventory/item_stock_card_screen.dart';

// ============================================================
// المحاسبة الإضافية (Additional Accounting)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/fiscal_periods_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/account_form_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/general_ledger_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/accounting/recurring_entries_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/cheques/cheques_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/assets/fixed_assets_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/assets/fixed_asset_detail_screen.dart';
import 'package:ya_seen_erp_flutter/presentation/screens/payroll/payroll_screen.dart'
    show PayrollManagementScreen;
import 'package:ya_seen_erp_flutter/presentation/screens/payroll/payroll_run_detail_screen.dart';

// ============================================================
// التقارير الإضافية (Additional Reports)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/reports/cash_flow_screen.dart';

// ============================================================
// الملف الشخصي (Profile)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/auth/profile_screen.dart';

// ============================================================
// صفحات الأخطاء (Errors)
// ============================================================
import 'package:ya_seen_erp_flutter/presentation/screens/errors/not_found_screen.dart';

class AppRouter {
  static final GoRouter router = GoRouter(
    initialLocation: '/splash',
    // أي مسار لا يطابقه أي GoRoute (سواء بمقطع واحد أو أكثر) يعرض
    // صفحة 404 موحّدة بدل شاشة الخطأ الحمراء الافتراضية.
    errorBuilder: (context, state) => NotFoundScreen(
      attemptedLocation: state.uri.toString(),
    ),
    redirect: (context, state) {
      final isLoggedIn = ApiClient().isAuthenticated;
      final location = state.matchedLocation;
      if (location == '/splash') return null;
      // شاشتا الدخول: اختيار المستخدم ثم كلمة المرور. كلتاهما عامة، وإلا
      // أُعيد توجيه المستخدم غير المسجّل من الثانية إلى الأولى في حلقة.
      final isLoginRoute = location == '/login' || location == '/login/password';
      // معالج الإعداد الأولي يعمل **قبل** وجود أي حساب، فلا يصح تسجيل
      // الدخول شرطاً له، وإلا دار المستخدم في حلقة: لا مستخدمون ⇒ شاشة
      // الدخول ⇒ لا مستخدمون إلى ما لا نهاية.
      final isFirstRunRoute =
          location == '/first-run' || location == '/first-run/processing';
      // معالج التهيئة المتدرّج يعمل **بعد** إنشاء المدير الأول: يحتاج توكناً
      // إدارياً، لذلك هو مسار محمي كبقية التطبيق — لا استثناء من الدخول.
      final isWizardRoute = location == '/first-run/wizard';
      if (!isLoggedIn && !isLoginRoute && !isFirstRunRoute) return '/login';
      if (isLoggedIn && isLoginRoute) return '/';

      // معالج البداية: إجبار إتمام الإعداد (أو تخطيه) قبل دخول التطبيق
      if (isLoggedIn &&
          location != '/setup' &&
          location != '/setup/tour' &&
          // معالج التهيئة المتدرّج نفسه: بلا هذا الاستثناء يعيد التوجيه
          // الشاشة إلى `/setup` في حلقة لا تنتهي، فلا يُكمَل الإعداد أبداً.
          !isWizardRoute &&
          OnboardingService.instance.requiresSetup) {
        return '/setup';
      }

      // §2.3 حماية الوصول للأقسام المتقدمة حسب الصلاحيات
      final auth = context.read<AuthProvider>();
      if (isLoggedIn && requiredPermissionsFor(location) != null) {
        final required = requiredPermissionsFor(location)!;
        final allowed = auth.isSuperAdmin ||
            auth.hasPermission('manage_users') ||
            auth.hasAnyPermission(required);
        if (!allowed) return '/';
      }
      return null;
    },
    routes: [
      // ============================================================
      // شاشة البداية (Splash) - بدون sidebar
      // ============================================================
      GoRoute(
        path: '/splash',
        name: 'splash',
        builder: (context, state) => const SplashScreen(),
      ),

      // ============================================================
      // المصادقة (Authentication) - بدون sidebar
      // ============================================================
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const UserPickerScreen(),
      ),
      // الخطوة الثانية: كلمة المرور لصاحب الحساب المختار.
      //
      // المعاملات تصل عبر query لا عبر state: المسار قد يُعاد بناؤه (تحديث
      // المتصفح مثلاً)، و query يبقى قابلاً للقراءة بعد إعادة البناء.
      GoRoute(
        path: '/login/password',
        name: 'login_password',
        builder: (context, state) {
          final q = state.uri.queryParameters;
          return LoginScreen(
            username: q['u'],
            fullName: q['n'],
            roleName: q['r'],
          );
        },
      ),

      // ============================================================
      // الإعداد الأولي (First-Run) — قبل وجود أي حساب
      // ============================================================
      //
      // معالج قصير (٣ خطوات) يجمع بيانات المنشأة والعملة والمدير الأول،
      // ثم شاشة تجهيز تعرض المراحل الثلاث. هذا غير معالج البداية أدناه:
      // ذاك يظهر بعد الدخول لمنشأة قائمة، وهذا يُنشئ المنشأة نفسها.
      GoRoute(
        path: '/first-run',
        name: 'first_run',
        builder: (context, state) => FirstRunScreen(
          initial: state.extra is FirstRunPayload
              ? state.extra! as FirstRunPayload
              : null,
        ),
      ),
      GoRoute(
        path: '/first-run/processing',
        name: 'first_run_processing',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is! FirstRunPayload) {
            // لا بيانات ⇒ لا شيء يُنفَّذ: نعود للمعالج بدل شاشة معطّلة.
            return const FirstRunScreen();
          }
          return SetupProcessingScreen(payload: extra);
        },
      ),
      // معالج التهيئة المتدرّج: يبدأ تلقائياً بعد إنشاء المدير الأول، ومعالج
      // البداية (`/setup`) يوجّه إليه بدل لوحة التحكم. مسار مستقل كي لا
      // يتضخّم `/first-run` بثلاث مراحل تُحفظ كل واحدة على الخادم وحده.
      GoRoute(
        path: '/first-run/wizard',
        name: 'first_run_wizard',
        builder: (context, state) => const SetupWizardScreen(),
      ),

      // ============================================================
      // معالج البداية والجولة التعريفية - بدون sidebar (شاشة كاملة)
      // ============================================================
      GoRoute(
        path: '/setup',
        name: 'setup',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/setup/tour',
        name: 'setup_tour',
        builder: (context, state) => const SetupTourScreen(),
      ),

      // ============================================================
      // كل الصفحات الأخرى مع Sidebar
      // ============================================================
      ShellRoute(
        builder: (context, state, child) => MainShell(child: child),
        routes: [
          // لوحة التحكم (Dashboard)
          GoRoute(
            path: '/',
            name: 'dashboard',
            builder: (context, state) => const DashboardScreen(),
          ),

          // المساعد الذكي (AI Assistant)
          GoRoute(
            path: '/ai-assistant',
            name: 'ai_assistant',
            builder: (context, state) => const AiChatScreen(),
          ),

          // المحاسبة (Accounting)
          GoRoute(
            path: '/accounting/journal-dashboard',
            name: 'journal_dashboard',
            builder: (context, state) => const JournalDashboardScreen(),
          ),
          GoRoute(
            path: '/journal-entries',
            name: 'journal_entries',
            builder: (context, state) {
              // الفلاتر تصل من لوحة المحاسبة في الاستعلام فتُمرَّر للشاشة،
              // فتُطبَّق على الخادم من أول تحميل بدل قائمة كاملة.
              final query = state.uri.queryParameters;
              return JournalEntryListScreen(
                initialCurrency: query['currency'],
                initialFromDate: _parseQueryDate(query['from_date']),
                initialToDate: _parseQueryDate(query['to_date']),
                initialKind: query['kind'],
              );
            },
          ),
          GoRoute(
            path: '/journal-entries/create',
            name: 'create_journal_entry',
            builder: (context, state) => const CreateJournalEntryScreen(),
          ),
          GoRoute(
            path: '/journal-entries/:id',
            name: 'journal_entry_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return JournalEntryDetailScreen(entryId: id);
            },
          ),
          GoRoute(
            path: '/chart-of-accounts',
            name: 'chart_of_accounts',
            builder: (context, state) => const ChartOfAccountsScreen(),
          ),

          // العملاء (Customers)
          GoRoute(
            path: '/customers',
            name: 'customers',
            builder: (context, state) => const CustomersListScreen(),
          ),
          GoRoute(
            path: '/customers/create',
            name: 'create_customer',
            builder: (context, state) => const CustomerFormScreen(),
          ),
          GoRoute(
            path: '/customers/:id',
            name: 'edit_customer',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return CustomerFormScreen(customerId: id);
            },
          ),
          GoRoute(
            path: '/customers/:id/statement',
            name: 'customer_statement',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              final name = state.uri.queryParameters['name'] ?? '';
              return CustomerStatementScreen(customerId: id, customerName: name);
            },
          ),

          // الموردين (Suppliers)
          GoRoute(
            path: '/suppliers',
            name: 'suppliers',
            builder: (context, state) => const SuppliersListScreen(),
          ),
          GoRoute(
            path: '/suppliers/create',
            name: 'create_supplier',
            builder: (context, state) => const SupplierFormScreen(),
          ),
          GoRoute(
            path: '/suppliers/:id',
            name: 'edit_supplier',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return SupplierFormScreen(supplierId: id);
            },
          ),
          GoRoute(
            path: '/suppliers/:id/statement',
            name: 'supplier_statement',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              final name = state.uri.queryParameters['name'] ?? '';
              return SupplierStatementScreen(supplierId: id, supplierName: name);
            },
          ),

          // المنتجات (Products)
          GoRoute(
            path: '/products',
            name: 'products',
            builder: (context, state) => const ProductsListScreen(),
          ),
          GoRoute(
            path: '/products/create',
            name: 'create_product',
            builder: (context, state) => const ProductFormScreen(),
          ),
          GoRoute(
            path: '/products/:id',
            name: 'edit_product',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return ProductFormScreen(productId: id);
            },
          ),

          // تصنيفات المنتجات (Categories)
          GoRoute(
            path: '/categories',
            name: 'categories',
            builder: (context, state) => const CategoriesScreen(),
          ),

          // الفواتير (Invoicing)
          GoRoute(
            path: '/invoices',
            name: 'invoices',
            builder: (context, state) => const InvoiceListScreen(),
          ),
          GoRoute(
            path: '/invoices/create',
            name: 'create_invoice',
            builder: (context, state) => const InvoiceCreateScreen(),
          ),
          // يجب أن يسبق '/invoices/:id' كي لا يُطابق 'grid' كمعرّف فاتورة.
          GoRoute(
            path: '/invoices/grid',
            name: 'sales_grid',
            builder: (context, state) => const SalesGridScreen(),
          ),
          GoRoute(
            path: '/invoices/:id',
            name: 'invoice_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return InvoiceDetailScreen(invoiceId: id);
            },
          ),

          // الصناديق (Funds)
          GoRoute(
            path: '/funds',
            name: 'funds',
            builder: (context, state) => const FundListScreen(),
          ),
          GoRoute(
            path: '/funds/create',
            name: 'create_fund',
            builder: (context, state) => const FundFormScreen(),
          ),
          GoRoute(
            path: '/funds/transfer',
            name: 'fund_transfer',
            builder: (context, state) => const FundTransferScreen(),
          ),
          GoRoute(
            path: '/funds/:id/detail',
            name: 'fund_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              final name = state.uri.queryParameters['name'] ?? '';
              return FundDetailScreen(fundId: id, fundName: name);
            },
          ),
          GoRoute(
            path: '/funds/:id',
            name: 'edit_fund',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return FundFormScreen(fundId: id);
            },
          ),

          // المشتريات (Purchasing)
          GoRoute(
            path: '/purchase-orders',
            name: 'purchase_orders',
            builder: (context, state) => const PurchaseOrderListScreen(),
          ),
          GoRoute(
            path: '/purchase-orders/create',
            name: 'create_purchase_order',
            builder: (context, state) => const PurchaseOrderFormScreen(),
          ),
          GoRoute(
            path: '/purchase-orders/:id',
            name: 'purchase_order_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return PurchaseOrderFormScreen(orderId: id, readOnly: true);
            },
          ),
          // تعديل مسودة أمر الشراء — يتطلّب صلاحية إنشاء/تعديل أوامر الشراء.
          // بدون هذا المسار كانت شاشة العرض للقراءة فقط، فتعطّل الحفظ
          // و«اعتماد» و«إلغاء الأمر» كلياً من واجهة المستخدم.
          GoRoute(
            path: '/purchase-orders/:id/edit',
            name: 'edit_purchase_order',
            redirect: (context, state) {
              final auth = context.read<AuthProvider>();
              final allowed = auth.isSuperAdmin ||
                  auth.hasPermission('purchasing.create_order') ||
                  auth.hasPermission('modify_draft');
              if (!allowed) {
                return '/purchase-orders/${state.pathParameters['id']}';
              }
              return null;
            },
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return PurchaseOrderFormScreen(orderId: id);
            },
          ),

          // دورة المبيعات (Sales Cycle)
          GoRoute(
            path: '/sales/quotes',
            name: 'sales_quotations',
            builder: (context, state) => const QuotationListScreen(),
          ),
          GoRoute(
            path: '/sales/quotes/create',
            name: 'create_quotation',
            builder: (context, state) => const QuotationFormScreen(),
          ),
          GoRoute(
            path: '/sales/quotes/:id',
            name: 'quotation_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return QuotationFormScreen(quotationId: id, readOnly: true);
            },
          ),
          GoRoute(
            path: '/sales/orders',
            name: 'sales_orders',
            builder: (context, state) => const OrderListScreen(),
          ),
          GoRoute(
            path: '/sales/orders/create',
            name: 'create_sales_order',
            builder: (context, state) => const OrderFormScreen(),
          ),
          GoRoute(
            path: '/sales/orders/:id',
            name: 'sales_order_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return OrderFormScreen(orderId: id, readOnly: true);
            },
          ),
          GoRoute(
            path: '/sales/deliveries',
            name: 'sales_deliveries',
            builder: (context, state) => const DeliveryListScreen(),
          ),
          GoRoute(
            path: '/sales/deliveries/:id',
            name: 'delivery_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return DeliveryDetailScreen(deliveryId: id);
            },
          ),
          GoRoute(
            path: '/sales/picking',
            name: 'sales_picking',
            builder: (context, state) => const PickingListScreen(),
          ),
          GoRoute(
            path: '/sales/picking/:id',
            name: 'picking_grid',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return PickingGridScreen(pickingId: id);
            },
          ),
          GoRoute(
            path: '/sales/shipping',
            name: 'sales_shipping',
            builder: (context, state) => const ShippingBoardScreen(),
          ),

          // نقطة البيع (POS)
          GoRoute(
            path: '/pos',
            name: 'pos_screen',
            builder: (context, state) => const PosCartScreen(),
          ),
          GoRoute(
            path: '/pos/receipts',
            name: 'pos_receipts',
            builder: (context, state) => const PosReceiptsListScreen(),
          ),

          // المرتجعات (Returns)
          GoRoute(
            path: '/returns/sales',
            name: 'sales_returns',
            builder: (context, state) => const SalesReturnScreen(),
          ),
          GoRoute(
            path: '/returns/purchases',
            name: 'purchase_returns',
            builder: (context, state) => const PurchaseReturnScreen(),
          ),

          // الدفعات (Payments)
          GoRoute(
            path: '/payments',
            name: 'payments',
            builder: (context, state) => const PaymentListScreen(),
          ),
          GoRoute(
            path: '/payments/create',
            name: 'create_payment',
            builder: (context, state) => const PaymentFormScreen(),
          ),
          GoRoute(
            path: '/payments/:id',
            name: 'payment_detail',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return PaymentFormScreen(paymentId: id, readOnly: true);
            },
          ),

          // المستخدمين (Users)
          GoRoute(
            path: '/users',
            name: 'users',
            builder: (context, state) => const UsersListScreen(),
          ),
          GoRoute(
            path: '/users/create',
            name: 'create_user',
            builder: (context, state) => const UserFormScreen(),
          ),
          GoRoute(
            path: '/users/:id',
            name: 'edit_user',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return UserFormScreen(userId: id);
            },
          ),
          GoRoute(
            path: '/roles',
            name: 'roles',
            builder: (context, state) => const RolesScreen(),
          ),

          // التقارير (Reports)
          GoRoute(
            path: '/reports/trial-balance',
            name: 'trial_balance_report',
            builder: (context, state) => const TrialBalanceReportScreen(),
          ),
          GoRoute(
            path: '/reports/income-statement',
            name: 'income_statement',
            builder: (context, state) => const IncomeStatementScreen(),
          ),
          GoRoute(
            path: '/reports/balance-sheet',
            name: 'balance_sheet',
            builder: (context, state) => const BalanceSheetScreen(),
          ),

          // سير العمل والاعتمادات (Workflows & Approvals)
          GoRoute(
            path: '/workflows',
            name: 'workflows',
            builder: (context, state) => const WorkflowsScreen(),
          ),
          GoRoute(
            path: '/approvals',
            name: 'approvals',
            builder: (context, state) => const ApprovalsScreen(),
          ),

          // الإشعارات (Notifications)
          GoRoute(
            path: '/notifications',
            name: 'notifications',
            builder: (context, state) => const NotificationsScreen(),
          ),

          // سجل التدقيق (Audit)
          GoRoute(
            path: '/audit',
            name: 'audit',
            builder: (context, state) => const AuditScreen(),
          ),

          // العملات والمواقع (Currencies, Sites, Centers)
          GoRoute(
            path: '/currencies',
            name: 'currencies',
            builder: (context, state) => const CurrenciesScreen(),
          ),
          GoRoute(
            path: '/sites',
            name: 'sites',
            builder: (context, state) => const SitesScreen(),
          ),
          GoRoute(
            path: '/centers',
            name: 'centers',
            builder: (context, state) => const CentersScreen(),
          ),
          GoRoute(
            path: '/projects',
            name: 'projects',
            builder: (context, state) => const ProjectsScreen(),
          ),
          GoRoute(
            path: '/projects/:projectId/accounting',
            name: 'project_accounting',
            builder: (context, state) => ProjectAccountingScreen(
              projectId: state.pathParameters['projectId']!,
            ),
          ),

          // M3.3 / M3.5 — Purchasing receiving & Manufacturing (MRP)
          GoRoute(
            path: '/purchase/grn',
            name: 'grn_entry',
            builder: (context, state) => GrnEntryScreen(
              orderId: state.uri.queryParameters['orderId'],
            ),
          ),
          GoRoute(
            path: '/purchase/matching',
            name: 'purchase_matching',
            builder: (context, state) => const MatchingGridScreen(),
          ),
          GoRoute(
            path: '/manufacturing/boms',
            name: 'bom_editor',
            builder: (context, state) => const BomEditorScreen(),
          ),
          GoRoute(
            path: '/manufacturing/work-orders',
            name: 'work_orders',
            builder: (context, state) => const WorkOrderBoardScreen(),
          ),
          GoRoute(
            path: '/manufacturing/planning',
            name: 'manufacturing_planning',
            builder: (context, state) => const PlanningGridScreen(),
          ),
          GoRoute(
            path: '/manufacturing/variance',
            name: 'manufacturing_variance',
            builder: (context, state) => const VarianceReportScreen(),
          ),

          // M3.8 — HR / Payroll
          GoRoute(
            path: '/hr/payroll',
            name: 'hr_payroll',
            builder: (context, state) => const PayrollScreen(),
          ),
          GoRoute(
            path: '/hr/timesheets',
            name: 'hr_timesheets',
            builder: (context, state) => const TimesheetScreen(),
          ),
          GoRoute(
            path: '/hr/leave-requests',
            name: 'hr_leave_requests',
            builder: (context, state) => const LeaveRequestsScreen(),
          ),

          // M3.10 — Excel Interop
          GoRoute(
            path: '/interop/import',
            name: 'interop_import',
            builder: (context, state) => const ImportWizardScreen(),
          ),
          GoRoute(
            path: '/interop/api-console',
            name: 'interop_api_console',
            builder: (context, state) => const ApiConsoleScreen(),
          ),
          GoRoute(
            path: '/branches',
            name: 'branches',
            builder: (context, state) => const BranchesScreen(),
          ),

          // الأصول الثابتة والمخزون (Assets & Inventory)
          GoRoute(
            path: '/assets',
            name: 'assets',
            builder: (context, state) => const AssetsScreen(),
          ),
          GoRoute(
            path: '/inventory',
            name: 'inventory',
            builder: (context, state) => const InventoryScreen(),
          ),
          GoRoute(
            path: '/inventory/item-card',
            name: 'item_stock_card',
            builder: (context, state) => ItemStockCardScreen(
              initialProductId: state.uri.queryParameters['productId'],
            ),
          ),

          // المحاسبة الإضافية (Additional Accounting)
          GoRoute(
            path: '/fiscal-periods',
            name: 'fiscal_periods',
            builder: (context, state) => const FiscalPeriodsScreen(),
          ),
          GoRoute(
            path: '/recurring-entries',
            name: 'recurring_entries',
            builder: (context, state) => const RecurringEntriesScreen(),
          ),

          // الحزمة المتقدمة الثانية: الشيكات والأصول الثابتة والرواتب
          GoRoute(
            path: '/cheques',
            name: 'cheques',
            builder: (context, state) => const ChequesScreen(),
          ),
          GoRoute(
            path: '/fixed-assets',
            name: 'fixed_assets',
            builder: (context, state) => const FixedAssetsScreen(),
          ),
          GoRoute(
            path: '/fixed-assets/:id',
            name: 'fixed_asset_detail',
            builder: (context, state) => FixedAssetDetailScreen(
              assetId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/payroll',
            name: 'payroll',
            builder: (context, state) => const PayrollManagementScreen(),
          ),
          GoRoute(
            path: '/payroll/runs/:id',
            name: 'payroll_run_detail',
            builder: (context, state) => PayrollRunDetailScreen(
              runId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/accounts/create',
            name: 'create_account',
            builder: (context, state) {
              final parent = state.uri.queryParameters['parent'];
              return AccountFormScreen(parentCode: parent);
            },
          ),
          GoRoute(
            path: '/accounts/:code/edit',
            name: 'edit_account',
            builder: (context, state) {
              final code = state.pathParameters['code']!;
              return AccountFormScreen(accountCode: code);
            },
          ),
          GoRoute(
            path: '/general-ledger',
            name: 'general_ledger',
            builder: (context, state) => const GeneralLedgerScreen(),
          ),
          GoRoute(
            path: '/opening-balances',
            name: 'opening_balances',
            builder: (context, state) => const OpeningBalancesScreen(),
          ),

          // التقارير الإضافية (Additional Reports)
          GoRoute(
            path: '/reports/cash-flow',
            name: 'cash_flow',
            builder: (context, state) => const CashFlowScreen(),
          ),
          GoRoute(
            path: '/reports/aging',
            name: 'aging_report',
            builder: (context, state) => const AgingReportScreen(),
          ),
          GoRoute(
            path: '/reports/reconciliation',
            name: 'reconciliation',
            builder: (context, state) => const ReconciliationScreen(),
          ),
          GoRoute(
            path: '/reports/budgets',
            name: 'budgets',
            builder: (context, state) => const BudgetsScreen(),
          ),

          // الملف الشخصي (Profile)
          GoRoute(
            path: '/profile',
            name: 'profile',
            builder: (context, state) => const ProfileScreen(),
          ),

          // الإعدادات (Settings)
          GoRoute(
            path: '/settings',
            name: 'settings',
            builder: (context, state) => const SettingsScreen(),
          ),
          GoRoute(
            path: '/import-center',
            name: 'import_center',
            builder: (context, state) => const ImportCenterScreen(),
          ),

          // صفحة 404 (غير موجودة)
          // `:path` يطابق مقطعاً واحداً فقط، لذا نضيف مساراً ثانياً
          // بمسارات متداخلة. كلاهما داخل ShellRoute لذا نمرّر embedded: true
          // كي لا يتكرر Scaffold و AppBar مع MainShell.
          GoRoute(
            path: '/:path',
            name: 'not_found',
            builder: (context, state) => NotFoundScreen(
              attemptedLocation: state.uri.toString(),
              embedded: true,
            ),
          ),
          GoRoute(
            path: '/:path/:sub',
            name: 'not_found_nested',
            builder: (context, state) => NotFoundScreen(
              attemptedLocation: state.uri.toString(),
              embedded: true,
            ),
          ),
        ],
      ),
    ],
  );

  // §2.3 الصلاحيات المطلوبة لفتح كل قسم.
  //
  // الفرق بين هذه الدالة والقائمة الجانبية: القائمة تُخفي، وهذه تمنع الوصول.
  // كان هذا الحرس يغطي المحاسبة والتقارير والإدارة فقط، فبقي `/pos` و`/invoices`
  // و`/inventory` و`/purchasing` مفتوحةً بالرابط لأي مستخدم داخل — وهو ما لم
  // يكن يظهر عيبُه لأن الشاشات لم تكن تُخفى قبلاً أيضاً. بعد إخفاء القائمة صار
  // لازماً أن يمنع الحرس ما يمنعه الإخفاء، وإلا صار الإخفاء تشويشاً: المستخدم
  // لا يرى الرابط، لكنه يصل إليه بأي إشارة قديمة أو عنوان محفوظ.
  //
  // المسارات غير المذكورة "أساسية": لوحة القيادة، الملف الشخصي، الإشعارات،
  // المساعد الذكي — لا تحتاج صلاحية لأنها شخصية لا تنتمي لقسم محاسبي.
  ///
  /// عامة (لا `_`) ليتمكن اختبار `route_permission_test.dart` من تثبيت الخريطة:
  /// خطأ صامت هنا — مسار يفلت من الحرس — لا يظهر في أي مكان آخر.
  static List<String>? requiredPermissionsFor(String route) {
    if (route.startsWith('/accounting/journal-dashboard') ||
        route.startsWith('/journal-entries') ||
        route.startsWith('/general-ledger') ||
        route.startsWith('/chart-of-accounts') ||
        route.startsWith('/fiscal-periods') ||
        route.startsWith('/recurring-entries') ||
        route.startsWith('/opening-balances') ||
        route.startsWith('/accounts') ||
        route.startsWith('/reports/')) {
      return ['post_entry', 'manage_accounts'];
    }
    if (route.startsWith('/cheques') ||
        route.startsWith('/fixed-assets') ||
        route.startsWith('/payroll')) {
      return [
        'view_cheques',
        'assets.run_depreciation',
        'view_payroll',
        'system_config',
      ];
    }
    // ── المبيعات ونقاط البيع ──
    if (route.startsWith('/pos')) {
      return ['pos.sell', 'pos.open_session', 'pos.view_sales'];
    }
    if (route.startsWith('/invoices')) {
      return ['invoicing.view_invoice', 'invoicing.create_invoice'];
    }
    if (route.startsWith('/sales')) {
      return [
        'sales.view_quotation',
        'sales.view_order',
        'sales.view_delivery',
        'sales.view_picking',
        'sales.view_shipping',
      ];
    }
    if (route.startsWith('/returns/sales')) {
      return ['invoicing.return_invoice', 'pos.return'];
    }
    // ── المشتريات والمخزون ──
    if (route.startsWith('/purchase-orders') ||
        route.startsWith('/purchase/')) {
      return [
        'purchasing.view_order',
        'purchasing.create_order',
        'purchasing.receive_order',
        'purchasing.post_order',
      ];
    }
    if (route.startsWith('/returns/purchases')) {
      return ['purchasing.return_order'];
    }
    if (route.startsWith('/inventory')) {
      return ['inventory.create_movement', 'products.view_product'];
    }
    if (route.startsWith('/products') || route.startsWith('/categories')) {
      return ['products.view_product', 'products.create_product'];
    }
    // ── العملاء والموردون والخزينة ──
    if (route.startsWith('/customers')) {
      return ['customers.view_customer', 'customers.create_customer'];
    }
    if (route.startsWith('/suppliers')) {
      return ['suppliers.view_supplier', 'suppliers.create_supplier'];
    }
    if (route.startsWith('/funds')) {
      return ['funds.view_fund', 'funds.deposit', 'funds.withdraw'];
    }
    if (route.startsWith('/payments')) {
      return ['payments.view_payment', 'payments.create_payment'];
    }
    // ── الموارد البشرية والتصنيع والتشغيل البيني ──
    //
    // `hr.py` و`manufacturing.py` و`interop.py` لا تفرض صلاحية على الخادم بعد
    // (مذكور في التقرير كفجوة). نُقيّد الواجهة بأقرب رمز موجود حتى لا يفتح
    // مستخدمٌ عادي شاشات لا تخصّه، مع علمنا أن الحجب الحقيقي يحتاج تعديل
    // الخادم لاحقاً.
    if (route.startsWith('/hr')) {
      return ['view_payroll', 'system_config'];
    }
    if (route.startsWith('/manufacturing') ||
        route.startsWith('/interop')) {
      return ['system_config'];
    }
    if (route.startsWith('/assets') ||
        route.startsWith('/currencies') ||
        route.startsWith('/sites') ||
        route.startsWith('/centers') ||
        route.startsWith('/projects') ||
        route.startsWith('/branches') ||
        route.startsWith('/import-center') ||
        route.startsWith('/settings')) {
      return ['system_config'];
    }
    if (route.startsWith('/workflows') ||
        route.startsWith('/approvals')) {
      return ['create_draft', 'system_config'];
    }
    if (route.startsWith('/users') ||
        route.startsWith('/roles') ||
        route.startsWith('/audit')) {
      return ['manage_users'];
    }
    return null;
  }
}

/// تحويل تاريخ من استعلام الرابط (YYYY-MM-DD) إلى DateTime، وإلا null.
///
/// نستعمل `DateTime.tryParse` لأنه لا يرمي استثناءً على رابط قديم أو مشوّه،
/// فلا تتعطل شاشة القيود بسبب معامل رابط.
DateTime? _parseQueryDate(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}
