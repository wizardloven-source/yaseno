import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../../presentation/widgets/app_toast.dart';
import '../../../presentation/widgets/app_table.dart';

class PayrollScreen extends StatefulWidget {
  const PayrollScreen({super.key});

  @override
  State<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends State<PayrollScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _payruns = [];
  bool _isLoading = true;
  String? _error;

  final _periodController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _periodController.text =
        '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')}';
    _load();
  }

  @override
  void dispose() {
    _periodController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final resp = await _api.get('hr/payruns');
      final data = resp['items'] ?? resp['data']?['items'] ?? [];
      if (!mounted) return;
      setState(() {
        _payruns = (data as List).cast<Map<String, dynamic>>();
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

  String _fmt(dynamic v) => formatMoney(v);

  Future<void> _createPayrun() async {
    // Minimal demo payrun: one employee, gross only, no deductions.
    final period = _periodController.text.trim();
    if (period.isEmpty) return;
    try {
      await _api.post('hr/payruns', data: {
        'period': period,
        'components': [
          {'employee_code': 'EMP-001', 'gross': 5000.0, 'deductions': 500.0},
        ],
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  Future<void> _viewItems(Map<String, dynamic> p) async {
    final id = p['id'];
    try {
      final resp = await _api.get('hr/payruns/$id/items');
      final items = (resp['items'] ?? []) as List;
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('بنود مسيّر ${p['period']}'),
          content: SizedBox(
            width: 420,
            child: items.isEmpty
                ? const EmptyState(icon: Icons.receipt_long, title: 'لا بنود')
                : SingleChildScrollView(
                    child: AppTableSurface(
child: DataTable(
                      columns: const [
                        DataColumn(label: Text('الموظف')),
                        DataColumn(label: Text('الإجمالي')),
                        DataColumn(label: Text('الخصومات')),
                        DataColumn(label: Text('الصافي')),
                      ],
                      rows: items.cast<Map<String, dynamic>>().map((it) {
                        return DataRow(cells: [
                          DataCell(Text('${it['employee_code']}')),
                          DataCell(Text(_fmt(it['gross']))),
                          DataCell(Text(_fmt(it['deductions']))),
                          DataCell(Text(_fmt(it['net']))),
                        ]);
                      }).toList(),
                    ),
),
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('إغلاق'))
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('مسيّرات الرواتب')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _periodController,
                    decoration: const InputDecoration(
                        labelText: 'الفترة (YYYY-MM)', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: _createPayrun,
                  icon: const Icon(Icons.add),
                  label: const Text('إنشاء مسيّر'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const LoadingState()
                : _error != null
                    ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
                    : _payruns.isEmpty
                        ? const EmptyState(
                            icon: Icons.payments_outlined,
                            title: 'لا توجد مسيّرات رواتب',
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: _payruns.length,
                              itemBuilder: (ctx, i) {
                                final p = _payruns[i];
                                return Card(
                                  child: ListTile(
                                    title: Text('فترة ${p['period']}'),
                                    subtitle: Text(
                                        '${p['employee_count'] ?? 0} موظف · صافي ${_fmt(p['total_net'])}'),
                                    trailing: Chip(label: Text('${p['status']}')),
                                    onTap: () => _viewItems(p),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

