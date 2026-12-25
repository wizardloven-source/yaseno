// ============================================================================
// PartySummaryCard — بطاقة ملخّص العميل/المورّد أعلى كشف الحساب (RTL)
// ============================================================================
// تُظهر أربعة مؤشرات سريعة قبل الجدول:
//   • إجمالي المدين (للعميل: مبيعات / للمورّد: مشتريات)
//   • إجمالي الدائن (المدفوعات)
//   • الرصيد الحالي
//   • الشيكات المعلّقة (عدداً ومبلغاً) من GET /api/cheques?party_type=...
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../services/api_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/money_utils.dart';

/// أنواع الأطراف المدعومة في البطاقة.
enum PartyKind { customer, supplier }

class PartySummaryCard extends StatefulWidget {
  final PartyKind kind;
  final String partyId;
  final String partyName;
  final String currency;
  final Decimal totalDebit;
  final Decimal totalCredit;
  final Decimal currentBalance;
  final int movementCount;

  const PartySummaryCard({
    super.key,
    required this.kind,
    required this.partyId,
    required this.partyName,
    required this.currency,
    required this.totalDebit,
    required this.totalCredit,
    required this.currentBalance,
    this.movementCount = 0,
  });

  @override
  State<PartySummaryCard> createState() => _PartySummaryCardState();
}

class _PartySummaryCardState extends State<PartySummaryCard> {
  final _api = ApiService();

  bool _loadingCheques = true;
  int _chequeCount = 0;
  Decimal _chequeAmount = Decimal.zero;
  int _dueSoonCount = 0;

  static const _pendingStatuses = {'in_portfolio', 'under_collection'};

  @override
  void initState() {
    super.initState();
    _loadCheques();
  }

  @override
  void didUpdateWidget(covariant PartySummaryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.partyId != widget.partyId) _loadCheques();
  }

  Future<void> _loadCheques() async {
    if (!mounted) return;
    setState(() => _loadingCheques = true);
    try {
      final res = await _api.get('cheques', queryParameters: {
        'party_type': widget.kind == PartyKind.customer ? 'customer' : 'supplier',
        'limit': 500,
      });
      final data = res['data'];
      final raw = data is Map ? data['items'] : data;
      final list = raw is List
          ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e))
          : const <Map<String, dynamic>>[];
      var count = 0;
      var amount = Decimal.zero;
      var soon = 0;
      final today = DateTime.now();
      for (final c in list) {
        if ((c['party_id'] ?? '').toString() != widget.partyId) continue;
        final st = (c['status'] ?? '').toString();
        if (!_pendingStatuses.contains(st)) continue;
        count++;
        amount += parseMoneyOrZero(c['amount']);
        final due = DateTime.tryParse((c['due_date'] ?? '').toString());
        if (due != null && !due.isBefore(today)) {
          if (due.difference(today).inDays <= 7) soon++;
        }
      }
      if (!mounted) return;
      setState(() {
        _chequeCount = count;
        _chequeAmount = amount;
        _dueSoonCount = soon;
        _loadingCheques = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingCheques = false);
    }
  }

  bool get _isCustomer => widget.kind == PartyKind.customer;

  @override
  Widget build(BuildContext context) {
    final debitLabel = _isCustomer ? 'إجمالي المبيعات (مدين)' : 'إجمالي المشتريات (مدين)';
    final creditLabel = _isCustomer ? 'إجمالي المقبوضات (دائن)' : 'إجمالي المدفوعات (دائن)';
    final chequeLabel = _isCustomer ? 'شيكات معلّقة واردة' : 'شيكات معلّقة صادرة';

    return Container(
      margin: const EdgeInsets.fromLTRB(
          AppDimens.s5, AppDimens.s3, AppDimens.s5, 0),
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: AppColors.isDark(context)
                      ? AppColors.darkPrimaryContainer
                      : AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                ),
                child: Icon(
                  _isCustomer ? Icons.person_outline : Icons.local_shipping_outlined,
                  size: 16,
                  color: AppColors.primaryTextFor(context),
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: Text(
                  widget.partyName,
                  style: AppTextStyles.titleSmallFor(context).copyWith(
                      fontSize: 14, fontWeight: FontWeight.w700),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.movementCount > 0)
                Text(
                  '${widget.movementCount} حركة في الفترة',
                  style: AppTextStyles.bodySmallFor(context)
                      .copyWith(fontSize: 11),
                ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          Wrap(
            spacing: AppDimens.s3,
            runSpacing: AppDimens.s2,
            children: [
              _stat(
                context,
                label: debitLabel,
                value: formatMoneyCurrency(widget.totalDebit,
                    currency: widget.currency),
                icon: Icons.arrow_upward,
                color: AppColors.dangerFor(context),
              ),
              _stat(
                context,
                label: creditLabel,
                value: formatMoneyCurrency(widget.totalCredit,
                    currency: widget.currency),
                icon: Icons.arrow_downward,
                color: AppColors.successFor(context),
              ),
              _stat(
                context,
                label: 'الرصيد الحالي',
                value: formatMoneyCurrency(widget.currentBalance,
                    currency: widget.currency),
                icon: Icons.account_balance_wallet_outlined,
                color: widget.currentBalance >= Decimal.zero
                    ? AppColors.primaryTextFor(context)
                    : AppColors.dangerFor(context),
                emphasis: true,
              ),
              _stat(
                context,
                label: chequeLabel,
                value: _loadingCheques
                    ? '...'
                    : (_chequeCount == 0
                        ? 'لا يوجد'
                        : formatMoneyCurrency(_chequeAmount, currency: widget.currency)),
                icon: _isCustomer
                    ? Icons.move_to_inbox_outlined
                    : Icons.outbox_outlined,
                color: AppColors.warningFor(context),
                badge: !_loadingCheques && _dueSoonCount > 0
                    ? '$_dueSoonCount مستحق قريباً'
                    : null,
                onTap: () => context.go('/cheques'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(
    BuildContext context, {
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    bool emphasis = false,
    String? badge,
    VoidCallback? onTap,
  }) {
    final body = Container(
      constraints: const BoxConstraints(minWidth: 168),
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: emphasis
            ? color.withValues(alpha: 0.08)
            : (AppColors.isDark(context)
                ? AppColors.darkSurfaceSunken
                : const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(
          color: emphasis ? color.withValues(alpha: 0.35) : Colors.transparent,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 10.5, fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              value,
              style: AppTextStyles.moneyCellFor(context).copyWith(
                fontSize: emphasis ? 14 : 13,
                fontWeight: emphasis ? FontWeight.w700 : FontWeight.w600,
                color: color,
              ),
            ),
          ),
          if (badge != null) ...[
            const SizedBox(height: 2),
            Text(
              badge,
              style: AppTextStyles.bodySmallFor(context).copyWith(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: AppColors.warningFor(context)),
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      child: body,
    );
  }
}
