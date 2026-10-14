import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.3 — GRN entry (استلام البضاعة).
/// Pick a posted PO, enter received quantities per line, POST `/api/grns`
/// (validates over-receipt server-side, writes grn_items + stock movements +
/// accrual JE), then show recent GRN lines from `/api/grns`.
class GrnEntryScreen extends StatefulWidget {
  const GrnEntryScreen({super.key});

  @override
  State<GrnEntryScreen> createState() => _GrnEntryScreenState();
}

class _GrnEntryScreenState extends State<GrnEntryScreen> {
  final ApiService _api = ApiService();

  List<Map<String, dynamic>> _purchaseOrders = [];
  List<Map<String, dynamic>> _recentGrns = [];
  Map<String, dynamic>? _selectedPo;
  List<Map<String, dynamic>> _poLines = [];
  final Map<String, TextEditingController> _qtyControllers = {};
  bool _isLoading = true;
  bool _submitting = false;
  String? _error;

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
      _error = null;
    });
    try {
      final posResp = await _api.get('purchase-orders',
          queryParameters: {'status': 'posted'});
      final posData = posResp['items'] ?? posResp['data']?['items'] ?? [];
      final grnResp = await _api.get('grns', queryParameters: {'limit': 30});
      final grnData = grnResp['items'] ?? grnResp['data']?['items'] ?? [];
      if (!mounted) return;
      setState(() {
        _purchaseOrders = (posData as List).cast<Map<String, dynamic>>();
        _recentGrns = (grnData as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _selectPo(Map<String, dynamic> po) async {
    final id = po['id'];
    if (id == null) return;
    setState(() {
      _selectedPo = po;
      _poLines = [];
    });
    try {
      final resp = await _api.get('purchase-orders/$id');
      final data = resp['data'] ?? resp;
      final lines = (data['lines'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      for (final c in _qtyControllers.values) {
        c.dispose();
      }
      _qtyControllers.clear();
      for (final ln in lines) {
        final ordered = _num(ln['quantity']);
        final received = _num(ln['received_quantity']);
        final remaining = ordered - received;
        _qtyControllers['${ln['product_code']}'] =
            TextEditingController(text: remaining > 0 ? '$remaining' : '0');
      }
      if (!mounted) return;
      setState(() => _poLines = lines);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    }
  }

  Future<void> _submit() async {
    final poNumber = _selectedPo?['number'];
    if (poNumber == null) return;
    final lines = <Map<String, dynamic>>[];
    for (final ln in _poLines) {
      final code = '${ln['product_code']}';
      final qty = double.tryParse(_qtyControllers[code]?.text ?? '') ?? 0;
      if (qty > 0) lines.add({'product_code': code, 'qty': qty});
    }
    if (lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('أدخل كمية استلام موجبة')));
      return;
    }
    setState(() => _submitting = true);
    try {
      final resp = await _api.post('grns', data: {
        'po_number': poNumber,
        'lines': lines,
      });
      final data = resp['data'] ?? resp;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('تم الاستلام: ${data['grn_number'] ?? ''} '
              '(${data['movement_count'] ?? lines.length} حركة)')));
      _selectedPo = null;
      _poLines = [];
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('إشعار استلام البضاعة (GRN)'),
        centerTitle: true,
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)],
      ),
      body: _buildBody(),
      floatingActionButton: _selectedPo == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.check),
              label: const Text('تسجيل الاستلام'),
            ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
          child: Text(_error!,
              style: const TextStyle(color: AppColors.danger)));
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const Text('اختر أمر شراء مرحّل',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (_purchaseOrders.isEmpty)
            const EmptyState(
                icon: Icons.receipt_long,
                title: 'لا توجد أوامر شراء',
                message: 'أنشئ وأرحّل أمراً شراء أولاً'),
          ..._purchaseOrders.map(_poChip),
          if (_selectedPo != null) ...[
            const SizedBox(height: 16),
            Text('استلام — ${_selectedPo!['number']} '
                '(${_selectedPo!['supplier_name'] ?? ''})',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ..._poLines.map(_lineRow),
            const SizedBox(height: 72),
          ],
          const Divider(height: 24),
          const Text('آخر إشعارات الاستلام',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (_recentGrns.isEmpty)
            const EmptyState(
                icon: Icons.inventory_2,
                title: 'لا توجد إشعارات استلام',
                message: 'ستظهر هنا بعد تسجيل أول GRN'),
          ..._recentGrns.map(_grnRow),
        ],
      ),
    );
  }

  Widget _poChip(Map<String, dynamic> po) {
    final selected = _selectedPo?['id'] == po['id'];
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: selected ? AppColors.primaryContainer : null,
      child: ListTile(
        dense: true,
        leading: Icon(Icons.receipt,
            color: selected ? AppColors.primary : Colors.grey),
        title: Text('${po['number']}'),
        subtitle: Text('${po['supplier_name'] ?? ''} · '
            '${formatMoney(_num(po['total']))} ${po['currency'] ?? ''}'),
        trailing: const Icon(Icons.chevron_left),
        onTap: () => _selectPo(po),
      ),
    );
  }

  Widget _lineRow(Map<String, dynamic> ln) {
    final code = '${ln['product_code']}';
    final ordered = _num(ln['quantity']);
    final received = _num(ln['received_quantity']);
    final remaining = ordered - received;
    final ctrl = _qtyControllers[code];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child:
                Text(code, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(
            flex: 2,
            child: Text('مطلوب: ${ordered.toStringAsFixed(0)}',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ),
          Expanded(
            flex: 2,
            child: Text('مستلم: ${received.toStringAsFixed(0)}',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ),
          SizedBox(
            width: 84,
            child: TextField(
              controller: ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                isDense: true,
                hintText: '${remaining > 0 ? remaining : 0}',
                border: const OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _grnRow(Map<String, dynamic> g) {
    return ListTile(
      dense: true,
      leading:
          const Icon(Icons.arrow_downward, size: 18, color: AppColors.success),
      title: Text('${g['product_code']} × ${_num(g['received_quantity'])}',
          style: const TextStyle(fontSize: 13)),
      subtitle: Text('${g['grn_number']} · ${g['purchase_order_number'] ?? ''}',
          style: const TextStyle(fontSize: 12)),
      trailing: Text(formatMoney(_num(g['extended_cost'])),
          style: const TextStyle(fontSize: 12)),
    );
  }
}
