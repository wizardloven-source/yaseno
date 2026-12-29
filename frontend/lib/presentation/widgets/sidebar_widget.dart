// ============================================================================
// SidebarWidget — القائمة الجانبية الرئيسية (RTL)
// ============================================================================
// بنية ثماني مجموعات منطقية قابلة للطي:
//   1. لوحة القيادة            5. العملاء والموردون والخزينة
//   2. المحاسبة والمالية       6. الأصول والرواتب والمشاريع
//   3. المبيعات ونقاط البيع    7. التقارير المالية
//   4. المشتريات والمخزون      8. الإدارة والإعدادات
// المجموعة التي تحتوي المسار الحالي تُفتح تلقائياً، وحالة الطي تُحفظ بين
// التنقلات. تظهر العناصر حسب صلاحيات المستخدم فقط.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../services/module_visibility.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/app_version.dart';
import '../providers/auth_provider.dart';
import 'app_dialog.dart';

/// عنصر داخل مجموعة في القائمة الجانبية.
class _SidebarItem {
  final IconData icon;
  final String label;
  final String route;

  const _SidebarItem(this.icon, this.label, this.route);
}

/// مجموعة منطقية في القائمة الجانبية.
class _SidebarGroup {
  final String id;
  final String title;
  final IconData icon;
  final List<_SidebarItem> items;

  const _SidebarGroup({
    required this.id,
    required this.title,
    required this.icon,
    required this.items,
  });
}

class SidebarWidget extends StatefulWidget {
  final String currentRoute;

  const SidebarWidget({super.key, required this.currentRoute});

  @override
  State<SidebarWidget> createState() => _SidebarWidgetState();
}

