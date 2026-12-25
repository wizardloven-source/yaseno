import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

class OrderListScreen extends StatefulWidget {
  const OrderListScreen({super.key});

  @override
  State<OrderListScreen> createState() => _OrderListScreenState();
}

class _OrderListScreenState extends State<OrderListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  Future<void> _loadOrders() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await _api.getSalesOrders(queryParameters: {
        if (_statusFilter.isNotEmpty) 'status': _statusFilter,
      });
      if (mounted) {
        setState(() {
          _items = items;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = ErrorUtils.sanitize(e);
          _isLoading = false;
        });
      }
    }
  }

  Color _statusColor(String? status) {
    switch (status) {
      case 'draft':
        return AppColors.warning;
      case 'confirmed':
        return AppColors.secondary;
      case 'in_progress':
        return AppColors.secondary;
      case 'partially_delivered':
        return AppColors.warning;
      case 'delivered':
        return AppColors.success;
      case 'cancelled':
        return AppColors.danger;
      default:
        return AppColors.secondary;
    }
  }

  String _statusLabel(String? status) {
    switch (status) {
      case 'draft':
        return 'مسودة';
      case 'confirmed':
        return 'مؤكد';
      case 'in_progress':
        return 'قيد التنفيذ';
      case 'partially_delivered':
        return 'تسليم جزئي';
      case 'delivered':
        return 'تم التسليم';
      case 'cancelled':
        return 'ملغي';
      default:
        return status ?? '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('أوامر البيع'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String?>(
            icon: const Icon(Icons.filter_list),
            onSelected: (v) {
              setState(() => _statusFilter = v ?? '');
              _loadOrders();
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(value: '', child: Text('الكل')),
              const PopupMenuItem(value: 'draft', child: Text('مسودة')),
              const PopupMenuItem(value: 'confirmed', child: Text('مؤكد')),
              const PopupMenuItem(value: 'partially_delivered', child: Text('تسليم جزئي')),
              const PopupMenuItem(value: 'delivered', child: Text('تم التسليم')),
              const PopupMenuItem(value: 'cancelled', child: Text('ملغي')),
            ],
          ),
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadOrders),
        ],
      ),
      body: _buildBody(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await context.push('/sales/orders/create');
          _loadOrders();
        },
        backgroundColor: AppColors.success,
        foregroundColor: AppColors.textOnPrimary,
        icon: const Icon(Icons.add),
        label: const Text('أمر بيع جديد'),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    return Column(
      children: [
        if (_error != null)
          MaterialBanner(
            content: Text(ErrorUtils.sanitize(_error)),
            leading: const Icon(Icons.wifi_off, color: AppColors.warning),
            actions: [
              TextButton(onPressed: _loadOrders, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
        if (_items.isEmpty && _error == null)
          Expanded(
            child: EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'لا توجد أوامر بيع',
              message: 'لم يتم إنشاء أي أوامر بيع بعد',
              actionLabel: 'أمر بيع جديد',
              onAction: () async {
                await context.push('/sales/orders/create');
                _loadOrders();
              },
            ),
          )
        else if (_items.isNotEmpty)
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadOrders,
              child: ListView.builder(
                padding: const EdgeInsets.all(AppDimens.s3),
                itemCount: _items.length,
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final status = item['status'] ?? 'draft';
                  return Card(
                    margin: const EdgeInsets.only(bottom: AppDimens.s2),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: _statusColor(status).withValues(alpha: 0.1),
                        child: Icon(Icons.shopping_bag, color: _statusColor(status)),
                      ),
                      title: Text(
                        item['order_number'] ?? 'أمر بيع',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('العميل: ${item['customer_name'] ?? ''}'),
                          if (item['delivery_progress'] != null)
                            Text(
                                'التسليم: ${item['delivery_progress'].toString()}%'),
                        ],
                      ),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Container(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: _statusColor(status).withValues(alpha: 0.1),
                              borderRadius:
                                  BorderRadius.circular(AppDimens.radiusCard),
                            ),
                            child: Text(
                              _statusLabel(status),
                              style: TextStyle(
                                  color: _statusColor(status), fontSize: 11),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            formatMoneyCurrency(
                              parseMoney(item['grand_total']) ?? 0,
                              currency: (item['currency'] ?? '').toString(),
                            ),
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                        ],
                      ),
                      onTap: () {
                        context.push('/sales/orders/${item['id']}');
                      },
                    ),
                  );
                },
              ),
            ),
          )
        else
          const Expanded(child: SizedBox.shrink()),
      ],
    );
  }
}