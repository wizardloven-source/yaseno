import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/loading_state.dart';

class OrderFormScreen extends StatefulWidget {
  final String? orderId;
  final bool readOnly;

  const OrderFormScreen({super.key, this.orderId, this.readOnly = false});

  @override
  State<OrderFormScreen> createState() => _OrderFormScreenState();
}

class _OrderFormScreenState extends State<OrderFormScreen> {
  final ApiService _api = ApiService();
  final _notesController = TextEditingController();
  Map<String, dynamic>? _data;
  bool _isLoading = true;


  bool get _isEdit => widget.orderId != null;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (_isEdit) {
      await _loadOrder();
    } else {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadOrder() async {
    try {
      final data = await _api.getSalesOrder(widget.orderId!);
      if (mounted) {
        setState(() {
          _data = data;
          _notesController.text = data['notes'] ?? '';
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

  Future<void> _confirm() async {
    try {
      await _api.confirmSalesOrder(widget.orderId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم تأكيد أمر البيع')));
        _loadOrder();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _ship() async {
    try {
      await _api.shipSalesOrder(widget.orderId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم تسجيل الشحن')));
        _loadOrder();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _deliver() async {
    try {
      final res = await _api.deliverSalesOrder(widget.orderId!);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تم إنشاء إشعار التسليم')));
        final deliveryId = (res['data'] is Map) ? res['data']['id'] : null;
        if (deliveryId != null) {
          context.push('/sales/deliveries/$deliveryId');
        } else {
          _loadOrder();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _invoice() async {
    try {
      await _api.createInvoiceFromOrder(widget.orderId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم إصدار الفاتورة')));
        _loadOrder();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _cancel() async {
    final reason = await _promptReason(context, 'سبب الإلغاء');
    if (reason == null) return;
    try {
      await _api.cancelSalesOrder(widget.orderId!, reason: reason);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم إلغاء أمر البيع')));
        _loadOrder();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<String?> _promptReason(BuildContext context, String title) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
              labelText: 'السبب', border: OutlineInputBorder()),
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
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.readOnly ||
                (_isEdit && _data != null && _data!['status'] != 'draft')
            ? 'تفاصيل أمر البيع'
            : 'أمر بيع جديد'),
        centerTitle: true,
      ),
      body: _isLoading
          ? const LoadingState(skeleton: false)
          : _data == null
              ? Center(
                  child: ElevatedButton.icon(
                    onPressed: () {
                      context.push('/sales/quotes');
                    },
                    icon: const Icon(Icons.request_quote),
                    label: const Text('أنشئ عرض سعر أولاً أو استخدم قائمة أوامر البيع'),
                  ),
                )
              : _buildDetail(),
    );
  }

  Widget _buildDetail() {
    final order = _data!;
    final status = (order['status'] ?? '').toString();
    final items = (order['items'] as List? ?? []);
    final now = status == 'draft';
    final confirmable = ['confirmed', 'in_progress', 'partially_delivered'].contains(status);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(order['order_number'] ?? '', style: AppTextStyles.titleMedium),
        const SizedBox(height: 4),
        _statusChip(status),
        const SizedBox(height: 8),
        _infoRow('العميل', order['customer_name'] ?? ''),
        _infoRow('رقم العميل', (order['customer_id'] ?? '').toString()),
        _infoRow('التاريخ', order['order_date'] ?? ''),
        if (order['expected_delivery_date'] != null)
          _infoRow('التسليم المتوقع', order['expected_delivery_date'].toString()),
        if (order['actual_delivery_date'] != null)
          _infoRow('تاريخ التسليم الفعلي', order['actual_delivery_date'].toString()),
        if (order['delivery_progress'] != null)
          _infoRow('نسبة التسليم', '${order['delivery_progress']}%'),
        if (order['invoice_id'] != null)
          _infoRow('الفاتورة', order['invoice_id'].toString()),
        _infoRow('العملة', order['currency'] ?? 'USD'),
        if ((order['notes'] ?? '').toString().isNotEmpty)
          _infoRow('ملاحظات', order['notes'].toString()),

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
                    Text(
                      '${l['product_name'] ?? ''} (${l['product_code'] ?? ''})',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'الكمية: ${l['quantity']} | سعر الوحدة: ${formatMoney(l['unit_price'])}',
                    ),
                    if (l['delivered_quantity'] != null &&
                        (l['delivered_quantity'] as num) > 0)
                      Text('تم التسليم: ${l['delivered_quantity']}'),
                    const SizedBox(height: 4),
                    Text(
                      'الإجمالي: ${formatMoney(l['total'])}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, color: AppColors.secondary),
                    ),
                  ],
                ),
              ),
            )),

        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(AppDimens.s3),
          decoration: BoxDecoration(
            color: AppColors.primaryContainer,
            borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الإجمالي الفرعي: ${formatMoney(order['subtotal'])}'),
              Text('الخصومات: ${formatMoney(order['total_discount'])}'),
              Text('الضريبة: ${formatMoney(order['total_tax'])}'),
              if (order['shipping_cost'] != null)
                Text('الشحن: ${formatMoney(order['shipping_cost'])}'),
              Text(
                'الإجمالي: ${formatMoneyCurrency(order['grand_total'], currency: order['currency'])}',
                style: AppTextStyles.moneyLarge,
              ),
            ],
          ),
        ),

        const SizedBox(height: 24),

        if (now)
          _actionButton(
            label: 'تأكيد أمر البيع',
            icon: Icons.check_circle,
            color: AppColors.success,
            onPressed: _confirm,
          ),
        if (confirmable) ...[
          _actionButton(
            label: 'تسجيل الشحن',
            icon: Icons.local_shipping,
            color: AppColors.secondary,
            onPressed: _ship,
          ),
          _actionButton(
            label: 'إنشاء إشعار تسليم',
            icon: Icons.delivery_dining,
            color: AppColors.success,
            onPressed: _deliver,
          ),
          _actionButton(
            label: 'إصدار فاتورة',
            icon: Icons.receipt,
            color: AppColors.primary,
            onPressed: _invoice,
          ),
        ],
        if (status != 'cancelled' && status != 'delivered')
          _actionButton(
            label: 'إلغاء أمر البيع',
            icon: Icons.cancel,
            color: AppColors.danger,
            onPressed: _cancel,
          ),
      ],
    );
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(48),
        ),
      ),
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
          Expanded(
            child: Text(value,
                style: const TextStyle(fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    final Color color;
    switch (status) {
      case 'draft':
        color = AppColors.warning;
      case 'confirmed':
      case 'in_progress':
        color = AppColors.secondary;
      case 'partially_delivered':
        color = AppColors.warning;
      case 'delivered':
        color = AppColors.success;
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
        return status;
    }
  }
}