import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../services/api_service.dart';
import '../../services/module_visibility.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';
import 'app_breadcrumbs.dart';
import 'app_widgets.dart';
import 'command_palette.dart';
import 'customer_balance_widget.dart';
import 'sidebar_widget.dart';

class MainShell extends StatefulWidget {
  final Widget child;
  const MainShell({super.key, required this.child});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const _mobileBreakpoint = 800.0;
  bool _quickAddEnabled = true;
  bool _customerBalanceEnabled = true;

  @override
  void initState() {
    super.initState();
    _loadUiSettings();
    ModuleVisibility.instance.load();
  }

  Future<void> _loadUiSettings() async {
    try {
      final res = await ApiService().getSettings();
      final data = res['data'] ?? res;
      final ui = (data is Map ? data['ui'] : null) as Map?;
      if (ui != null && mounted) {
        setState(() {
          _quickAddEnabled =
              ui['quick_add_enabled'] ?? ui['quickAddEnabled'] ?? true;
          _customerBalanceEnabled =
              ui['customer_balance_enabled'] ?? ui['customerBalanceEnabled'] ?? true;
        });
      }
    } catch (_) {}
  }

  static int _activeTabFor(String route) {
    if (route == '/' || route.startsWith('/dashboard')) return 0;
    if (route.startsWith('/invoices') ||
        route.startsWith('/customers') ||
        route.startsWith('/payments')) {
      return 1;
    }
    if (route.startsWith('/inventory') ||
        route.startsWith('/products') ||
        route.startsWith('/assets')) {
      return 2;
    }
    return 3;
  }

  /// اختصارات لوحة المفاتيح العامة:
  ///   Ctrl+K / Ctrl+P → لوحة الأوامر
  ///   Alt+← → رجوع
  ///   F2 → إجراءات سريعة
  KeyEventResult _handleShortcuts(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final key = event.logicalKey;

    if (ctrl && (key == LogicalKeyboardKey.keyK || key == LogicalKeyboardKey.keyP)) {
      showCommandPalette(context);
      return KeyEventResult.handled;
    }
    if (alt && key == LogicalKeyboardKey.arrowLeft) {
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f2 && _quickAddEnabled) {
      _showQuickActions(context);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final currentRoute = GoRouterState.of(context).matchedLocation;
    final isSmallScreen = MediaQuery.of(context).size.width < _mobileBreakpoint;
    // قالب النشاط قد يُخفي وحدة: نعرض شرحاً عربياً بدل شاشة معطّلة.
    final hidden = ModuleVisibility.instance.isHidden(currentRoute);
    final content = hidden
        ? _ModuleHiddenNotice(route: currentRoute)
        : widget.child;

    if (isSmallScreen) {
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
              showCommandPalette(context),
        },
        child: Scaffold(
          appBar: _buildNavbar(
            context,
            leading: Builder(
              builder: (ctx) => IconButton(
                icon: const Icon(Icons.menu),
                onPressed: () => Scaffold.of(ctx).openDrawer(),
                tooltip: 'القائمة',
              ),
            ),
          ),
          drawer: Drawer(child: SidebarWidget(currentRoute: currentRoute)),
          body: content,
          floatingActionButton:
              _quickAddEnabled ? _buildFloatingActions(context) : null,
          floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
          bottomNavigationBar: _buildBottomNavigation(context, currentRoute),
        ),
      );
    }

