import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../../presentation/widgets/app_toast.dart';

class LeaveRequestsScreen extends StatefulWidget {
  const LeaveRequestsScreen({super.key});

  @override
  State<LeaveRequestsScreen> createState() => _LeaveRequestsScreenState();
}

class _LeaveRequestsScreenState extends State<LeaveRequestsScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _requests = [];
  bool _isLoading = true;
  String? _error;

  final _empController = TextEditingController(text: 'EMP-001');
  final _daysController = TextEditingController(text: '1');
  String _leaveCode = 'ANNUAL';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _empController.dispose();
    _daysController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final resp = await _api.get('hr/leave-requests');
      final data = resp['items'] ?? resp['data']?['items'] ?? [];
      if (!mounted) return;
      setState(() {
        _requests = (data as List).cast<Map<String, dynamic>>();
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

  Future<void> _request() async {
    final emp = _empController.text.trim();
    final days = int.tryParse(_daysController.text.trim()) ?? 0;
    if (emp.isEmpty || days <= 0) return;
    try {
      await _api.post('hr/leave-requests', data: {
        'employee_code': emp,
        'leave_code': _leaveCode,
        'from_date': DateTime.now().toIso8601String(),
        'to_date': DateTime.now().add(Duration(days: days)).toIso8601String(),
        'days': days,
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  Future<void> _approve(String id) async {
    try {
      await _api.post('hr/leave-requests/$id/approve');
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('طلبات الإجازة')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _empController,
                    decoration: const InputDecoration(
                        labelText: 'رمز الموظف', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _leaveCode,
                  items: const [
                    DropdownMenuItem(value: 'ANNUAL', child: Text('سنوية')),
                    DropdownMenuItem(value: 'SICK', child: Text('مرضية')),
                  ],
                  onChanged: (v) => setState(() => _leaveCode = v ?? 'ANNUAL'),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 70,
                  child: TextField(
                    controller: _daysController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'أيام'),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: _request,
                  icon: const Icon(Icons.add),
                  label: const Text('طلب'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const LoadingState()
                : _error != null
                    ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
                    : _requests.isEmpty
                        ? const EmptyState(
                            icon: Icons.event_busy,
                            title: 'لا طلبات إجازة',
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: _requests.length,
                              itemBuilder: (ctx, i) {
                                final r = _requests[i];
                                final pending = '${r['status']}' != 'approved';
                                return Card(
                                  child: ListTile(
                                    leading: const Icon(Icons.beach_access),
                                    title: Text('${r['employee_code']} — ${r['leave_code']}'),
                                    subtitle: Text(
                                        '${r['days'] ?? r['days_count'] ?? ''} يوم · ${r['status']}'),
                                    trailing: pending
                                        ? TextButton(
                                            onPressed: () =>
                                                _approve('${r['id']}'),
                                            child: const Text('موافقة'))
                                        : const Chip(label: Text('معتمد')),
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