class _SidebarWidgetState extends State<SidebarWidget> {
  /// المجموعات المفتوحة حالياً (تُحفظ أثناء الجلسة).
  late Set<String> _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = {_groupForRoute(widget.currentRoute)};
    ModuleVisibility.instance.addListener(_onVisibilityChanged);
  }

  void _onVisibilityChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ModuleVisibility.instance.removeListener(_onVisibilityChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SidebarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentRoute != widget.currentRoute) {
      final groupId = _groupForRoute(widget.currentRoute);
      if (groupId.isNotEmpty) _expanded.add(groupId);
    }
  }

  // ─────────────────────── تعريف المجموعات ───────────────────────

  List<_SidebarGroup> _groups(BuildContext context) {
    return [
      // ══ 2. المحاسبة والمالية ══
      _SidebarGroup(
        id: 'accounting',
        title: 'المحاسبة والمالية',
        icon: Icons.menu_book_outlined,
        items: [
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(Icons.dashboard_outlined, 'لوحة المحاسبة',
                '/accounting/journal-dashboard'),
          if (_canShow(context, ['post_entry', 'create_entry']))
            const _SidebarItem(
                Icons.post_add_outlined, 'قيود اليومية', '/journal-entries'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.account_tree_outlined, 'دليل الحسابات', '/chart-of-accounts'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.library_books_outlined, 'دفتر الأستاذ العام', '/general-ledger'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.flag_outlined, 'الأرصدة الافتتاحية', '/opening-balances'),
          if (_canShow(context, ['post_entry', 'open_period', 'close_period']))
            const _SidebarItem(
                Icons.calendar_month_outlined, 'الفترات المالية', '/fiscal-periods'),
          if (_canShow(context, ['post_entry', 'create_entry']))
            const _SidebarItem(
                Icons.repeat_outlined, 'القيود المتكررة', '/recurring-entries'),
        ],
      ),

      // ══ 3. المبيعات ونقاط البيع ══
      // كل عنصر هنا مقيّد برمز الصلاحية الحقيقي الذي يفرضه الخادم على
      // الراوتر المقابل (`api_routers\pos.py` و`sales.py` و`invoices.py`).
      // قبل ذلك كان هذا القسم — وهو الأكثر استخداماً — ظاهراً للجميع،
      // فيرى محاسبٌ أو مدقّقٌ شاشات لا يملك صلاحيتها ويصطدم بـ403 عند
      // أول ضغطة. الإخفاء هنا لا يُغني عن حرس الراوتر؛ الخادم يبقى الحاكم.
      _SidebarGroup(
        id: 'sales',
        title: 'المبيعات ونقاط البيع',
        icon: Icons.point_of_sale_outlined,
        items: [
          if (_canShow(context, ['pos.sell', 'pos.open_session', 'pos.view_sales']))
            const _SidebarItem(Icons.point_of_sale, 'نقطة البيع', '/pos'),
          if (_canShow(context, ['pos.view_sales', 'pos.sell']))
            const _SidebarItem(Icons.receipt_outlined, 'إيصالات نقطة البيع',
                '/pos/receipts'),
          if (_canShow(context, ['invoicing.view_invoice', 'invoicing.create_invoice']))
            const _SidebarItem(Icons.receipt_long_outlined, 'الفواتير', '/invoices'),
          if (_canShow(context, ['sales.view_quotation', 'sales.create_quotation']))
            const _SidebarItem(Icons.request_quote_outlined, 'عروض الأسعار',
                '/sales/quotes'),
          if (_canShow(context, ['sales.view_order', 'sales.create_order']))
            const _SidebarItem(Icons.shopping_bag_outlined, 'أوامر البيع',
                '/sales/orders'),
          if (_canShow(context, ['sales.view_delivery', 'sales.create_delivery']))
            const _SidebarItem(Icons.local_shipping_outlined, 'أذون التسليم',
                '/sales/deliveries'),
          if (_canShow(context, ['sales.view_picking', 'sales.pick_picking']))
            const _SidebarItem(Icons.inventory_outlined, 'أوامر التحضير',
                '/sales/picking'),
          if (_canShow(context, ['sales.view_shipping', 'sales.create_shipping']))
            const _SidebarItem(Icons.rocket_launch_outlined, 'الشحن',
                '/sales/shipping'),
          if (_canShow(context, ['invoicing.return_invoice', 'pos.return']))
            const _SidebarItem(Icons.assignment_return_outlined,
                'مرتجعات المبيعات', '/returns/sales'),
        ],
      ),

      // ══ 4. المشتريات والمخزون ══
      _SidebarGroup(
        id: 'purchasing',
        title: 'المشتريات والمخزون',
        icon: Icons.warehouse_outlined,
        items: [
          if (_canShow(
              context, ['purchasing.view_order', 'purchasing.create_order']))
            const _SidebarItem(Icons.add_shopping_cart, 'أوامر الشراء',
                '/purchase-orders'),
          if (_canShow(context, ['purchasing.receive_order']))
            const _SidebarItem(Icons.move_to_inbox_outlined, 'استلام البضاعة',
                '/purchase/grn'),
          if (_canShow(context, ['purchasing.view_order', 'purchasing.post_order']))
            const _SidebarItem(Icons.compare_arrows, 'مطابقة الفواتير',
                '/purchase/matching'),
          if (_canShow(context, ['purchasing.return_order']))
            const _SidebarItem(Icons.keyboard_return_outlined,
                'مرتجعات المشتريات', '/returns/purchases'),
          if (_canShow(context, ['inventory.create_movement', 'products.view_product']))
            const _SidebarItem(Icons.warehouse, 'المخزون', '/inventory'),
          if (_canShow(context, ['inventory.create_movement', 'products.view_product']))
            const _SidebarItem(Icons.style_outlined, 'كشف حركة الصنف',
                '/inventory/item-card'),
          if (_canShow(context, ['products.view_product', 'products.create_product']))
            const _SidebarItem(Icons.inventory_2_outlined, 'المنتجات', '/products'),
          if (_canShow(context, ['products.view_product', 'products.create_product']))
            const _SidebarItem(Icons.category_outlined, 'التصنيفات', '/categories'),
        ],
      ),

      // ══ 5. العملاء والموردون والخزينة ══
      _SidebarGroup(
        id: 'partners',
        title: 'العملاء والموردون والخزينة',
        icon: Icons.handshake_outlined,
        items: [
          if (_canShow(context, ['customers.view_customer', 'customers.create_customer']))
            const _SidebarItem(Icons.people_outline, 'العملاء', '/customers'),
          if (_canShow(
              context, ['suppliers.view_supplier', 'suppliers.create_supplier']))
            const _SidebarItem(Icons.local_shipping_outlined, 'الموردون',
                '/suppliers'),
          if (_canShow(context, ['funds.view_fund', 'funds.deposit', 'funds.withdraw']))
            const _SidebarItem(
                Icons.account_balance_wallet_outlined, 'الصناديق', '/funds'),
          if (_canShow(context, ['payments.view_payment', 'payments.create_payment']))
            const _SidebarItem(Icons.payments_outlined, 'المدفوعات', '/payments'),
          if (_canShow(context, ['view_cheques', 'system_config']))
            const _SidebarItem(Icons.savings_outlined, 'الشيكات', '/cheques'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(
                Icons.currency_exchange, 'العملات', '/currencies'),
        ],
      ),

      // ══ 6. الأصول والرواتب والمشاريع ══
      _SidebarGroup(
        id: 'assets_hr',
        title: 'الأصول والرواتب والمشاريع',
        icon: Icons.business_outlined,
        items: [
          if (_canShow(context, ['assets.run_depreciation', 'system_config']))
            const _SidebarItem(Icons.business, 'الأصول الثابتة', '/fixed-assets'),
          if (_canShow(context, ['system_config', 'post_entry']))
            const _SidebarItem(Icons.apartment, 'سجل الأصول', '/assets'),
          if (_canShow(context, ['view_payroll', 'system_config']))
            const _SidebarItem(Icons.badge_outlined, 'الرواتب والسلف', '/payroll'),
          // شاشات `/hr/*` لا تفرض عليها `api_routers\hr.py` أي صلاحية على
          // الخادم بعد. نُقيّدها هنا برموز الرواتب لأنها الشاشات الأقرب
          // موضوعاً، مع تسجيل الفجوة في التقرير: الحجب في الواجهة وحده
          // ليس أماناً، والمطلوب لاحقاً فرض `payroll.view_payroll` هناك.
          if (_canShow(context, ['view_payroll', 'system_config']))
            const _SidebarItem(Icons.payments, 'مسير الرواتب', '/hr/payroll'),
          if (_canShow(context, ['view_payroll', 'system_config']))
            const _SidebarItem(Icons.schedule, 'سجلات الدوام', '/hr/timesheets'),
          if (_canShow(context, ['view_payroll', 'system_config']))
            const _SidebarItem(Icons.beach_access_outlined, 'طلبات الإجازة',
                '/hr/leave-requests'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.work_outline, 'المشاريع', '/projects'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(
                Icons.account_tree_outlined, 'قوائم المواد (BOM)', '/manufacturing/boms'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.precision_manufacturing_outlined,
                'أوامر التصنيع', '/manufacturing/work-orders'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.calendar_view_month, 'تخطيط الإنتاج',
                '/manufacturing/planning'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(
                Icons.insights, 'انحرافات التصنيع', '/manufacturing/variance'),
        ],
      ),

      // ══ 7. التقارير المالية ══
      _SidebarGroup(
        id: 'reports',
        title: 'التقارير المالية',
        icon: Icons.pie_chart_outline,
        items: [
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.balance_outlined, 'ميزان المراجعة', '/reports/trial-balance'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(Icons.show_chart, 'قائمة الدخل',
                '/reports/income-statement'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(Icons.assessment_outlined, 'الميزانية العمومية',
                '/reports/balance-sheet'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(Icons.water_drop_outlined, 'التدفقات النقدية',
                '/reports/cash-flow'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.hourglass_bottom_outlined, 'أعمار الديون', '/reports/aging'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(Icons.rule_outlined, 'المطابقة البنكية',
                '/reports/reconciliation'),
          if (_canShow(context, ['post_entry', 'manage_accounts']))
            const _SidebarItem(
                Icons.donut_large, 'الموازنات التقديرية', '/reports/budgets'),
        ],
      ),

      // ══ 8. الإدارة والإعدادات ══
      _SidebarGroup(
        id: 'admin',
        title: 'الإدارة والإعدادات',
        icon: Icons.admin_panel_settings_outlined,
        items: [
          if (_canShow(context, ['manage_users']))
            const _SidebarItem(Icons.group_outlined, 'المستخدمون', '/users'),
          if (_canShow(context, ['manage_users']))
            const _SidebarItem(Icons.security, 'الأدوار والصلاحيات', '/roles'),
          if (_canShow(context, ['manage_users']))
            const _SidebarItem(Icons.history, 'سجل التدقيق', '/audit'),
          if (_canShow(context, ['create_draft']))
            const _SidebarItem(Icons.approval_outlined, 'الموافقات', '/approvals'),
          if (_canShow(context, ['create_draft', 'system_config']))
            const _SidebarItem(Icons.account_tree, 'مسارات العمل', '/workflows'),
          const _SidebarItem(Icons.notifications_outlined, 'الإشعارات',
              '/notifications'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.store_outlined, 'الفروع', '/branches'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.location_city_outlined, 'المراكز', '/centers'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.place_outlined, 'المواقع', '/sites'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.upload_file_outlined, 'مركز الاستيراد',
                '/import-center'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.table_view, 'معالج الاستيراد', '/interop/import'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.api, 'وحدة التكامل', '/interop/api-console'),
          const _SidebarItem(Icons.person_outline, 'الملف الشخصي', '/profile'),
          if (_canShow(context, ['system_config']))
            const _SidebarItem(Icons.settings_outlined, 'الإعدادات', '/settings'),
        ],
      ),
    ];
  }

  /// معرّف المجموعة التي تنتمي إليها الصفحة الحالية.
  String _groupForRoute(String route) {
    if (route == '/') return '';
    const map = <String, String>{
      'accounting': '/accounting/journal-dashboard,/journal-entries,'
          '/chart-of-accounts,/general-ledger,'
          '/opening-balances,/fiscal-periods,/recurring-entries,/accounts',
      'sales': '/pos,/invoices,/sales,/returns/sales',
      'purchasing': '/purchase-orders,/purchase,/returns/purchases,/inventory,'
          '/products,/categories',
      'partners': '/customers,/suppliers,/funds,/payments,/cheques,/currencies',
      'assets_hr': '/fixed-assets,/assets,/payroll,/hr,/projects,/manufacturing',
      'reports': '/reports',
      'admin': '/users,/roles,/audit,/approvals,/workflows,/notifications,'
          '/branches,/centers,/sites,/import-center,/interop,/profile,/settings',
    };
    for (final entry in map.entries) {
      for (final prefix in entry.value.split(',')) {
        if (route == prefix || route.startsWith('$prefix/')) return entry.key;
      }
    }
    return '';
  }

  bool _isRouteActive(String route) =>
      widget.currentRoute == route ||
      (route != '/' && widget.currentRoute.startsWith('$route/'));

  // القائمة الجانبية تُبسط لكل أنواع الشركات (§2.3 Modular):
  // المؤسسات ترى كل الأقسام المتقدمة، والدكان الصغير يرى المصرّح به فقط.
  bool _canShow(BuildContext context, List<String> required) {
    final auth = context.watch<AuthProvider>();
    if (auth.isSuperAdmin) return true;
    if (auth.hasPermission('manage_users')) return true;
    if (required.isEmpty) return true;
    return auth.hasAnyPermission(required);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final auth = context.watch<AuthProvider>();

    // القائمة الجانبية سوداء عالية التباين في الوضعين (نهاري/داكن).
    return Container(
      width: AppDimens.sidebarWidth,
      decoration: const BoxDecoration(
        color: AppColors.sidebarBackground,
        boxShadow: [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 14,
            offset: Offset(2, 0),
          ),
        ],
      ),
      child: Column(
        children: [
          _buildHeader(isDark),
          _buildUserCard(context, isDark, auth),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 8),
              children: [
                // ══ 1. لوحة القيادة ══
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                  child: _buildMenuItem(
                    context,
                    icon: Icons.dashboard_outlined,
                    label: 'لوحة القيادة',
                    route: '/',
                    isSelected: widget.currentRoute == '/',
                  ),
                ),
                // ══ 2. المساعد الذكي ══
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
                  child: _buildMenuItem(
                    context,
                    icon: Icons.auto_awesome,
                    label: 'المساعد الذكي',
                    route: '/ai-assistant',
                    isSelected: widget.currentRoute == '/ai-assistant',
                  ),
                ),
                for (final group in _groups(context))
                  if (group.items.isNotEmpty) _buildGroup(context, group, isDark),
              ],
            ),
          ),
          _buildFooter(context, isDark),
        ],
      ),
    );
  }

  // ─────────────────────── الرأس ───────────────────────

  Widget _buildHeader(bool isDark) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1E3A8A), AppColors.sidebarBackgroundSolid],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            ),
            child: const Icon(Icons.account_balance, size: 24, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'YAseen ERP',
                  style: AppTextStyles.titleMedium.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  'نظام محاسبي متكامل',
                  style: AppTextStyles.labelSmall.copyWith(
                    color: Colors.white.withValues(alpha: 0.72),
                    fontSize: 10.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────── بطاقة المستخدم ───────────────────────

  Widget _buildUserCard(BuildContext context, bool isDark, AuthProvider auth) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.sidebarHover,
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          border: Border.all(
            color: AppColors.sidebarDivider,
            width: 0.8,
          ),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 15,
              backgroundColor: AppColors.primaryFor(context),
              child: const Icon(Icons.person, color: Colors.white, size: 17),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    auth.username ?? 'مدير النظام',
                    style: AppTextStyles.labelLarge.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.sidebarText,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    (auth.user?['email'] as String?)?.isNotEmpty == true
                        ? auth.user!['email'] as String
                        : (auth.roles.isNotEmpty ? auth.roles.first : 'مستخدم'),
                    style: AppTextStyles.labelSmall.copyWith(
                      fontSize: 10,
                      color: AppColors.sidebarTextMuted,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Tooltip(
              message: 'تسجيل الخروج',
              child: InkWell(
                onTap: () => _confirmLogout(context),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                child: const Padding(
                  padding: EdgeInsets.all(5),
                  child: Icon(
                    Icons.logout,
                    size: 17,
                    color: AppColors.sidebarTextMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────── مجموعة قابلة للطي ───────────────────────

  Widget _buildGroup(BuildContext context, _SidebarGroup group, bool isDark) {
    final isOpen = _expanded.contains(group.id);
    final hasActive = group.items.any((it) => _isRouteActive(it.route));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(
          height: 1,
          thickness: 0.6,
          color: AppColors.sidebarDivider,
        ),
        InkWell(
          onTap: () => setState(() {
            if (isOpen) {
              _expanded.remove(group.id);
            } else {
              _expanded.add(group.id);
            }
          }),
          child: Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Icon(
                  group.icon,
                  size: 17,
                  color: hasActive
                      ? AppColors.sidebarText
                      : AppColors.sidebarSectionHeader,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    group.title,
                    style: AppTextStyles.labelMedium.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.1,
                      color: hasActive
                          ? AppColors.sidebarText
                          : AppColors.sidebarSectionHeader,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                AnimatedRotation(
                  turns: isOpen ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: const Icon(
                    Icons.expand_more,
                    size: 16,
                    color: AppColors.sidebarSectionHeader,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox(width: double.infinity, height: 0),
          secondChild: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in group.items)
                if (!ModuleVisibility.instance.isHidden(item.route))
                  _buildMenuItem(
                    context,
                    icon: item.icon,
                    label: item.label,
                    route: item.route,
                    isSelected: _isRouteActive(item.route),
                  ),
            ],
          ),
          crossFadeState:
              isOpen ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: const Duration(milliseconds: 170),
          sizeCurve: Curves.easeOutCubic,
        ),
      ],
    );
  }

  // ─────────────────────── عنصر قائمة ───────────────────────

  Widget _buildMenuItem(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String route,
    bool isSelected = false,
    bool enabled = true,
  }) {
    // القائمة سوداء دائماً: النشط أبيض على أزرق داكن، وغيره أبيض/رمادي فاتح.
    final Color iconColor = isSelected
        ? AppColors.sidebarIconSelected
        : enabled
            ? AppColors.sidebarIcon
            : AppColors.sidebarTextMuted;
    final Color textColor = isSelected
        ? AppColors.sidebarTextSelected
        : enabled
            ? AppColors.sidebarText
            : AppColors.sidebarTextMuted;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0.5),
      child: Material(
        color: isSelected ? AppColors.sidebarSelected : Colors.transparent,
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        child: InkWell(
          onTap: enabled
              ? () {
                  if (route != widget.currentRoute) context.go(route);
                }
              : null,
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          hoverColor: AppColors.sidebarHover,
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Icon(icon, size: 17, color: iconColor),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    label,
                    style: AppTextStyles.navItem.copyWith(
                      color: textColor,
                      fontSize: 12.5,
                      fontWeight:
                          isSelected ? FontWeight.w700 : FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
                if (isSelected)
                  Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                      color: AppColors.sidebarAccent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────────── التذييل ───────────────────────

  Widget _buildFooter(BuildContext context, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(
            color: AppColors.sidebarDivider,
            width: 0.6,
          ),
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.sidebarSelected,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  AppVersion.short,
                  style: AppTextStyles.labelSmall.copyWith(
                    fontSize: 9.5,
                    color: AppColors.sidebarText,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'YAseen ERP © 2026',
                style: AppTextStyles.labelSmall.copyWith(
                  fontSize: 9.5,
                  color: AppColors.sidebarSectionHeader,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ─────────────────────── تسجيل الخروج ───────────────────────

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await AppDialog.confirm(
      context,
      title: 'تسجيل الخروج',
      message: 'هل تريد إنهاء الجلسة الحالية؟ ستحتاج إلى إدخال بياناتك للدخول مجدداً.',
      confirmLabel: 'تسجيل الخروج',
      icon: Icons.logout,
      danger: true,
    );
    if (ok != true || !context.mounted) return;
    final auth = context.read<AuthProvider>();
    await auth.logout();
    if (context.mounted) context.go('/login');
  }
}
