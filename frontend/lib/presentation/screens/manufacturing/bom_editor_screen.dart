import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.5 — BOM editor (محرّر قائمة المواد).
/// Lists BOMs from `/api/manufacturing/boms` with their lines, and creates a
/// new BOM (product + component lines) via POST. Each line: component code,
/// quantity per unit, waste %.
class BomEditorScreen extends StatefulWidget {
  const BomEditorScreen({super.key});

  @override
  State<BomEditorScreen> createState() => _BomEditorScreenState();
}

class _BomEditorScreenState extends State<BomEditorScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _boms = [];
  bool _isLoading = true;
  bool _saving = false;
  String? _error;

  // new-BOM form state
  final _productCtrl = TextEditingController();
  final List<Map<String, TextEditingController>> _lineCtrls = [];

  @override
  void initState() {
    super.initState();
    _addLine();
    _load();
  }

  @override
  void dispose() {
    _productCtrl.dispose();
    for (final m in _lineCtrls) {
      m['component']?.dispose();
      m['qty']?.dispose();
      m['waste']?.dispose();
    }
    super.dispose();
  }

  void _addLine() {
    _lineCtrls.add({
      'component': TextEditingController(),
      'qty': TextEditingController(text: '1'),
      'waste': TextEditingController(text: '0'),
    });
  }

  void _removeLine(int i) {
    final m = _lineCtrls.removeAt(i);
    m['component']?.dispose();
    m['qty']?.dispose();
    m['waste']?.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('manufacturing/boms');
      final items = response['items'] ?? response['data']?['items'] ?? [];
      setState(() {
        _boms = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _save() async {
    final product = _productCtrl.text.trim();
    if (product.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('أدخل رمز المنتج')));
      return;
    }
    final lines = <Map<String, dynamic>>[];
    for (final m in _lineCtrls) {
      final comp = m['component']!.text.trim();
      final qty = double.tryParse(m['qty']!.text) ?? 0;
      if (comp.isEmpty || qty <= 0) continue;
      lines.add({
        'component_code': comp,
        'quantity_per_unit': qty,
        'waste_percent': double.tryParse(m['waste']!.text) ?? 0,
      });
    }
    if (lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('أضف بنداً واحداً على الأقل')));
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.post('manufacturing/boms', data: {
        'product_code': product,
        'lines': lines,
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم إنشاء BOM لـ $product')));
      _productCtrl.clear();
      for (final m in _lineCtrls) {
        m['component']!.clear();
        m['qty']!.text = '1';
        m['waste']!.text = '0';
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('محرّر قائمة المواد (BOM)'),
        centerTitle: true,
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
          child:
              Text(_error!, style: const TextStyle(color: AppColors.danger)));
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _formCard(),
          const SizedBox(height: 16),
          Text('قوائم المواد المعرفة (${_boms.length})',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (_boms.isEmpty)
            const EmptyState(
                icon: Icons.account_tree,
                title: 'لا توجد قوائم مواد',
                message: 'أنشئ قائمة مواد من النموذج أعلاه'),
          ..._boms.map(_bomCard),
        ],
      ),
    );
  }

  Widget _formCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('إنشاء قائمة مواد جديدة',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(
              controller: _productCtrl,
              decoration: const InputDecoration(
                labelText: 'رمز المنتج النهائي',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            ..._lineCtrls.asMap().entries.map((e) {
              final i = e.key;
              final m = e.value;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: TextField(
                        controller: m['component'],
                        decoration: const InputDecoration(
                          labelText: 'رمز المكوّن',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: m['qty'],
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'الكمية/وحدة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: m['waste'],
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'هالك %',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: _lineCtrls.length > 1
                          ? () => setState(() => _removeLine(i))
                          : null,
                    ),
                  ],
                ),
              );
            }),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => setState(_addLine),
                  icon: const Icon(Icons.add),
                  label: const Text('بند'),
                ),
                const Spacer(),
                ElevatedButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save),
                  label: const Text('حفظ'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _bomCard(Map<String, dynamic> b) {
    final lines = (b['lines'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ExpansionTile(
        leading: const Icon(Icons.account_tree, size: 20),
        title: Text('${b['bom_code']} ← ${b['product_code']}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        subtitle: Text(
            'تكلفة معيارية ${b['standard_cost']} · هالك ${b['scrap_percent']}% · '
            '(${b['status']})'),
        children: [
          if (lines.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text('لا توجد بنود',
                  style: TextStyle(color: Colors.grey, fontSize: 12)),
            ),
          ...lines.map((l) => ListTile(
                dense: true,
                title: Text('${l['component_code']}',
                    style: const TextStyle(fontSize: 13)),
                trailing: Text('× ${l['quantity_per_unit']} '
                    '(هالك ${l['waste_percent']}%)',
                    style: const TextStyle(fontSize: 12)),
              )),
        ],
      ),
    );
  }
}
