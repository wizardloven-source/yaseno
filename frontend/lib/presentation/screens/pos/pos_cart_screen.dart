import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:ya_seen_erp_flutter/data/repositories/product_repository.dart';
import 'package:ya_seen_erp_flutter/presentation/widgets/app_widgets.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_dimensions.dart';
import 'package:ya_seen_erp_flutter/utils/error_utils.dart';
import 'package:ya_seen_erp_flutter/utils/money_utils.dart';

/// نقطة البيع (POS) - شاشة كاشير احترافية للجرد الفوري وإصدار الإيصالات.
///
/// يعتمد على دوال POS المؤكدة في ApiService:
/// getPosSessions / openPosSession / closePosSession /
/// getPosReceipts / getPosReceipt / createPosReceipt /
/// returnPosReceipt / voidPosReceipt / getPosTerminals / registerPosTerminal.
class PosCartScreen extends StatefulWidget {
  const PosCartScreen({super.key});

  @override
  State<PosCartScreen> createState() => _PosCartScreenState();
}

class _PosCartScreenState extends State<PosCartScreen> {
  final ApiService _api = ApiService();
  final _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  String? _sessionId;
  String? _sessionStatus;
  bool _loadingSessions = false;

  final List<Map<String, dynamic>> _cart = [];
  List<Map<String, dynamic>> _products = [];
  String? _error;
  String? _lastReceiptNumber;

  String _tenderType = 'cash';
  bool _submitting = false;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadOrCreateSession();
      _loadProducts();
      _searchFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------
  // الجلسة
  // ---------------------------------------------------------------

