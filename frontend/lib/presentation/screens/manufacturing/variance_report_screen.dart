import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.5 — Variance report. Reads `/api/manufacturing/variance`
/// (planned std cost vs actual cost per completed work order).
class VarianceReportScreen extends StatefulWidget {
  const VarianceReportScreen({super.key});

  @override
  State<VarianceReportScreen> createState() => _VarianceReportScreenState();
}

class _VarianceReportScreenState extends State<VarianceReportScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _rows = [];
  bool _isLoading = true;
  String? _error;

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
      final response = await _api.get('manufacturing/variance');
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('تقرير فروقات التكلفة'),
        centerTitle: true,
        actions: [
          IconButton(tooltip: 'تحديث البيانات', icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(child: Text(_error!, style: const TextStyle(color: AppColors.danger)));
    }
    if (_rows.isEmpty) {
      return const EmptyState(
          icon: Icons.insights,
          title: 'لا توجد فروقات',
          message: 'لم تُسجَّل فروقات تكلفة بعد');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        children: [
          _summary(),
          const Divider(height: 1),
          _tableHeader(),
          ..._rows.map(_row),
        ],
      ),
    );
  }

  Widget _summary() {
    double totalStd = 0, totalActual = 0, totalVar = 0;
    for (final r in _rows) {
      totalStd += _num(r['std_cost']);
      totalActual += _num(r['actual_cost']);
      totalVar += _num(r['variance']);
    }
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          _kpi('تكلفة معيارية', formatMoney(totalStd)),
          _kpi('تكلفة فعلية', formatMoney(totalActual)),
          _kpi('الفرق', formatMoney(totalVar),
              color: totalVar > 0 ? AppColors.danger : AppColors.success),
        ],
      ),
    );
  }

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  Widget _kpi(String label, String value, {Color? color}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 4),
            Text(value,
                style: TextStyle(fontWeight: FontWeight.bold, color: color)),
          ],
        ),
      );

  Widget _tableHeader() => Container(
        color: AppColors.surfaceContainerHigh,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: const Row(
          children: [
            Expanded(flex: 3, child: Text('أمر العمل', style: _h)),
            Expanded(flex: 2, child: Text('معياري', style: _h)),
            Expanded(flex: 2, child: Text('فعلي', style: _h)),
            Expanded(flex: 2, child: Text('الفرق', style: _h)),
          ],
        ),
      );

  Widget _row(Map<String, dynamic> r) {
    final variance = _num(r['variance']);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text('${r['work_order_number']}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(flex: 2, child: Text(formatMoney(_num(r['std_cost'])))),
          Expanded(flex: 2, child: Text(formatMoney(_num(r['actual_cost'])))),
          Expanded(
            flex: 2,
            child: Text(formatMoney(variance),
                style: TextStyle(
                    color: variance > 0 ? AppColors.danger : AppColors.success,
                    fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

const TextStyle _h = TextStyle(fontWeight: FontWeight.bold, fontSize: 12);
