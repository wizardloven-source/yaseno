import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

class PickingListScreen extends StatefulWidget {
  const PickingListScreen({super.key});

  @override
  State<PickingListScreen> createState() => _PickingListScreenState();
}

class _PickingListScreenState extends State<PickingListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final q = _searchController.text.trim();
      final items = await _api.getPickingLists(queryParameters: {
        if (_statusFilter.isNotEmpty) 'status': _statusFilter,
        if (q.isNotEmpty) 'q': q,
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
      case 'pending':
        return AppColors.warning;
      case 'picking':
        return AppColors.info;
      case 'packed':
        return AppColors.secondary;
      case 'shipped':
        return AppColors.success;
      case 'cancelled':
        return AppColors.danger;
      default:
        return AppColors.secondary;
    }
  }

  String _statusLabel(String? status) {
    switch (status) {
      case 'pending':
        return 'بالانتظار';
      case 'picking':
        return 'قيد الانتقاء';
      case 'packed':
        return 'مجهزة';
      case 'shipped':
        return 'مشحونة';
      case 'cancelled':
        return 'ملغاة';
      default:
        return status ?? '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('قوائم الانتقاء'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String?>(
            icon: const Icon(Icons.filter_list),
            onSelected: (v) {
              setState(() => _statusFilter = v ?? '');
              _load();
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(value: '', child: Text('الكل')),
              PopupMenuItem(value: 'pending', child: Text('بالانتظار')),
              PopupMenuItem(value: 'picking', child: Text('قيد الانتقاء')),
              PopupMenuItem(value: 'packed', child: Text('مجهزة')),
              PopupMenuItem(value: 'shipped', child: Text('مشحونة')),
              PopupMenuItem(value: 'cancelled', child: Text('ملغاة')),
            ],
          ),
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppDimens.s3),
            child: TextField(
              controller: _searchController,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              decoration: InputDecoration(
                hintText: 'بحث برقم القائمة أو العميل أو الأمر',
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _searchController.clear();
                    _load();
                  },
                ),
              ),
            ),
          ),
          Expanded(child: _buildBody()),
        ],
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
              TextButton(onPressed: _load, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
        if (_items.isEmpty && _error == null)
          const Expanded(
            child: EmptyState(
              icon: Icons.inventory_2_outlined,
              title: 'لا توجد قوائم انتقاء',
              message: 'تُنشأ قوائم الانتقاء من أمر البيع المؤكد',
            ),
          )
        else if (_items.isNotEmpty)
          Expanded(
            child: RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
                itemCount: _items.length,
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final status = (item['status'] ?? 'pending').toString();
                  return Card(
                    margin: const EdgeInsets.only(bottom: AppDimens.s2),
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor:
                            _statusColor(status).withValues(alpha: 0.1),
                        child: Icon(Icons.inventory_2,
                            color: _statusColor(status)),
                      ),
                      title: Text(
                        item['picking_number'] ?? 'قائمة انتقاء',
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
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusCard),
                        ),
                        child: Text(
                          _statusLabel(status),
                          style: TextStyle(
                              color: _statusColor(status), fontSize: 11),
                        ),
                      ),
                      onTap: () => context.push('/sales/picking/${item['id']}'),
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
