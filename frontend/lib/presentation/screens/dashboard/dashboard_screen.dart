// ============================================================================
// لوحة القيادة — الشاشة الرئيسية
// ============================================================================
// تعرض:
//   1) خمس بطاقات مؤشرات: مبيعات اليوم، مبيعات الشهر، النقد المتاح،
//      ذمم العملاء (مدين)، ذمم الموردين (دائن).
//   2) رسم بياني "المبيعات مقابل المصروفات" لآخر ٦ أشهر.
//   3) قائمة أحدث العمليات (فواتير + قيود).
//   4) بطاقة تنبيهات ذكية: مخزون منخفض، شيكات مستحقة قريباً، فواتير مسودة.
//   5) إجراءات سريعة.
// ============================================================================

import 'dart:math' as math;

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/empty_state.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

/// نقطة بيانات في رسم المبيعات مقابل المصروفات.
class _MonthPoint {
  _MonthPoint(this.month, this.label, this.sales, this.expenses);

  final DateTime month;
  final String label;
  Decimal sales;
  Decimal expenses;
}

/// عملية حديثة موحّدة (فاتورة أو قيد).
class _Operation {
  _Operation({
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.date,
    required this.icon,
    required this.color,
    required this.route,
  });

  final String title;
  final String subtitle;
  final Decimal? amount;
  final DateTime? date;
  final IconData icon;
  final Color color;
  final String route;
}

class _DashboardScreenState extends State<DashboardScreen> {
  final ApiService _api = ApiService();

  bool _isLoading = true;
  String? _error;
  String _companyName = 'Ya Seen ERP';
  /// رمز عملة النظام — يُقرأ من الخادم ويبدأ بالاحتياط المعتمد (الدولار).
  String _currencySymbol = ApiService.defaultBaseCurrencySymbol;

  Decimal _todaySales = Decimal.zero;
  Decimal _monthSales = Decimal.zero;
  Decimal _cashAvailable = Decimal.zero;
  Decimal _customerReceivables = Decimal.zero;
  Decimal _supplierPayables = Decimal.zero;

  int _invoiceCount = 0;
  int _journalCount = 0;
  int _draftInvoices = 0;
  int _lowStockCount = 0;
  int _chequesDueSoon = 0;
  int _chequesOverdue = 0;
  int _pendingPayments = 0;

  List<_MonthPoint> _chart = [];
  List<_Operation> _recent = [];
  final List<String> _failures = [];

  static const List<String> _arabicMonths = [
    'يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو',
    'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر',
  ];

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  // ─────────────────────────────────────────────────────────────────
  // تحميل البيانات
  // ─────────────────────────────────────────────────────────────────

  /// مهلة قصوى لكل طلب شبكي داخل لوحة القيادة: يمنع بقاء مؤشر التحميل
  /// يدور إلى الأبد إذا لم يستجب الخادم أو تعطّل أحد الطلبات الفرعية.
  static const Duration _fetchTimeout = Duration(seconds: 12);