  /// يفتح جلسة تلقائياً إذا لم توجد جلسة مفعلة.
  Future<void> _loadOrCreateSession() async {
    setState(() => _loadingSessions = true);
    try {
      final sessions = await _api.getPosSessions(
        queryParameters: {'status': 'open'},
      );
      if (sessions.isNotEmpty) {
        final s = sessions.first;
        setState(() {
          _sessionId = (s['id'] ?? s['session_id'])?.toString();
          _sessionStatus = (s['status'] ?? 'open').toString();
        });
        return;
      }
      final opened = await _api.openPosSession({
        'opening_cash': 0,
        'device_id': 'frontend-pos',
        'notes': 'جلسة فتحها نقطة البيع تلقائياً',
      });
      final s = opened['data'] is Map
          ? (opened['data'] as Map)
          : (opened['session'] is Map
              ? (opened['session'] as Map)
              : opened);
      setState(() {
        _sessionId = (s['id'] ?? s['session_id'])?.toString();
        _sessionStatus = 'open';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) setState(() => _loadingSessions = false);
    }
  }

  // ---------------------------------------------------------------
  // تحميل المنتجات والبحث
  // ---------------------------------------------------------------

  /// يحمّل المنتجات المتاحة ويبقيها في القائمة؛ عند تمرير استعلام يصفّيها.
  /// (بدون استعلام تُعرض المنتجات كاملة فور فتح الشاشة).
  Future<void> _loadProducts([String query = '']) async {
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final found = await ProductRepository.getProducts(
        limit: 300,
        offset: 0,
      );
      final q = query.trim().toLowerCase();
      final matches = found
          .where((p) =>
              q.isEmpty ||
              (p.code.toLowerCase().contains(q)) ||
              (p.name.toLowerCase().contains(q)))
          .map((p) => {
                'id': p.id,
                'code': p.code,
                'name': p.name,
                'sell_price':
                    p.unitPrice.toString(),
              })
          .toList();
      if (!mounted) return;
      setState(() => _products = matches);
    } catch (e) {
      if (mounted) setState(() => _error = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _searchProduct(String query) => _loadProducts(query);

  // ---------------------------------------------------------------
  // السلة
  // ---------------------------------------------------------------

  /// يفتح نافذة إدخال الكمية ثم يضيف المنتج إلى السلة.
  Future<void> _promptAddToCart(Map<String, dynamic> p) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => _QuantityDialog(
        productName: (p['name'] ?? '').toString(),
        code: (p['code'] ?? '').toString(),
        price: (p['sell_price'] ?? '').toString(),
      ),
    );
    if (picked == null || !mounted) return;
    _addToCart(p, picked);
  }

  void _addToCart(Map<String, dynamic> p, String qty) {
    final q = parseMoney(qty);
    if (q == null || q <= Decimal.zero) return;
    setState(() {
      final id = p['id']?.toString();
      final idx = _cart.indexWhere((l) => l['product_id'] == id);
      if (idx >= 0) {
        final oldQ = parseMoney(_cart[idx]['quantity']) ?? Decimal.one;
        _cart[idx]['quantity'] = (oldQ + q).toString();
      } else {
        _cart.add({
          'product_id': id,
          'product_code': p['code'],
          'product_name': p['name'],
          'price': p['sell_price'],
          'quantity': q.toString(),
        });
      }
    });
  }

  /// تعديل كمية صنف داخل السلة عبر أزرار - / +.
  void _changeQty(int index, Decimal delta) {
    setState(() {
      final l = _cart[index];
      final q = (parseMoney(l['quantity']) ?? Decimal.one) + delta;
      if (q <= Decimal.zero) {
        _cart.removeAt(index);
        return;
      }
      l['quantity'] = q.toString();
    });
  }

  void _removeLine(int index) {
    setState(() => _cart.removeAt(index));
  }

  Decimal _lineTotal(Map<String, dynamic> l) =>
      (parseMoney(l['price']) ?? Decimal.zero) *
      (parseMoney(l['quantity']) ?? Decimal.zero);

  Decimal get _total =>
      _cart.fold(Decimal.zero, (sum, l) => sum + _lineTotal(l));

  void _clearCart() {
    setState(() => _cart.clear());
  }

  // ---------------------------------------------------------------
  // إصدار الإيصال
  // ---------------------------------------------------------------

  Future<void> _submitReceipt() async {
    if (_cart.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('السلة فارغة - أضف منتجاً أولاً')),
      );
      return;
    }
    if (_sessionId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا توجد جلسة مفتوحة - افتح جلسة أولاً')),
      );
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final result = await _api.createPosReceipt({
        'session_id': _sessionId,
        'tender_type': _tenderType,
        'tenders': {
          _tenderType: _total.toStringAsFixed(2),
        },
        'lines': _cart
            .map((l) => {
                  if (l['product_id'] != null) 'product_id': l['product_id'],
                  if (l['product_code'] != null)
                    'product_code': l['product_code'],
                  'quantity': parseMoney(l['quantity'])?.toDouble() ?? 1,
                  'notes': null,
                })
            .toList(),
        'device_id': 'frontend-pos',
        'notes': 'إيصال من نقطة البيع',
      });
      if (!mounted) return;
      setState(() {
        _lastReceiptNumber = _safeStr(result, ['receipt_number', 'number']);
        _cart.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'تم إصدار الإيصال${_lastReceiptNumber != null ? ' رقم $_lastReceiptNumber' : ''}'),
      ));
    } catch (e) {
      if (mounted) setState(() => _error = ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  static String? _safeStr(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m['data'] is Map ? (m['data'] as Map)[k] : m[k];
      if (v != null) return v.toString();
    }
    return null;
  }

  // ---------------------------------------------------------------
  // البناء
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('نقطة البيع'),
          leading: Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu),
              onPressed: () {
                final root =
                    context.findRootAncestorStateOfType<ScaffoldState>();
                if (root != null && root.hasDrawer) root.openDrawer();
              },
            ),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.receipt_long),
              tooltip: 'سجل الإيصالات',
              onPressed: _showReceipts,
            ),
            IconButton(
              icon: const Icon(Icons.cleaning_services_outlined),
              tooltip: 'تفريغ السلة',
              onPressed: _cart.isEmpty ? null : _clearCart,
            ),
          ],
        ),
        body: _loadingSessions
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  _buildSessionBar(),
                  if (_error != null)
                    MaterialBanner(
                      content: Text(ErrorUtils.sanitize(_error)),
                      leading: const Icon(Icons.wifi_off,
                          color: AppColors.warning),
                      actions: [
                        TextButton(
                          onPressed: () => setState(() => _error = null),
                          child: const Text('إغلاق'),
                        ),
                      ],
                      backgroundColor: AppColors.warningContainer,
                    ),
                  const Divider(height: 1),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 3,
                          child: _buildProductPanel(),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(
                          flex: 2,
                          child: _buildCartPanel(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildSessionBar() {
    return Container(
      color: AppColors.primaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          const Icon(Icons.storefront, size: 22, color: AppColors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _sessionId == null
                  ? 'لا توجد جلسة مفتوحة'
                  : 'الجلسة: ${_sessionId!.substring(0, _sessionId!.length > 10 ? 8 : _sessionId!.length)}…'
                      ' (${_sessionStatus ?? 'open'})',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          TextButton.icon(
            onPressed: _loadOrCreateSession,
            icon: const Icon(Icons.refresh),
            label: const Text('تنشيط الجلسة'),
          ),
        ],
      ),
    );
  }

  // ─── لوحة المنتجات ────────────────────────────────────────────

  Widget _buildProductPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: TextField(
            controller: _searchController,
            focusNode: _searchFocus,
            onSubmitted: _searchProduct,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'ابحث برمز المنتج أو اسمه ثم أضفه للمرة…',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: const Icon(Icons.qr_code_scanner),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
              filled: true,
              fillColor: AppColors.surfaceContainer,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              const Icon(Icons.inventory_2, size: 18, color: AppColors.primary),
              const SizedBox(width: 6),
              const Text('المنتجات',
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700)),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius:
                      BorderRadius.circular(AppDimens.radiusButtonSmall),
                ),
                child: Text('${_products.length} منتج',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.primary)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        const Divider(height: 1),
        Expanded(
          child: _products.isEmpty
              ? _buildSearchPrompt()
              : _buildProductGrid(),
        ),
      ],
    );
  }

  Widget _buildSearchPrompt() {
    return Center(
      child: _searching
          ? const CircularProgressIndicator()
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.inventory_2_outlined,
                    size: 56, color: AppColors.textMuted),
                const SizedBox(height: 12),
                const Text(
                  'لم يتم العثور على منتجات.\nتأكد من وجود منتجات في النظام ثم أعد المحاولة.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 12),
                AppButton(
                  label: 'إعادة تحميل المنتجات',
                  variant: AppButtonVariant.secondary,
                  icon: Icons.refresh,
                  onPressed: () => _loadProducts(),
                ),
              ],
            ),
    );
  }

  Widget _buildProductGrid() {
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width > 900 ? 4 : (width > 600 ? 3 : 2);
    return RefreshIndicator(
      onRefresh: () => _loadProducts(),
      child: GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: crossAxisCount,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.25,
        ),
        itemCount: _products.length,
        itemBuilder: (context, i) => _buildProductCard(_products[i]),
      ),
    );
  }

  Widget _buildProductCard(Map<String, dynamic> p) {
    final price = parseMoney(p['sell_price']) ?? Decimal.zero;
    return InkWell(
      borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      onTap: () => _promptAddToCart(p),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surfaceContainer,
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(color: AppColors.cardBorder),
          boxShadow: AppDimens.cardShadow,
        ),
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    (p['name'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  width: 26,
                  height: 26,
                  decoration: const BoxDecoration(
                    color: AppColors.successContainer,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.add, size: 18, color: AppColors.success),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              (p['code'] ?? '').toString(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 11, color: AppColors.textSecondary),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.primaryContainer,
                borderRadius: BorderRadius.circular(AppDimens.radiusButtonSmall),
              ),
              alignment: Alignment.center,
              child: Text(
                formatMoney(price),
                style: const TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w800,
                    fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─── لوحة السلة ──────────────────────────────────────────────

  Widget _buildCartPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Row(
            children: [
              const Icon(Icons.shopping_cart_outlined,
                  size: 20, color: AppColors.primary),
              const SizedBox(width: 6),
              const Text('السلة',
                  style:
                      TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              if (_cart.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius:
                        BorderRadius.circular(AppDimens.radiusButtonSmall),
                  ),
                  child: Text('${_cart.length}',
                      style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                          fontWeight: FontWeight.bold)),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _cart.isEmpty
              ? const _EmptyCart()
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _cart.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _buildCartLine(i),
                ),
        ),
        const Divider(height: 1),
        _buildCheckoutArea(),
      ],
    );
  }

  Widget _buildCartLine(int index) {
    final l = _cart[index];
    final qty = parseMoney(l['quantity']) ?? Decimal.one;
    final lineTotal = _lineTotal(l);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainer,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (l['product_name'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  '${formatMoney(l['price'])} × ${formatMoney(qty, decimals: 3)}',
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildStepper(index, qty),
          const SizedBox(width: 8),
          SizedBox(
            width: 92,
            child: Text(
              formatMoney(lineTotal),
              textAlign: TextAlign.end,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, fontSize: 14),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => _removeLine(index),
            icon: const Icon(Icons.remove_circle_outline,
                color: AppColors.danger, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildStepper(int index, Decimal qty) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.outline),
        borderRadius: BorderRadius.circular(AppDimens.radiusButtonSmall),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _stepButton(Icons.remove, () => _changeQty(index, Decimal.fromInt(-1))),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44),
            child: Text(
              formatMoney(qty, decimals: 3, grouping: false),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, fontSize: 13),
            ),
          ),
          _stepButton(Icons.add, () => _changeQty(index, Decimal.one)),
        ],
      ),
    );
  }

  Widget _stepButton(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppDimens.radiusButtonSmall),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Icon(icon, size: 18, color: AppColors.primary),
      ),
    );
  }

  Widget _buildCheckoutArea() {
    return Container(
      color: AppColors.surfaceContainerHigh,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text('طريقة الدفع', style: TextStyle(fontSize: 14)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _tenderType,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'cash', child: Text('نقداً')),
                    DropdownMenuItem(value: 'card', child: Text('بطاقة')),
                    DropdownMenuItem(value: 'credit', child: Text('آجل')),
                  ],
                  onChanged: (v) => setState(() => _tenderType = v ?? 'cash'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('الإجمالي',
                  style:
                      TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              Text(
                formatMoney(_total),
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          AppButton(
            label: _submitting ? 'جارٍ الإصدار…' : 'إصدار الإيصال',
            variant: AppButtonVariant.success,
            icon: Icons.point_of_sale,
            expanded: true,
            loading: _submitting,
            onPressed: _submitting ? null : _submitReceipt,
          ),
        ],
      ),
    );
  }

  void _showReceipts() {
    context.go('/pos/receipts');
  }
}

