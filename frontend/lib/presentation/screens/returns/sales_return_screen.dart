import 'package:flutter/material.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';

class SalesReturnScreen extends StatefulWidget {
  const SalesReturnScreen({super.key});

  @override
  State<SalesReturnScreen> createState() => _SalesReturnScreenState();
}

class _SalesReturnScreenState extends State<SalesReturnScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _invoices = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadInvoices();
  }

  Future<void> _loadInvoices() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('invoices', queryParameters: {
        'limit': 500,
      });
      final items = response['items'] ?? [];
      final all = (items as List).cast<Map<String, dynamic>>();
      setState(() {
        _invoices = all.where((inv) {
          final status = inv['status']?.toString() ?? '';
          return status == 'posted' || status == 'active';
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

  Future<void> _returnInvoice(Map<String, dynamic> invoice) async {
    // جلب تفاصيل الفاتورة مع البنود
    Map<String, dynamic>? invoiceDetail;
    try {
      final detailRes = await _api.get('invoices/${invoice['id']}');
      invoiceDetail = detailRes['data'] ?? detailRes;
    } catch (e) {
      invoiceDetail = invoice;
    }

    final detail = invoiceDetail ?? invoice;
    final lines = (detail['lines'] ?? []) as List?;
    if (lines == null || lines.isEmpty) {
      if (mounted) {
        AppToast.warning(context, 'لا توجد بنود في هذه الفاتورة');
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
      final qty = Decimal.tryParse(line['quantity']?.toString() ?? '0') ?? Decimal.zero;
      availableQuantities[lineId] = qty.abs();
      selectedLines[lineId] = true;
      qtyControllers[lineId] = TextEditingController(text: availableQuantities[lineId].toString());
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('مرتجع فاتورة مبيعات'),
          content: SizedBox(
            width: double.maxFinite,
            height: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('رقم الفاتورة: ${detail['number'] ?? detail['id']?.toString().substring(0, 8) ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                Text('العميل: ${detail['customer_name'] ?? ''}'),
                Text('المبلغ الإجمالي: ${detail['total'] ?? 0} ${detail['currency'] ?? 'USD'}'),
                const SizedBox(height: 12),
                const Text('حدد البنود والكميات المرتجعة:', style: TextStyle(fontWeight: FontWeight.w600)),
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
                          subtitle: Text('الكمية الأصلية: ${available.toString()}',
                              style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (val) {
                            setDialogState(() {
                              selectedLines[lineId] = val ?? false;
                              if (!(val ?? false)) {
                                qtyControllers[lineId]!.text = '0';
                              } else {
                                qtyControllers[lineId]!.text = available.toString();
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
                bool hasValid = false;
                for (final line in lines) {
                  final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
                  if (selectedLines[lineId] == true) {
                    final qty = Decimal.tryParse(qtyControllers[lineId]?.text ?? '0') ?? Decimal.zero;
                    if (qty > Decimal.zero) {
                      hasValid = true;
                      break;
                    }
                  }
                }
                if (!hasValid) {
                  AppToast.success(ctx, 'يرجى تحديد بند واحد على الأقل مع كمية صالحة');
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

    final List<Map<String, dynamic>> returnLines = [];
    for (final line in lines) {
      final lineId = line['line_id'] ?? line['id']?.toString() ?? '';
      if (selectedLines[lineId] != true) continue;
      final qty = Decimal.tryParse(qtyControllers[lineId]?.text ?? '0') ?? Decimal.zero;
      if (qty <= Decimal.zero) continue;

      returnLines.add({
        'line_id': lineId,
        'product_code': line['product_code'] ?? '',
        'product_name': line['product_name'] ?? '',
        'quantity': qty.toDouble(),
        'unit_price': (line['unit_price'] ?? 0).toDouble(),
        'tax_rate': (line['tax_rate'] ?? 0).toDouble(),
        'tax_amount': (line['tax_amount'] ?? 0).toDouble(),
      });
    }

    try {
      final result = await _api.returnInvoice(
        invoice['id'].toString(),
        reason: reasonController.text.trim(),
        lines: returnLines,
      );
      if (mounted) {
        final success = result['success'] ?? false;
        AppToast.error(context, success ? (result['message'] ?? 'تم إنشاء المرتجع بنجاح') : (result['message'] ?? 'فشل إنشاء المرتجع'));
        if (success) _loadInvoices();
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
        title: const Text('مرتجع المبيعات'),
        centerTitle: true,
        actions: [
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _loadInvoices),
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
              TextButton(onPressed: _loadInvoices, child: const Text('إعادة المحاولة')),
            ],
            backgroundColor: AppColors.warningContainer,
          ),
          const Expanded(child: SizedBox.shrink()),
        ],
      );
    }

    if (_invoices.isEmpty) {
      return const EmptyState(
        icon: Icons.replay,
        title: 'لا توجد فواتير مرحلة',
        message: 'لا توجد فواتير مبيعات مرحلة لإنشاء مرتجع منها',
      );
    }

    return RefreshIndicator(
      onRefresh: _loadInvoices,
      child: ListView.builder(
        padding: const EdgeInsets.all(AppDimens.s3),
        itemCount: _invoices.length,
        itemBuilder: (context, index) {
          final invoice = _invoices[index];
          final number = invoice['number'] ?? invoice['id']?.toString().substring(0, 8) ?? '';
          final customer = invoice['customer_name'] ?? '';
          final total = invoice['total'] ?? 0;
          final currency = invoice['currency'] ?? 'USD';
          return Card(
            margin: const EdgeInsets.only(bottom: AppDimens.s2),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: AppColors.danger.withValues(alpha: 0.1),
                child: const Icon(Icons.replay, color: AppColors.danger),
              ),
              title: Text(
                'فاتورة #$number',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('العميل: $customer'),
                  Text('المبلغ: $total $currency'),
                ],
              ),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
              onTap: () => _returnInvoice(invoice),
            ),
          );
        },
      ),
    );
  }
}
