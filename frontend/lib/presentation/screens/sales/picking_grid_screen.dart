import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/loading_state.dart';

class PickingGridScreen extends StatefulWidget {
  final String pickingId;

  const PickingGridScreen({super.key, required this.pickingId});

  @override
  State<PickingGridScreen> createState() => _PickingGridScreenState();
}

class _PickingGridScreenState extends State<PickingGridScreen> {
  final ApiService _api = ApiService();
  Map<String, dynamic>? _data;
  bool _isLoading = true;
  bool _isSaving = false;
  final Map<String, TextEditingController> _qtyControllers = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _qtyControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
    });
    try {
      final data = await _api.getPickingList(widget.pickingId);
      if (!mounted) return;
      for (final c in _qtyControllers.values) {
        c.dispose();
      }
      _qtyControllers.clear();
      final items = (data['items'] as List? ?? []);
      for (final raw in items) {
        final item = raw as Map<String, dynamic>;
        final id = item['id'].toString();
        _qtyControllers[id] = TextEditingController(
          text: _fmt(item['picked_quantity'] as num?),
        );
      }
      setState(() {
        _data = data;
        _isLoading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        _showError(e);
      }
    }
  }

  String _fmt(num? value) {
    if (value == null) return '0';
    final d = value.toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }

  void _showError(Object e) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
  }

  void _showMessage(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Map<String, List<Map<String, dynamic>>> _grouped(
      List<Map<String, dynamic>> items) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final item in items) {
      final key = (item['warehouse_id'] ?? '').toString();
      grouped.putIfAbsent(key, () => []).add(item);
    }
    return grouped;
  }

  String _warehouseLabel(String key) {
    if (key.isEmpty) return 'بدون مخزن محدد';
    return 'المخزن: ${key.substring(0, key.length < 8 ? key.length : 8)}';
  }

  Future<void> _pickAll() async {
    final items = (_data?['items'] as List? ?? []);
    for (final raw in items) {
      final item = raw as Map<String, dynamic>;
      final requested = (item['requested_quantity'] as num?)?.toDouble() ?? 0;
      final availability = item['availability'];
      double target = requested;
      if (availability is Map && availability['available'] is num) {
        final available = (availability['available'] as num).toDouble();
        if (available < target) target = available < 0 ? 0 : available;
      }
      _qtyControllers[item['id'].toString()]?.text = _fmt(target);
    }
    setState(() {});
  }

  Future<void> _savePicking() async {
    final items = (_data?['items'] as List? ?? []);
    final payload = <Map<String, dynamic>>[];
    for (final raw in items) {
      final item = raw as Map<String, dynamic>;
      final id = item['id'].toString();
      final qty = double.tryParse(_qtyControllers[id]?.text.trim() ?? '') ?? 0;
      payload.add({
        'order_item_id': item['order_item_id'],
        'picked_quantity': qty,
      });
    }
    final warehouseId = (_data?['warehouse_id'] as String?)?.trim();
    setState(() => _isSaving = true);
    try {
      await _api.pickPickingList(
        widget.pickingId,
        items: payload,
        warehouseId: (warehouseId ?? '').isEmpty ? null : warehouseId,
      );
      if (mounted) _showMessage('تم تسجيل الانتقاء بنجاح');
      await _load();
    } catch (e) {
      if (mounted) _showError(e);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _pack() async {
    setState(() => _isSaving = true);
    try {
      await _api.packPickingList(widget.pickingId);
      if (mounted) _showMessage('تم تغليف قائمة الانتقاء');
      await _load();
    } catch (e) {
      if (mounted) _showError(e);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _ship() async {
    final carrier = TextEditingController();
    final tracking = TextEditingController();
    final method = TextEditingController(text: 'standard');
    final cost = TextEditingController(text: '0');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إنشاء شحنة'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: carrier,
                decoration: const InputDecoration(
                    labelText: 'الناقل', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: tracking,
                decoration: const InputDecoration(
                    labelText: 'رقم التتبع', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: method,
                decoration: const InputDecoration(
                    labelText: 'طريقة الشحن', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: cost,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'تكلفة الشحن', border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إنشاء')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _isSaving = true);
    try {
      await _api.createShippingFromPicking(widget.pickingId, data: {
        'carrier': carrier.text.trim().isEmpty ? null : carrier.text.trim(),
        'tracking_number':
            tracking.text.trim().isEmpty ? null : tracking.text.trim(),
        'shipping_method':
            method.text.trim().isEmpty ? null : method.text.trim(),
        'shipping_cost': double.tryParse(cost.text.trim()) ?? 0,
      });
      if (mounted) {
        _showMessage('تم إنشاء الشحنة');
        await _load();
        if (mounted) context.push('/sales/shipping');
      }
    } catch (e) {
      if (mounted) _showError(e);
    } finally {
      carrier.dispose();
      tracking.dispose();
      method.dispose();
      cost.dispose();
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _cancel() async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء قائمة الانتقاء'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
              labelText: 'السبب', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('رجوع')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
            child: const Text('تأكيد الإلغاء'),
          ),
        ],
      ),
    );
    if (reason == null || reason.isEmpty) return;
    try {
      await _api.cancelPickingList(widget.pickingId, reason: reason);
      if (mounted) _showMessage('تم إلغاء قائمة الانتقاء');
      await _load();
    } catch (e) {
      if (mounted) _showError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('شبكة الانتقاء'),
        centerTitle: true,
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _isLoading
          ? const LoadingState(skeleton: false)
          : _data == null
              ? const SizedBox.shrink()
              : _buildGrid(),
    );
  }

  Widget _buildGrid() {
    final d = _data!;
    final status = (d['status'] ?? '').toString();
    final items = ((d['items'] as List? ?? [])
        .map((e) => e as Map<String, dynamic>)
        .toList());
    final grouped = _grouped(items);
    final canPick = ['pending', 'picking'].contains(status);
    final canPack = status == 'picking';
    final canShip = status == 'packed';
    final canCancel = !['shipped', 'cancelled'].contains(status);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(AppDimens.s3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(d['picking_number'] ?? '',
                        style: AppTextStyles.titleMedium),
                  ),
                  _statusChip(status),
                ],
              ),
              const SizedBox(height: 6),
              _infoRow('العميل', d['customer_name'] ?? ''),
              _infoRow('أمر البيع', d['order_number'] ?? ''),
            ],
          ),
        ),
        if (canPick)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
            child: Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _pickAll,
                  icon: const Icon(Icons.done_all),
                  label: const Text('انتقاء الكل حسب المتاح'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
            children: [
              for (final entry in grouped.entries) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppDimens.s2),
                  child: Text(_warehouseLabel(entry.key),
                      style: AppTextStyles.titleSmall),
                ),
                ...entry.value.map(_buildItemCard),
              ],
              const SizedBox(height: 12),
            ],
          ),
        ),
        _buildActions(
          canPick: canPick,
          canPack: canPack,
          canShip: canShip,
          canCancel: canCancel,
        ),
      ],
    );
  }

  Widget _buildItemCard(Map<String, dynamic> item) {
    final id = item['id'].toString();
    final requested = (item['requested_quantity'] as num?)?.toDouble() ?? 0;
    final availability = item['availability'];
    String? availText;
    if (availability is Map) {
      availText = 'المتاح: ${availability['available']} '
          '(فعلي ${availability['on_hand']} - محجوز ${availability['reserved']})';
    }
    return Card(
      margin: const EdgeInsets.only(bottom: AppDimens.s2),
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${item['product_name'] ?? ''}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text('${item['product_code'] ?? ''}',
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 12)),
            if (availText != null) ...[
              const SizedBox(height: 4),
              Text(availText,
                  style: const TextStyle(
                      color: AppColors.textSecondary, fontSize: 12)),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text('المطلوب: ${_fmt(requested)} ${item['unit'] ?? ''}'),
                ),
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: _qtyControllers[id],
                    enabled: ['pending', 'picking'].contains(
                        (_data?['status'] ?? '').toString()),
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    textAlign: TextAlign.center,
                    decoration: const InputDecoration(
                      labelText: 'المنتقى',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActions({
    required bool canPick,
    required bool canPack,
    required bool canShip,
    required bool canCancel,
  }) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s3),
        child: Column(
          children: [
            if (canPick)
              ElevatedButton.icon(
                onPressed: _isSaving ? null : _savePicking,
                icon: const Icon(Icons.save),
                label: const Text('حفظ الانتقاء'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
            if (canPack) ...[
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: _isSaving ? null : _pack,
                icon: const Icon(Icons.inventory_2),
                label: const Text('تغليف القائمة'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.secondary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
            ],
            if (canShip) ...[
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: _isSaving ? null : _ship,
                icon: const Icon(Icons.local_shipping),
                label: const Text('إنشاء شحنة'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
            ],
            if (canCancel) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _isSaving ? null : _cancel,
                icon: const Icon(Icons.cancel),
                label: const Text('إلغاء القائمة'),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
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

  Widget _statusChip(String status) {
    final Color color;
    switch (status) {
      case 'pending':
        color = AppColors.warning;
      case 'picking':
        color = AppColors.info;
      case 'packed':
        color = AppColors.secondary;
      case 'shipped':
        color = AppColors.success;
      case 'cancelled':
        color = AppColors.danger;
      default:
        color = AppColors.secondary;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      ),
      child: Text(_statusLabel(status),
          style: TextStyle(color: color, fontSize: 12)),
    );
  }

  String _statusLabel(String status) {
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
        return status;
    }
  }
}