// ────────────────────────────────────────────────────────────────────
// نافذة إدخال الكمية - تُفتح عند لمس منتج قبل إضافته للسلة
// ────────────────────────────────────────────────────────────────────

class _QuantityDialog extends StatefulWidget {
  const _QuantityDialog({
    required this.productName,
    required this.code,
    required this.price,
  });

  final String productName;
  final String code;
  final String price;

  @override
  State<_QuantityDialog> createState() => _QuantityDialogState();
}

class _QuantityDialogState extends State<_QuantityDialog> {
  final TextEditingController _qtyController =
      TextEditingController(text: '1');

  @override
  void dispose() {
    _qtyController.dispose();
    super.dispose();
  }

  Decimal _parse() {
    final d = parseMoney(_qtyController.text);
    if (d == null || d < Decimal.one) return Decimal.one;
    return d;
  }

  void _step(Decimal delta) {
    final d = _parse() + delta;
    _qtyController.text = (d < Decimal.one ? Decimal.one : d).toString();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final price = parseMoney(widget.price) ?? Decimal.zero;
    final qty = _parse();
    final lineTotal = price * qty;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: const BoxDecoration(
                color: AppColors.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.add_shopping_cart,
                  color: AppColors.primary, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.productName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${widget.code}  •  ${formatMoney(price)} للوحدة',
              style:
                  const TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _qtyStepButton(Icons.remove, () => _step(Decimal.fromInt(-1))),
                Container(
                  width: 90,
                  alignment: Alignment.center,
                  child: TextField(
                    controller: _qtyController,
                    textAlign: TextAlign.center,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true),
                    style: const TextStyle(
                        fontSize: 30, fontWeight: FontWeight.w900),
                    decoration: const InputDecoration(
                      hintText: 'الكمية',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                _qtyStepButton(Icons.add, () => _step(Decimal.one)),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(foregroundColor: AppColors.buttonCancel),
            child: const Text('إلغاء'),
          ),
          AppButton(
            label: 'إضافة إلى السلة  •  ${formatMoney(lineTotal)}',
            variant: AppButtonVariant.success,
            icon: Icons.shopping_cart_checkout,
            onPressed: () => Navigator.pop(context, qty.toString()),
          ),
        ],
      ),
    );
  }

  Widget _qtyStepButton(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppDimens.radiusInput),
      child: Container(
        width: 52,
        height: 52,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: AppColors.primaryContainer,
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        ),
        child: Icon(icon, color: AppColors.primary, size: 28),
      ),
    );
  }
}

/// حالة فارغة للسلة عند عدم وجود أصناف.
class _EmptyCart extends StatelessWidget {
  const _EmptyCart();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.shopping_cart_outlined,
              size: 56, color: AppColors.textMuted),
          SizedBox(height: 12),
          Text('السلة فارغة',
              style: TextStyle(
                  color: AppColors.textSecondary, fontSize: 15)),
          SizedBox(height: 4),
          Text('اختر منتجاً من القائمة لإضافته',
              style: TextStyle(color: AppColors.textHint, fontSize: 12)),
        ],
      ),
    );
  }
}