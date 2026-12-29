import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../../presentation/widgets/app_toast.dart';

class ShippingBoardScreen extends StatefulWidget {
  const ShippingBoardScreen({super.key});

  @override
  State<ShippingBoardScreen> createState() => _ShippingBoardScreenState();
}

class _ShippingBoardScreenState extends State<ShippingBoardScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;
  final _searchController = TextEditingController();

  static const List<String> _columns = ['created', 'shipped', 'delivered', 'cancelled'];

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
      final items = await _api.getShippings(queryParameters: {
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

  List<Map<String, dynamic>> _forStatus(String status) =>
      _items.where((s) => (s['status'] ?? 'created').toString() == status).toList();

  Color _statusColor(String status) {
    switch (status) {
      case 'created':
        return AppColors.warning;
      case 'shipped':
        return AppColors.info;
      case 'delivered':
        return AppColors.success;
      case 'cancelled':
        return AppColors.danger;
      default:
        return AppColors.secondary;
    }
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'created':
        return 'منشأة';
      case 'shipped':
        return 'مشحونة';
      case 'delivered':
        return 'مسلّمة';
      case 'cancelled':
        return 'ملغاة';
      default:
        return status;
    }
  }

  Future<void> _confirm(Map<String, dynamic> shipping) async {
    try {
      await _api.confirmShipping(shipping['id'].toString());
      if (mounted) {
        AppToast.success(context, 'تم تأكيد الشحنة');
        await _load();
      }
    } catch (e) {
      if (mounted) {
        AppToast.success(context, ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _showDetail(Map<String, dynamic> shipping) async {
    Map<String, dynamic> detail = shipping;
    try {
      detail = await _api.getShipping(shipping['id'].toString());
    } catch (_) {}
    if (!mounted) return;
    final items = (detail['items'] as List? ?? []);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.all(AppDimens.s3),
          children: [
            Text(detail['shipping_number'] ?? '',
                style: AppTextStyles.titleMedium),
            const SizedBox(height: 8),
            _row('الحالة', _statusLabel((detail['status'] ?? '').toString())),
            _row('العميل', (detail['customer_name'] ?? '').toString()),
            _row('الأمر', (detail['order_number'] ?? '').toString()),
            if (detail['carrier'] != null) _row('الناقل', detail['carrier'].toString()),
            if (detail['tracking_number'] != null)
              _row('رقم التتبع', detail['tracking_number'].toString()),
            if (detail['shipping_method'] != null)
              _row('طريقة الشحن', detail['shipping_method'].toString()),
            if (detail['shipped_at'] != null)
              _row('تاريخ الشحن', detail['shipped_at'].toString()),
            _row('تكلفة الشحن', (detail['shipping_cost'] ?? 0).toString()),
            const Divider(height: 24),
            const Text('البنود', style: AppTextStyles.titleMedium),
            const SizedBox(height: 8),
            ...items.map((raw) {
              final it = raw as Map<String, dynamic>;
              return ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(it['product_name']?.toString() ?? ''),
                subtitle: Text('${it['product_code'] ?? ''}'),
                trailing: Text(
                  '${it['shipped_quantity']} ${it['unit'] ?? ''}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(label,
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 13)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('لوحة الشحن'),
        centerTitle: true,
        actions: [
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _buildBody(),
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
        Padding(
          padding: const EdgeInsets.all(AppDimens.s3),
          child: TextField(
            controller: _searchController,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _load(),
            decoration: InputDecoration(
              hintText: 'بحث برقم الشحنة أو التتبع أو العميل',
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
        Expanded(
          child: _items.isEmpty && _error == null
              ? const EmptyState(
                  icon: Icons.local_shipping_outlined,
                  title: 'لا توجد شحنات',
                  message: 'أنشئ شحنة من قائمة انتقاء مجهزة',
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final status in _columns)
                        _buildColumn(status, _forStatus(status)),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildColumn(String status, List<Map<String, dynamic>> items) {
    return Container(
      width: 280,
      // اتجاهيّ: الفاصل بين الأعمدة يقف عند نهاية العمود في اتجاه القراءة.
      margin: const EdgeInsetsDirectional.only(end: AppDimens.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _statusColor(status),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(_statusLabel(status), style: AppTextStyles.titleSmall),
              const Spacer(),
              Text('${items.length}',
                  style: const TextStyle(color: AppColors.textSecondary)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              itemCount: items.length,
              itemBuilder: (context, index) => _buildCard(items[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(Map<String, dynamic> shipping) {
    final status = (shipping['status'] ?? 'created').toString();
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: InkWell(
        onTap: () => _showDetail(shipping),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(shipping['shipping_number'] ?? '',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('العميل: ${shipping['customer_name'] ?? ''}',
                  style: const TextStyle(fontSize: 12)),
              Text('الأمر: ${shipping['order_number'] ?? ''}',
                  style: const TextStyle(fontSize: 12)),
              if (shipping['carrier'] != null)
                Text('الناقل: ${shipping['carrier']}',
                    style: const TextStyle(fontSize: 12)),
              if (shipping['tracking_number'] != null)
                Text('تتبع: ${shipping['tracking_number']}',
                    style: const TextStyle(fontSize: 12)),
              if (status == 'created') ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () => _confirm(shipping),
                    icon: const Icon(Icons.check, size: 16),
                    label: const Text('تأكيد الشحن'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.success,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(36),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
