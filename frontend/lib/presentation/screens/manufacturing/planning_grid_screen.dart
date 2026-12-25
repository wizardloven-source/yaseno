import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.5 — Planning grid (شبكة التخطيط / MRP-lite).
/// Reads `/api/manufacturing/planning`: component demand from open work
/// orders vs on-hand stock; shortage is the replenishment signal.
class PlanningGridScreen extends StatefulWidget {
  const PlanningGridScreen({super.key});

  @override
  State<PlanningGridScreen> createState() => _PlanningGridScreenState();
}

class _PlanningGridScreenState extends State<PlanningGridScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _rows = [];
  bool _isLoading = true;
  String? _error;
  bool _onlyShortage = false;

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
      final response = await _api.get('manufacturing/planning');
      final items = response['items'] ?? response['data']?['items'] ?? [];
      setState(() {
        _rows = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  List<Map<String, dynamic>> get _visible => _onlyShortage
      ? _rows.where((r) => _num(r['shortage']) > 0).toList()
      : _rows;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('شبكة تخطيط المواد'),
        centerTitle: true,
        actions: [IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _load)],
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
    final shortageCount = _rows.where((r) => _num(r['shortage']) > 0).length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _kpi('مكونات مطلوبة', '${_rows.length}'),
              _kpi('بحاجة توريد', '$shortageCount',
                  color: AppColors.danger),
              const Spacer(),
              FilterChip(
                label: const Text('النقص فقط'),
                selected: _onlyShortage,
                onSelected: (v) => setState(() => _onlyShortage = v),
              ),
            ],
          ),
        ),
        _tableHeader(),
        Expanded(
          child: _visible.isEmpty
              ? const EmptyState(
              icon: Icons.check_circle,
              title: 'لا يوجد عجز',
              message: 'التغطية مكتملة لجميع المكوّنات')
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    itemCount: _visible.length,
                    itemBuilder: (ctx, i) => _row(_visible[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _kpi(String label, String value, {Color? color}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 4),
            Text(value,
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: color ?? AppColors.primary)),
          ],
        ),
      );

  Widget _tableHeader() => Container(
        color: AppColors.surfaceContainerHigh,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: const Row(
          children: [
            Expanded(flex: 3, child: Text('المكوّن', style: _h)),
            Expanded(flex: 2, child: Text('مطلوب', style: _h)),
            Expanded(flex: 2, child: Text('متوفر', style: _h)),
            Expanded(flex: 2, child: Text('عجز', style: _h)),
            Expanded(flex: 2, child: Text('توريد', style: _h)),
          ],
        ),
      );

  Widget _row(Map<String, dynamic> r) {
    final shortage = _num(r['shortage']);
    final critical = shortage > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${r['component_code']}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text('${r['product_name'] ?? ''}',
                    style:
                        const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(_num(r['required']).toStringAsFixed(1)),
          ),
          Expanded(
            flex: 2,
            child: Text(_num(r['on_hand']).toStringAsFixed(1)),
          ),
          Expanded(
            flex: 2,
            child: Text(shortage.toStringAsFixed(1),
                style: TextStyle(
                    color: critical ? AppColors.danger : AppColors.success,
                    fontWeight: FontWeight.w600)),
          ),
          Expanded(
            flex: 2,
            child: Icon(
              critical ? Icons.warning_amber : Icons.check_circle,
              size: 16,
              color: critical ? AppColors.warning : AppColors.success,
            ),
          ),
        ],
      ),
    );
  }
}

const TextStyle _h = TextStyle(fontWeight: FontWeight.bold, fontSize: 12);
