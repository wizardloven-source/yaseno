import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';

class ApiConsoleScreen extends StatefulWidget {
  const ApiConsoleScreen({super.key});

  @override
  State<ApiConsoleScreen> createState() => _ApiConsoleScreenState();
}

class _ApiConsoleScreenState extends State<ApiConsoleScreen> {
  final ApiService _api = ApiService();
  bool _isLoading = false;
  String? _token;
  String? _error;

  final _nameController = TextEditingController(text: 'default');
  final _scopesController = TextEditingController(text: 'read,write');

  @override
  void dispose() {
    _nameController.dispose();
    _scopesController.dispose();
    super.dispose();
  }

  Future<void> _issue() async {
    final name = _nameController.text.trim();
    final scopes = _scopesController.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (name.isEmpty) return;
    setState(() {
      _isLoading = true;
      _error = null;
      _token = null;
    });
    try {
      final resp = await _api.post('interop/tokens',
          data: {'name': name, 'scopes': scopes});
      if (!mounted) return;
      setState(() {
        _token = '${resp['token'] ?? resp['data']?['token'] ?? ''}';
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('لوحة التكامل')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                  labelText: 'اسم الرمز', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _scopesController,
              decoration: const InputDecoration(
                  labelText: 'الصلاحيات (مفصولة بفواصل)',
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _isLoading ? null : _issue,
              icon: const Icon(Icons.vpn_key),
              label: const Text('إصدار رمز'),
            ),
            const SizedBox(height: 16),
            if (_isLoading) const LoadingState(),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: Colors.red)),
            if (_token != null) ...[
              const Text('الرمز (يُعرض مرة واحدة):',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              SelectableText(_token!),
            ],
            if (_token == null && !_isLoading && _error == null)
              const EmptyState(
                icon: Icons.vpn_key_outlined,
                title: 'لم يتم إصدار رمز بعد',
              ),
          ],
        ),
      ),
    );
  }
}
