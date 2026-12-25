import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:decimal/decimal.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../../services/api_service.dart';
import '../../../services/pdf_purchase_order_service.dart';
import '../../../utils/error_logger.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/status_chip.dart';

/// شاشة قائمة أوامر الشراء — بحث سريع، تصفية (المورد/الحالة/الفترة)،
/// شريط ملخّص، وشارات حالة موحّدة مع مفردات الخادم.
class PurchaseOrderListScreen extends StatefulWidget {
  const PurchaseOrderListScreen({super.key});

  @override
  State<PurchaseOrderListScreen> createState() => _PurchaseOrderListScreenState();
}

class _PurchaseOrderListScreenState extends State<PurchaseOrderListScreen> {
  final ApiService _api = ApiService();
  final _searchController = TextEditingController();

  List<Map<String, dynamic>> _orders = [];
  bool _isLoading = true;
  String? _error;
  String _statusFilter = '';
  String _supplierFilter = '';
  DateTime? _fromDate;
  DateTime? _toDate;

  /// مفردات الحالة كما يعرّفها الخادم في
  /// `core/domain/purchasing/value_objects.py`.
  static const _statuses = <String, String>{
    'draft': 'مسودة',
    'posted': 'مرحّل',
    'partially_received': 'مستلم جزئياً',
    'fully_received': 'مستلم كاملاً',
    'cancelled': 'ملغي',
  };

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadOrders() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('purchase-orders', queryParameters: {
        if (_statusFilter.isNotEmpty) 'status': _statusFilter,
        'limit': 500,
      });
      if (!mounted) return;
      // الخادم يُرجع success=false في جسم الاستجابة (HTTP 200) عند خطأ
      // مثل حالة غير معروفة، لذلك لا يكفي catch وحده.
      if (response['success'] == false) {
        setState(() {
          _error = _messageOf(response, 'تعذّر تحميل أوامر الشراء');
          _isLoading = false;
          _orders = [];
        });
        return;
      }
      final data = response['data'] is Map ? response['data'] as Map : response;
      final items = data['items'] ?? response['items'] ?? [];
      setState(() {
        _orders = (items as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
        _orders = [];
      });
    }
  }

  String _messageOf(Map<String, dynamic> resp, String fallback) {
    final msg = (resp['message'] ?? '').toString().trim();
    if (msg.isNotEmpty) return msg;
    final errors = resp['errors'];
    if (errors is List && errors.isNotEmpty) {
      return errors.map((e) => '$e').join(' · ');
    }
    return fallback;
  }

  // ─────────────────────────────────────────────────────────────────────
  // التصفية المحلية (بحث نصي + مورد + فترة) فوق بيانات الخادم
  // ─────────────────────────────────────────────────────────────────────

  List<Map<String, dynamic>> get _visibleOrders {
    final query = _searchController.text.trim().toLowerCase();
    return _orders.where((o) {
      if (_supplierFilter.isNotEmpty) {
        final supplierId = (o['supplier_id'] ?? '').toString();
        final supplierName = (o['supplier_name'] ?? '').toString();
        if (supplierId != _supplierFilter && supplierName != _supplierFilter) {
          return false;
        }
      }
      if (_fromDate != null || _toDate != null) {
        final raw = (o['date'] ?? '').toString();
        final date = DateTime.tryParse(raw);
        if (date != null) {
          if (_fromDate != null && date.isBefore(_fromDate!)) return false;
          if (_toDate != null &&
              date.isAfter(_toDate!.add(const Duration(days: 1)))) {
            return false;
          }
        }
      }
      if (query.isNotEmpty) {
        final haystack = [
          o['number'],
          o['supplier_name'],
          o['reference'],
          o['currency'],
        ].map((v) => (v ?? '').toString().toLowerCase()).join(' ');
        if (!haystack.contains(query)) return false;
      }
      return true;
    }).toList();
  }

  List<String> get _supplierOptions {
    final seen = <String, String>{};
    for (final o in _orders) {
      final name = (o['supplier_name'] ?? '').toString().trim();
      final id = (o['supplier_id'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      seen.putIfAbsent(id.isEmpty ? name : id, () => name);
    }
    final entries = seen.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return entries.map((e) => e.key).toList();
  }

  String _supplierLabel(String key) {
    for (final o in _orders) {
      final id = (o['supplier_id'] ?? '').toString().trim();
      final name = (o['supplier_name'] ?? '').toString().trim();
      if ((id.isEmpty ? name : id) == key) return name;
    }
    return key;
  }

  bool get _hasActiveFilters =>
      _statusFilter.isNotEmpty ||
      _supplierFilter.isNotEmpty ||
      _fromDate != null ||
      _toDate != null ||
      _searchController.text.trim().isNotEmpty;

  void _clearFilters() {
    setState(() {
      _statusFilter = '';
      _supplierFilter = '';
      _fromDate = null;
      _toDate = null;
      _searchController.clear();
    });
    _loadOrders();
  }

  Color _statusColor(String? status) {
    switch (status) {
      case 'draft':
        return AppColors.warningFor(context);
      case 'posted':
        return AppColors.infoFor(context);
      case 'partially_received':
        return AppColors.warningFor(context);
      case 'fully_received':
        return AppColors.successFor(context);
      case 'cancelled':
        return AppColors.dangerFor(context);
      default:
        return AppColors.textMutedFor(context);
    }
  }

  String _statusLabel(String? status) =>
      _statuses[status ?? ''] ?? (status ?? '—');

  String _numberOf(Map<String, dynamic> order) {
    final number = (order['number'] ?? '').toString().trim();
    if (number.isNotEmpty) return number;
    final id = (order['id'] ?? '').toString();
    // بعض المعرّفات قصيرة/فارغة — لا نقطعها إلا إذا كانت أطول من 8.
    return id.length > 8 ? id.substring(0, 8) : (id.isEmpty ? '—' : id);
  }

  String _dateOf(Map<String, dynamic> order) {
    final raw = (order['date'] ?? '').toString();
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw.isEmpty ? '—' : raw;
    return DateFormat('yyyy-MM-dd').format(parsed);
  }

  // ─────────────────────────────────────────────────────────────────────
  // الطباعة / PDF
  // ─────────────────────────────────────────────────────────────────────

  Future<void> _printList() async {
    final items = _visibleOrders;
    if (items.isEmpty) {
      AppToast.info(context, 'لا توجد أوامر شراء للطباعة');
      return;
    }
    try {
      final total = items.fold(Decimal.zero, (sum, o) {
        return sum + (parseMoney(o['total']) ?? Decimal.zero);
      });
      // إعدادات الهوية اختيارية: فشل جلبها لا يمنع طباعة القائمة، لكن
      // نجاحها يجعل الترويسة والشعار يطابقان بقية المستندات.
      Map<String, dynamic> settings = const <String, dynamic>{};
      try {
        settings = await _api.getSettings();
      } catch (_) {}
      await PurchaseOrderPdf.exportList(
        orders: items,
        statusLabel: _statusLabel,
        total: total,
        currency: (items.first['currency'] ?? '').toString(),
        settings: settings,
      );
    } catch (e, s) {
      await ErrorLogger.log('po_list_print', e, s);
      if (!mounted) return;
      AppToast.error(
          context, 'تعذّرت الطباعة: ${ErrorUtils.sanitize(e)}');
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // الواجهة
  // ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('أوامر الشراء'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'طباعة القائمة',
            icon: const Icon(Icons.print_outlined),
            onPressed: _isLoading ? null : _printList,
          ),
          IconButton(
            tooltip: 'تحديث البيانات',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _loadOrders,
          ),
        ],
      ),
      body: _buildBody(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          await context.push('/purchase-orders/create');
          _loadOrders();
        },
        backgroundColor: AppColors.successFor(context),
        foregroundColor: AppColors.textOnPrimary,
        icon: const Icon(Icons.add),
        label: const Text('أمر شراء جديد'),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) return _buildError();
    return RefreshIndicator(
      onRefresh: _loadOrders,
      child: Column(
        children: [
          _buildFilters(),
          _buildSummaryBar(),
          Expanded(child: _buildList()),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline,
                size: 44, color: AppColors.dangerFor(context)),
            const SizedBox(height: AppDimens.s3),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMediumFor(context)
                  .copyWith(color: AppColors.dangerFor(context)),
            ),
            const SizedBox(height: AppDimens.s4),
            FilledButton.icon(
              onPressed: _loadOrders,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s3, AppDimens.s2, AppDimens.s3, AppDimens.s1),
      child: Column(
        children: [
          Wrap(
            spacing: AppDimens.s2,
            runSpacing: AppDimens.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _searchController,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'بحث: رقم الأمر / المورد / المرجع',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() {});
                            },
                          ),
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppDimens.s2, vertical: AppDimens.s2),
                  ),
                ),
              ),
              SizedBox(
                width: 180,
                child: DropdownButtonFormField<String>(
                  initialValue:
                      _statusFilter.isEmpty ? null : _statusFilter,
                  isDense: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'الحالة',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                        horizontal: AppDimens.s2, vertical: AppDimens.s2),
                  ),
                  items: [
                    const DropdownMenuItem<String>(
                        value: '', child: Text('الكل')),
                    ..._statuses.entries.map((e) => DropdownMenuItem<String>(
                        value: e.key, child: Text(e.value))),
                  ],
                  onChanged: (v) {
                    setState(() => _statusFilter = v ?? '');
                    _loadOrders();
                  },
                ),
              ),
              if (_supplierOptions.isNotEmpty)
                SizedBox(
                  width: 200,
                  child: DropdownButtonFormField<String>(
                    initialValue: _supplierFilter.isEmpty
                        ? null
                        : _supplierFilter,
                    isDense: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'المورد',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(
                          horizontal: AppDimens.s2, vertical: AppDimens.s2),
                    ),
                    items: [
                      const DropdownMenuItem<String>(
                          value: '', child: Text('الكل')),
                      ..._supplierOptions.map((key) => DropdownMenuItem<String>(
                          value: key, child: Text(_supplierLabel(key)))),
                    ],
                    onChanged: (v) =>
                        setState(() => _supplierFilter = v ?? ''),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: _pickDateRange,
                icon: const Icon(Icons.date_range, size: 18),
                label: Text(_dateRangeLabel),
              ),
              if (_hasActiveFilters)
                TextButton.icon(
                  onPressed: _clearFilters,
                  icon: const Icon(Icons.filter_alt_off, size: 18),
                  label: const Text('مسح التصفية'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String get _dateRangeLabel {
    if (_fromDate == null && _toDate == null) return 'الفترة';
    final fmt = DateFormat('yyyy-MM-dd');
    if (_fromDate != null && _toDate != null) {
      return '${fmt.format(_fromDate!)} ← ${fmt.format(_toDate!)}';
    }
    if (_fromDate != null) return 'من ${fmt.format(_fromDate!)}';
    return 'إلى ${fmt.format(_toDate!)}';
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
      initialDateRange: (_fromDate != null && _toDate != null)
          ? DateTimeRange(start: _fromDate!, end: _toDate!)
          : null,
    );
    if (picked == null) return;
    setState(() {
      _fromDate = picked.start;
      _toDate = picked.end;
    });
  }

  Widget _buildSummaryBar() {
    final visible = _visibleOrders;
    final total = visible.fold(Decimal.zero,
        (sum, o) => sum + (parseMoney(o['total']) ?? Decimal.zero));
    final currency = visible.isEmpty
        ? ''
        : (visible.first['currency'] ?? '').toString();

    // العملات قد تختلف بين الأوامر — ننبّه بدل جمع مبالغ بعملات متباينة.
    final mixedCurrencies = visible
            .map((o) => (o['currency'] ?? '').toString())
            .toSet()
            .length >
        1;

    return Container(
      margin: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s1),
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.totalContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Wrap(
        spacing: AppDimens.s4,
        runSpacing: AppDimens.s1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _summaryItem('عدد الأوامر', '${visible.length}', Icons.receipt_long_outlined),
          _summaryItem(
            'الإجمالي',
            mixedCurrencies
                ? 'عملات متعددة'
                : formatMoneyCurrency(total, currency: currency),
            Icons.payments_outlined,
            accent: true,
          ),
          if (_orders.length != visible.length)
            _summaryItem(
                'المعروض من', '${_orders.length}', Icons.filter_alt_outlined),
          if (_statusFilter.isNotEmpty)
            _summaryItem('الحالة', _statusLabel(_statusFilter),
                Icons.tune_outlined),
        ],
      ),
    );
  }

  Widget _summaryItem(String label, String value, IconData icon,
      {bool accent = false}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon,
            size: 16,
            color: accent
                ? AppColors.totalAccentFor(context)
                : AppColors.textMutedFor(context)),
        const SizedBox(width: AppDimens.s1),
        Text('$label:',
            style: AppTextStyles.bodySmallFor(context)
                .copyWith(color: AppColors.textMutedFor(context), fontSize: 12)),
        const SizedBox(width: AppDimens.s1),
        Text(
          value,
          textDirection: accent ? TextDirection.ltr : null,
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: accent ? 14 : 13,
            fontWeight: accent ? FontWeight.w700 : FontWeight.w600,
            color: accent
                ? AppColors.totalAccentFor(context)
                : AppColors.textFor(context),
          ),
        ),
      ],
    );
  }

  Widget _buildList() {
    final visible = _visibleOrders;
    if (visible.isEmpty) {
      return EmptyState(
        icon: Icons.receipt_long,
        title: _hasActiveFilters
            ? 'لا توجد أوامر مطابقة للتصفية'
            : 'لا توجد أوامر شراء بعد',
        message: _hasActiveFilters
            ? 'جرّب توسيع نطاق الفترة أو مسح التصفية'
            : 'ابدأ بإنشاء أول أمر شراء لمورد',
        actionLabel: _hasActiveFilters ? 'مسح التصفية' : 'أمر شراء جديد',
        onAction: _hasActiveFilters
            ? _clearFilters
            : () async {
                await context.push('/purchase-orders/create');
                _loadOrders();
              },
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s3, AppDimens.s1, AppDimens.s3, AppDimens.s7),
      itemCount: visible.length,
      itemBuilder: (context, index) {
        final order = visible[index];
        final status = (order['status'] ?? '').toString();
        final color = _statusColor(status);
        final receivedPct =
            (parseMoney(order['received_percentage']) ?? Decimal.zero)
                .toDouble();
        return Card(
          margin: const EdgeInsets.only(bottom: AppDimens.s2),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppDimens.radiusCard),
            onTap: () async {
              await context.push('/purchase-orders/${order['id']}');
              _loadOrders();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.s3, vertical: AppDimens.s2),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: color.withValues(alpha: 0.14),
                    child: Icon(Icons.receipt_long_outlined,
                        size: 18, color: color),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                _numberOf(order),
                                style: AppTextStyles.bodyMediumFor(context)
                                    .copyWith(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: AppDimens.s1),
                            Text(
                              _dateOf(order),
                              textDirection: TextDirection.ltr,
                              style: AppTextStyles.bodySmallFor(context)
                                  .copyWith(
                                      fontSize: 11,
                                      color: AppColors.textMutedFor(context)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${order['supplier_name'] ?? '—'} · '
                          'العملة: ${order['currency'] ?? ''}',
                          style: AppTextStyles.bodySmallFor(context).copyWith(
                              fontSize: 12,
                              color: AppColors.textMutedFor(context)),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (receivedPct > 0 && receivedPct < 100) ...[
                          const SizedBox(height: 4),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: (receivedPct / 100).clamp(0.0, 1.0),
                              minHeight: 4,
                              backgroundColor:
                                  AppColors.borderFor(context),
                              color: AppColors.warningFor(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      StatusChip(status: status, dense: true),
                      const SizedBox(height: 4),
                      Text(
                        formatMoneyCurrency(
                          parseMoney(order['total']) ?? Decimal.zero,
                          currency: (order['currency'] ?? '').toString(),
                        ),
                        textDirection: TextDirection.ltr,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: AppColors.textFor(context)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