  Future<void> _loadDashboard() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
        _failures.clear();
      });
    }

    var anySuccess = false;
    final failures = _failures;

    // ألوان تُقرأ قبل أي عملية غير متزامنة (لتجنّب استخدام context بعد await)
    final salesAccent = AppColors.successFor(context);
    final journalAccent = AppColors.primaryTextFor(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monthStart = DateTime(now.year, now.month, 1);

    // الأشهر الستة الأخيرة
    final months = <DateTime>[];
    for (var i = 5; i >= 0; i--) {
      months.add(DateTime(now.year, now.month - i, 1));
    }
    final chartMap = <String, _MonthPoint>{
      for (final m in months)
        _mk(m): _MonthPoint(m, _arabicMonths[m.month - 1], Decimal.zero,
            Decimal.zero),
    };

    /// طلب آمن: يعيد null عند أي فشل أو تجاوز المهلة الزمنية.
    Future<Map<String, dynamic>?> safeGet(
      String path, {
      Map<String, dynamic>? queryParameters,
      required String label,
    }) async {
      try {
        final res = await _api
            .get(path, queryParameters: queryParameters)
            .timeout(_fetchTimeout);
        anySuccess = true;
        return res;
      } catch (_) {
        failures.add(label);
        return null;
      }
    }

    try {
      // ١) الإعدادات (اسم الشركة)
      try {
        final settings = await _api.getSettings().timeout(_fetchTimeout);
        final name = settings['company_name'];
        if (mounted) {
          setState(() => _companyName =
              (name == null || name.toString().trim().isEmpty)
                  ? 'Ya Seen ERP'
                  : name.toString());
        }
        anySuccess = true;
      } catch (_) {
        failures.add('الإعدادات');
      }

      // ٢) العملة الأساسية — المصدر الوحيد للحقيقة هو إعدادات النظام.
      try {
        final baseRes = await _api.get('currency/base').timeout(_fetchTimeout);
        final baseData = baseRes['data'];
        final symbol = (baseData is Map ? baseData['symbol'] : null);
        final text = symbol?.toString().trim() ?? '';
        if (mounted) {
          setState(() => _currencySymbol = text.isEmpty
              ? ApiService.defaultBaseCurrencySymbol
              : text);
        }
      } catch (_) {
        // العملة غير حرجة — نبقى على رمز الاحتياط المعتمد.
        ApiService.clearCurrencyCache();
      }

      // ٣) الفواتير: مبيعات اليوم/الشهر + مسودات + الرسم البياني
      final invRes = await safeGet('invoices',
          queryParameters: {'limit': 1000}, label: 'الفواتير');
      if (invRes != null) {
        final raw = invRes['items'] ?? invRes['data'] ?? const [];
        final items = raw is List
            ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
            : <Map<String, dynamic>>[];

        var todaySum = Decimal.zero;
        var monthSum = Decimal.zero;
        var drafts = 0;
        final ops = <_Operation>[];

        for (final inv in items) {
          final amount = parseMoneyOrZero(inv['total'] ?? inv['amount']);
          final d = _parseDate(inv['date'] ?? inv['invoice_date'] ?? inv['created_at']);
          final status = (inv['status'] ?? '').toString();

          if (status == 'draft') drafts++;
          if (d != null) {
            if (!d.isBefore(today) && d.isBefore(today.add(const Duration(days: 1)))) {
              todaySum += amount;
            }
            if (!d.isBefore(monthStart)) monthSum += amount;
            chartMap[_mk(d)]?.sales += amount;
          }

          if (ops.length < 12 && status != 'cancelled') {
            ops.add(_Operation(
              title: (inv['number'] ??
                      inv['code'] ??
                      inv['invoice_number'] ??
                      'فاتورة')
                  .toString(),
              subtitle: (inv['customer_name'] ?? '').toString(),
              amount: amount,
              date: d,
              icon: Icons.receipt_long,
              color: salesAccent,
              route: inv['id'] == null ? '/invoices' : '/invoices/${inv['id']}',
            ));
          }
        }

        if (mounted) {
          setState(() {
            _invoiceCount = items.length;
            _todaySales = todaySum;
            _monthSales = monthSum;
            _draftInvoices = drafts;
            _recent.removeWhere((o) => o.icon == Icons.receipt_long);
            _recent.addAll(ops);
          });
        }
      }

      // ٤) القيود اليومية: العدد + أحدث العمليات
      final jvRes = await safeGet('journal-entries',
          queryParameters: {'limit': 12}, label: 'القيود اليومية');
      if (jvRes != null) {
        final raw = jvRes['items'] ?? jvRes['data'] ?? const [];
        final items = raw is List
            ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
            : <Map<String, dynamic>>[];

        final ops = <_Operation>[];
        for (final j in items.take(6)) {
          final d = _parseDate(j['date'] ?? j['entry_date'] ?? j['created_at']);
          ops.add(_Operation(
            title: (j['code'] ?? j['number'] ?? j['entry_number'] ?? 'قيد').toString(),
            subtitle: (j['description'] ?? j['memo'] ?? '').toString(),
            amount: parseMoneyOrZero(j['total_debit'] ?? j['total'] ?? j['amount']),
            date: d,
            icon: Icons.menu_book_outlined,
            color: journalAccent,
            route: j['id'] == null ? '/journal-entries' : '/journal-entries/${j['id']}',
          ));
        }

        if (mounted) {
          setState(() {
            _journalCount = items.length;
            _recent.removeWhere((o) => o.icon == Icons.menu_book_outlined);
            _recent.addAll(ops);
          });
        }
      }

      // ٥) المدفوعات: المصروفات + المعلّقة
      final payRes = await safeGet('payments',
          queryParameters: {'limit': 1000}, label: 'المدفوعات');
      if (payRes != null) {
        final raw = payRes['items'] ?? payRes['data'] ?? const [];
        final items = raw is List
            ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
            : <Map<String, dynamic>>[];

        var pending = 0;
        for (final p in items) {
          final status = (p['status'] ?? '').toString();
          if (status == 'pending' || status == 'draft') pending++;
          if ((p['payment_type'] ?? '') != 'pay') continue;
          final d = _parseDate(p['date'] ?? p['created_at']);
          if (d == null) continue;
          chartMap[_mk(d)]?.expenses += parseMoneyOrZero(p['amount']);
        }
        if (mounted) setState(() => _pendingPayments = pending);
      }

      // ٦) النقد المتاح = مجموع أرصدة الصناديق
      final fundRes = await safeGet('funds',
          queryParameters: {'limit': 200}, label: 'الصناديق');
      if (fundRes != null) {
        final raw = fundRes['items'] ?? const [];
        final funds = raw is List
            ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
            : <Map<String, dynamic>>[];

        var total = Decimal.zero;
        for (final f in funds) {
          final id = f['id'];
          if (id == null) continue;
          try {
            final bal = await _api
                .get('funds/$id/balance')
                .timeout(_fetchTimeout);
            total += parseMoneyOrZero(bal['balance']);
          } catch (_) {
            // صندوق بلا صلاحية أو بلا رصيد — نتجاوزه
          }
        }
        if (mounted) setState(() => _cashAvailable = total);
      }

      // ٧) أعمار ذمم العملاء
      final arRes = await safeGet('customers/aging', label: 'ذمم العملاء');
      if (arRes != null) {
        final raw = arRes['items'] ?? const [];
        var total = Decimal.zero;
        if (raw is List) {
          for (final r in raw) {
            if (r is Map) total += parseMoneyOrZero(r['total']);
          }
        }
        if (mounted) setState(() => _customerReceivables = total);
      }

      // ٨) أعمار ذمم الموردين
      final apRes = await safeGet('suppliers/aging', label: 'ذمم الموردين');
      if (apRes != null) {
        final raw = apRes['items'] ?? const [];
        var total = Decimal.zero;
        if (raw is List) {
          for (final r in raw) {
            if (r is Map) total += parseMoneyOrZero(r['total']);
          }
        }
        if (mounted) setState(() => _supplierPayables = total);
      }

      // ٩) المخزون المنخفض
      final lowRes = await safeGet('inventory/low-stock', label: 'تنبيهات المخزون');
      if (lowRes != null) {
        final raw = lowRes['items'] ?? lowRes['data'] ?? const [];
        if (mounted) {
          setState(() => _lowStockCount = raw is List ? raw.length : 0);
        }
      }

      // ١٠) الشيكات المستحقة قريباً / المتأخرة
      final chqRes = await safeGet('cheques/alerts/due-soon',
          queryParameters: {'days': 7}, label: 'تنبيهات الشيكات');
      if (chqRes != null && mounted) {
        setState(() {
          _chequesDueSoon = (chqRes['due_soon_count'] as num?)?.toInt() ?? 0;
          _chequesOverdue = (chqRes['overdue_count'] as num?)?.toInt() ?? 0;
        });
      }

      if (!mounted) return;

      // ترتيب أحدث العمليات حسب التاريخ تنازلياً
      final ops = List<_Operation>.from(_recent)
        ..sort((a, b) {
          final da = a.date, db = b.date;
          if (da == null && db == null) return 0;
          if (da == null) return 1;
          if (db == null) return -1;
          return db.compareTo(da);
        });

      setState(() {
        _chart = months.map((m) => chartMap[_mk(m)]!).toList();
        _recent = ops.take(8).toList();
        if (!anySuccess) {
          _error = 'تعذّر تحميل لوحة التحكم الآن. تحقّق من الاتصال ثم أعد المحاولة.';
        }
      });

      if (failures.isNotEmpty && mounted) {
        AppToast.warning(
          context,
          'بعض البيانات لم تُحمَّل بالكامل',
          details: 'تعذّر تحميل: ${failures.join('، ')}',
        );
      }
    } catch (e) {
      // أي استثناء غير متوقع لا يجب أن يُبقي المؤشر يدور.
      if (mounted) {
        setState(() {
          _error = ErrorUtils.sanitize(e);
        });
      }
    } finally {
      // ضمان إيقاف مؤشر التحميل في كل الحالات.
      if (mounted) {
        setState(() => _isLoading = false);
      } else {
        _isLoading = false;
      }
    }
  }

  static String _mk(DateTime d) => '${d.year}-${d.month}';

  static DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    final s = raw.toString();
    return DateTime.tryParse(s.length >= 10 ? s.substring(0, 10) : s);
  }

  // ─────────────────────────────────────────────────────────────────
  // البناء
  // ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_companyName),
        centerTitle: true,
        automaticallyImplyLeading: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'تحديث البيانات',
            onPressed: _isLoading ? null : _loadDashboard,
          ),
          const SizedBox(width: AppDimens.s1),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError()
              : RefreshIndicator(
                  onRefresh: _loadDashboard,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDimens.s4),
                    children: [
                      _buildWelcomeHeader(),
                      const SizedBox(height: AppDimens.s5),
                      _buildKpis(),
                      const SizedBox(height: AppDimens.s5),
                      _buildChartSection(),
                      const SizedBox(height: AppDimens.s5),
                      _buildAlertSection(),
                      const SizedBox(height: AppDimens.s5),
                      _buildRecentSection(),
                      const SizedBox(height: AppDimens.s5),
                      _buildQuickActions(),
                      const SizedBox(height: AppDimens.s6),
                    ],
                  ),
                ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.cloud_off, color: AppColors.dangerFor(context), size: 64),
          const SizedBox(height: AppDimens.s4),
          Text('حدث خطأ', style: AppTextStyles.headlineSmallFor(context)),
          const SizedBox(height: AppDimens.s2),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Text(
              ErrorUtils.sanitize(_error),
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMediumFor(context),
            ),
          ),
          const SizedBox(height: AppDimens.s5),
          ElevatedButton.icon(
            onPressed: _loadDashboard,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }

  Widget _buildWelcomeHeader() {
    final hour = DateTime.now().hour;
    final greeting = hour < 12 ? 'صباح الخير' : 'مساء الخير';
    final totalAlerts = _lowStockCount + _chequesDueSoon + _draftInvoices + _chequesOverdue;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimens.s5),
      decoration: BoxDecoration(
        gradient: AppColors.headerGradient,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$greeting!',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppDimens.s1),
                Text(
                  'مرحباً بك في $_companyName — ملخص أداء اليوم',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          if (totalAlerts > 0)
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.s3, vertical: AppDimens.s2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.notifications_active_outlined,
                      size: 16, color: Colors.white),
                  const SizedBox(width: AppDimens.s2),
                  Text(
                    '$totalAlerts تنبيه نشط',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// بطاقات المؤشرات الخمسة — تتكيّف مع عرض الشاشة.
  Widget _buildKpis() {
    final cards = <Widget>[
      _KpiCard(
        title: 'مبيعات اليوم',
        value: _fmt(_todaySales),
        icon: Icons.today_outlined,
        color: AppColors.primaryTextFor(context),
        onTap: () => context.go('/invoices'),
      ),
      _KpiCard(
        title: 'مبيعات الشهر',
        value: _fmt(_monthSales),
        icon: Icons.calendar_month_outlined,
        color: AppColors.successFor(context),
        onTap: () => context.go('/invoices'),
      ),
      _KpiCard(
        title: 'النقد المتاح',
        value: _fmt(_cashAvailable),
        icon: Icons.account_balance_wallet_outlined,
        color: AppColors.infoFor(context),
        onTap: () => context.go('/funds'),
      ),
      _KpiCard(
        title: 'ذمم العملاء (مدين)',
        value: _fmt(_customerReceivables),
        icon: Icons.person_outline,
        color: AppColors.warningFor(context),
        onTap: () => context.go('/reports/aging'),
      ),
      _KpiCard(
        title: 'ذمم الموردين (دائن)',
        value: _fmt(_supplierPayables),
        icon: Icons.local_shipping_outlined,
        color: AppColors.dangerFor(context),
        onTap: () => context.go('/reports/aging'),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 1280 ? 5 : (width >= 980 ? 3 : (width >= 640 ? 2 : 1));
        const gap = AppDimens.s3;
        final itemWidth = (width - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final c in cards) SizedBox(width: itemWidth, child: c),
          ],
        );
      },
    );
  }

  Widget _buildChartSection() {
    return _Section(
      title: 'المبيعات مقابل المصروفات',
      subtitle: 'آخر ٦ أشهر',
      trailing:
          _Legend(color: AppColors.successFor(context), label: 'مبيعات'),
      trailing2: _Legend(color: AppColors.dangerFor(context), label: 'مصروفات'),
      child: _SalesExpensesChart(points: _chart, currency: _currencySymbol),
    );
  }

  Widget _buildAlertSection() {
    final alerts = <Widget>[];

    if (_lowStockCount > 0) {
      alerts.add(_AlertTile(
        icon: Icons.inventory_2_outlined,
        color: AppColors.warningFor(context),
        title: '$_lowStockCount صنف تحت الحد الأدنى',
        subtitle: 'راجع المخزون وأعد الطلب قبل نفاده',
        actionLabel: 'عرض',
        onTap: () => context.go('/inventory'),
      ));
    }
    if (_chequesOverdue > 0) {
      alerts.add(_AlertTile(
        icon: Icons.error_outline,
        color: AppColors.dangerFor(context),
        title: '$_chequesOverdue شيك متأخر عن الاستحقاق',
        subtitle: 'مطلوب إجراء فوري — تحصيل أو ترحيل',
        actionLabel: 'الشيكات',
        onTap: () => context.go('/cheques'),
      ));
    }
    if (_chequesDueSoon > 0) {
      alerts.add(_AlertTile(
        icon: Icons.schedule,
        color: AppColors.warningFor(context),
        title: '$_chequesDueSoon شيك يستحق خلال ٧ أيام',
        subtitle: 'جهّز الأرصدة اللازمة قبل تاريخ الاستحقاق',
        actionLabel: 'الشيكات',
        onTap: () => context.go('/cheques'),
      ));
    }
    if (_draftInvoices > 0) {
      alerts.add(_AlertTile(
        icon: Icons.edit_note_outlined,
        color: AppColors.primaryTextFor(context),
        title: '$_draftInvoices فاتورة مسودة غير مُرحّلة',
        subtitle: 'ترحيل الفواتير يحدّث الأرصدة والقيود',
        actionLabel: 'الفواتير',
        onTap: () => context.go('/invoices'),
      ));
    }
    if (_pendingPayments > 0) {
      alerts.add(_AlertTile(
        icon: Icons.pending_actions_outlined,
        color: AppColors.infoFor(context),
        title: '$_pendingPayments دفعة بانتظار الاعتماد',
        subtitle: 'الدفعات المعلّقة لا تؤثر على الأرصدة حتى تُعتمد',
        actionLabel: 'المدفوعات',
        onTap: () => context.go('/payments'),
      ));
    }

    return _Section(
      title: 'تنبيهات ذكية',
      subtitle: alerts.isEmpty ? null : '${alerts.length} تنبيه',
      child: alerts.isEmpty
          ? const EmptyState(
              icon: Icons.verified_outlined,
              title: 'لا توجد تنبيهات',
              message: 'كل شيء تحت السيطرة — لا مخزون منخفض ولا شيكات مستحقة.',
              compact: true,
            )
          : Column(
              children: [
                for (var i = 0; i < alerts.length; i++) ...[
                  if (i > 0) const SizedBox(height: AppDimens.s2),
                  alerts[i],
                ],
              ],
            ),
    );
  }

  Widget _buildRecentSection() {
    return _Section(
      title: 'أحدث العمليات',
      subtitle: '$_invoiceCount فاتورة · $_journalCount قيد',
      trailing: TextButton.icon(
        onPressed: () => context.go('/journal-entries'),
        icon: const Icon(Icons.arrow_forward, size: 15),
        label: const Text('عرض الكل'),
      ),
      child: _recent.isEmpty
          ? const EmptyState(
              icon: Icons.history,
              title: 'لا توجد عمليات بعد',
              message: 'ستظهر هنا أحدث الفواتير والقيود فور إنشائها.',
              compact: true,
            )
          : Column(
              children: [
                for (var i = 0; i < _recent.length; i++) ...[
                  if (i > 0)
                    Divider(
                        height: 1,
                        color: AppColors.borderFor(context)
                            .withValues(alpha: 0.6)),
                  _OperationTile(
                    op: _recent[i],
                    currency: _currencySymbol,
                    onTap: () => context.go(_recent[i].route),
                  ),
                ],
              ],
            ),
    );
  }

  Widget _buildQuickActions() {
    final actions = <(IconData, String, String, Color, String)>[
      (Icons.point_of_sale, 'نقطة بيع', 'إصدار إيصال سريع', AppColors.successFor(context), '/pos'),
      (Icons.add_circle_outline, 'قيد يومي', 'إنشاء قيد محاسبي', AppColors.primaryTextFor(context), '/journal-entries/create'),
      (Icons.receipt_long, 'فاتورة جديدة', 'فاتورة مبيعات', AppColors.infoFor(context), '/invoices/create'),
      (Icons.payments_outlined, 'دفعة جديدة', 'تسجيل دفعة', AppColors.warningFor(context), '/payments/create'),
      (Icons.swap_horiz, 'تحويل صناديق', 'تحويل بين الصناديق', AppColors.dangerFor(context), '/funds/transfer'),
    ];

    return _Section(
      title: 'إجراءات سريعة',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final cols = width >= 1100 ? 5 : (width >= 860 ? 3 : (width >= 560 ? 2 : 1));
          const gap = AppDimens.s3;
          final itemWidth = (width - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final a in actions)
                SizedBox(
                  width: itemWidth,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                    onTap: () => context.go(a.$5),
                    child: Container(
                      padding: const EdgeInsets.all(AppDimens.s3),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceFor(context),
                        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                        border: Border.all(color: AppColors.borderFor(context)),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: a.$4.withValues(alpha: 0.12),
                              borderRadius:
                                  BorderRadius.circular(AppDimens.radiusSmall),
                            ),
                            child: Icon(a.$1, size: 19, color: a.$4),
                          ),
                          const SizedBox(width: AppDimens.s3),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(a.$2,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.bodySmallFor(context)
                                        .copyWith(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700)),
                                Text(a.$3,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.bodySmallFor(context)
                                        .copyWith(
                                            fontSize: 11,
                                            color:
                                                AppColors.textMutedFor(context))),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  String _fmt(dynamic amount) {
    final d = parseMoneyOrZero(amount);
    final text = d == d.truncate() && d.abs() < Decimal.fromInt(1000000000)
        ? formatMoney(d, decimals: 0)
        : formatMoney(d, decimals: 2);
    return '$text $_currencySymbol';
  }
}

// ════════════════════════════════════════════════════════════════════
// عناصر مساعدة
// ════════════════════════════════════════════════════════════════════

/// قسم بعنوان ووصف اختياريين وشريط أدوات مصغّر.
class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
    this.trailing2,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget? trailing2;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(title,
                style: AppTextStyles.titleMediumFor(context)
                    .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
            if (subtitle != null) ...[
              const SizedBox(width: AppDimens.s2),
              Text(
                subtitle!,
                style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontSize: 11.5, color: AppColors.textMutedFor(context)),
              ),
            ],
            const Spacer(),
            if (trailing2 != null) ...[trailing2!, const SizedBox(width: AppDimens.s3)],
            if (trailing != null) trailing!,
          ],
        ),
        const SizedBox(height: AppDimens.s3),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppDimens.s4),
          decoration: BoxDecoration(
            color: AppColors.surfaceFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusCard),
            border: Border.all(color: AppColors.borderFor(context)),
            boxShadow: AppColors.isDark(context) ? null : AppDimens.cardShadow,
          ),
          child: child,
        ),
      ],
    );
  }
}

