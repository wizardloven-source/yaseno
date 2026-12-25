import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/data/repositories/customer_repository.dart';
import 'package:ya_seen_erp_flutter/data/models/customer_model.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_text_styles.dart';
import '../../utils/money_utils.dart';
import 'app_widgets.dart';

class CustomerBalanceDialog extends StatefulWidget {
  const CustomerBalanceDialog({super.key});

  @override
  State<CustomerBalanceDialog> createState() => _CustomerBalanceDialogState();
}

class _CustomerBalanceDialogState extends State<CustomerBalanceDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<Customer> _customers = [];
  List<Customer> _filtered = [];
  Customer? _selected;
  Map<String, dynamic>? _statement;
  bool _isLoading = false;
  bool _isStatementLoading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_onSearchCtrlChanged);
    _loadCustomers();
  }

  @override
  void dispose() {
    _searchCtrl.removeListener(_onSearchCtrlChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchCtrlChanged() => setState(() {});

  void _clearSearch() {
    _searchCtrl.clear();
    setState(() => _selected = null);
    _onSearchChanged('');
  }

  Future<void> _loadCustomers() async {
    setState(() => _isLoading = true);
    final list = await CustomerRepository.getCustomers(limit: 200);
    if (!mounted) return;
    setState(() {
      _customers = list;
      _filtered = list;
      _isLoading = false;
    });
  }

  void _onSearchChanged(String query) {
    if (query.isEmpty) {
      setState(() => _filtered = _customers);
      return;
    }
    final q = query.toLowerCase();
    setState(() {
      _filtered = _customers.where((c) => c.name.toLowerCase().contains(q) || c.code.toLowerCase().contains(q)).toList();
    });
  }

  Future<void> _selectCustomer(Customer c) async {
    setState(() {
      _selected = c;
      _searchCtrl.text = c.name;
      _searchCtrl.selection = TextSelection.collapsed(offset: c.name.length);
      _filtered = [];
      _isStatementLoading = true;
      _error = null;
    });
    try {
      final data = await ApiService.staticGet('customers/${c.id}/statement');
      if (!mounted) return;
      setState(() {
        _statement = data;
        _isStatementLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر تحميل كشف الحساب';
        _isStatementLoading = false;
      });
    }
  }

  void _openStatement() {
    final c = _selected!;
    final name = Uri.encodeComponent(c.name);
    Navigator.pop(context);
    context.push('/customers/${c.id}/statement?name=$name');
  }

  void _openNewInvoice() {
    Navigator.pop(context);
    context.go('/invoices/create');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: AppColors.primaryContainer, borderRadius: BorderRadius.circular(10)),
                    child: const Icon(Icons.account_balance_wallet, color: AppColors.primary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Text('رصيد عميل', style: AppTextStyles.titleMedium),
                  const Spacer(),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close, size: 20)),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _searchCtrl,
                decoration: InputDecoration(
                  hintText: 'ابحث باسم العميل أو الكود...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(icon: const Icon(Icons.clear, size: 18), onPressed: _clearSearch)
                      : null,
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onChanged: _onSearchChanged,
              ),
              const SizedBox(height: 12),
              if (_isLoading)
                const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              else if (_filtered.isNotEmpty && _selected == null)
                Container(
                  constraints: const BoxConstraints(maxHeight: 180),
                  decoration: BoxDecoration(
                    color: scheme.surface,
                    border: Border.all(color: AppColors.outlineVariant),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _filtered.length > 8 ? 8 : _filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (ctx, i) {
                      final c = _filtered[i];
                      return ListTile(
                        dense: true,
                        leading: CircleAvatar(radius: 16, backgroundColor: AppColors.primaryContainer, child: Text(c.name.characters.first.toUpperCase(), style: const TextStyle(fontSize: 12, color: AppColors.primary))),
                        title: Text(c.name, style: AppTextStyles.bodyMedium),
                        subtitle: Text(c.code, style: AppTextStyles.bodySmall),
                        onTap: () => _selectCustomer(c),
                      );
                    },
                  ),
                ),
              if (_selected != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.primaryContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.primaryContainer),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(_selected!.name, style: AppTextStyles.titleSmall),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(6)),
                            child: Text(_selected!.code, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_isStatementLoading)
                        const Center(child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator(strokeWidth: 2)))
                      else if (_error != null)
                        Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12))
                      else if (_statement != null)
                        _buildBalanceInfo()
                      else
                        const Text('لا توجد بيانات رصيد', style: AppTextStyles.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: AppButton(label: 'كشف حساب', icon: Icons.receipt_long, onPressed: _openStatement)),
                    const SizedBox(width: 8),
                    Expanded(child: AppButton(label: 'فاتورة جديدة', icon: Icons.add, variant: AppButtonVariant.success, onPressed: _openNewInvoice)),
                  ],
                ),
              ],
              if (_selected == null && !_isLoading && _filtered.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(Icons.search_off, size: 32, color: AppColors.textHint),
                      SizedBox(height: 8),
                      Text('اكتب اسم العميل لعرض رصيده', style: AppTextStyles.bodySmall),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBalanceInfo() {
    final s = _statement!;
    final balance = _toDouble(s['balance']);
    final isDebit = balance > 0;
    final items = (s['items'] as List?) ?? const [];
    final recent = items.length > 5 ? items.sublist(items.length - 5) : items;
    double totalDebit = 0;
    double totalCredit = 0;
    for (final raw in items) {
      if (raw is Map) {
        totalDebit += _toDouble(raw['debit']);
        totalCredit += _toDouble(raw['credit']);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('الرصيد الحالي', style: AppTextStyles.bodySmall),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                formatMoney(balance),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: AppTextStyles.titleMedium.copyWith(
                  color: isDebit ? AppColors.danger : AppColors.success,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Divider(height: 1),
        const SizedBox(height: 8),
        if (items.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'إجمالي مدين: ${formatMoney(totalDebit)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodySmall,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'إجمالي دائن: ${formatMoney(totalCredit)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: AppTextStyles.bodySmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text('آخر الحركات', style: AppTextStyles.bodySmall),
          const SizedBox(height: 6),
          for (final raw in recent.reversed)
            if (raw is Map)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${raw['description'] ?? ''}',
                        style: AppTextStyles.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      formatMoney(_toDouble(raw['balance'])),
                      style: AppTextStyles.bodySmall.copyWith(
                        color: _toDouble(raw['balance']) >= 0
                            ? AppColors.danger
                            : AppColors.success,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
        ] else
          const Text('لا توجد حركات مسجلة', style: AppTextStyles.bodySmall),
      ],
    );
  }

  double _toDouble(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? 0;
  }
}

void showCustomerBalanceDialog(BuildContext context) {
  showDialog(context: context, builder: (_) => const CustomerBalanceDialog());
}
