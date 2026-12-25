import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/currency_helper.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_dialog.dart';

class FundListScreen extends StatefulWidget {
  const FundListScreen({super.key});

  @override
  State<FundListScreen> createState() => _FundListScreenState();
}

class _FundListScreenState extends State<FundListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _funds = [];
  bool _isLoading = true;
  String? _error;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadFunds();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// الصناديق بعد تطبيق البحث (الاسم أو الرمز أو العملة).
  List<Map<String, dynamic>> get _visibleFunds {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _funds;
    return _funds.where((f) {
      final haystack = [
        f['name'],
        f['code'],
        f['currency'],
        f['fund_type'],
      ].map((e) => (e ?? '').toString().toLowerCase()).join(' ');
      return haystack.contains(q);
    }).toList();
  }

  /// شريط البحث أعلى قائمة الصناديق.
  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      child: SizedBox(
        height: AppDimens.inputHeight,
        child: TextField(
          controller: _searchController,
          onChanged: (v) => setState(() => _query = v),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'بحث بالاسم أو الرمز أو العملة…',
            prefixIcon: const Icon(Icons.search, size: 20),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    tooltip: 'مسح البحث',
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  ),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ),
    );
  }

  Future<void> _loadFunds() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('funds');
      final data = response['data'] ?? response;
      final items = (data is Map ? data['items'] : data) ?? [];
      setState(() {
        _funds = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _deleteFund(String fundId) async {
    final confirmed = await AppDialog.confirm(
      context,
      title: 'حذف الصندوق',
      message: 'هل أنت متأكد من حذف هذا الصندوق؟',
      confirmLabel: 'حذف',
      danger: true,
    );
    if (confirmed != true) return;
    try {
      final res = await _api.delete('funds/$fundId');
      if (res['success'] == false) {
        throw Exception(res['message'] ?? 'فشل حذف الصندوق');
      }
      _loadFunds();
    } catch (e) {
      if (mounted) AppToast.info(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الصناديق النقدية'),
        centerTitle: true,
        actions: [
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadFunds),
        ],
      ),
      body: _buildBody(),
      floatingActionButton: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          FloatingActionButton.extended(
            heroTag: 'transfer',
            onPressed: () async {
              await context.push('/funds/transfer');
              _loadFunds();
            },
            icon: const Icon(Icons.swap_horiz),
            label: const Text('تحويل'),
          ),
          const SizedBox(height: 12),
          FloatingActionButton(
            heroTag: 'add',
            onPressed: () async {
              await context.push('/funds/create');
              _loadFunds();
            },
            child: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    final visible = _visibleFunds;
    return Column(
      children: [
        if (_error != null)
          MaterialBanner(
            content: Text(ErrorUtils.sanitize(_error)),
            leading: const Icon(Icons.wifi_off, color: AppColors.warning),
            actions: [
              TextButton(onPressed: _loadFunds, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
        if (_funds.isNotEmpty) _buildSearchBar(),
        if (_funds.isEmpty && _error == null)
          Expanded(
            child: EmptyState(
              icon: Icons.account_balance_wallet_outlined,
              title: 'لا توجد صناديق بعد',
              message: 'أنشئ أول صندوق لتتبع النقدية.',
              actionLabel: 'صندوق جديد',
              onAction: () async {
                await context.push('/funds/create');
                _loadFunds();
              },
            ),
          )
        else if (visible.isEmpty)
          Expanded(
            child: EmptyState(
              icon: Icons.search_off,
              title: 'لا توجد نتائج مطابقة',
              message: 'جرّب تعديل كلمة البحث.',
              actionLabel: 'مسح البحث',
              onAction: () {
                _searchController.clear();
                setState(() => _query = '');
              },
            ),
          )
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadFunds,
              child: ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final fund = visible[index];
                  final status = fund['status'] ?? 'active';
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: status == 'active' ? AppColors.successContainer : Theme.of(context).colorScheme.outlineVariant,
                        child: Icon(Icons.account_balance_wallet,
                            color: status == 'active' ? AppColors.success : Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      title: Text('${fund['name'] ?? ''}', style: AppTextStyles.titleMedium),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('الرمز: ${fund['code'] ?? ''}'),
                          Text('العملة: ${fund['currency'] ?? CurrencyHelper.baseCurrency}'),
                          if (fund['fund_type'] != null) Text('النوع: ${fund['fund_type']}'),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.receipt_long),
                            tooltip: 'التفاصيل',
                            onPressed: () async {
                              final fundId = fund['id']?.toString() ?? '';
                              final fundName = '${fund['name'] ?? ''}';
                              await context.push('/funds/$fundId/detail?name=${Uri.encodeComponent(fundName)}');
                              _loadFunds();
                            },
                          ),
                          PopupMenuButton(
                            itemBuilder: (ctx) => [
                              const PopupMenuItem(value: 'edit', child: Text('تعديل')),
                              const PopupMenuItem(value: 'delete', child: Text('حذف', style: TextStyle(color: AppColors.danger))),
                            ],
                            onSelected: (v) async {
                              if (v == 'edit') {
                                await context.push('/funds/${fund['id']}');
                                _loadFunds();
                              } else if (v == 'delete') {
                                _deleteFund(fund['id']);
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}
