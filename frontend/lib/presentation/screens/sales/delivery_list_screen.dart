import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';

class DeliveryListScreen extends StatefulWidget {
  const DeliveryListScreen({super.key});

  @override
  State<DeliveryListScreen> createState() => _DeliveryListScreenState();
}

class _DeliveryListScreenState extends State<DeliveryListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';

  @override
  void initState() {
    super.initState();
    _loadDeliveries();
  }

  Future<void> _loadDeliveries() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await _api.getDeliveries(queryParameters: {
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
      case 'scheduled':
        return AppColors.secondary;
      case 'in_transit':
        return AppColors.secondary;
      case 'delivered':
        return AppColors.success;
      case 'failed':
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
      case 'scheduled':
        return 'مجدول';
      case 'in_transit':
        return 'قيد التوصيل';
      case 'delivered':
        return 'تم التسليم';
      case 'failed':
        return 'فشل التسليم';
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
        title: const Text('إشعارات التسليم'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String?>(
            icon: const Icon(Icons.filter_list),
            onSelected: (v) {
              setState(() => _statusFilter = v ?? '');
              _loadDeliveries();
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(value: '', child: Text('الكل')),
              const PopupMenuItem(value: 'draft', child: Text('مسودة')),
              const PopupMenuItem(value: 'scheduled', child: Text('مجدول')),
              const PopupMenuItem(value: 'in_transit', child: Text('قيد التوصيل')),
              const PopupMenuItem(value: 'delivered', child: Text('تم التسليم')),
              const PopupMenuItem(value: 'failed', child: Text('فشل التسليم')),
            ],
          ),
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadDeliveries),
        ],
      ),
      body: _buildBody(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          // إنشاء إشعار تسليم يتم من صفحة أمر البيع
          AppToast.info(context, 'أنشئ إشعار التسليم من صفحة أمر البيع');
        },
        backgroundColor: AppColors.success,
        foregroundColor: AppColors.textOnPrimary,
        icon: const Icon(Icons.add),
        label: const Text('إشعار تسليم'),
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
              TextButton(
                  onPressed: _loadDeliveries, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
        if (_items.isEmpty && _error == null)
          const Expanded(
            child: EmptyState(
              icon: Icons.delivery_dining_outlined,
              title: 'لا توجد إشعارات تسليم',
              message: 'لم يتم إنشاء أي إشعارات تسليم بعد',
            ),
          )
        else if (_items.isNotEmpty)
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadDeliveries,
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
                        backgroundColor:
                            _statusColor(status).withValues(alpha: 0.1),
                        child: Icon(Icons.delivery_dining,
                            color: _statusColor(status)),
                      ),
                      title: Text(
                        item['delivery_number'] ?? 'إشعار تسليم',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('العميل: ${item['customer_name'] ?? ''}'),
                          Text('الأمر: ${item['order_number'] ?? ''}'),
                        ],
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: _statusColor(status).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                        ),
                        child: Text(
                          _statusLabel(status),
                          style: TextStyle(
                              color: _statusColor(status), fontSize: 11),
                        ),
                      ),
                      onTap: () {
                        context.push('/sales/deliveries/${item['id']}');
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