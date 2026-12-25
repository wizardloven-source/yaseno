import 'package:flutter/material.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/error_state.dart';

/// M3.3 — 3-way matching grid (مطابقة ثلاثية).
///
/// يقرأ `/api/purchase-matching`: صف لكل بند فاتورة مورد يقارن
/// أمر الشراء (PO) مع سند الاستلام (GRN) مع الفاتورة — كميةً وسعراً.
/// الخادم يحسب `qty_match` و`price_match` و`line_match`، فنعرض سبب
/// الفرق لا مجرّد أيقونة حمراء.
class MatchingGridScreen extends StatefulWidget {
  const MatchingGridScreen({super.key});

  @override
  State<MatchingGridScreen> createState() => _MatchingGridScreenState();
}

class _MatchingGridScreenState extends State<MatchingGridScreen> {
  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _rows = [];
  bool _isLoading = true;
  String? _error;

  /// all | matched | mismatch | qty | price
  String _filter = 'all';

  /// بلا تمرير أفقي يكون الجدول مقروءاً من ~1040px؛ دونه نمرّر أفقياً
  /// بدل ضغط الأعمدة حتى يتكسّر النص العربي.
  static const double _minTableWidth = 1040;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ─────────────────────────────────────────────────────────────────────
  // التحميل
  // ─────────────────────────────────────────────────────────────────────

  String _messageOf(Map<String, dynamic> resp, String fallback) {
    final message = (resp['message'] ?? '').toString().trim();
    if (message.isNotEmpty) return message;
    final errors = resp['errors'];
    if (errors is List && errors.isNotEmpty) {
      final joined =
          errors.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).join(' · ');
      if (joined.isNotEmpty) return joined;
    }
    return fallback;
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('purchase-matching');

