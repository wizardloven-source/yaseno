// frontend/lib/presentation/screens/accounting/journal_dashboard_screen.dart
//
// لوحة المحاسبة — بطاقة لكل دفتر قيود (مبيعات / مشتريات / صندوق / بنك).
//
// البيانات تأتي مجمَّعة من الخادم عبر `GET /api/accounting/journal-dashboard`
// (تجميع SQL مع limit/offset)، فلا تُحمَّل الجداول كاملة في الواجهة أبداً.
// الفلاتر (العملة + نطاق التاريخ) تُطبَّق على الخادم وتُحمل معنا إلى شاشة
// التفصيل، فيفتح الضغط على البطاقة قائمة القيود بنفس العملة ونفس المدة.

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';

import '../../../data/models/accounting/journal_dashboard_card.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/money_utils.dart';
import '../../providers/accounting_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// العملات المعروضة في قائمة الفلتر. القائمة ثابتة ومقصورة على العملات
/// الرئيسية المتداولة في النظام، وتُرسل للخادم بحروف كبيرة كما يتوقع.
const List<String> _kDashboardCurrencies = <String>['SYP', 'USD', 'EUR', 'TRY'];

class JournalDashboardScreen extends StatefulWidget {
  const JournalDashboardScreen({super.key});

  @override
  State<JournalDashboardScreen> createState() => _JournalDashboardScreenState();
}

class _JournalDashboardScreenState extends State<JournalDashboardScreen> {
  String? _currency;
  DateTime? _fromDate;
  DateTime? _toDate;

  static const int _pageSize = 10;
  int _offset = 0;

