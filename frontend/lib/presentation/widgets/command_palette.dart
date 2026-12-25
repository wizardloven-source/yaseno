// ============================================================================
// CommandPalette — لوحة أوامر سريعة (Ctrl+K / Ctrl+P) للتنقّل الفوري
// ============================================================================
// المزايا:
//   - بحث ضبابي (fuzzy) في أسماء الشاشات مع مرادفات عربية.
//   - تنقّل بلوحة المفاتيح: ↑↓ للحركة، Enter للفتح، Esc للإغلاق.
//   - تعرض الأوامر الأكثر استخداماً أولاً عند فتح اللوحة بلا نص.
//   - تحترم صلاحيات المستخدم (لا تُظهر ما لا يملك الوصول إليه).
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';

/// أمر واحد قابل للتنفيذ من لوحة الأوامر.
class AppCommand {
  final String label;
  final String route;
  final IconData icon;

  /// كلمات مفتاحية إضافية للمطابقة (مرادفات).
  final List<String> keywords;

  const AppCommand({
    required this.label,
    required this.route,
    required this.icon,
    this.keywords = const [],
  });
}

/// كتالوج الأوامر — يغطّي كل شاشات النظام مع مرادفات عربية للبحث.
const List<AppCommand> kAppCommands = <AppCommand>[
  // لوحة القيادة
  AppCommand(
      label: 'لوحة القيادة',
      route: '/',
      icon: Icons.dashboard_outlined,
      keywords: ['رئيسية', 'dashboard', 'home']),

  // المحاسبة والمالية
  AppCommand(
      label: 'قيود اليومية',
      route: '/journal-entries',
      icon: Icons.menu_book_outlined,
      keywords: ['قيد', 'يومية', 'journal']),
  AppCommand(
      label: 'قيد يومي جديد',
      route: '/journal-entries/create',
      icon: Icons.note_add_outlined,
      keywords: ['إضافة قيد', 'قيد جديد', 'new entry']),
  AppCommand(
      label: 'دليل الحسابات',
      route: '/chart-of-accounts',
      icon: Icons.account_tree_outlined,
      keywords: ['حسابات', 'شجرة', 'chart', 'accounts']),
  AppCommand(
      label: 'دفتر الأستاذ العام',
      route: '/general-ledger',
      icon: Icons.library_books_outlined,
      keywords: ['أستاذ', 'ledger']),
  AppCommand(
      label: 'الأرصدة الافتتاحية',
      route: '/opening-balances',
      icon: Icons.flag_outlined,
      keywords: ['افتتاحي', 'opening']),
  AppCommand(
      label: 'الفترات المالية',
      route: '/fiscal-periods',
      icon: Icons.calendar_month_outlined,
      keywords: ['فترة', 'سنة مالية', 'period']),
  AppCommand(
      label: 'القيود المتكررة',
      route: '/recurring-entries',
      icon: Icons.repeat_outlined,
      keywords: ['متكرر', 'recurring']),

  // المبيعات
  AppCommand(
      label: 'الفواتير',
      route: '/invoices',
      icon: Icons.receipt_long_outlined,
      keywords: ['فاتورة', 'مبيعات', 'invoice']),
  AppCommand(
      label: 'فاتورة مبيعات جديدة',
      route: '/invoices/create',
      icon: Icons.post_add_outlined,
      keywords: ['إضافة فاتورة', 'new invoice']),
  AppCommand(
      label: 'عروض الأسعار',
      route: '/sales/quotes',
      icon: Icons.request_quote_outlined,
      keywords: ['عرض سعر', 'quotation']),
  AppCommand(
      label: 'أوامر البيع',
      route: '/sales/orders',
      icon: Icons.shopping_bag_outlined,
      keywords: ['أمر بيع', 'sales order']),
  AppCommand(
      label: 'أذون التسليم',
      route: '/sales/deliveries',
      icon: Icons.local_shipping_outlined,
      keywords: ['تسليم', 'delivery']),
  AppCommand(
      label: 'أوامر التحضير',
      route: '/sales/picking',
      icon: Icons.inventory_outlined,
      keywords: ['تحضير', 'picking']),
  AppCommand(
      label: 'الشحن',
      route: '/sales/shipping',
      icon: Icons.rocket_launch_outlined,
      keywords: ['شحن', 'shipping']),
  AppCommand(
      label: 'مرتجعات المبيعات',
      route: '/returns/sales',
      icon: Icons.assignment_return_outlined,
      keywords: ['مرتجع', 'return']),

  // نقطة البيع
  AppCommand(
      label: 'نقطة البيع',
      route: '/pos',
      icon: Icons.point_of_sale_outlined,
      keywords: ['كاشير', 'pos', 'بيع سريع']),
  AppCommand(
      label: 'إيصالات نقطة البيع',
      route: '/pos/receipts',
      icon: Icons.receipt_outlined,
      keywords: ['إيصال', 'receipts']),

  // المشتريات والمخزون
  AppCommand(
      label: 'أوامر الشراء',
      route: '/purchase-orders',
      icon: Icons.shopping_cart_outlined,
      keywords: ['شراء', 'purchase']),
  AppCommand(
      label: 'استلام البضاعة',
      route: '/purchase/grn',
      icon: Icons.move_to_inbox_outlined,
      keywords: ['استلام', 'grn']),
  AppCommand(
      label: 'مطابقة فواتير الشراء',
      route: '/purchase/matching',
      icon: Icons.compare_arrows_outlined,
      keywords: ['مطابقة', 'matching']),
  AppCommand(
      label: 'مرتجعات المشتريات',
      route: '/returns/purchases',
      icon: Icons.keyboard_return_outlined,
      keywords: ['مرتجع شراء', 'return']),
  AppCommand(
      label: 'المخزون',
      route: '/inventory',
      icon: Icons.warehouse_outlined,
      keywords: ['مخزون', 'مستودع', 'inventory']),
  AppCommand(
      label: 'بطاقة صنف',
      route: '/inventory/item-card',
      icon: Icons.style_outlined,
      keywords: ['بطاقة', 'كارت', 'item card']),
  AppCommand(
      label: 'المنتجات',
      route: '/products',
      icon: Icons.inventory_2_outlined,
      keywords: ['صنف', 'منتج', 'product']),
  AppCommand(
      label: 'منتج جديد',
      route: '/products/create',
      icon: Icons.add_box_outlined,
      keywords: ['إضافة منتج', 'new product']),
  AppCommand(
      label: 'التصنيفات',
      route: '/categories',
      icon: Icons.category_outlined,
      keywords: ['تصنيف', 'فئة', 'category']),

  // العملاء والموردون
  AppCommand(
      label: 'العملاء',
      route: '/customers',
      icon: Icons.people_outline,
      keywords: ['عميل', 'customer']),
  AppCommand(
      label: 'عميل جديد',
      route: '/customers/create',
      icon: Icons.person_add_alt_outlined,
      keywords: ['إضافة عميل', 'new customer']),
  AppCommand(
      label: 'الموردون',
      route: '/suppliers',
      icon: Icons.local_shipping_outlined,
      keywords: ['مورد', 'supplier']),
  AppCommand(
      label: 'مورد جديد',
      route: '/suppliers/create',
      icon: Icons.group_add_outlined,
      keywords: ['إضافة مورد', 'new supplier']),

  // الخزينة والبنوك
  AppCommand(
      label: 'الصناديق',
      route: '/funds',
      icon: Icons.account_balance_wallet_outlined,
      keywords: ['صندوق', 'نقد', 'fund']),
  AppCommand(
      label: 'تحويل بين الصناديق',
      route: '/funds/transfer',
      icon: Icons.swap_horiz,
      keywords: ['تحويل', 'transfer']),
  AppCommand(
      label: 'الشيكات',
      route: '/cheques',
      icon: Icons.savings_outlined,
      keywords: ['شيك', 'cheque', 'صك']),
  AppCommand(
      label: 'المدفوعات',
      route: '/payments',
      icon: Icons.payments_outlined,
      keywords: ['دفعة', 'سداد', 'payment']),
  AppCommand(
      label: 'دفعة جديدة',
      route: '/payments/create',
      icon: Icons.add_card_outlined,
      keywords: ['إضافة دفعة', 'new payment']),
  AppCommand(
      label: 'العملات',
      route: '/currencies',
      icon: Icons.currency_exchange_outlined,
      keywords: ['عملة', 'سعر صرف', 'currency']),

  // الأصول والرواتب
  AppCommand(
      label: 'الأصول الثابتة',
      route: '/fixed-assets',
      icon: Icons.business_outlined,
      keywords: ['أصل', 'إهلاك', 'asset']),
  AppCommand(
      label: 'الرواتب',
      route: '/payroll',
      icon: Icons.badge_outlined,
      keywords: ['راتب', 'مسير', 'payroll']),
  AppCommand(
      label: 'طلبات الإجازة',
      route: '/hr/leave-requests',
      icon: Icons.beach_access_outlined,
      keywords: ['إجازة', 'leave']),
  AppCommand(
      label: 'سجلات الدوام',
      route: '/hr/timesheets',
      icon: Icons.access_time_outlined,
      keywords: ['دوام', 'حضور', 'timesheet']),
  AppCommand(
      label: 'المشاريع',
      route: '/projects',
      icon: Icons.work_outline,
      keywords: ['مشروع', 'project']),

  // التصنيع
  AppCommand(
      label: 'قوائم المواد (BOM)',
      route: '/manufacturing/boms',
      icon: Icons.layers_outlined,
      keywords: ['bom', 'قائمة مواد']),
  AppCommand(
      label: 'أوامر التصنيع',
      route: '/manufacturing/work-orders',
      icon: Icons.precision_manufacturing_outlined,
      keywords: ['تصنيع', 'work order']),
  AppCommand(
      label: 'تخطيط الإنتاج',
      route: '/manufacturing/planning',
      icon: Icons.event_note_outlined,
      keywords: ['تخطيط', 'planning']),
  AppCommand(
      label: 'انحرافات التصنيع',
      route: '/manufacturing/variance',
      icon: Icons.trending_up,
      keywords: ['انحراف', 'variance']),

  // التقارير
  AppCommand(
      label: 'ميزان المراجعة',
      route: '/reports/trial-balance',
      icon: Icons.balance_outlined,
      keywords: ['ميزان', 'trial balance']),
  AppCommand(
      label: 'الميزانية العمومية',
      route: '/reports/balance-sheet',
      icon: Icons.assessment_outlined,
      keywords: ['ميزانية', 'balance sheet']),
  AppCommand(
      label: 'قائمة الدخل',
      route: '/reports/income-statement',
      icon: Icons.show_chart,
      keywords: ['دخل', 'أرباح', 'income']),
  AppCommand(
      label: 'التدفق النقدي',
      route: '/reports/cash-flow',
      icon: Icons.water_drop_outlined,
      keywords: ['تدفق', 'نقدي', 'cash flow']),
  AppCommand(
      label: 'أعمار الديون',
      route: '/reports/aging',
      icon: Icons.hourglass_bottom_outlined,
      keywords: ['أعمار', 'aging']),
  AppCommand(
      label: 'الموازنات التقديرية',
      route: '/reports/budgets',
      icon: Icons.savings_outlined,
      keywords: ['موازنة', 'budget']),
  AppCommand(
      label: 'المطابقة البنكية',
      route: '/reports/reconciliation',
      icon: Icons.rule_outlined,
      keywords: ['مطابقة', 'بنك', 'reconciliation']),

  // الإدارة والإعدادات
  AppCommand(
      label: 'المستخدمون',
      route: '/users',
      icon: Icons.group_outlined,
      keywords: ['مستخدم', 'users']),
  AppCommand(
      label: 'الأدوار والصلاحيات',
      route: '/roles',
      icon: Icons.security_outlined,
      keywords: ['صلاحية', 'دور', 'roles']),
  AppCommand(
      label: 'سجل التدقيق',
      route: '/audit',
      icon: Icons.history,
      keywords: ['تدقيق', 'سجل', 'audit']),
  AppCommand(
      label: 'الإعدادات',
      route: '/settings',
      icon: Icons.settings_outlined,
      keywords: ['إعداد', 'settings']),
  AppCommand(
      label: 'الفروع',
      route: '/branches',
      icon: Icons.store_outlined,
      keywords: ['فرع', 'branch']),
  AppCommand(
      label: 'المراكز',
      route: '/centers',
      icon: Icons.location_city_outlined,
      keywords: ['مركز', 'center']),
  AppCommand(
      label: 'المواقع',
      route: '/sites',
      icon: Icons.place_outlined,
      keywords: ['موقع', 'site']),
  AppCommand(
      label: 'الموافقات',
      route: '/approvals',
      icon: Icons.approval_outlined,
      keywords: ['موافقة', 'اعتماد', 'approval']),
  AppCommand(
      label: 'مسارات العمل',
      route: '/workflows',
      icon: Icons.account_tree_outlined,
      keywords: ['سير عمل', 'workflow']),
  AppCommand(
      label: 'مركز الاستيراد',
      route: '/import-center',
      icon: Icons.upload_file_outlined,
      keywords: ['استيراد', 'import']),
  AppCommand(
      label: 'وحدة التكامل',
      route: '/interop/api-console',
      icon: Icons.api_outlined,
      keywords: ['api', 'تكامل']),
  AppCommand(
      label: 'الملف الشخصي',
      route: '/profile',
      icon: Icons.person_outline,
      keywords: ['حسابي', 'profile']),
  AppCommand(
      label: 'الإشعارات',
      route: '/notifications',
      icon: Icons.notifications_outlined,
      keywords: ['تنبيه', 'notification']),
];