      // عند الخطأ يعيد الخادم الغلاف كاملاً (`success:false`)، وعند النجاح
      // يعيد `{items, total}` — لذا الفحص يجب أن يسبق أي قراءة للبنود.
      if (response['success'] == false) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _rows = [];
          _error = _messageOf(response, 'تعذّر جلب جدول المطابقة الثلاثية');
        });
        return;
      }

      final raw = response['items'] ??
          (response['data'] is Map ? (response['data'] as Map)['items'] : null);
      final items = raw is List
          ? raw
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
          : <Map<String, dynamic>>[];

      if (!mounted) return;
      setState(() {
        _rows = items;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
        _rows = [];
      });
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // التصفية والبحث (محليّة فوق نتيجة الخادم)
  // ─────────────────────────────────────────────────────────────────────

  bool _qtyOk(Map<String, dynamic> r) => r['qty_match'] == true;
  bool _priceOk(Map<String, dynamic> r) => r['price_match'] == true;
  bool _lineOk(Map<String, dynamic> r) =>
      r['line_match'] == 'matched' || (_qtyOk(r) && _priceOk(r));

  List<Map<String, dynamic>> get _visible {
    final query = _searchController.text.trim().toLowerCase();
    return _rows.where((r) {
      switch (_filter) {
        case 'matched':
          if (!_lineOk(r)) return false;
        case 'mismatch':
          if (_lineOk(r)) return false;
        case 'qty':
          if (_qtyOk(r)) return false;
        case 'price':
          if (_priceOk(r)) return false;
      }
      if (query.isEmpty) return true;
      final haystack = [
        r['invoice_number'],
        r['po_number'],
        r['supplier_name'],
        r['product_code'],
        r['product_name'],
      ].map((v) => (v ?? '').toString().toLowerCase()).join(' ');
      return haystack.contains(query);
    }).toList();
  }

  bool get _hasActiveFilters =>
      _filter != 'all' || _searchController.text.trim().isNotEmpty;

  void _clearFilters() {
    setState(() {
      _filter = 'all';
      _searchController.clear();
    });
  }

  int get _matchedCount => _rows.where(_lineOk).length;
  int get _qtyMismatchCount => _rows.where((r) => !_qtyOk(r)).length;
  int get _priceMismatchCount => _rows.where((r) => !_priceOk(r)).length;

  // ─────────────────────────────────────────────────────────────────────
  // الواجهة
  // ─────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('المطابقة الثلاثية'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'تحديث البيانات',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return ErrorState(
        title: 'تعذّر تحميل المطابقة الثلاثية',
        message: _error,
        hint: 'تحقّق من الاتصال ثم أعد المحاولة',
        onRetry: _load,
      );
    }
    if (_rows.isEmpty) {
      return const EmptyState(
        icon: Icons.compare_arrows,
        title: 'لا توجد بنود مطابقة',
        message: 'أنشئ فاتورة مورد مرتبطة بأمر شراء لبدء المطابقة الثلاثية',
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: Column(
        children: [
          _buildKpis(),
          _buildFilters(),
          Expanded(child: _buildTable()),
        ],
      ),
    );
  }

  // ── مؤشرات علوية ──────────────────────────────────────────────────────

  Widget _buildKpis() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s3, AppDimens.s3, AppDimens.s3, AppDimens.s1),
      child: Wrap(
        spacing: AppDimens.s3,
        runSpacing: AppDimens.s2,
        children: [
          _kpi('إجمالي البنود', '${_rows.length}', Icons.receipt_long_outlined,
              AppColors.textFor(context)),
          _kpi('مطابقة', '$_matchedCount', Icons.check_circle_outline,
              AppColors.successFor(context)),
          _kpi('فروقات كمية', '$_qtyMismatchCount', Icons.inventory_2_outlined,
              AppColors.warningFor(context)),
          _kpi('فروقات سعر', '$_priceMismatchCount', Icons.sell_outlined,
              AppColors.dangerFor(context)),
        ],
      ),
    );
  }

  Widget _kpi(String label, String value, IconData icon, Color color) {
    return Container(
      constraints: const BoxConstraints(minWidth: 152),
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: AppDimens.s1),
              Text(label,
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 11, color: AppColors.textMutedFor(context))),
            ],
          ),
          const SizedBox(height: AppDimens.s1),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: AppTextStyles.bodyLargeFor(context).copyWith(
                fontSize: 16, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }

  // ── التصفية والبحث ────────────────────────────────────────────────────

  Widget _buildFilters() {
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s1),
      child: Wrap(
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
                hintText: 'بحث: فاتورة / أمر شراء / مورد / منتج',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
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
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            segments: const [
              ButtonSegment(value: 'all', label: Text('الكل')),
              ButtonSegment(value: 'matched', label: Text('مطابقة')),
              ButtonSegment(value: 'mismatch', label: Text('فروقات')),
              ButtonSegment(value: 'qty', label: Text('كمية')),
              ButtonSegment(value: 'price', label: Text('سعر')),
            ],
            selected: {_filter},
            onSelectionChanged: (s) => setState(() => _filter = s.first),
          ),
          if (_hasActiveFilters)
            TextButton.icon(
              onPressed: _clearFilters,
              icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
              label: const Text('مسح التصفية'),
            ),
        ],
      ),
    );
  }

  // ── الجدول ────────────────────────────────────────────────────────────

  Widget _buildTable() {
    final visible = _visible;
    if (visible.isEmpty) {
      return EmptyState(
        icon: Icons.filter_alt_off_outlined,
        title: 'لا توجد بنود مطابقة للتصفية',
        message: 'جرّب تغيير نوع الفرق أو مسح البحث',
        actionLabel: 'مسح التصفية',
        onAction: _clearFilters,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= _minTableWidth;
        final table = SizedBox(
          width: wide ? constraints.maxWidth : _minTableWidth,
          child: Column(
            children: [
              _tableHeader(),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: AppDimens.s6),
                  itemCount: visible.length,
                  itemBuilder: (ctx, i) => _row(visible[i], i),
                ),
              ),
            ],
          ),
        );
        if (wide) return table;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: table,
        );
      },
    );
  }

  Widget _tableHeader() {
    final style = AppTextStyles.tableHeaderFor(context);
    final bg = AppColors.isDark(context)
        ? AppColors.darkSurfaceElevated
        : AppColors.primaryContainer;
    final fg = AppColors.primaryTextFor(context);

    return Container(
      height: AppDimens.tableHeaderHeight,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
      child: Row(
        children: [
          _hCell('الفاتورة / أمر الشراء', 3, style, fg),
          _hCell('المنتج', 3, style, fg),
          _hCell('كمية PO', 2, style, fg, ltr: true),
          _hCell('كمية GRN', 2, style, fg, ltr: true),
          _hCell('كمية الفاتورة', 2, style, fg, ltr: true),
          _hCell('سعر PO', 2, style, fg, ltr: true),
          _hCell('سعر GRN', 2, style, fg, ltr: true),
          _hCell('سعر الفاتورة', 2, style, fg, ltr: true),
          _hCell('المطابقة', 2, style, fg, center: true),
        ],
      ),
    );
  }

  Widget _hCell(String label, int flex, TextStyle style, Color fg,
      {bool ltr = false, bool center = false}) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        textDirection: ltr ? TextDirection.ltr : null,
        textAlign: center ? TextAlign.center : null,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: fg, fontSize: 12),
      ),
    );
  }

  Widget _row(Map<String, dynamic> r, int index) {
    final lineOk = _lineOk(r);
    final qtyOk = _qtyOk(r);
    final priceOk = _priceOk(r);
    final alt = index.isEven ? Colors.transparent : AppColors.tableRowAltFor(context);

    return Container(
      color: alt,
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${r['invoice_number'] ?? '—'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyMediumFor(context).copyWith(
                          fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '${r['po_number'] ?? '—'} · ${r['supplier_name'] ?? '—'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 11,
                          color: AppColors.textMutedFor(context)),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${r['product_name'] ?? r['product_code'] ?? '—'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyMediumFor(context)
                          .copyWith(fontSize: 13),
                    ),
                    Text(
                      '${r['product_code'] ?? ''}',
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 11,
                          color: AppColors.textMutedFor(context)),
                    ),
                  ],
                ),
              ),
              _qtyCell(r['po_qty'], 2, qtyOk),
              _qtyCell(r['grn_qty'], 2, qtyOk),
              _qtyCell(r['invoice_qty'], 2, qtyOk),
              _priceCell(r['po_price'], 2, priceOk),
              _priceCell(r['grn_price'], 2, priceOk),
              _priceCell(r['invoice_price'], 2, priceOk),
              Expanded(
                flex: 2,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _matchIcon(
                      ok: qtyOk,
                      tooltip: qtyOk ? 'الكميات متطابقة' : 'فرق في الكمية',
                    ),
                    const SizedBox(width: AppDimens.s1),
                    _matchIcon(
                      ok: priceOk,
                      tooltip: priceOk ? 'الأسعار متطابقة' : 'فرق في السعر',
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s1),
          Divider(
            height: 1,
            color: lineOk
                ? AppColors.borderFor(context)
                : AppColors.warningFor(context).withValues(alpha: 0.35),
          ),
        ],
      ),
    );
  }

  Widget _qtyCell(dynamic raw, int flex, bool groupOk) {
    final value = parseMoney(raw);
    final missing = value == null;
    // نُبرز الخلية فقط إذا كان الفرق في الكمية، لا في السعر.
    final highlight = !missing && !groupOk;
    return Expanded(
      flex: flex,
      child: Text(
        missing ? '—' : _fmtNumber(value),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyles.moneyCellFor(context).copyWith(
          fontSize: 13,
          color: missing
              ? AppColors.dangerFor(context)
              : highlight
                  ? AppColors.dangerFor(context)
                  : AppColors.textFor(context),
          fontWeight: highlight || missing ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _priceCell(dynamic raw, int flex, bool groupOk) {
    final value = parseMoney(raw);
    final missing = value == null;
    final highlight = !missing && !groupOk;
    return Expanded(
      flex: flex,
      child: Text(
        missing ? '—' : formatMoney(value, decimals: 2),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyles.moneyCellFor(context).copyWith(
          fontSize: 13,
          color: missing
              ? AppColors.dangerFor(context)
              : highlight
                  ? AppColors.dangerFor(context)
                  : AppColors.textFor(context),
          fontWeight: highlight || missing ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _matchIcon({required bool ok, required String tooltip}) {
    return Tooltip(
      message: tooltip,
      child: Icon(
        ok ? Icons.check_circle : Icons.error,
        size: 16,
        color:
            ok ? AppColors.successFor(context) : AppColors.dangerFor(context),
      ),
    );
  }

  /// أرقام الكميات تُعرض بلا أصفار زائدة (`10` لا `10.00`)، والأسعار
  /// تبقى بمنزلتين لأنها مبالغ.
  String _fmtNumber(Decimal value) {
    final text = value.toStringAsFixed(3);
    if (!text.contains('.')) return text;
    final trimmed = text
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
    return trimmed.isEmpty ? '0' : trimmed;
  }
}
