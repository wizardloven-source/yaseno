import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../../presentation/widgets/app_toast.dart';

class TimesheetScreen extends StatefulWidget {
  const TimesheetScreen({super.key});

  @override
  State<TimesheetScreen> createState() => _TimesheetScreenState();
}

class _TimesheetScreenState extends State<TimesheetScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _records = [];
  bool _isLoading = true;
  String? _error;

  final _empController = TextEditingController(text: 'EMP-001');
  String _status = 'present';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _empController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final resp = await _api.get('hr/attendance');
      final data = resp['items'] ?? resp['data']?['items'] ?? [];
      if (!mounted) return;
      setState(() {
        _records = (data as List).cast<Map<String, dynamic>>();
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

  Future<void> _mark() async {
    final emp = _empController.text.trim();
    if (emp.isEmpty) return;
    try {
      await _api.post('hr/attendance', data: {
        'employee_code': emp,
        'work_date': DateTime.now().toIso8601String(),
        'status': _status,
        'source': 'app',
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجل الحضور')),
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
                const SizedBox(width: 12),
                DropdownButton<String>(
                  value: _status,
                  items: const [
                    DropdownMenuItem(value: 'present', child: Text('حاضر')),
                    DropdownMenuItem(value: 'absent', child: Text('غائب')),
                    DropdownMenuItem(value: 'late', child: Text('متأخر')),
                  ],
                  onChanged: (v) => setState(() => _status = v ?? 'present'),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: _mark,
                  icon: const Icon(Icons.check),
                  label: const Text('تسجيل'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const LoadingState()
                : _error != null
                    ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
                    : _records.isEmpty
                        ? const EmptyState(
                            icon: Icons.access_time,
                            title: 'لا سجلات حضور',
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: _records.length,
                              itemBuilder: (ctx, i) {
                                final r = _records[i];
                                return ListTile(
                                  leading: const Icon(Icons.schedule),
                                  title: Text('${r['employee_code']} — ${r['status']}'),
                                  subtitle: Text('${r['work_date']} · ${r['source']}'),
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