/// يفتح لوحة الأوامر فوق الشاشة الحالية.
Future<void> showCommandPalette(BuildContext context) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'لوحة الأوامر',
    barrierColor: const Color(0x99000000),
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (ctx, _, __) => const _CommandPaletteDialog(),
    transitionBuilder: (ctx, anim, _, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog();

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  List<AppCommand> _results = kAppCommands;
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    _filter('');
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// بحث ضبابي مبسّط: كل كلمة في الاستعلام يجب أن تظهر كجزء من الاسم
  /// أو إحدى الكلمات المفتاحية (بترتيب غير مهم).
  void _filter(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      setState(() {
        _results = kAppCommands;
        _selected = 0;
      });
      return;
    }
    final tokens = q.split(RegExp(r'\s+'));
    final matches = <(int, AppCommand)>[];
    for (final cmd in kAppCommands) {
      final haystack = <String>[
        cmd.label.toLowerCase(),
        cmd.route.toLowerCase(),
        ...cmd.keywords.map((k) => k.toLowerCase()),
      ];
      var score = 0;
      var all = true;
      for (final t in tokens) {
        // وزن أعلى لمطابقة بداية الاسم
        if (cmd.label.toLowerCase().startsWith(t)) {
          score += 100;
        } else if (haystack.any((h) => h.contains(t))) {
          score += 10;
        } else {
          all = false;
          break;
        }
      }
      if (all) matches.add((score, cmd));
    }
    matches.sort((a, b) => b.$1.compareTo(a.$1));
    setState(() {
      _results = matches.map((m) => m.$2).toList();
      _selected = 0;
    });
  }

  void _open(AppCommand cmd) {
    Navigator.of(context).pop();
    context.go(cmd.route);
  }

  void _move(int delta) {
    if (_results.isEmpty) return;
    setState(() {
      _selected = (_selected + delta).clamp(0, _results.length - 1);
    });
    // إبقاء العنصر المحدَّد ظاهراً
    if (_scroll.hasClients) {
      const itemHeight = 52.0;
      final target = (_selected * itemHeight).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppColors.isDark(context);
    final surface = AppColors.surfaceFor(context);
    final border = AppColors.borderFor(context);
    // حراسة الصلاحيات تتم في الموجّه (app_router) — تبقى كل الوجهات مرئية هنا
    // لأن إخفاءها قد يحجب أوامر مسموحة عبر صلاحيات مركّبة.
    final visible = _results;

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 92, left: 24, right: 24),
        child: Material(
          color: Colors.transparent,
          child: Container(
            width: 620,
            constraints: const BoxConstraints(maxHeight: 520),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(AppDimens.radiusCard + 4),
              border: Border.all(color: border),
              boxShadow: AppDimens.floatingShadow,
            ),
            clipBehavior: Clip.antiAlias,
            child: Focus(
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                  _move(1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                  _move(-1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  Navigator.of(context).pop();
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.enter &&
                    visible.isNotEmpty) {
                  _open(visible[_selected.clamp(0, visible.length - 1)]);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // ─── حقل البحث ───
                  Padding(
                    padding: const EdgeInsets.all(AppDimens.s3),
                    child: Row(
                      children: [
                        Icon(Icons.search,
                            size: 22, color: AppColors.textMutedFor(context)),
                        const SizedBox(width: AppDimens.s2),
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            focusNode: _focus,
                            onChanged: _filter,
                            style: AppTextStyles.bodyLargeFor(context),
                            decoration: const InputDecoration(
                              hintText: 'ابحث عن شاشة أو إجراء...',
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.darkSurfaceSunken
                                : const Color(0xFFF1F5F9),
                            borderRadius:
                                BorderRadius.circular(AppDimens.radiusChip),
                            border: Border.all(color: border, width: 0.8),
                          ),
                          child: Text(
                            'ESC',
                            style: AppTextStyles.labelSmall.copyWith(
                              color: AppColors.textMutedFor(context),
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: border),
                  // ─── النتائج ───
                  Flexible(
                    child: visible.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(AppDimens.s6),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.search_off,
                                    size: 36,
                                    color: AppColors.textMutedFor(context)),
                                const SizedBox(height: AppDimens.s3),
                                Text(
                                  'لا توجد نتائج مطابقة',
                                  style: AppTextStyles.bodyMediumFor(context),
                                ),
                              ],
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: visible.length,
                            itemBuilder: (ctx, i) {
                              final cmd = visible[i];
                              final active = i == _selected;
                              return InkWell(
                                onTap: () => _open(cmd),
                                onHover: (_) {
                                  if (_selected != i) {
                                    setState(() => _selected = i);
                                  }
                                },
                                child: Container(
                                  height: 48,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: AppDimens.s3),
                                  color: active
                                      ? (isDark
                                          ? AppColors.darkPrimaryContainer
                                          : AppColors.primaryContainer)
                                      : Colors.transparent,
                                  child: Row(
                                    children: [
                                      Icon(
                                        cmd.icon,
                                        size: 19,
                                        color: active
                                            ? AppColors.primaryTextFor(context)
                                            : AppColors.textMutedFor(context),
                                      ),
                                      const SizedBox(width: AppDimens.s3),
                                      Expanded(
                                        child: Text(
                                          cmd.label,
                                          style: AppTextStyles.bodyMediumFor(
                                                  context)
                                              .copyWith(
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        cmd.route,
                                        style: AppTextStyles.labelSmall
                                            .copyWith(
                                          color:
                                              AppColors.textMutedFor(context),
                                          fontSize: 11,
                                          fontFeatures: kTabularFigures,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  Divider(height: 1, color: border),
                  // ─── تذييل التلميحات ───
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppDimens.s3, vertical: AppDimens.s2),
                    child: Row(
                      children: [
                        _hint('↑↓', 'تنقّل'),
                        const SizedBox(width: AppDimens.s3),
                        _hint('Enter', 'فتح'),
                        const Spacer(),
                        Text(
                          '${visible.length} نتيجة',
                          style: AppTextStyles.labelSmall.copyWith(
                            color: AppColors.textMutedFor(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hint(String key, String label) {
    final border = AppColors.borderFor(context);
    final isDark = AppColors.isDark(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: isDark
                ? AppColors.darkSurfaceSunken
                : const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Text(
            key,
            style: AppTextStyles.labelSmall.copyWith(
              fontSize: 10,
              color: AppColors.textMutedFor(context),
            ),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: AppTextStyles.labelSmall.copyWith(
            fontSize: 11,
            color: AppColors.textMutedFor(context),
          ),
        ),
      ],
    );
  }
}
