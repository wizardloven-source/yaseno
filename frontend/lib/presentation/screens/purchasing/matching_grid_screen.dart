import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.3 — 3-way matching grid (مطابقة ثلاثية).
/// Reads `/api/purchase-matching`: one row per invoice line comparing
/// PO vs GRN vs supplier-invoice quantity & price; line_match is computed
/// server-side (matched / mismatch).
class MatchingGridScreen extends StatefulWidget {
  const MatchingGridScreen({super.key});

  @override
  State<MatchingGridScreen> createState() => _MatchingGridScreenState();
}

class _MatchingGridScreenState extends State<MatchingGridScreen> {
  final ApiService _api = ApiService();
  List<Map<String, dynamic>> _rows = [];
  bool _isLoading = true;
  String? _error;
  String _filter = 'all'; // all | matched | mismatch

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
      final response = await _api.get('purchase-matching');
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

  List<Map<String, dynamic>> get _visible {
    if (_filter == 'all') return _rows;
    return _rows.where((r) => r['line_match'] == _filter).toList();
  }

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('المطابقة الثلاثية'),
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
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _kpi('إجمالي البنود', '${_rows.length}'),
              _kpi('مطابقة',
                  '${_rows.where((r) => r['line_match'] == 'matched').length}',
                  color: AppColors.success),
              _kpi('فروقات',
                  '${_rows.where((r) => r['line_match'] == 'mismatch').length}',
                  color: AppColors.danger),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'all', label: Text('الكل')),
              ButtonSegment(value: 'matched', label: Text('مطابقة')),
              ButtonSegment(value: 'mismatch', label: Text('فروقات')),
            ],
            selected: {_filter},
            onSelectionChanged: (s) => setState(() => _filter = s.first),
          ),
        ),
        const SizedBox(height: 8),
        _tableHeader(),
        Expanded(
          child: _visible.isEmpty
              ? const EmptyState(
                  icon: Icons.compare_arrows,
                  title: 'لا توجد بنود مطابقة',
                  message: 'أنشئ فاتورة مورد لبدء المطابقة الثلاثية')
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
            Expanded(flex: 3, child: Text('الفاتورة / أمر الشراء', style: _h)),
            Expanded(flex: 3, child: Text('المنتج', style: _h)),
            Expanded(flex: 2, child: Text('PO', style: _h)),
            Expanded(flex: 2, child: Text('GRN', style: _h)),
            Expanded(flex: 2, child: Text('فاتورة', style: _h)),
            Expanded(flex: 2, child: Text('الحالة', style: _h)),
          ],
        ),
      );

  Widget _row(Map<String, dynamic> r) {
    final ok = r['line_match'] == 'matched';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: Text('${r['invoice_number']}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              Expanded(
                flex: 3,
                child: Text('${r['product_code']}',
                    style: const TextStyle(fontSize: 13)),
              ),
              Expanded(
                flex: 2,
                child: Text('${_num(r['po_qty'])}',
                    style: const TextStyle(fontSize: 13)),
              ),
              Expanded(
                flex: 2,
                child: Text('${_num(r['grn_qty'])}',
                    style: TextStyle(
                        fontSize: 13,
                        color:
                            r['grn_qty'] == null ? AppColors.danger : null)),
              ),
              Expanded(
                flex: 2,
                child: Text('${_num(r['invoice_qty'])}',
                    style: const TextStyle(fontSize: 13)),
              ),
              Expanded(
                flex: 2,
                child: Icon(
                  ok ? Icons.check_circle : Icons.error,
                  size: 16,
                  color: ok ? AppColors.success : AppColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${r['po_number'] ?? '—'} · ${r['supplier_name'] ?? ''} · '
            'سعر PO ${formatMoney(_num(r['po_price']))} / '
            'GRN ${formatMoney(_num(r['grn_price']))} / '
            'فاتورة ${formatMoney(_num(r['invoice_price']))}',
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
          const Divider(height: 10),
        ],
      ),
    );
  }
}

const TextStyle _h = TextStyle(fontWeight: FontWeight.bold, fontSize: 12);
