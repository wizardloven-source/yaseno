import 'package:flutter/material.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';

class PurchaseReturnScreen extends StatefulWidget {
  const PurchaseReturnScreen({super.key});

  @override
  State<PurchaseReturnScreen> createState() => _PurchaseReturnScreenState();
}

class _PurchaseReturnScreenState extends State<PurchaseReturnScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _orders = [];
  bool _isLoading = true;
  String? _error;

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
      final response = await _api.get('purchase-orders');
      final items = response['items'] ?? [];
      final all = (items as List).cast<Map<String, dynamic>>();
      setState(() {
        _orders = all.where((o) {
          final s = o['status']?.toString() ?? '';
          return s == 'posted' || s == 'confirmed' || s == 'received' || s == 'fully_received';
        }).toList();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _returnOrder(Map<String, dynamic> order) async {
    // جلب تفاصيل الأمر مع البنود
    Map<String, dynamic>? orderDetail;
    try {
      final detailRes = await _api.get('purchase-orders/${order['id']}');
      orderDetail = detailRes['data'] ?? detailRes;
    } catch (e) {
      // إذا فشل جلب التفاصيل، استخدم البيانات الأساسية
      orderDetail = order;
    }

    final detail = orderDetail ?? order;
    final lines = (detail['lines'] ?? []) as List?;
    if (lines == null || lines.isEmpty) {
      if (mounted) {
        AppToast.warning(context, 'لا توجد بنود في هذا الأمر');
      }
      return;
    }
    if (!mounted) return;

    final reasonController = TextEditingController();
    final Map<String, bool> selectedLines = {};
    final Map<String, TextEditingController> qtyControllers = {};
    final Map<String, Decimal> availableQuantities = {};

    for (final line in lines) {
      final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
      final receivedQty = Decimal.tryParse(line['received_quantity']?.toString() ?? '0') ?? Decimal.zero;
      final orderedQty = Decimal.tryParse(line['quantity']?.toString() ?? '0') ?? Decimal.zero;
      final availableQty = receivedQty > Decimal.zero ? receivedQty : orderedQty;
      availableQuantities[lineId] = availableQty;
      selectedLines[lineId] = true;
      qtyControllers[lineId] =
          TextEditingController(text: availableQty.toStringAsFixed(3));
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('مرتجع أمر شراء'),
          content: SizedBox(
            width: double.maxFinite,
            height: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('رقم الأمر: ${detail['number'] ?? detail['id']?.toString().substring(0, 8) ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                Text('المورد: ${detail['supplier_name'] ?? ''}'),
                const SizedBox(height: 12),
                const Text('اختر البنود والكميات للإرجاع:', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.builder(
                    itemCount: lines.length,
                    itemBuilder: (ctx, i) {
                      final line = lines[i];
                      final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
                      final productName = line['product_name'] ?? 'منتج غير محدد';
                      final available = availableQuantities[lineId] ?? Decimal.zero;
                      final isSelected = selectedLines[lineId] ?? false;

                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: CheckboxListTile(
                          value: isSelected,
                          title: Text(productName, style: const TextStyle(fontSize: 13)),
                          subtitle: Text('المتوفر للإرجاع: ${available.toStringAsFixed(3)}',
                              style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (val) {
                            setDialogState(() {
                              selectedLines[lineId] = val ?? false;
                              if (!(val ?? false)) {
                                qtyControllers[lineId]!.text = '0';
                              } else {
                                qtyControllers[lineId]!.text = available.toStringAsFixed(3);
                              }
                            });
                          },
                          secondary: SizedBox(
                            width: 100,
                            child: TextFormField(
                              controller: qtyControllers[lineId],
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              ),
                              onChanged: (val) {
                                final parsed = Decimal.tryParse(val);
                                if (parsed != null && parsed > available) {
                                  // لا نمنع هنا، نترك التحقق عند الحفظ
                                }
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  decoration: const InputDecoration(
                    labelText: 'سبب المرتجع',
                    border: OutlineInputBorder(),
                  ),
                  minLines: 2,
                  maxLines: 3,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () {
                if (reasonController.text.trim().length < 2) {
                  AppToast.success(ctx, 'أدخل سبباً للمرتجع (حرفين على الأقل)');
                  return;
                }
                // التحقق من وجود بند واحد على الأقل مع كمية أكبر من صفر
                bool hasValidLine = false;
                for (final line in lines) {
                  final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
                  if (selectedLines[lineId] == true) {
                    final qtyText = qtyControllers[lineId]?.text ?? '0';
                    final qty = Decimal.tryParse(qtyText) ?? Decimal.zero;
                    if (qty > Decimal.zero) {
                      hasValidLine = true;
                      break;
                    }
                  }
                }
                if (!hasValidLine) {
                  AppToast.success(ctx, 'اختر بنداً واحداً على الأقل مع كمية أكبر من صفر');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('تأكيد المرتجع'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    // تجميع البنود المحددة للإرسال للخادم
    final List<Map<String, dynamic>> returnLines = [];
    for (final line in lines) {
      final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
      if (selectedLines[lineId] != true) continue;
      final qtyText = qtyControllers[lineId]?.text ?? '0';
      final qty = Decimal.tryParse(qtyText) ?? Decimal.zero;
      if (qty <= Decimal.zero) continue;

      returnLines.add({
        'line_id': lineId,
        'product_code': line['product_code'] ?? '',
        'product_name': line['product_name'] ?? '',
        'quantity': qty.toStringAsFixed(3),
        'unit_price': (line['unit_price'] ?? 0).toString(),
        'tax_rate': (line['tax_rate'] ?? 0).toString(),
        'tax_amount': (line['tax_amount'] ?? 0).toString(),
      });
    }

    final paymentTerms = detail['payment_terms'] ?? 'net_30';

    try {
      final result = await _api.returnPurchaseOrder(
        order['id'].toString(),
        reason: reasonController.text.trim(),
        lines: returnLines,
        paymentTerms: paymentTerms,
      );
      if (mounted) {
        final success = result['success'] ?? false;
        AppToast.error(context, success ? (result['message'] ?? 'تم إنشاء المرتجع بنجاح') : (result['message'] ?? 'فشل إنشاء المرتجع'));
        if (success) _loadOrders();
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(context, ErrorUtils.sanitize(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('مرتجع المشتريات'),
        centerTitle: true,
        actions: [
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadOrders),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();

    if (_error != null) {
      return Column(
        children: [
          MaterialBanner(
            content: Text(ErrorUtils.sanitize(_error)),
            leading: const Icon(Icons.wifi_off, color: AppColors.warning),
            actions: [
              TextButton(onPressed: _loadOrders, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
          const Expanded(child: SizedBox.shrink()),
        ],
      );
    }

    if (_orders.isEmpty) {
      return const EmptyState(
        icon: Icons.replay,
        title: 'لا توجد أوامر شراء مرحلة',
        message: 'لا توجد أوامر شراء مرحلة لإنشاء مرتجع منها',
      );
    }

    return RefreshIndicator(
      onRefresh: _loadOrders,
      child: ListView.builder(
        padding: const EdgeInsets.all(AppDimens.s3),
        itemCount: _orders.length,
        itemBuilder: (context, index) {
          final order = _orders[index];
          final number = order['number'] ?? order['id']?.toString().substring(0, 8) ?? '';
          final supplier = order['supplier_name'] ?? '';
          final total = order['total'] ?? 0;
          final currency = order['currency'] ?? 'USD';
          return Card(
            margin: const EdgeInsets.only(bottom: AppDimens.s2),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: AppColors.danger.withValues(alpha: 0.1),
                child: const Icon(Icons.replay, color: AppColors.danger),
              ),
              title: Text(
                'أمر شراء #$number',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('المورد: $supplier'),
                  Text('المبلغ: $total $currency'),
                ],
              ),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
              onTap: () => _returnOrder(order),
            ),
          );
        },
      ),
    );
  }
}