    return Focus(
      autofocus: true,
      onKeyEvent: _handleShortcuts,
      child: Scaffold(
        body: Row(
          children: [
            SidebarWidget(currentRoute: currentRoute),
            VerticalDivider(width: 1, color: AppColors.borderFor(context)),
            Expanded(
              child: Column(
                children: [
                  _buildNavbar(context),
                  // شريط المسار (Breadcrumbs + رجوع + Ctrl+K)
                  AppBreadcrumbs(location: currentRoute),
                  Expanded(child: content),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton:
            _quickAddEnabled ? _buildFloatingActions(context) : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      ),
    );
  }

  Widget _buildFloatingActions(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // حجم مصغّر ومتناسق (48×48) كي لا يحجب الجداول أو أزرار الصفوف السفلية.
    return FloatingActionButton(
      onPressed: () => _showQuickActions(context),
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      elevation: 4,
      mini: false,
      tooltip: 'إضافة سريعة',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: const Icon(Icons.add, size: 22),
    );
  }

  void _showQuickActions(BuildContext context) {
    final isSmall = MediaQuery.of(context).size.width < _mobileBreakpoint;
    if (isSmall) {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        builder: (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Text('إجراءات سريعة',
                      style: Theme.of(ctx).textTheme.titleMedium),
                ),
                const Divider(height: 8),
                _quickAction(ctx, Icons.receipt_long, 'فاتورة مبيعات',
                    '/invoices/create'),
                _quickAction(ctx, Icons.shopping_cart, 'فاتورة مشتريات',
                    '/purchase-orders/create'),
                _quickAction(ctx, Icons.payments, 'دفعة', '/payments/create'),
                const Divider(height: 8),
                _quickAction(ctx, Icons.swap_horiz, 'تحويل بين الصناديق',
                    '/funds/transfer'),
                _quickAction(
                    ctx, Icons.menu_book, 'قيد يومي', '/journal-entries/create'),
              ],
            ),
          ),
        ),
      );
    } else {
      // قائمة احترافية منحنية بجانب زر + مباشرة (Desktop)
      showGeneralDialog<String>(
        context: context,
        barrierColor: const Color(0x33000000),
        barrierDismissible: true,
        barrierLabel: 'إجراءات سريعة',
        transitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (ctx, a1, a2) => Align(
          // اتجاهيّ: لوحة الإشعارات تنبت من الزاوية السفلى في نهاية السطر.
          alignment: AlignmentDirectional.bottomEnd,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 24, bottom: 88),
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 300,
                decoration: BoxDecoration(
                  color: AppColors.surfaceFor(context),
                  borderRadius: BorderRadius.circular(AppDimens.radiusCard + 4),
                  border: Border.all(color: AppColors.borderFor(context)),
                  boxShadow: AppDimens.floatingShadow,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(7),
                            decoration: BoxDecoration(
                              color: AppColors.isDark(context)
                                  ? AppColors.darkPrimaryContainer
                                  : AppColors.primaryContainer,
                              borderRadius: BorderRadius.circular(
                                  AppDimens.radiusSmall),
                            ),
                            child: Icon(Icons.bolt,
                                color: AppColors.primaryTextFor(context), size: 17),
                          ),
                          const SizedBox(width: 10),
                          Text('إجراءات سريعة',
                              style: AppTextStyles.titleSmallFor(context)
                                  .copyWith(
                                color: AppColors.primaryTextFor(context),
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              )),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => Navigator.pop(ctx),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            tooltip: 'إغلاق',
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: AppColors.borderFor(context)),
                    const SizedBox(height: 6),
                    _desktopAction(ctx, Icons.receipt_long, 'فاتورة مبيعات',
                        'إنشاء فاتورة بيع جديدة', '/invoices/create'),
                    _desktopAction(ctx, Icons.shopping_cart, 'فاتورة مشتريات',
                        'إنشاء فاتورة شراء', '/purchase-orders/create'),
                    _desktopAction(ctx, Icons.payments, 'دفعة',
                        'تسجيل دفعة نقدية/بنكية', '/payments/create'),
                    Divider(height: 1, color: AppColors.borderFor(context)),
                    _desktopAction(ctx, Icons.swap_horiz, 'تحويل بين الصناديق',
                        null, '/funds/transfer'),
                    _desktopAction(
                        ctx, Icons.menu_book, 'قيد يومي', null, '/journal-entries/create'),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
        transitionBuilder: (ctx, anim, secAnim, child) {
          final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
          return ScaleTransition(
            scale: Tween<double>(begin: 0.88, end: 1).animate(curved),
            alignment: Alignment.bottomRight,
            child: FadeTransition(opacity: anim, child: child),
          );
        },
      ).then((route) {
        if (route != null && route.isNotEmpty && context.mounted) context.go(route);
      });
    }
  }

  Widget _desktopAction(
      BuildContext ctx, IconData icon, String label, String? subtitle, String route) {
    final accent = AppColors.primaryFor(ctx);
    return InkWell(
      onTap: () => Navigator.pop(ctx, route),
      borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.isDark(ctx)
                    ? AppColors.darkPrimaryContainer
                    : AppColors.primaryContainer,
                borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              ),
              child: Icon(icon, size: 19, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: AppTextStyles.bodyMediumFor(ctx)
                          .copyWith(fontWeight: FontWeight.w600)),
                  if (subtitle != null)
                    Text(subtitle,
                        style: AppTextStyles.labelSmall
                            .copyWith(color: AppColors.textMutedFor(ctx))),
                ],
              ),
            ),
            Icon(Icons.chevron_left,
                size: 18, color: AppColors.textMutedFor(ctx)),
          ],
        ),
      ),
    );
  }

  Widget _quickAction(
      BuildContext context, IconData icon, String label, String route) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: AppColors.isDark(context)
              ? AppColors.darkPrimaryContainer
              : AppColors.primaryContainer,
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        ),
        child: Icon(icon, color: AppColors.primaryTextFor(context), size: 20),
      ),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
      trailing: Icon(Icons.chevron_left,
          size: 18, color: AppColors.textMutedFor(context)),
      onTap: () {
        Navigator.pop(context);
        context.go(route);
      },
    );
  }

  Widget _buildBottomNavigation(BuildContext context, String currentRoute) {
    final scheme = Theme.of(context).colorScheme;
    final active = _activeTabFor(currentRoute);

    return NavigationBar(
      height: 68,
      backgroundColor: AppColors.surfaceFor(context),
      indicatorColor: scheme.primary.withValues(alpha: 0.15),
      selectedIndex: active,
      onDestinationSelected: (index) {
        switch (index) {
          case 0:
            context.go('/');
            break;
          case 1:
            context.go('/invoices');
            break;
          case 2:
            context.go('/inventory');
            break;
          case 3:
            Scaffold.of(context).openDrawer();
            break;
        }
      },
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home),
          label: 'الرئيسية',
        ),
        NavigationDestination(
          icon: Icon(Icons.sell_outlined),
          selectedIcon: Icon(Icons.sell),
          label: 'المبيعات',
        ),
        NavigationDestination(
          icon: Icon(Icons.inventory_2_outlined),
          selectedIcon: Icon(Icons.inventory_2),
          label: 'المخزون',
        ),
        NavigationDestination(
          icon: Icon(Icons.more_horiz),
          selectedIcon: Icon(Icons.more_horiz),
          label: 'المزيد',
        ),
      ],
    );
  }

  PreferredSizeWidget _buildNavbar(BuildContext context, {Widget? leading}) {
    return AppBar(
      toolbarHeight: AppDimens.navbarHeight,
      leading: leading,
      titleSpacing: 16,
      title: Row(
        children: [
          // حقل بحث يفتح لوحة الأوامر — أسرع وأدق من البحث الموضعي
          SizedBox(
            width: 340,
            height: AppDimens.inputHeight,
            child: InkWell(
              onTap: () => showCommandPalette(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: AppColors.isDark(context)
                      ? AppColors.darkSurfaceSunken
                      : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                  border: Border.all(color: AppColors.borderFor(context)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.search,
                        size: 19, color: AppColors.textMutedFor(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'ابحث في النظام... (Ctrl+K)',
                        style: AppTextStyles.bodySmallFor(context)
                            .copyWith(color: AppColors.textMutedFor(context)),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        // اختصار المساعد الذكي — متاح من أي شاشة
        Tooltip(
          message: 'المساعد الذكي',
          child: TextButton.icon(
            onPressed: () => context.go('/ai-assistant'),
            icon: const Icon(Icons.auto_awesome, size: 18),
            label: const Text('المساعد الذكي'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.totalAccentFor(context),
              textStyle: AppTextStyles.bodySmallFor(context).copyWith(
                fontWeight: FontWeight.w700,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
          ),
        ),
        if (_customerBalanceEnabled)
          IconButton(
            icon: const Icon(Icons.account_balance_wallet_outlined),
            onPressed: () => showCustomerBalanceDialog(context),
            tooltip: 'رصيد عميل',
          ),
        IconButton(
          icon: const Icon(Icons.notifications_outlined),
          onPressed: () => context.go('/notifications'),
          tooltip: 'الإشعارات',
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: 'الملف الشخصي',
          child: InkWell(
            onTap: () => context.go('/profile'),
            borderRadius: BorderRadius.circular(20),
            child: CircleAvatar(
              radius: 16,
              backgroundColor: AppColors.primaryFor(context),
              child: const Icon(Icons.person, size: 19, color: Colors.white),
            ),
          ),
        ),
        const SizedBox(width: 16),
      ],
    );
  }
}

/// لافتة تظهر حين يُخفي قالب النشاط وحدةً ما (بدل شاشة معطّلة أو رابط ميّت).
class _ModuleHiddenNotice extends StatelessWidget {
  final String route;

  const _ModuleHiddenNotice({required this.route});

  @override
  Widget build(BuildContext context) {
    final preset = ModuleVisibility.instance.activePreset;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.layers_clear_outlined,
                size: 44,
                color: AppColors.textMutedFor(context),
              ),
              const SizedBox(height: AppDimens.s3),
              Text(
                'هذه الشاشة غير مُفعّلة في قالب نشاطك',
                textAlign: TextAlign.center,
                style: AppTextStyles.titleSmallFor(context).copyWith(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textFor(context),
                ),
              ),
              const SizedBox(height: AppDimens.s2),
              Text(
                preset.isEmpty
                    ? 'يمكنك إعادة تفعيل الوحدة من الإعدادات ← قالب النشاط، '
                        'ثم «حفظ كافة الإعدادات».'
                    : 'القالب الحالي لا يحتاج هذه الوحدة. لإعادتها افتح '
                        'الإعدادات ← قالب النشاط، ثم اضغط «حفظ كافة الإعدادات».',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.7,
                  color: AppColors.textMutedFor(context),
                ),
              ),
              const SizedBox(height: AppDimens.s4),
              AppButton(
                label: 'فتح الإعدادات',
                icon: Icons.settings_outlined,
                onPressed: () => context.go('/settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
