import 'dart:convert';

import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../../presentation/widgets/app_toast.dart';

class ImportWizardScreen extends StatefulWidget {
  const ImportWizardScreen({super.key});

  @override
  State<ImportWizardScreen> createState() => _ImportWizardScreenState();
}

class _ImportWizardScreenState extends State<ImportWizardScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _batches = [];
  bool _isLoading = true;
  String? _error;

  final _rowsController = TextEditingController(
      text: '[{"code": "1000", "name": "Cash", "balance": 0}]');
  String _importType = 'accounts';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _rowsController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final resp = await _api.get('interop/batches');
      final data = resp['items'] ?? resp['data']?['items'] ?? [];
      if (!mounted) return;
      setState(() {
        _batches = (data as List).cast<Map<String, dynamic>>();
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

  Future<void> _create() async {
    try {
      final rows = _parseRows(_rowsController.text);
      await _api.post('interop/batches', data: {
        'import_type': _importType,
        'file_name': 'inline.json',
        'rows': rows,
      });
      await _load();
      if (!mounted) return;
      AppToast.success(context, 'تم إنشاء الدفعة');
    } catch (e) {
      if (!mounted) return;
      AppToast.success(context, ErrorUtils.sanitize(e));
    }
  }

  List<Map<String, dynamic>> _parseRows(String src) {
    final decoded = jsonDecode(src.trim());
    if (decoded is! List) {
      throw const FormatException('expected a JSON array of row objects');
    }
    return decoded
        .cast<Map<String, dynamic>>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('استيراد البيانات')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: _importType,
                        items: const [
                          DropdownMenuItem(value: 'accounts', child: Text('دليل الحسابات')),
                          DropdownMenuItem(value: 'customers', child: Text('العملاء')),
                          DropdownMenuItem(value: 'products', child: Text('الأصناف')),
                        ],
                        onChanged: (v) => setState(() => _importType = v ?? 'accounts'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: _create,
                      icon: const Icon(Icons.upload),
                      label: const Text('إنشاء دفعة'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const LoadingState()
                : _error != null
                    ? Center(child: Text(_error!, style: const TextStyle(color: Colors.red)))
                    : _batches.isEmpty
                        ? const EmptyState(
                            icon: Icons.upload_file,
                            title: 'لا دفعات استيراد',
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: _batches.length,
                              itemBuilder: (ctx, i) {
                                final b = _batches[i];
                                return ListTile(
                                  leading: const Icon(Icons.table_chart),
                                  title: Text('${b['import_type']} — ${b['file_name']}'),
                                  subtitle: Text('${b['row_count']} صف · ${b['status']}'),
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
