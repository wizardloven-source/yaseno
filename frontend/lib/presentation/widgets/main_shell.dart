import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'sidebar_widget.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_colors.dart';
import '../../services/api_service.dart';
import 'customer_balance_widget.dart';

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
  }

  Future<void> _loadUiSettings() async {
    try {
      final res = await ApiService().getSettings();
      final data = res['data'] ?? res;
      final ui = (data is Map ? data['ui'] : null) as Map?;
      if (ui != null && mounted) {
        setState(() {
          _quickAddEnabled = ui['quick_add_enabled'] ?? ui['quickAddEnabled'] ?? true;
          _customerBalanceEnabled = ui['customer_balance_enabled'] ?? ui['customerBalanceEnabled'] ?? true;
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

  @override
  Widget build(BuildContext context) {
    final currentRoute = GoRouterState.of(context).matchedLocation;
    final isSmallScreen = MediaQuery.of(context).size.width < _mobileBreakpoint;

    if (isSmallScreen) {
      return Scaffold(
        appBar: _buildNavbar(context, leading: Builder(
          builder: (ctx) => IconButton(
            icon: const Icon(Icons.menu),
            onPressed: () => Scaffold.of(ctx).openDrawer(),
          ),
        )),
        drawer: Drawer(
          child: SidebarWidget(currentRoute: currentRoute),
        ),
        body: widget.child,
        floatingActionButton: _quickAddEnabled ? _buildFloatingActions(context) : null,
        floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
        bottomNavigationBar: _buildBottomNavigation(context, currentRoute),
      );
    }

    return Scaffold(
      body: Row(
        children: [
          SidebarWidget(currentRoute: currentRoute),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: [
                _buildNavbar(context),
                Expanded(child: widget.child),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: _quickAddEnabled ? _buildFloatingActions(context) : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
    );
  }

  Widget _buildFloatingActions(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 64,
      height: 64,
      child: FloatingActionButton.large(
        onPressed: () => _showQuickActions(context),
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 6,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: const Icon(Icons.add, size: 36),
      ),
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
                  child: Text('إجراءات سريعة', style: Theme.of(ctx).textTheme.titleMedium),
                ),
                const Divider(height: 8),
                _quickAction(ctx, Icons.receipt_long, 'فاتورة مبيعات', '/invoices/create'),
                _quickAction(ctx, Icons.shopping_cart, 'فاتورة مشتريات', '/purchase-orders/create'),
                _quickAction(ctx, Icons.payments, 'دفعة', '/payments/create'),
                const Divider(height: 8),
                _quickAction(ctx, Icons.swap_horiz, 'تحويل بين الصناديق', '/funds/transfer'),
                _quickAction(ctx, Icons.menu_book, 'قيد يومي', '/journal-entries/create'),
              ],
            ),
          ),
        ),
      );
    } else {
      // قائمة احترافية منحنية بجانب زر + مباشرة (Desktop)
      showGeneralDialog<String>(
        context: context,
        barrierColor: Colors.black12,
        barrierDismissible: true,
        barrierLabel: 'إجراءات سريعة',
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, a1, a2) => Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 24, bottom: 88),
            child: Material(
              color: Colors.transparent,
              child: Container(
                width: 300,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.outlineVariant, width: 1),
                  boxShadow: const [
                    BoxShadow(color: Color(0x1A000000), blurRadius: 20, offset: Offset(0, 8)),
                    BoxShadow(color: Color(0x0F000000), blurRadius: 6, offset: Offset(0, 2)),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(color: AppColors.primaryContainer, borderRadius: BorderRadius.circular(10)),
                            child: const Icon(Icons.bolt, color: AppColors.primary, size: 18),
                          ),
                          const SizedBox(width: 10),
                          Text('إجراءات سريعة', style: Theme.of(context).textTheme.titleSmall?.copyWith(color: AppColors.primary, fontWeight: FontWeight.w700, fontSize: 14)),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => Navigator.pop(ctx),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    const SizedBox(height: 6),
                    _desktopAction(ctx, Icons.receipt_long, 'فاتورة مبيعات', 'إنشاء فاتورة بيع جديدة', '/invoices/create'),
                    _desktopAction(ctx, Icons.shopping_cart, 'فاتورة مشتريات', 'إنشاء فاتورة شراء', '/purchase-orders/create'),
                    _desktopAction(ctx, Icons.payments, 'دفعة', 'تسجيل دفعة نقدية/بنكية', '/payments/create'),
                    const Divider(height: 1),
                    _desktopAction(ctx, Icons.swap_horiz, 'تحويل بين الصناديق', null, '/funds/transfer'),
                    _desktopAction(ctx, Icons.menu_book, 'قيد يومي', null, '/journal-entries/create'),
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
            scale: Tween<double>(begin: 0.85, end: 1).animate(curved),
            alignment: Alignment.bottomRight,
            child: FadeTransition(opacity: anim, child: child),
          );
        },
      ).then((route) {
        if (route != null && route.isNotEmpty && context.mounted) context.go(route);
      });
    }
  }

  Widget _desktopAction(BuildContext ctx, IconData icon, String label, String? subtitle, String route) {
    return InkWell(
      onTap: () => Navigator.pop(ctx, route),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: AppColors.primaryContainer, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 20, color: AppColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
                  if (subtitle != null) Text(subtitle, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                ],
              ),
            ),
            const Icon(Icons.chevron_left, size: 18, color: AppColors.textHint),
          ],
        ),
      ),
    );
  }

  Widget _quickAction(BuildContext context, IconData icon, String label, String route) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: AppColors.primaryContainer, borderRadius: BorderRadius.circular(10)),
        child: Icon(icon, color: Theme.of(context).colorScheme.primary, size: 20),
      ),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w500)),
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
      backgroundColor: Theme.of(context).colorScheme.surface,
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
    final scheme = Theme.of(context).colorScheme;
    return AppBar(
      toolbarHeight: AppDimens.navbarHeight,
      leading: leading,
      titleSpacing: 16,
      title: SizedBox(
        height: AppDimens.inputHeight,
        child: TextField(
          decoration: InputDecoration(
            hintText: 'بحث...',
            prefixIcon: const Icon(Icons.search, size: 20),
            isDense: true,
            filled: true,
            fillColor: scheme.surface,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: scheme.outlineVariant),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: scheme.primary),
            ),
          ),
        ),
      ),
      actions: [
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
        CircleAvatar(
          radius: 16,
          backgroundColor: scheme.primary,
          child: IconButton(
            icon: Icon(Icons.person, size: 20, color: scheme.onPrimary),
            onPressed: () => context.go('/profile'),
            padding: EdgeInsets.zero,
            tooltip: 'الملف الشخصي',
          ),
        ),
        const SizedBox(width: 16),
      ],
    );
  }
}
