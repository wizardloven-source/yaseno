import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/loading_state.dart';

class DeliveryDetailScreen extends StatefulWidget {
  final String deliveryId;

  const DeliveryDetailScreen({super.key, required this.deliveryId});

  @override
  State<DeliveryDetailScreen> createState() => _DeliveryDetailScreenState();
}

class _DeliveryDetailScreenState extends State<DeliveryDetailScreen> {
  final ApiService _api = ApiService();
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _order;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadDelivery();
  }

  Future<void> _loadDelivery() async {
    try {
      final data = await _api.getDelivery(widget.deliveryId);
      Map<String, dynamic>? order;
      final orderId = data['order_id']?.toString();
      if (orderId != null && orderId.isNotEmpty) {
        try {
          order = await _api.getSalesOrder(orderId);
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _data = data;
          _order = order;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _complete() async {
    final receivedBy = await _promptText(
        context, 'مستلم التسليم',
        hint: 'اسم المستلم');
    if (!mounted) return;
    if (receivedBy == null || receivedBy.trim().isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اكتب اسم المستلم')));
      return;
    }
    try {
      await _api.completeDelivery(widget.deliveryId, {
        'received_by': receivedBy.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم اكتمال التسليم')));
        _loadDelivery();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _fail() async {
    final reason = await _promptText(context, 'سبب فشل التسليم');
    if (!mounted) return;
    if (reason == null || reason.trim().isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اكتب سبب الفشل')));
      return;
    }
    try {
      await _api.failDelivery(widget.deliveryId, reason.trim());
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم تسجيل فشل التسليم')));
        _loadDelivery();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _cancel() async {
    try {
      await _api.cancelDelivery(widget.deliveryId);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم إلغاء إشعار التسليم')));
        _loadDelivery();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<String?> _promptText(BuildContext context, String title,
      {String? hint}) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          decoration: InputDecoration(
              labelText: hint, border: const OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('تفاصيل إشعار التسليم'),
          centerTitle: true,
          bottom: _data == null
              ? null
              : const TabBar(
                  tabs: [
                    Tab(text: 'التفاصيل', icon: Icon(Icons.info_outline, size: 18)),
                    Tab(text: 'الفاتورة', icon: Icon(Icons.receipt_long, size: 18)),
                  ],
                ),
        ),
        body: _isLoading
            ? const LoadingState(skeleton: false)
            : _data == null
                ? const SizedBox.shrink()
                : TabBarView(
                    children: [
                      _buildDetail(),
                      _buildInvoiceTab(),
                    ],
                  ),
      ),
    );
  }

  Widget _buildInvoiceTab() {
    final d = _data!;
    final order = _order;
    final status = (d['status'] ?? '').toString();
    final invoiceIds = <String>[];
    final rawIds = order?['invoice_ids'];
    if (rawIds is List) {
      invoiceIds.addAll(rawIds.map((e) => e.toString()));
    } else if (rawIds is String && rawIds.trim().isNotEmpty) {
      invoiceIds.addAll(rawIds
          .replaceAll(RegExp(r'[\[\]"]'), '')
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty));
    }
    final singleInvoiceId = order?['invoice_id']?.toString();

    if (order == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('تعذّر جلب بيانات أمر البيع لعرض الفاتورة'),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('ربط الفاتورة بأمر البيع', style: AppTextStyles.titleMedium),
        const SizedBox(height: 8),
        _infoRow('أمر البيع', order['order_number']?.toString() ?? ''),
        _infoRow('رقم الفاتورة', order['invoice_number']?.toString() ?? '—'),
        _infoRow('المبلغ المفوتر',
            order['invoiced_amount']?.toString() ?? '—'),
        _infoRow('حالة الدفع', order['payment_status']?.toString() ?? '—'),
        const SizedBox(height: 8),
        if (status != 'delivered')
          const Card(
            color: AppColors.warningContainer,
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'تُنشأ الفاتورة المبدئية تلقائياً عند اكتمال التسليم',
                style: TextStyle(fontSize: 13),
              ),
            ),
          ),
        const Divider(height: 24),
        const Text('الفواتير المرتبطة', style: AppTextStyles.titleMedium),
        const SizedBox(height: 8),
        if (invoiceIds.isEmpty)
          const Text('لا توجد فواتير مرتبطة بعد',
              style: TextStyle(color: AppColors.textSecondary))
        else
          ...invoiceIds.map((id) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const Icon(Icons.receipt_long, color: AppColors.primary),
                  title: Text(id == singleInvoiceId
                      ? '${order['invoice_number'] ?? 'فاتورة'} (الحالية)'
                      : 'فاتورة'),
                  subtitle: Text(id),
                  trailing: const Icon(Icons.arrow_forward_ios, size: 14),
                  onTap: () => context.push('/invoices/$id'),
                ),
              )),
      ],
    );
  }

  Widget _buildDetail() {
    final d = _data!;
    final status = (d['status'] ?? '').toString();
    final items = (d['items'] as List? ?? []);
    final actionable = ['draft', 'scheduled', 'in_transit'].contains(status);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(d['delivery_number'] ?? '', style: AppTextStyles.titleMedium),
        const SizedBox(height: 4),
        _statusChip(status),
        const SizedBox(height: 8),
        _infoRow('العميل', d['customer_name'] ?? ''),
        _infoRow('أمر البيع', d['order_number'] ?? ''),
        _infoRow('تاريخ التسليم', d['delivery_date'] ?? ''),
        if (d['scheduled_date'] != null)
          _infoRow('المجدول', d['scheduled_date'].toString()),
        if (d['actual_delivery_time'] != null)
          _infoRow('وقت التسليم الفعلي', d['actual_delivery_time'].toString()),
        if (d['carrier'] != null)
          _infoRow('الناقل', d['carrier'].toString()),
        if (d['driver_name'] != null)
          _infoRow('السائق', d['driver_name'].toString()),
        if (d['received_by'] != null)
          _infoRow('مستلم التسليم', d['received_by'].toString()),
        if (d['failure_reason'] != null)
          _infoRow('سبب الفشل', d['failure_reason'].toString()),
        if ((d['notes'] ?? '').toString().isNotEmpty)
          _infoRow('ملاحظات', d['notes'].toString()),

        const Divider(height: 24),

        const Text('البنود', style: AppTextStyles.titleMedium),
        const SizedBox(height: 8),
        ...items.map((l) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(AppDimens.s3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${l['product_name'] ?? ''}',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      'الكمية المسلّمة: ${l['delivered_quantity']}'
                      '${(l['ordered_quantity'] != null && (l['ordered_quantity'] as num) > 0) ? ' من ${l['ordered_quantity']}' : ''}',
                    ),
                  ],
                ),
              ),
            )),

        const SizedBox(height: 24),

        if (actionable) ...[
          ElevatedButton.icon(
            onPressed: _complete,
            icon: const Icon(Icons.check_circle),
            label: const Text('اكتمال التسليم'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.success,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _fail,
            icon: const Icon(Icons.error),
            label: const Text('فشل التسليم'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.danger,
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _cancel,
            icon: const Icon(Icons.cancel),
            label: const Text('إلغاء الإشعار'),
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
          ),
        ],
      ],
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(label,
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 13)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    final Color color;
    switch (status) {
      case 'draft':
        color = AppColors.warning;
      case 'scheduled':
      case 'in_transit':
        color = AppColors.secondary;
      case 'delivered':
        color = AppColors.success;
      case 'failed':
      case 'cancelled':
        color = AppColors.danger;
      default:
        color = AppColors.secondary;
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        ),
        child: Text(_statusLabel(status),
            style: TextStyle(color: color, fontSize: 12)),
      ),
    );
  }

  String _statusLabel(String status) {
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
        return status;
    }
  }
}