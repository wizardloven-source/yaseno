import 'package:flutter/material.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/utils/error_utils.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/utils/money_utils.dart';

/// قائمة إيصالات نقطة البيع (M3.2) — يعرض الإيصالات الصادرة مع إجراءات
/// الإرجاع والإلغاء من خلال دوال api_service المؤكدة:
/// getPosReceipts / getPosReceipt / returnPosReceipt / voidPosReceipt.
class PosReceiptsListScreen extends StatefulWidget {
  const PosReceiptsListScreen({super.key});

  @override
  State<PosReceiptsListScreen> createState() => _PosReceiptsListScreenState();
}

class _PosReceiptsListScreenState extends State<PosReceiptsListScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _receipts = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _api.getPosReceipts();
      if (mounted) setState(() => _receipts = items);
    } catch (e) {
      if (mounted) setState(() => _error = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _field(Map<String, dynamic> r, String key) =>
      r[key]?.toString() ?? '';

  Future<void> _returnReceipt(Map<String, dynamic> r) async {
    final reasonCtrl = TextEditingController();
    final qty = double.tryParse(_field(r, 'total_qty')) ?? 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('إرجاع الإيصال ${_field(r, 'receipt_number')}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('سبب الإرجاع:'),
            TextField(controller: reasonCtrl, decoration: const InputDecoration(hintText: 'سبب الإرجاع')),
            const SizedBox(height: 8),
            Text('الكمية القابلة للإرجاع: $qty'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إرجاع كامل'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _loading = true);
    try {
      await _api.returnPosReceipt(
        r['id']?.toString() ?? '',
        data: {
          'items': qty > 0
              ? [
                  {'product_code': null, 'quantity': qty}
                ]
              : [],
          'refund_tender': 'cash',
          'reason': reasonCtrl.text.trim(),
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم إرجاع الإيصال')),
        );
        await _load();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _voidReceipt(Map<String, dynamic> r) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('إلغاء الإيصال ${_field(r, 'receipt_number')}'),
        content: TextField(
          controller: reasonCtrl,
          decoration: const InputDecoration(hintText: 'سبب الإلغاء'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('تراجع')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إلغاء الإيصال'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _loading = true);
    try {
      await _api.voidPosReceipt(
        r['id']?.toString() ?? '',
        data: {'reason': reasonCtrl.text.trim()},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم إلغاء الإيصال')),
        );
        await _load();
      }
    } catch (e) {
      if (mounted) setState(() => _error = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showDetails(Map<String, dynamic> r) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('إيصال ${_field(r, 'receipt_number')}',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ListTile(
              dense: true,
              leading: const Icon(Icons.store),
              title: const Text('رقم الإيصال'),
              trailing: Text(_field(r, 'receipt_number')),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.receipt),
              title: const Text('الإجمالي'),
              trailing: Text(
                  '${formatMoney(_field(r, 'total'))} ${_field(r, 'currency')}'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.event_note),
              title: const Text('الحالة'),
              trailing: Text(_field(r, 'status')),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.date_range),
              title: const Text('التاريخ'),
              trailing: Text(_field(r, 'created_at')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('إيصالات نقطة البيع'),
          leading: Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu),
              onPressed: () {
                final root = context
                    .findRootAncestorStateOfType<ScaffoldState>();
                if (root != null && root.hasDrawer) root.openDrawer();
              },
            ),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _load,
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!, style: const TextStyle(color: AppColors.danger)))
                : _receipts.isEmpty
                    ? const Center(child: Text('لا توجد إيصالات بعد'))
                    : ListView.separated(
                        itemCount: _receipts.length,
                        separatorBuilder: (_, index) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final r = _receipts[i];
                          final status = _field(r, 'status');
                          final color = status == 'completed'
                              ? AppColors.success
                              : status == 'returned' || status == 'voided'
                                  ? AppColors.danger
                                  : AppColors.warning;
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundColor: color.withOpacity(.15),
                              child: Icon(Icons.receipt, color: color),
                            ),
                            title: Text('إيصال ${_field(r, 'receipt_number')}'),
                            subtitle: Text(
                                '${_field(r, 'created_at')} • ${_field(r, 'total')} ${_field(r, 'currency')}'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.visibility),
                                  tooltip: 'التفاصيل',
                                  onPressed: () => _showDetails(r),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.replay),
                                  tooltip: 'إرجاع',
                                  onPressed: () => _returnReceipt(r),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.block),
                                  tooltip: 'إلغاء',
                                  onPressed: () => _voidReceipt(r),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
      ),
    );
  }
}
