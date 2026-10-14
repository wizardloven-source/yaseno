import 'package:flutter/material.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

/// M3.7 — Project accounting workspace (dashboard / cost feed / billing).
/// Tabs:
///  * لوحة: KPIs from `/api/projects/{id}/dashboard` (contract, incurred, WIP,
///    billed, cost breakdown).
///  * التكاليف: rows from `/api/projects/{id}/costs` + capture dialog
///    (POST `/costs` — deduped server-side by source).
///  * الفوترة: `/api/projects/{id}/billing-schedule` + bill action
///    (POST `/milestones/{mid}/bill` — contract cap enforced server-side).
class ProjectAccountingScreen extends StatefulWidget {
  const ProjectAccountingScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<ProjectAccountingScreen> createState() =>
      _ProjectAccountingScreenState();
}

class _ProjectAccountingScreenState extends State<ProjectAccountingScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _api = ApiService();
  late final TabController _tab;

  Map<String, dynamic>? _dashboard;
  List<Map<String, dynamic>> _costs = [];
  Map<String, dynamic>? _billing;
  bool _isLoading = true;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    final id = widget.projectId;
    try {
      final dash = await _api.get('projects/$id/dashboard');
      final costs = await _api.get('projects/$id/costs');
      final billing = await _api.get('projects/$id/billing-schedule');
      if (!mounted) return;
      setState(() {
        _dashboard = (dash['data'] ?? dash) as Map<String, dynamic>;
        final cItems = (costs['data'] ?? costs);
        _costs =
            ((cItems['items'] ?? []) as List).cast<Map<String, dynamic>>();
        _billing = (billing['data'] ?? billing) as Map<String, dynamic>;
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

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  Future<void> _captureCost() async {
    final sourceCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    const sourceTypes = ['expense', 'purchase', 'payroll', 'inventory', 'misc'];
    const categories = ['labour', 'material', 'overhead', 'misc'];
    String sourceType = 'expense';
    String category = 'misc';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('تسجيل تكلفة على المشروع'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: sourceType,
                  items: sourceTypes
                      .map((s) => DropdownMenuItem(
                          value: s,
                          child: Text(
                              {'expense': 'مصروف', 'purchase': 'شراء',
                               'payroll': 'رواتب', 'inventory': 'مخزون',
                               'misc': 'أخرى'}[s] ?? s)))
                      .toList(),
                  onChanged: (v) => setDlg(() => sourceType = v ?? 'expense'),
                  decoration: const InputDecoration(labelText: 'المصدر'),
                ),
                TextField(
                  controller: sourceCtrl,
                  decoration:
                      const InputDecoration(labelText: 'معرّف المستند المصدر'),
                ),
                TextField(
                  controller: amountCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'المبلغ'),
                ),
                DropdownButtonFormField<String>(
                  value: category,
                  items: categories
                      .map((c) => DropdownMenuItem(
                          value: c,
                          child: Text(
                              {'labour': 'عمالة', 'material': 'مواد',
                               'overhead': 'عام', 'misc': 'متنوع'}[c] ?? c)))
                      .toList(),
                  onChanged: (v) => setDlg(() => category = v ?? 'misc'),
                  decoration: const InputDecoration(labelText: 'فئة التكلفة'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تسجيل')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final amount = double.tryParse(amountCtrl.text) ?? 0;
    if (amount <= 0 || sourceCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('أدخل معرّف مستند ومبلغاً موجباً')));
      return;
    }
    setState(() => _busy = true);
    try {
      await _api.post('projects/${widget.projectId}/costs', data: {
        'source_type': sourceType,
        'source_id': sourceCtrl.text.trim(),
        'amount': amount,
        'cost_category': category,
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تم تسجيل التكلفة')));
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bill(Map<String, dynamic> ms) async {
    final invCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('فوترة: ${ms['name'] ?? ''}'),
        content: TextField(
          controller: invCtrl,
          decoration: const InputDecoration(labelText: 'رقم الفاتورة'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('فوترة')),
        ],
      ),
    );
    if (ok != true || invCtrl.text.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await _api.post(
          'projects/${widget.projectId}/milestones/${ms['id']}/bill',
          data: {'invoice_number': invCtrl.text.trim()});
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تمت الفوترة')));
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(ErrorUtils.sanitize(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('محاسبة المشروع'),
        centerTitle: true,
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _load)],
        bottom: TabBar(
          controller: _tab,
          tabs: const [
            Tab(text: 'لوحة'),
            Tab(text: 'التكاليف'),
            Tab(text: 'الفوترة'),
          ],
        ),
      ),
      body: _buildBody(),
      floatingActionButton: _tab.index == 1
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _captureCost,
              icon: const Icon(Icons.add),
              label: const Text('تكلفة'),
            )
          : null,
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
          child:
              Text(_error!, style: const TextStyle(color: AppColors.danger)));
    }
    return TabBarView(
      controller: _tab,
      children: [_dashboardTab(), _costsTab(), _billingTab()],
    );
  }

  // ------------------------------------------------------------- dashboard
  Widget _dashboardTab() {
    final d = _dashboard ?? {};
    final proj = (d['project'] as Map<String, dynamic>?) ?? {};
    final breakdown =
        ((d['cost_breakdown'] as List?) ?? []).cast<Map<String, dynamic>>();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text('${proj['name'] ?? ''} (${proj['code'] ?? ''})',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('الحالة: ${proj['status'] ?? ''}',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 12),
          Row(children: [
            _kpi('العقد', formatMoney(_num(d['contract_amount']))),
            _kpi('المُنفق', formatMoney(_num(d['incurred_cost'])),
                color: AppColors.warning),
          ]),
          Row(children: [
            _kpi('WIP', formatMoney(_num(d['wip_balance'])),
                color: AppColors.info),
            _kpi('مفوتر', formatMoney(_num(d['billed_to_date'])),
                color: AppColors.success),
          ]),
          Row(children: [
            _kpi('متبقي الفوترة', formatMoney(_num(d['billing_remaining']))),
            _kpi('العملة', '${proj['budget_currency'] ?? ''}'),
          ]),
          const Divider(height: 24),
          const Text('تفصيل التكاليف',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (breakdown.isEmpty)
            const EmptyState(
                icon: Icons.receipt_long,
                title: 'لا توجد تكاليف',
                message: 'لم تُسجَّل تكاليف على هذا المشروع بعد'),
          ...breakdown.map((b) => ListTile(
                dense: true,
                title: Text('${b['cost_category']} · ${b['source_type']}',
                    style: const TextStyle(fontSize: 13)),
                trailing: Text(
                    '${formatMoney(_num(b['total']))} (${b['count']})',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              )),
        ],
      ),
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

  // ----------------------------------------------------------------- costs
  Widget _costsTab() {
    if (_costs.isEmpty) {
      return const EmptyState(
          icon: Icons.payments,
          title: 'لا توجد قيود تكلفة',
          message: 'سجّل تكلفة من زر + أسفل الشاشة');
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 80),
        itemCount: _costs.length,
        itemBuilder: (ctx, i) {
          final c = _costs[i];
          final date = '${c['transaction_date'] ?? ''}'.split('T').first;
          return ListTile(
            dense: true,
            leading: const Icon(Icons.arrow_downward,
                size: 18, color: AppColors.warning),
            title: Text(
                '${c['source_type']} · ${c['cost_category']} — '
                '${c['source_id']}',
                style: const TextStyle(fontSize: 13)),
            subtitle: Text(date, style: const TextStyle(fontSize: 11)),
            trailing: Text(formatMoney(_num(c['amount'])),
                style: const TextStyle(fontWeight: FontWeight.w600)),
          );
        },
      ),
    );
  }

  // -------------------------------------------------------------- billing
  Widget _billingTab() {
    final b = _billing ?? {};
    final milestones =
        ((b['milestones'] as List?) ?? []).cast<Map<String, dynamic>>();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Row(children: [
            _kpi('العقد', formatMoney(_num(b['contract_amount']))),
            _kpi('مفوتر حتى الآن', formatMoney(_num(b['billed_to_date'])),
                color: AppColors.success),
            _kpi('المتبقي', formatMoney(_num(b['remaining'])),
                color: AppColors.warning),
          ]),
          const Divider(height: 24),
          if (milestones.isEmpty)
            const EmptyState(
                icon: Icons.flag,
                title: 'لا توجد محطات فوترة',
                message: 'أضف محطات لجدول الفوترة'),
          ...milestones.map((m) {
            final billed = '${m['status']}' == 'billed';
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              child: ListTile(
                dense: true,
                leading: Icon(
                    billed ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 20,
                    color: billed ? AppColors.success : Colors.grey),
                title: Text('${m['name']}',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                subtitle: Text(
                    '${m['billing_percent']}% · ${formatMoney(_num(m['billing_amount']))}'
                    '${billed ? ' · ${m['invoice_number'] ?? ''}' : ''}',
                    style: const TextStyle(fontSize: 11)),
                trailing: billed
                    ? null
                    : TextButton(
                        onPressed: _busy ? null : () => _bill(m),
                        child: const Text('فوترة'),
                      ),
              ),
            );
          }),
        ],
      ),
    );
  }
}