  @override
  void initState() {
    super.initState();
    // الجلب الأول بعد بناء الشجرة كي لا نستخدم context قبل أن يكون جاهزاً.
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() {
    return context.read<AccountingProvider>().loadJournalDashboard(
          limit: _pageSize,
          offset: _offset,
          currency: _currency,
          fromDate: _fromDate,
          toDate: _toDate,
        );
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _fromDate = picked;
      } else {
        _toDate = picked;
      }
      _offset = 0; // تغيير الفلتر يعيد الترقيم إلى الصفحة الأولى.
    });
    await _load();
  }

  void _clearFilters() {
    setState(() {
      _currency = null;
      _fromDate = null;
      _toDate = null;
      _offset = 0;
    });
    _load();
  }

  bool get _hasFilters =>
      _currency != null || _fromDate != null || _toDate != null;

  /// بناء رابط قائمة القيود مع حمل الفلترة الحالية إليها.
  ///
  /// نمرّر التاريخ والعملة في الاستعلام نفسه، فتُقرأ في شاشة القائمة من
  /// `GoRouterState.uri.queryParameters` وتُطبَّق مباشرة على الخادم.
  String _listRouteFor(JournalDashboardCard card) {
    final params = <String, String>{'kind': card.kind};
    if (_currency != null) params['currency'] = _currency!;
    if (_fromDate != null) {
      params['from_date'] = _isoDate(_fromDate!);
    }
    if (_toDate != null) params['to_date'] = _isoDate(_toDate!);
    final query = Uri(queryParameters: params).query;
    return '/journal-entries?$query';
  }

  String _isoDate(DateTime value) => value.toIso8601String().split('T')[0];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          _buildFilterBar(),
          Expanded(
            child: Consumer<AccountingProvider>(
              builder: (context, provider, _) {
                if (provider.isLoading && provider.dashboardCards.isEmpty) {
                  return const LoadingState();
                }
                if (provider.error != null && provider.dashboardCards.isEmpty) {
                  return EmptyState(
                    icon: Icons.error_outline,
                    title: 'تعذر تحميل لوحة المحاسبة',
                    message: '${provider.error}',
                    actionLabel: 'إعادة المحاولة',
                    onAction: _load,
                  );
                }
                if (provider.dashboardCards.isEmpty) {
                  return EmptyState(
                    icon: Icons.dashboard_outlined,
                    title: 'لا توجد دفاتر قيود',
                    message: 'لا توجد بيانات مطابقة للفترة أو العملة المختارة',
                    actionLabel: _hasFilters ? 'إزالة الفلاتر' : null,
                    onAction: _hasFilters ? _clearFilters : null,
                  );
                }
                return RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(AppDimens.s3),
                    children: [
                      _buildSummaryStrip(provider.dashboardCards),
                      const SizedBox(height: AppDimens.s3),
                      ...provider.dashboardCards.map(_buildCard),
                      _buildPager(provider),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // ─── شريط الفلاتر (العملة + التاريخ) ─────────────────────────────────
  Widget _buildFilterBar() {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: const BoxDecoration(
        color: AppColors.cardBackground,
        boxShadow: AppDimens.cardShadow,
      ),
      child: Row(
        children: [
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outline),
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String?>(
                  value: _currency,
                  isExpanded: true,
                  hint: const Text('كل العملات'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('كل العملات'),
                    ),
                    ..._kDashboardCurrencies.map(
                      (code) => DropdownMenuItem<String?>(
                        value: code,
                        child: Text(code),
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    setState(() {
                      _currency = value;
                      _offset = 0;
                    });
                    _load();
                  },
                ),
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _pickDate(isFrom: true),
              icon: const Icon(Icons.calendar_today, size: 16),
              label: Text(
                _fromDate != null
                    ? DateFormat('dd/MM').format(_fromDate!)
                    : 'من',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _pickDate(isFrom: false),
              icon: const Icon(Icons.calendar_today, size: 16),
              label: Text(
                _toDate != null ? DateFormat('dd/MM').format(_toDate!) : 'إلى',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (_hasFilters) ...[
            const SizedBox(width: AppDimens.s2),
            IconButton(
              tooltip: 'إزالة الفلاتر',
              onPressed: _clearFilters,
              icon: const Icon(Icons.filter_alt_off, color: AppColors.danger),
            ),
          ],
        ],
      ),
    );
  }

  // ─── شريط ملخّص أعلى البطاقات ────────────────────────────────────────
  Widget _buildSummaryStrip(List<JournalDashboardCard> cards) {
    var drafts = 0;
    var posted = 0;
    var pending = 0.0;
    for (final card in cards) {
      drafts += card.draftCount;
      posted += card.postedCount;
      pending += card.pendingAmount;
    }
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _summaryItem('مسودات', '$drafts', AppColors.warning),
          _summaryItem('مرحّل', '$posted', AppColors.success),
          _summaryItem(
            'معلّق',
            formatMoneyCurrency(pending, currency: _currency),
            AppColors.totalAccent,
          ),
        ],
      ),
    );
  }

  Widget _summaryItem(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: AppDimens.s1),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
      ],
    );
  }

  // ─── بطاقة دفتر واحد ─────────────────────────────────────────────────
  Widget _buildCard(JournalDashboardCard card) {
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s3),
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        onTap: () => context.push(_listRouteFor(card)),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(AppDimens.s2),
                    decoration: BoxDecoration(
                      color: _kindColor(card.kind).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                    ),
                    child: Icon(
                      _kindIcon(card.kind),
                      color: _kindColor(card.kind),
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          card.label,
                          style: AppTextStyles.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          card.lastPostingDate != null
                              ? 'آخر ترحيل: ${card.lastPostingDate}'
                              : 'لم يُرحَّل أي قيد بعد',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildPeriodChip(card),
                ],
              ),
              const SizedBox(height: AppDimens.s3),
              const Divider(height: 1),
              const SizedBox(height: AppDimens.s2),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _cardAmount('مسودات', '${card.draftCount}', AppColors.warning),
                  _cardAmount(
                    'معلّق',
                    formatMoney(card.pendingAmount),
                    AppColors.totalAccent,
                  ),
                  _cardAmount('مرحّل', '${card.postedCount}', AppColors.success),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cardAmount(String label, String value, Color color) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: AppDimens.s1),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
      ],
    );
  }

  /// شريحة حالة الفترة المالية. «غير معروفة» تظهر رمادية بلا تلوين خادع.
  Widget _buildPeriodChip(JournalDashboardCard card) {
    late final Color background;
    late final Color foreground;
    late final String text;
    if (card.isPeriodClosed) {
      background = AppColors.errorContainer;
      foreground = AppColors.danger;
      text = 'فترة مغلقة';
    } else if (card.periodStatus == 'open') {
      background = AppColors.successContainer;
      foreground = AppColors.success;
      text = 'فترة مفتوحة';
    } else {
      background = AppColors.surfaceContainerHigh;
      foreground = AppColors.textSecondary;
      text = 'فترة غير محددة';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Text(
        card.periodName != null ? '$text · ${card.periodName}' : text,
        style: TextStyle(
          color: foreground,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Color _kindColor(String kind) {
    switch (kind) {
      case 'sales':
        return AppColors.success;
      case 'purchases':
        return AppColors.warning;
      case 'cash':
        return AppColors.secondary;
      case 'bank':
        return AppColors.primary;
      default:
        return AppColors.textSecondary;
    }
  }

  IconData _kindIcon(String kind) {
    switch (kind) {
      case 'sales':
        return Icons.point_of_sale_outlined;
      case 'purchases':
        return Icons.shopping_cart_outlined;
      case 'cash':
        return Icons.payments_outlined;
      case 'bank':
        return Icons.account_balance_outlined;
      default:
        return Icons.receipt_long_outlined;
    }
  }

  // ─── الترقيم (limit/offset) ───────────────────────────────────────────
  Widget _buildPager(AccountingProvider provider) {
    if (provider.dashboardTotal <= _pageSize && _offset == 0) {
      return const SizedBox.shrink();
    }
    final page = (_offset ~/ _pageSize) + 1;
    final pages = (provider.dashboardTotal / _pageSize).ceil();
    return Padding(
      padding: const EdgeInsets.only(top: AppDimens.s2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          OutlinedButton.icon(
            onPressed: _offset >= _pageSize
                ? () {
                    setState(() => _offset -= _pageSize);
                    _load();
                  }
                : null,
            icon: const Icon(Icons.chevron_right, size: 18),
            label: const Text('السابق'),
          ),
          const SizedBox(width: AppDimens.s3),
          Text(
            'صفحة $page من ${pages == 0 ? 1 : pages}',
            style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(width: AppDimens.s3),
          OutlinedButton.icon(
            onPressed: provider.dashboardHasMore
                ? () {
                    setState(() => _offset += _pageSize);
                    _load();
                  }
                : null,
            icon: const Icon(Icons.chevron_left, size: 18),
            label: const Text('التالي'),
          ),
        ],
      ),
    );
  }
}
