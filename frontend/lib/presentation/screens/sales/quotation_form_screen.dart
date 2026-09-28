import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../utils/currency_helper.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';

final Decimal _percentFactor = Decimal.parse('0.01');

class QuotationFormScreen extends StatefulWidget {
  final String? quotationId;
  final bool readOnly;

  const QuotationFormScreen({super.key, this.quotationId, this.readOnly = false});

  @override
  State<QuotationFormScreen> createState() => _QuotationFormScreenState();
}

class _QuotationFormScreenState extends State<QuotationFormScreen> {
  final ApiService _api = ApiService();
  final _formKey = GlobalKey<FormState>();
  final _notesController = TextEditingController();

  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _products = [];
  String? _customerId;
  String _currency = 'USD';
  List<_QuotationLine> _lines = [];
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isEditing = false;
  Map<String, dynamic>? _data;

  bool get _isEdit => widget.quotationId != null;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await Future.wait([
      _loadCustomers(),
      _loadProducts(),
      CurrencyHelper.load(),
    ]);
    _currency = (CurrencyHelper.baseCurrency.isNotEmpty
        ? CurrencyHelper.baseCurrency
        : 'USD');
    if (mounted) setState(() {});
    if (_isEdit) {
      await _loadQuotation();
    } else {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadCustomers() async {
    try {
      final res = await _api.get('customers', queryParameters: {'limit': 1000});
      final items = res['items'] ?? [];
      if (mounted) {
        setState(() => _customers = (items as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
  }

  Future<void> _loadProducts() async {
    try {
      final res = await _api.get('products', queryParameters: {'limit': 1000});
      final items = res['items'] ?? res['products'] ?? [];
      if (mounted) {
        setState(() => _products = (items as List).cast<Map<String, dynamic>>());
      }
    } catch (_) {}
  }

  Future<void> _loadQuotation() async {
    try {
      final data = await _api.getQuotation(widget.quotationId!);
      if (mounted) {
        setState(() {
          _data = data;
          _customerId = (data['customer_id'] ?? '').toString();
          _currency = (data['currency'] ?? 'USD').toString();
          _notesController.text = data['notes'] ?? '';
          _lines = (data['items'] as List? ?? []).map((l) {
            final unitPrice = parseMoney(l['unit_price']) ?? Decimal.zero;
            final taxRate = parseMoney(l['tax_percent']) ?? Decimal.zero;
            return _QuotationLine(
              productId: (l['product_id'] ?? '').toString(),
              productName: l['product_name'] ?? '',
              quantity: parseMoney(l['quantity']) ?? Decimal.one,
              unitPrice: unitPrice,
              discountPercent: parseMoney(l['discount_percent']) ?? Decimal.zero,
              taxRate: taxRate,
              taxAmount: (unitPrice *
                  (parseMoney(l['quantity']) ?? Decimal.one) *
                  (Decimal.one -
                      (parseMoney(l['discount_percent']) ?? Decimal.zero) *
                          _percentFactor) *
                  taxRate *
                  _percentFactor),
            );
          }).toList();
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

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_customerId == null || _customerId!.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('اختر العميل')));
      return;
    }
    if (_lines.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('أضف سطراً واحداً على الأقل')));
      return;
    }
    setState(() => _isSaving = true);
    try {
      final customer =
          _customers.firstWhere((c) => (c['id'] ?? '').toString() == _customerId,
              orElse: () => {});
      final payload = {
        'customer_id': _customerId,
        'customer_name': customer['name'] ?? '',
        'currency': _currency,
        'notes': _notesController.text.trim().isNotEmpty
            ? _notesController.text.trim()
            : null,
        'lines': _lines.map((l) => {
              'product_id': l.productId,
              'quantity': l.quantity.toDouble(),
              'unit_price': l.unitPrice.toDouble(),
              'discount_percent': l.discountPercent.toDouble(),
            }).toList(),
      };
      if (_isEdit) {
        await _api.updateQuotation(widget.quotationId!, {
          'notes': payload['notes'],
          'lines': payload['lines'],
        });
      } else {
        await _api.createQuotation(payload);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _addLine() {
    setState(() => _lines.add(_QuotationLine(
          productId: '',
          productName: '',
          quantity: Decimal.one,
          unitPrice: Decimal.zero,
          discountPercent: Decimal.zero,
          taxRate: Decimal.zero,
          taxAmount: Decimal.zero,
        )));
  }

  void _removeLine(int index) {
    setState(() => _lines.removeAt(index));
  }

  void _selectProductForLine(int index, Map<String, dynamic> product) {
    final unitPrice = parseMoney(product['unit_price']) ?? Decimal.zero;
    final taxRate = parseMoney(product['tax_rate']) ?? Decimal.zero;
    setState(() {
      _lines[index].productId = (product['id'] ?? '').toString();
      _lines[index].productName = product['name'] ?? '';
      _lines[index].unitPrice = unitPrice;
      _lines[index].taxRate = taxRate;
      _lines[index].taxAmount = Decimal.zero;
    });
  }

  Future<void> _sendQuotation() async {
    try {
      await _api.sendQuotation(widget.quotationId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم إرسال عرض السعر')));
        _loadQuotation();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _acceptQuotation() async {
    try {
      await _api.acceptQuotation(widget.quotationId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم قبول عرض السعر')));
        _loadQuotation();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _rejectQuotation() async {
    final reason = await _promptReason(context, 'سبب الرفض');
    if (reason == null) return;
    try {
      await _api.rejectQuotation(widget.quotationId!, reason);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم رفض عرض السعر')));
        _loadQuotation();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
      }
    }
  }

  Future<void> _convertQuotation() async {
    try {
      final res = await _api.convertQuotation(widget.quotationId!);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('تم التحويل لأمر بيع')));
        final orderId = (res['data'] is Map)
            ? res['data']['order_id']
            : null;
        if (orderId != null) {
          context.push('/sales/orders/$orderId');
        } else {
          _loadQuotation();
        }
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
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Decimal get _subtotal => _lines.fold(
      Decimal.zero, (sum, l) => sum + l.quantity * l.unitPrice);

  Decimal get _totalDiscount => _lines.fold(Decimal.zero,
      (sum, l) => sum + (l.quantity * l.unitPrice * l.discountPercent * _percentFactor));

  Decimal get _amountAfterDiscount => _subtotal - _totalDiscount;

  Decimal get _totalTax => _lines.fold(Decimal.zero,
      (sum, l) => sum + (_amountAfterTaxable(l)));

  Decimal _amountAfterTaxable(_QuotationLine l) {
    final afterDisc = l.quantity * l.unitPrice *
        (Decimal.one - l.discountPercent * _percentFactor);
    return afterDisc * l.taxRate * _percentFactor;
  }

  Decimal get _grandTotal => _amountAfterDiscount + _totalTax;

  @override
  Widget build(BuildContext context) {
    final status = (_data?['status'] ?? 'draft').toString();
    final isViewOnly = widget.readOnly ||
        (_isEdit && status.isNotEmpty && status != 'draft' && !_isEditing);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.readOnly
            ? 'تفاصيل عرض السعر'
            : (_isEdit ? 'تعديل عرض السعر' : 'عرض سعر جديد')),
        centerTitle: true,
        actions: [
          if (_isEdit && !widget.readOnly && status == 'draft')
            IconButton(
              tooltip: 'تعديل',
              icon: const Icon(Icons.edit),
              onPressed: () => setState(() => _isEditing = true),
            ),
        ],
      ),
      bottomNavigationBar: !isViewOnly
          ? (_isEdit && status == 'accepted'
              ? _buildConvertBar()
              : (_isEdit && status == 'sent'
                  ? _buildSentActions()
                  : (_isEdit && status == 'draft'
                      ? _buildDraftActions(isSaving: _isSaving)
                      : null)))
          : null,
      body: _isLoading
          ? const LoadingState(skeleton: false)
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_isEdit && _data != null) ...[
                    Text(
                      '${_data!['quotation_number'] ?? ''}',
                      style: AppTextStyles.moneyLarge,
                    ),
                    _statusChip(status),
                    const SizedBox(height: 8),
                  ],
                  DropdownButtonFormField<String>(
                    initialValue: _customerId,
                    decoration: const InputDecoration(
                        labelText: 'العميل', border: OutlineInputBorder()),
                    items: _customers.map((c) => DropdownMenuItem(
                          value: (c['id'] ?? '').toString(),
                          child: Text(c['name'] ?? ''),
                        )).toList(),
                    onChanged: (isViewOnly || _isEdit)
                        ? null
                        : (v) => setState(() => _customerId = v),
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'اختر عميلاً' : null,
                  ),
                  if (widget.quotationId == null) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: _currency,
                      decoration: const InputDecoration(
                          labelText: 'العملة', border: OutlineInputBorder()),
                      items: (CurrencyHelper.currencyCodes.isNotEmpty
                              ? CurrencyHelper.currencyCodes
                              : ['USD'])
                          .map((c) =>
                              DropdownMenuItem(value: c, child: Text(c)))
                          .toList(),
                      onChanged: isViewOnly
                          ? null
                          : (v) => setState(() => _currency = v ?? 'USD'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesController,
                    decoration: const InputDecoration(
                        labelText: 'ملاحظات', border: OutlineInputBorder()),
                    enabled: isViewOnly ? false : !_isEdit || _isEditing,
                    maxLines: 2,
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      const Text('بنود عرض السعر', style: AppTextStyles.titleMedium),
                      const Spacer(),
                      if (!isViewOnly && !_isEdit)
                        IconButton(
                          icon: const Icon(Icons.add_circle,
                              color: AppColors.success, size: 30),
                          onPressed: _addLine,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ..._lines.asMap().entries.map((entry) {
                    final i = entry.key;
                    final line = entry.value;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(AppDimens.s3),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: DropdownButtonFormField<String>(
                                    initialValue: line.productId.isNotEmpty
                                        ? line.productId
                                        : null,
                                    decoration: const InputDecoration(
                                        labelText: 'المنتج',
                                        border: OutlineInputBorder(),
                                        isDense: true),
                                    items: _products.map((p) =>
                                        DropdownMenuItem(
                                          value: (p['id'] ?? '').toString(),
                                          child: Text(
                                              '${p['name'] ?? ''} (${p['code'] ?? ''})',
                                              overflow: TextOverflow.ellipsis),
                                        )).toList(),
                                    onChanged: (isViewOnly || _isEdit)
                                        ? null
                                        : (v) {
                                            final prod = _products.firstWhere(
                                                (p) => (p['id'] ?? '').toString() == v,
                                                orElse: () => {});
                                            _selectProductForLine(i, prod);
                                          },
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (!isViewOnly && !_isEdit)
                                  IconButton(
                                    icon: const Icon(Icons.remove_circle,
                                        color: AppColors.danger),
                                    onPressed: () => _removeLine(i),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    controller: line._qtyController,
                                    decoration: const InputDecoration(
                                        labelText: 'الكمية',
                                        border: OutlineInputBorder(),
                                        isDense: true),
                                    keyboardType: TextInputType.number,
                                    enabled: !isViewOnly && !_isEdit,
                                    onChanged: (v) => line.quantity =
                                        parseMoney(v) ?? Decimal.one,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextFormField(
                                    controller: line._priceController,
                                    decoration: const InputDecoration(
                                        labelText: 'سعر الوحدة',
                                        border: OutlineInputBorder(),
                                        isDense: true),
                                    keyboardType: TextInputType.number,
                                    enabled: !isViewOnly && !_isEdit,
                                    onChanged: (v) => line.unitPrice =
                                        parseMoney(v) ?? Decimal.zero,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextFormField(
                                    controller: line._discountController,
                                    decoration: const InputDecoration(
                                        labelText: 'خصم %',
                                        border: OutlineInputBorder(),
                                        isDense: true),
                                    keyboardType: TextInputType.number,
                                    enabled: !isViewOnly && !_isEdit,
                                    onChanged: (v) => line.discountPercent =
                                        parseMoney(v) ?? Decimal.zero,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'الإجمالي: ${formatMoney(line.total)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.secondary),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  if (_lines.isNotEmpty) ...[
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
                          Text('الإجمالي الفرعي: ${formatMoney(_subtotal)}'),
                          Text('الخصومات: ${formatMoney(_totalDiscount)}'),
                          Text('الضريبة: ${formatMoney(_totalTax)}'),
                          Text(
                            'الإجمالي: ${formatMoneyCurrency(_grandTotal, currency: _currency)}',
                            style: AppTextStyles.moneyLarge,
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  if (!isViewOnly)
                    AppButton(
                      onPressed: _isSaving ? null : _save,
                      loading: _isSaving,
                      expanded: true,
                      icon: Icons.save,
                      label: _isEdit ? 'حفظ التعديلات' : 'حفظ عرض السعر',
                      variant: AppButtonVariant.success,
                    ),
                ],
              ),
            ),
    );
  }

  Widget _statusChip(String status) {
    final Color color;
    switch (status) {
      case 'draft':
        color = AppColors.warning;
      case 'sent':
        color = AppColors.secondary;
      case 'accepted':
        color = AppColors.success;
      case 'converted':
        color = AppColors.success;
      case 'rejected':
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
      case 'sent':
        return 'مُرسل';
      case 'viewed':
        return 'تم الاطلاع';
      case 'accepted':
        return 'مقبول';
      case 'converted':
        return 'تم التحويل';
      case 'rejected':
        return 'مرفوض';
      default:
        return status;
    }
  }

  Widget _buildConvertBar() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: AppButton(
          onPressed: _convertQuotation,
          expanded: true,
          icon: Icons.swap_horiz,
          label: 'تحويل لأمر بيع',
          variant: AppButtonVariant.success,
        ),
      ),
    );
  }

  Widget _buildDraftActions({bool isSaving = false}) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: isSaving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: const Text('حفظ'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: isSaving ? null : _sendQuotation,
                icon: const Icon(Icons.send_outlined),
                label: const Text('إرسال عرض السعر'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSentActions() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _rejectQuotation,
                icon: const Icon(Icons.close),
                label: const Text('رفض'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _acceptQuotation,
                icon: const Icon(Icons.check),
                label: const Text('قبول'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuotationLine {
  String productId;
  String productName;
  Decimal quantity;
  Decimal unitPrice;
  Decimal discountPercent;
  Decimal taxRate;
  Decimal taxAmount;

  final TextEditingController _qtyController;
  final TextEditingController _priceController;
  final TextEditingController _discountController;

  _QuotationLine({
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.discountPercent,
    required this.taxRate,
    required this.taxAmount,
  })  : _qtyController = TextEditingController(text: quantity.toString()),
        _priceController = TextEditingController(text: unitPrice.toString()),
        _discountController =
            TextEditingController(text: discountPercent.toString());

  Decimal get afterDiscount =>
      quantity * unitPrice * (Decimal.one - discountPercent * _percentFactor);

  Decimal get tax => afterDiscount * taxRate * _percentFactor;

  Decimal get total => afterDiscount + tax;

  void dispose() {
    _qtyController.dispose();
    _priceController.dispose();
    _discountController.dispose();
  }
}