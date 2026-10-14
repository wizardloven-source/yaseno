import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.5 — Work-Order board. Lists work orders (from `/api/manufacturing/work-orders`)
/// with a status filter and lifecycle actions (release / start / complete / cancel).
class WorkOrderBoardScreen extends StatefulWidget {
  const WorkOrderBoardScreen({super.key});

  @override
  State<WorkOrderBoardScreen> createState() => _WorkOrderBoardScreenState();
}

class _WorkOrderBoardScreenState extends State<WorkOrderBoardScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _orders = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('manufacturing/work-orders',
          queryParameters: {
            if (_statusFilter.isNotEmpty) 'status': _statusFilter,
          });
      final items = response['items'] ?? response['data']?['items'] ?? [];
      setState(() {
        _orders = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _action(String wo, String verb, {double? qty}) async {
    setState(() => _busy = true);
    try {
      if (verb == 'complete') {
        await _api.post('manufacturing/work-orders/$wo/complete',
            data: {'produced_qty': qty ?? 0, 'scrap_qty': 0});
      } else {
        await _api.post('manufacturing/work-orders/$wo/$verb');
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم تنفيذ: $verb على $wo')),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _completeDialog(Map<String, dynamic> o) async {
    final qtyCtrl = TextEditingController(
        text: '${o['produced_qty'] ?? o['planned_qty'] ?? 0}');
    final result = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إنهاء ${o['work_order_number']}'),
        content: TextField(
          controller: qtyCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'الكمية المنتجة'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () =>
                Navigator.pop(ctx, double.tryParse(qtyCtrl.text) ?? 0),
            child: const Text('إنهاء'),
          ),
        ],
      ),
    );
    if (result != null) _action(o['work_order_number'], 'complete', qty: result);
  }

  Color _statusColor(String? s) {
    switch (s) {
      case 'planned': return AppColors.secondary;
      case 'released': return AppColors.info;
      case 'in_progress': return AppColors.warning;
      case 'completed': return AppColors.success;
      case 'cancelled': return AppColors.danger;
      default: return AppColors.secondary;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('لوحة أوامر العمل'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.filter_list),
            onSelected: (v) {
              setState(() => _statusFilter = v);
              _load();
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(value: '', child: Text('الكل')),
              PopupMenuItem(value: 'planned', child: Text('مخطّط')),
              PopupMenuItem(value: 'released', child: Text('محرَّر')),
              PopupMenuItem(value: 'in_progress', child: Text('قيد التنفيذ')),
              PopupMenuItem(value: 'completed', child: Text('مكتمل')),
            ],
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _busy ? const LoadingState() : _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(child: Text(_error!, style: const TextStyle(color: AppColors.danger)));
    }
    if (_orders.isEmpty) {
      return const EmptyState(
          icon: Icons.engineering,
          title: 'لا توجد أوامر عمل',
          message: 'أنشئ أمراً من محرّر قوائم المواد');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: _orders.length,
        itemBuilder: (ctx, i) => _card(_orders[i]),
      ),
    );
  }
  Widget _card(Map<String, dynamic> o) {
    final status = o['status'] as String?;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${o['work_order_number']} — ${o['product_code']}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
                Chip(
                  label: Text(status ?? '', style: const TextStyle(fontSize: 11)),
                  backgroundColor: _statusColor(status).withValues(alpha: 0.15),
                  labelStyle: TextStyle(color: _statusColor(status)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('مخطّط: ${formatMoney(o['planned_qty'])} | منتج: '
                '${formatMoney(o['produced_qty'])} | هالك: ${formatMoney(o['scrap_qty'])}'),
            Text('التكلفة الفعلية: ${formatMoney(o['total_actual_cost'])}'),
            const SizedBox(height: 8),
            _actions(status, o),
          ],
        ),
      ),
    );
  }

  Widget _actions(String? status, Map<String, dynamic> o) {
    final wo = o['work_order_number'] as String;
    final buttons = <Widget>[];
    if (status == 'planned') buttons.add(_btn('تحرير', () => _action(wo, 'release')));
    if (status == 'released') buttons.add(_btn('بدء', () => _action(wo, 'start')));
    if (status == 'in_progress') buttons.add(_btn('إنهاء', () => _completeDialog(o)));
    if (status == 'planned' || status == 'released') {
      buttons.add(_btn('إلغاء', () => _action(wo, 'cancel'), danger: true));
    }
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 8, children: buttons);
  }

  Widget _btn(String label, VoidCallback onTap, {bool danger = false}) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: danger ? AppColors.danger : null,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(label),
    );
  }
}