/// بطاقة مؤشر واحدة.
class _KpiCard extends StatelessWidget {
  const _KpiCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      onTap: onTap,
      child: Container(
        height: 96,
        padding: const EdgeInsets.all(AppDimens.s3),
        decoration: BoxDecoration(
          color: AppColors.surfaceFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(color: AppColors.borderFor(context)),
          boxShadow: AppColors.isDark(context) ? null : AppDimens.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                  ),
                  child: Icon(icon, size: 15, color: color),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMutedFor(context)),
                  ),
                ),
              ],
            ),
            const Spacer(),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                value,
                style: AppTextStyles.moneyCellFor(context).copyWith(
                    fontSize: 19, fontWeight: FontWeight.w800, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// مفتاح الرسم البياني.
class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
              color: color, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 5),
        Text(label,
            style: AppTextStyles.bodySmallFor(context).copyWith(
                fontSize: 11, color: AppColors.textMutedFor(context))),
      ],
    );
  }
}

/// رسم أعمدة مزدوج: مبيعات ومصروفات لكل شهر.
class _SalesExpensesChart extends StatelessWidget {
  const _SalesExpensesChart({required this.points, required this.currency});

  final List<_MonthPoint> points;
  final String currency;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return const SizedBox(
        height: 160,
        child: EmptyState(
          icon: Icons.bar_chart,
          title: 'لا توجد بيانات كافية',
          message: 'سيظهر الرسم البياني بعد تسجيل فواتير ومدفوعات.',
          compact: true,
        ),
      );
    }

    var maxValue = Decimal.zero;
    for (final p in points) {
      final m = p.sales > p.expenses ? p.sales : p.expenses;
      if (m > maxValue) maxValue = m;
    }
    if (maxValue == Decimal.zero) maxValue = Decimal.one;

    final salesColor = AppColors.successFor(context);
    final expenseColor = AppColors.dangerFor(context);
    final gridColor = AppColors.borderFor(context).withValues(alpha: 0.7);

    return LayoutBuilder(
      builder: (context, constraints) {
        const chartHeight = 168.0;
        return Column(
          children: [
            SizedBox(
              height: chartHeight,
              child: Stack(
                children: [
                  // خطوط الشبكة الأفقية
                  Positioned.fill(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (var i = 0; i < 4; i++)
                          Container(height: 1, color: gridColor),
                      ],
                    ),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final p in points)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _bar(
                                  value: p.sales,
                                  max: maxValue,
                                  maxHeight: chartHeight,
                                  color: salesColor,
                                  tooltip:
                                      '${p.label}: ${formatMoney(p.sales, decimals: 0)} $currency',
                                ),
                                const SizedBox(width: 3),
                                _bar(
                                  value: p.expenses,
                                  max: maxValue,
                                  maxHeight: chartHeight,
                                  color: expenseColor,
                                  tooltip:
                                      '${p.label}: ${formatMoney(p.expenses, decimals: 0)} $currency',
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppDimens.s2),
            Row(
              children: [
                for (final p in points)
                  Expanded(
                    child: Center(
                      child: Text(
                        p.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 10.5,
                            color: AppColors.textMutedFor(context)),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _bar({
    required Decimal value,
    required Decimal max,
    required double maxHeight,
    required Color color,
    required String tooltip,
  }) {
    final ratio = max == Decimal.zero
        ? 0.0
        : (value.toDouble() / max.toDouble()).clamp(0.0, 1.0);
    final height = math.max(2.0, (maxHeight - 6) * ratio);
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 12,
        height: height,
        decoration: BoxDecoration(
          color: value == Decimal.zero
              ? color.withValues(alpha: 0.25)
              : color,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        ),
      ),
    );
  }
}

/// سطر تنبيه واحد.
class _AlertTile extends StatelessWidget {
  const _AlertTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.s3, vertical: AppDimens.s2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: AppDimens.s3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: color)),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 11,
                          color: AppColors.textMutedFor(context))),
                ],
              ),
            ),
            const SizedBox(width: AppDimens.s2),
            Text(actionLabel,
                style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: color)),
            const SizedBox(width: 2),
            Icon(Icons.chevron_left, size: 16, color: color),
          ],
        ),
      ),
    );
  }
}

/// سطر عملية حديثة.
class _OperationTile extends StatelessWidget {
  const _OperationTile({
    required this.op,
    required this.currency,
    required this.onTap,
  });

  final _Operation op;
  final String currency;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppDimens.s2),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: op.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Icon(op.icon, size: 16, color: op.color),
            ),
            const SizedBox(width: AppDimens.s3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(op.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 12.5, fontWeight: FontWeight.w700)),
                  if (op.subtitle.isNotEmpty)
                    Text(op.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 11,
                            color: AppColors.textMutedFor(context))),
                ],
              ),
            ),
            const SizedBox(width: AppDimens.s2),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (op.amount != null)
                  Text(
                    '${formatMoney(op.amount, decimals: 0)} $currency',
                    style: AppTextStyles.moneyCellFor(context)
                        .copyWith(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                if (op.date != null)
                  Text(
                    _formatDate(op.date!),
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                        fontSize: 10.5,
                        color: AppColors.textMutedFor(context)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _formatDate(DateTime d) {
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    return '$dd/$mm/${d.year}';
  }
}
