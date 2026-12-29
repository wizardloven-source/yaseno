import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:ya_seen_erp_flutter/data/repositories/product_repository.dart';
import 'package:ya_seen_erp_flutter/presentation/widgets/app_toast.dart';
import 'package:ya_seen_erp_flutter/presentation/widgets/app_widgets.dart';
import 'package:ya_seen_erp_flutter/services/api_service.dart';
import 'package:ya_seen_erp_flutter/services/pdf_pos_receipt_service.dart';
import 'package:ya_seen_erp_flutter/services/print_dispatch.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_dimensions.dart';
import 'package:ya_seen_erp_flutter/theme/app_text_styles.dart';
import 'package:ya_seen_erp_flutter/utils/error_utils.dart';
import 'package:ya_seen_erp_flutter/utils/money_utils.dart';
import 'package:ya_seen_erp_flutter/utils/currency_helper.dart';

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

  /// هوية المنشأة المطبوعة على الإيصال (تُقرأ من `GET /api/settings`).
  Map<String, String> _company = const <String, String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadOrCreateSession();
      _loadProducts();
      _loadCurrency();
      _loadCompany();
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

  /// يحمّل رمز العملة الأساسية لعرضه بجانب الإجمالي (لا يؤثر على منطق البيع).
  Future<void> _loadCurrency() async {
    try {
      await CurrencyHelper.load();
      if (mounted) setState(() {});
    } catch (_) {
      // تجاهل: العملة الأساسية تبقى القيمة الافتراضية دون تعطيل الشاشة.
    }
  }

  /// يحمّل اسم المنشأة وهاتفها وعنوانها ورقمها الضريبي لترويسة الإيصال.
  /// فشل التحميل لا يعطّل الكاشير: يبقى الإيصال بالاسم الافتراضي.
  Future<void> _loadCompany() async {
    try {
      final res = await _api.getSettings();
      final data = res['data'];
      final map = <String, dynamic>{
        if (data is Map) ...Map<String, dynamic>.from(data),
        ...res,
      };
      final company = <String, String>{
        'name': '${map['company_name'] ?? ''}'.trim(),
        'phone': '${map['company_phone'] ?? ''}'.trim(),
        'address': '${map['company_address'] ?? ''}'.trim(),
        'tax_number': '${map['tax_number'] ?? ''}'.trim(),
        // الشعار وتذييل الإيصال يُقرآن من الإعدادات نفسها.
        'logo': '${map['company_logo'] ?? ''}'.trim(),
        'footer': '${map['print_footer_text'] ?? ''}'.trim(),
        // الطابعة المفضّلة تُقرأ هنا مع بقية هوية المنشأة مرة واحدة.
        'printer': '${map['print_printer_name'] ?? ''}'.trim(),
      };
      if (!mounted) return;
      setState(() => _company = company);
    } catch (_) {
      // تجاهل: الترويسة تعود للاسم الافتراضي دون تعطيل البيع.
    }
  }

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
                'sell_price': p.unitPrice.toString(),
                // لازمة لعرض مؤشر «بقية محدودة / غير متوفر» على البطاقة
                'stock_quantity': p.stockQuantity,
                'min_stock': p.minStock.toDouble(),
                'base_unit': p.baseUnit,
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

  // ---------------------------------------------------------------
  // قراءة الباركود (وحدة أساسية أو وحدة فرعية)
  // ---------------------------------------------------------------

  /// يبحث عن باركود مطابق عبر الخادم؛ إن وُجد يضيف الصنف فوراً إلى السلة.
  /// يدعم باركودات الوحدات الفرعية (علبة/كرتونة) ويستخدم سعرها ومعامل تحويلها.
  /// إن لم يُطابق أي باركود يُعامَل النص كبحث عادي بالاسم أو الكود.
  Future<void> _submitSearch(String raw) async {
    final query = raw.trim();
    if (query.isEmpty) {
      await _loadProducts();
      return;
    }
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final hit = await _api.lookupBarcode(query);
      if (!mounted) return;
      if (hit == null) {
        // ليس باركوداً — بحث نصي عادي
        await _loadProducts(query);
        return;
      }
      final productId = (hit['product_id'] ?? '').toString();
      final matchedOn = (hit['matched_on'] ?? '').toString();
      final rawFactor = hit['conversion_factor'];
      final factor = parseMoney(rawFactor) ?? Decimal.one;
      final price = hit['price'] ?? hit['unit_price'] ?? hit['sale_price'];

      if (matchedOn == 'unit' && factor > Decimal.one) {
        // وحدة فرعية: نافذة كمية تعرض الوحدة والسعر ومعامل التحويل
        final picked = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (ctx) => _UnitQuantityDialog(
            productName: (hit['name'] ?? hit['product_name'] ?? '').toString(),
            unitName: (hit['unit_name'] ?? '').toString(),
            factor: factor,
            price: (price ?? '').toString(),
            unitId: int.tryParse((hit['unit_id'] ?? '').toString()),
          ),
        );
        if (picked == null || !mounted) return;
        _addToCart(
          {
            'id': productId,
            'code': hit['code'],
            'name': hit['name'] ?? hit['product_name'],
            'sell_price': price,
          },
          (picked['quantity'] ?? '').toString(),
          unitId: picked['unit_id'] as int?,
          unitName: picked['unit_name']?.toString(),
          factor: factor,
        );
      } else {
        _addToCart(
          {
            'id': productId,
            'code': hit['code'],
            'name': hit['name'] ?? hit['product_name'],
            'sell_price': price,
          },
          '1',
        );
      }
      _searchController.clear();
    } catch (e) {
      if (mounted) {
        setState(() => _error = ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) {
        setState(() => _searching = false);
        _searchFocus.requestFocus();
      }
    }
  }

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

  void _addToCart(
    Map<String, dynamic> p,
    String qty, {
    int? unitId,
    String? unitName,
    Decimal? factor,
  }) {
    final q = parseMoney(qty);
    if (q == null || q <= Decimal.zero) return;
    final f = (factor == null || factor <= Decimal.zero) ? Decimal.one : factor;
    setState(() {
      final id = p['id']?.toString();
      // مفتاح السطر يميّز بين الوحدات المختلفة للصنف نفسه
      final key = unitId == null ? id : '${id}_u$unitId';
      final idx = _cart.indexWhere((l) => l['line_key'] == key);
      if (idx >= 0) {
        final oldQ = parseMoney(_cart[idx]['quantity']) ?? Decimal.one;
        _cart[idx]['quantity'] = (oldQ + q).toString();
      } else {
        _cart.add({
          'line_key': key,
          'product_id': id,
          'product_code': p['code'],
          'product_name': p['name'],
          'price': p['sell_price'],
          'quantity': q.toString(),
          if (unitId != null) 'unit_id': unitId,
          if (unitName != null) 'unit_name': unitName,
          if (unitId != null) 'conversion_factor': f.toString(),
          if (unitId != null) 'base_quantity': (q * f).toString(),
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
      if (l['unit_id'] != null) {
        final f = parseMoney(l['conversion_factor']) ?? Decimal.one;
        l['base_quantity'] = (q * f).toString();
      }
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
    setState(() {
      _cart.clear();
      _cashReceived = Decimal.zero;
    });
  }

  /// خروج آمن من نقطة البيع: يطلب تأكيداً فقط إذا كانت السلة تحتوي أصنافاً.
  Future<void> _confirmExit() async {
    if (_cart.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('الخروج من نقطة البيع'),
          content: const Text(
              'السلة تحتوي أصنافاً لم تُصدر بعد. هل تريد الخروج وتفريغ السلة؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('البقاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('خروج وتفريغ'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.goNamed('dashboard');
    }
  }

  // ---------------------------------------------------------------
  // إصدار الإيصال
  // ---------------------------------------------------------------

  Future<void> _submitReceipt() async {
    if (_cart.isEmpty) {
      AppToast.warning(context, 'السلة فارغة', details: 'أضف صنفاً واحداً على الأقل قبل إصدار الإيصال.');
      return;
    }
    if (_sessionId == null) {
      AppToast.warning(context, 'لا توجد جلسة مفتوحة',
          details: 'اضغط «تنشيط الجلسة» لفتح جلسة صندوق جديدة.');
      return;
    }
    // نسخة من السلة قبل التفريغ — لازمة لطباعة الإيصال بعد النجاح.
    final snapshot = _cart.map((l) => Map<String, dynamic>.from(l)).toList();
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
                  if (l['unit_id'] != null) 'unit_id': l['unit_id'],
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
        _cashReceived = Decimal.zero;
      });
      AppToast.success(
        context,
        _lastReceiptNumber == null
            ? 'تم إصدار الإيصال'
            : 'تم إصدار الإيصال رقم $_lastReceiptNumber',
        details: 'اضغط F12 لإصدار إيصال جديد، أو طباعة نسخة من الإشعار.',
        actionLabel: 'طباعة',
        onAction: () => _printReceipt(result, snapshot),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _error = ErrorUtils.sanitize(e));
        AppToast.error(context, 'تعذّر إصدار الإيصال',
            details: ErrorUtils.sanitize(e));
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        _searchFocus.requestFocus();
      }
    }
  }

  /// طباعة الإيصال بعد نجاح الإصدار (80mm حراري أو A6).
  Future<void> _printReceipt(
    Map<String, dynamic> receipt,
    List<Map<String, dynamic>> lines,
  ) async {
    try {
      final bytes = await PdfPosReceiptService.instance.generateReceipt(
        receipt: receipt,
        lines: lines,
        company: _company,
        tenderType: _tenderType,
        footerText: _company['footer'],
      );
      await PrintDispatch.send(
        bytes: bytes,
        documentName:
            'pos-${_lastReceiptNumber ?? DateTime.now().millisecondsSinceEpoch}',
        preferredPrinter: PrintDispatch.preferredFrom(_company),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, 'تعذّرت طباعة الإيصال',
          details: ErrorUtils.sanitize(e));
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
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          // إتمام البيع وطباعة الإيصال
          const SingleActivator(LogicalKeyboardKey.f12): () {
            if (!_submitting) _submitReceipt();
          },
          // تفريغ السلة
          const SingleActivator(LogicalKeyboardKey.f8): () {
            if (_cart.isNotEmpty) _clearCart();
          },
          // تركيز حقل الباركود
          const SingleActivator(LogicalKeyboardKey.f2): () {
            _searchFocus.requestFocus();
          },
          // نافذة المبلغ المستلم
          const SingleActivator(LogicalKeyboardKey.f4): () {
            if (_cart.isNotEmpty) _promptCashReceived();
          },
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: const Row(
                children: [
                  Icon(Icons.point_of_sale, size: 20),
                  SizedBox(width: 8),
                  Text('نقطة البيع'),
                ],
              ),
              leading: Builder(
                builder: (context) => IconButton(
                  icon: const Icon(Icons.menu),
                  tooltip: 'القائمة',
                  onPressed: () {
                    final root =
                        context.findRootAncestorStateOfType<ScaffoldState>();
                    if (root != null && root.hasDrawer) root.openDrawer();
                  },
                ),
              ),
              actions: [
                // زر عودة صريح للخروج الآمن من نقطة البيع (مع تأكيد عند وجود أصناف).
                IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: 'رجوع',
                  onPressed: _confirmExit,
                ),
                IconButton(
                  icon: const Icon(Icons.receipt_long),
                  tooltip: 'سجل الإيصالات',
                  onPressed: _showReceipts,
                ),
                IconButton(
                  icon: const Icon(Icons.cleaning_services_outlined),
                  tooltip: 'تفريغ السلة (F8)',
                  onPressed: _cart.isEmpty ? null : _clearCart,
                ),
                const SizedBox(width: AppDimens.s2),
                const _KeyHint(keyLabel: 'F2', label: 'بحث'),
                const _KeyHint(keyLabel: 'F4', label: 'المستلم'),
                const _KeyHint(keyLabel: 'F8', label: 'تفريغ'),
                const _KeyHint(keyLabel: 'F12', label: 'إتمام البيع', highlight: true),
                const SizedBox(width: 8),
              ],
            ),
            body: _loadingSessions
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      _buildSessionBar(),
                      if (_error != null)
                        _buildErrorBanner(),
                      const Divider(height: 1),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(flex: 3, child: _buildProductPanel()),
                            const VerticalDivider(width: 1),
                            Expanded(flex: 2, child: _buildCartPanel()),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      width: double.infinity,
      color: AppColors.warningContainerFor(context),
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s4, vertical: AppDimens.s2),
      child: Row(
        children: [
          Icon(Icons.wifi_off, size: 18, color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              ErrorUtils.sanitize(_error),
              style: AppTextStyles.bodySmallFor(context),
            ),
          ),
          TextButton(
            onPressed: _loadOrCreateSession,
            child: const Text('إعادة المحاولة'),
          ),
          IconButton(
            iconSize: 18,
            tooltip: 'إغلاق',
            onPressed: () => setState(() => _error = null),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionBar() {
    // الخلفية كانت ثابتة فاتحة (primaryContainer) بينما نصّها يورث بياض السمة
    // الليلية، فيظهر شريط فاتح بنص أبيض غير مقروء. نربط الحاوية والنص والأيقونة
    // بسمة الوضع الحالي عبر مساعدات AppColors.
    final hasSession = _sessionId != null;
    return Container(
      color: AppColors.secondaryContainerFor(context),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.storefront,
              size: 22, color: AppColors.primaryTextFor(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              !hasSession
                  ? 'لا توجد جلسة مفتوحة'
                  : 'الجلسة: ${_sessionId!.substring(0, _sessionId!.length > 10 ? 8 : _sessionId!.length)}…'
                      ' (${_sessionStatus ?? 'open'})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodyMediumFor(context)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            hasSession
                ? Icons.check_circle_outline
                : Icons.warning_amber_rounded,
            size: 16,
            color: hasSession
                ? AppColors.successFor(context)
                : AppColors.warningFor(context),
          ),
          const SizedBox(width: 4),
          TextButton.icon(
            onPressed: _loadOrCreateSession,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('تنشيط الجلسة'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primaryTextFor(context),
              textStyle: const TextStyle(fontWeight: FontWeight.w700),
            ),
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
            onSubmitted: _submitSearch,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'امسح الباركود أو ابحث بالرمز/الاسم…',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: const Icon(Icons.qr_code_scanner),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppDimens.radiusInput),
              ),
              filled: true,
              fillColor: AppColors.surfaceFor(context),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              Icon(Icons.inventory_2,
                  size: 18, color: AppColors.primaryTextFor(context)),
              const SizedBox(width: 6),
              Text('المنتجات',
                  style: AppTextStyles.bodyLargeFor(context)
                      .copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.secondaryContainerFor(context),
                  borderRadius:
                      BorderRadius.circular(AppDimens.radiusButtonSmall),
                ),
                child: Text(
                  '${_products.length} منتج',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primaryTextFor(context),
                  ),
                ),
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
                Icon(Icons.inventory_2_outlined,
                    size: 56, color: AppColors.textMutedFor(context)),
                const SizedBox(height: 12),
                Text(
                  'لم يتم العثور على منتجات.\nتأكد من وجود منتجات في النظام ثم أعد المحاولة.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface),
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

  /// لون وأيقونة ثابتان لكل صنف (مشتقّان من اسمه) لتمييزه بصرياً بسرعة.
  static const List<IconData> _productIcons = [
    Icons.inventory_2_outlined,
    Icons.local_drink_outlined,
    Icons.bakery_dining_outlined,
    Icons.shopping_bag_outlined,
    Icons.kitchen_outlined,
    Icons.build_outlined,
    Icons.electrical_services_outlined,
    Icons.spa_outlined,
  ];

  static const List<Color> _productColors = [
    Color(0xFF3B82F6),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFF8B5CF6),
    Color(0xFFEC4899),
    Color(0xFF06B6D4),
    Color(0xFFEF4444),
    Color(0xFF14B8A6),
  ];

  Widget _buildProductCard(Map<String, dynamic> p) {
    final price = parseMoney(p['sell_price']) ?? Decimal.zero;
    final name = (p['name'] ?? '').toString();
    final code = (p['code'] ?? '').toString();
    final hash = (name.isEmpty ? code : name).hashCode.abs();
    final accent = _productColors[hash % _productColors.length];
    final icon = _productIcons[(hash ~/ 7) % _productIcons.length];

    // ── حالة المخزون: تُحسب من stock_quantity مقابل حدّ التنبيه min_stock ──
    final stockQty = parseMoney(p['stock_quantity'] ?? 0) ?? Decimal.zero;
    final minStock = parseMoney(p['min_stock'] ?? 0) ?? Decimal.zero;
    final baseUnit = (p['base_unit'] ?? '').toString();
    final isOut = stockQty <= Decimal.zero;
    final isLow = !isOut && stockQty <= (minStock > Decimal.zero ? minStock : Decimal.fromInt(5));

    // ألوان الحالة مشتقّة من الثيم لتبقى واضحة في الليلي والنهاري.
    final stateColor = isOut
        ? AppColors.dangerFor(context)
        : (isLow ? AppColors.warningFor(context) : AppColors.successFor(context));

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        onTap: () => _promptAddToCart(p),
        child: Ink(
          decoration: BoxDecoration(
            color: AppColors.surfaceFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusCard),
            // حدّ ملوّن هادئ عند نقص/نفاد المخزون دون تعطيل القراءة.
            border: Border.all(
              color: isOut || isLow
                  ? stateColor.withValues(alpha: 0.65)
                  : AppColors.borderFor(context),
              width: isOut || isLow ? 1.4 : 1,
            ),
          ),
          padding: const EdgeInsets.all(AppDimens.s2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius:
                          BorderRadius.circular(AppDimens.radiusSmall),
                    ),
                    child: Icon(icon, size: 18, color: accent),
                  ),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: AppColors.successFor(context).withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.add,
                        size: 15, color: AppColors.successFor(context)),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      code,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 10.5, color: AppColors.textMutedFor(context)),
                    ),
                  ),
                  // شارة حالة المخزون — واضحة وهادئة، لا تظهر إلا عند الحاجة.
                  if (isOut || isLow)
                    Flexible(
                      child: Container(
                        margin:
                            const EdgeInsetsDirectional.only(start: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: stateColor.withValues(alpha: 0.16),
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusChip),
                          border: Border.all(
                              color: stateColor.withValues(alpha: 0.45)),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isOut
                                    ? Icons.block
                                    : Icons.warning_amber_rounded,
                                size: 11,
                                color: stateColor,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                isOut
                                    ? 'غير متوفر'
                                    : 'بقية ${formatMoney(stockQty, decimals: 0)}'
                                        '${baseUnit.isEmpty ? '' : ' $baseUnit'}',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: stateColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                ),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatMoney(price),
                    style: AppTextStyles.moneyCellFor(context).copyWith(
                        color: accent,
                        fontWeight: FontWeight.w800,
                        fontSize: 14),
                  ),
                ),
              ),
            ],
          ),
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
              Icon(Icons.shopping_cart_outlined,
                  size: 20, color: AppColors.primaryTextFor(context)),
              const SizedBox(width: 6),
              Text('السلة',
                  style: AppTextStyles.bodyLargeFor(context)
                      .copyWith(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(width: 8),
              if (_cart.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.primaryFor(context),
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
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context)),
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
                  style: AppTextStyles.bodyMediumFor(context)
                      .copyWith(fontWeight: FontWeight.w700, fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  '${formatMoney(l['price'])} × ${formatMoney(qty, decimals: 3)}',
                  style: AppTextStyles.bodySmallFor(context)
                      .copyWith(fontSize: 12),
                ),
                if (l['unit_id'] != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.secondaryContainerFor(context),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${l['unit_name'] ?? 'وحدة'} × ${formatMoney(l['conversion_factor'])} '
                        '= ${formatMoney(parseMoney(l['quantity'] ?? 0)! * (parseMoney(l['conversion_factor']) ?? Decimal.one), decimals: 3)} أساسي',
                        style: TextStyle(
                            fontSize: 10.5,
                            color: AppColors.primaryTextFor(context),
                            fontWeight: FontWeight.w700),
                      ),
                    ),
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
        border: Border.all(color: AppColors.borderFor(context)),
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
        child: Icon(icon, size: 18, color: AppColors.primaryTextFor(context)),
      ),
    );
  }

  /// المبلغ المستلم نقداً (لحساب الباقي). يُصفَّر عند تفريغ السلة.
  Decimal _cashReceived = Decimal.zero;

  /// يغيّر طريقة الدفع من القائمة المنسدلة أو الأزرار السريعة بنفس المنطق.
  void _setTenderType(String? v) {
    final next = (v == null || v.isEmpty) ? 'cash' : v;
    setState(() {
      _tenderType = next;
      if (_tenderType != 'cash') _cashReceived = Decimal.zero;
    });
  }

  /// زر تبديل سريع لطريقة الدفع (نقد / بطاقة / آجل).
  Widget _tenderChip({
    required String type,
    required String label,
    required IconData icon,
  }) {
    final selected = _tenderType == type;
    final activeColor = type == 'cash'
        ? AppColors.successFor(context)
        : (type == 'card'
            ? AppColors.primaryTextFor(context)
            : AppColors.warningFor(context));
    return OutlinedButton.icon(
      onPressed: () => _setTenderType(type),
      icon: Icon(icon, size: 16, color: selected ? activeColor : null),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: selected ? activeColor : null,
        ),
      ),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(36),
        padding: const EdgeInsets.symmetric(horizontal: AppDimens.s2),
        backgroundColor:
            selected ? activeColor.withValues(alpha: 0.12) : null,
        side: BorderSide(
          color: selected
              ? activeColor.withValues(alpha: 0.75)
              : AppColors.borderFor(context),
          width: selected ? 1.5 : 1,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        ),
      ),
    );
  }

  Widget _buildCheckoutArea() {
    final change = _cashReceived - _total;
    final hasCash = _cashReceived > Decimal.zero;

    return Container(
      color: AppColors.isDark(context)
          ? AppColors.darkSurfaceElevated
          : AppColors.surfaceContainerHigh,
      padding: const EdgeInsets.all(AppDimens.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('طريقة الدفع',
                  style: AppTextStyles.bodySmallFor(context)
                      .copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                child: DropdownButtonFormField<String>(
                  // المفتاح يضمن مزامنة القائمة المنسدلة مع الأزرار السريعة.
                  key: ValueKey<String>('tender-$_tenderType'),
                  initialValue: _tenderType,
                  isDense: true,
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
                  onChanged: _setTenderType,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          // أزرار تبديل سريع لطريقة الدفع — نقرة واحدة تُحدّث النوع فوراً.
          Row(
            children: [
              Expanded(
                child: _tenderChip(
                  type: 'cash',
                  label: 'نقد',
                  icon: Icons.payments_outlined,
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: _tenderChip(
                  type: 'card',
                  label: 'بطاقة',
                  icon: Icons.credit_card_outlined,
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              Expanded(
                child: _tenderChip(
                  type: 'credit',
                  label: 'آجل',
                  icon: Icons.schedule_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          // لوحة المبلغ المستلم — تظهر للنقد فقط
          if (_tenderType == 'cash') ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _promptCashReceived,
                    icon: const Icon(Icons.calculate_outlined, size: 18),
                    label: const Text('المبلغ المستلم (F4)'),
                    style: OutlinedButton.styleFrom(
                      minimumSize:
                          const Size.fromHeight(AppDimens.inputHeight),
                    ),
                  ),
                ),
                const SizedBox(width: AppDimens.s2),
                Container(
                  height: AppDimens.inputHeight,
                  constraints: const BoxConstraints(minWidth: 120),
                  alignment: Alignment.center,
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppDimens.s3),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceFor(context),
                    borderRadius:
                        BorderRadius.circular(AppDimens.radiusInput),
                    border: Border.all(color: AppColors.borderFor(context)),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      hasCash ? formatMoney(_cashReceived) : '—',
                      style: AppTextStyles.moneyCellFor(context)
                          .copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
            if (hasCash) ...[
              const SizedBox(height: AppDimens.s2),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    change < Decimal.zero ? 'المبلغ المتبقي على العميل' : 'الباقي للعميل',
                    style: AppTextStyles.bodySmallFor(context)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    formatMoney(change < Decimal.zero ? change * Decimal.fromInt(-1) : change),
                    style: AppTextStyles.moneyCellFor(context).copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: change < Decimal.zero
                          ? AppColors.dangerFor(context)
                          : AppColors.successFor(context),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppDimens.s3),
          ],
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.s3, vertical: AppDimens.s2),
            decoration: BoxDecoration(
              color: AppColors.primaryTextFor(context).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('الإجمالي',
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 14, fontWeight: FontWeight.w700)),
                    // عملة الإجمالي صريحة لتفادي أي لبس مع تعدد العملات.
                    Text(
                      'العملة: ${CurrencyHelper.baseCurrency}',
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMutedFor(context),
                      ),
                    ),
                  ],
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatMoney(_total),
                    style: AppTextStyles.moneyCellFor(context).copyWith(
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primaryTextFor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppDimens.s3),
          AppButton(
            label: _submitting ? 'جارٍ الإصدار…' : 'إتمام البيع وطباعة الإيصال (F12)',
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

  /// نافذة إدخال المبلغ المستلم مع لوحة أرقام كبيرة (مناسبة للمس والشاشات اللمسية).
  Future<void> _promptCashReceived() async {
    final picked = await showDialog<Decimal>(
      context: context,
      builder: (ctx) => _CashReceivedDialog(
        total: _total,
        initial: _cashReceived,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _cashReceived = picked);
  }

  void _showReceipts() {
    context.go('/pos/receipts');
  }
}

// ────────────────────────────────────────────────────────────────────
// شارة اختصار لوحة المفاتيح في شريط العنوان
// ────────────────────────────────────────────────────────────────────

class _KeyHint extends StatelessWidget {
  const _KeyHint({
    required this.keyLabel,
    required this.label,
    this.highlight = false,
  });

  final String keyLabel;
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final accent =
        highlight ? AppColors.successFor(context) : AppColors.primaryTextFor(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: accent.withValues(alpha: 0.35)),
            ),
            child: Text(
              keyLabel,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: AppColors.textMutedFor(context),
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────
// نافذة المبلغ المستلم — لوحة أرقام كبيرة مع حساب فوري للباقي
// ────────────────────────────────────────────────────────────────────

class _CashReceivedDialog extends StatefulWidget {
  const _CashReceivedDialog({required this.total, required this.initial});

  final Decimal total;
  final Decimal initial;

  @override
  State<_CashReceivedDialog> createState() => _CashReceivedDialogState();
}

class _CashReceivedDialogState extends State<_CashReceivedDialog> {
  /// accepts input from physical keyboard, Numpad, paste, and buttons.
  /// values are auto-cleaned on paste to keep only digits and one decimal.
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();

  /// allows whole numbers and up to 2 decimal places.
  static final RegExp _pattern = RegExp(r'^\d{0,9}(\.\d{0,2})?$');

  @override
  void initState() {
    super.initState();
    final initial = widget.initial > Decimal.zero
        ? widget.initial.toStringAsFixed(2)
        : '';
    _controller = TextEditingController(text: initial);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  String get _buffer => _controller.text;

  Decimal get _value => parseMoneyOrZero(_buffer.isEmpty ? '0' : _buffer);

  Decimal get _change => _value - widget.total;

  void _setText(String value) {
    _controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _push(String ch) {
    setState(() {
      if (ch == '.') {
        if (_buffer.contains('.')) return;
        _setText(_buffer.isEmpty ? '0.' : '$_buffer.');
        return;
      }
      final next = _buffer == '0' ? ch : '$_buffer$ch';
      if (!_pattern.hasMatch(next)) return;
      _setText(next);
    });
    _focusNode.requestFocus();
  }

  void _backspace() {
    setState(() {
      if (_buffer.isNotEmpty) {
        _setText(_buffer.substring(0, _buffer.length - 1));
      }
    });
    _focusNode.requestFocus();
  }

  void _clear() {
    setState(() => _setText(''));
    _focusNode.requestFocus();
  }

  void _roundUpTo(int unit) {
    final v = _value;
    final step = Decimal.fromInt(unit);
    if (v <= Decimal.zero) return;
    final remainder = v % step;
    final target = remainder == Decimal.zero ? v : v + (step - remainder);
    setState(() => _setText(target.toStringAsFixed(2)));
    _focusNode.requestFocus();
  }

  void _submit() => Navigator.of(context).pop(_value);

  Widget _key(String label, {VoidCallback? onTap, Color? color}) {
    return Padding(
      padding: const EdgeInsets.all(3),
      child: SizedBox(
        height: 52,
        child: OutlinedButton(
          onPressed: onTap ?? () => _push(label),
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.zero,
            foregroundColor: color,
            side: BorderSide(color: AppColors.borderFor(context)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final exact = _value == widget.total && _value > Decimal.zero;
    final accent = AppColors.primaryTextFor(context);

    return AlertDialog(
      title: const Text('المبلغ المستلم'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.s3, vertical: AppDimens.s2),
              decoration: BoxDecoration(
                color: AppColors.surfaceFor(context),
                borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                border: Border.all(color: AppColors.borderFor(context)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('المبلغ',
                          style: AppTextStyles.bodySmallFor(context)
                              .copyWith(fontSize: 11)),
                      Text('الإجمالي ${formatMoney(widget.total)}',
                          style: AppTextStyles.bodySmallFor(context)
                              .copyWith(fontSize: 11)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  SizedBox(
                    height: 46,
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      autofocus: true,
                      textAlign: TextAlign.start,
                      textDirection: TextDirection.ltr,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: false,
                      ),
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _submit(),
                      // لا يوجد فلتر يسبق المقيّد: المقيّد نفسه ينظّف الكتابة
                      // واللصق (Ctrl+V) معاً — يحوّل الأرقام العربية ويحتفظ
                      // بنقطة عشرية واحدة وخانتين عشريتين كحد أقصى.
                      inputFormatters: const [_CashAmountFormatter()],
                      style: AppTextStyles.moneyLargeFor(context).copyWith(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: accent,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppDimens.s2,
                          vertical: AppDimens.s2,
                        ),
                        hintText: '0.00',
                        hintStyle: AppTextStyles.moneyLargeFor(context).copyWith(
                          fontSize: 26,
                          color: AppColors.textMutedFor(context),
                        ),
                        filled: true,
                        fillColor: AppColors.surfaceFor(context),
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusSmall),
                          borderSide:
                              BorderSide(color: AppColors.borderFor(context)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusSmall),
                          borderSide:
                              BorderSide(color: AppColors.borderFor(context)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusSmall),
                          borderSide: BorderSide(color: accent, width: 1.6),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _change < Decimal.zero ? 'ناقص' : 'الباقي',
                        style: AppTextStyles.bodySmallFor(context)
                            .copyWith(fontSize: 11.5),
                      ),
                      Text(
                        formatMoney(_change < Decimal.zero
                            ? _change * Decimal.fromInt(-1)
                            : _change),
                        style: AppTextStyles.moneyCellFor(context).copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: _change < Decimal.zero
                              ? AppColors.dangerFor(context)
                              : AppColors.successFor(context),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppDimens.s2),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: exact ? null : _clear,
                    child: const Text('تصفير'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: () => _roundUpTo(5),
                    child: const Text('٥'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: () => _roundUpTo(10),
                    child: const Text('١٠'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: () => _roundUpTo(50),
                    child: const Text('٥٠'),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(flex: 3, child: _key('7')),
                Expanded(flex: 3, child: _key('8')),
                Expanded(flex: 3, child: _key('9')),
                Expanded(
                  flex: 3,
                  child: _key('⌫',
                      onTap: _backspace,
                      color: AppColors.dangerFor(context)),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(flex: 3, child: _key('4')),
                Expanded(flex: 3, child: _key('5')),
                Expanded(flex: 3, child: _key('6')),
                Expanded(
                  flex: 3,
                  child: _key('000', onTap: () => _push('000')),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(flex: 3, child: _key('1')),
                Expanded(flex: 3, child: _key('2')),
                Expanded(flex: 3, child: _key('3')),
                Expanded(
                  flex: 3,
                  child: _key('0', onTap: () => _push('0')),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(flex: 3, child: _key('.')),
                Expanded(
                  flex: 9,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: SizedBox(
                      height: 52,
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context)
                            .pop(widget.total),
                        style: OutlinedButton.styleFrom(
                          padding: EdgeInsets.zero,
                          side: BorderSide(color: accent),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppDimens.radiusSmall),
                          ),
                        ),
                        child: Text('المبلغ بالضبط (${formatMoney(widget.total)})',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: accent)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _submit,
          style: FilledButton.styleFrom(
            minimumSize: const Size(110, AppDimens.inputHeight),
          ),
          child: const Text('تأكيد'),
        ),
      ],
    );
  }
}

/// مقيّد إدخال نقدي: خانة عشرية واحدة، وخانتان عشريتان، وبلا صفر بادئ زائد.
///
/// يعمل مع الكتابة بلوحة المفاتيح واللصق والتعديل، فلا يمنع أي إدخال طبيعي.
class _CashAmountFormatter extends TextInputFormatter {
  const _CashAmountFormatter();

  static final RegExp _valid = RegExp(r'^\d{0,9}(\.\d{0,2})?$');

  /// ينظّف أي نص قادم (كتابة، لصق، أو تعديل) إلى صيغة مبلغ صحيحة:
  /// أرقام فقط، ونقطة عشرية واحدة، وخانتان عشريتان كحد أقصى.
  ///
  /// يتعامل مع الواقع كما هو: نسخ «1,250.75» أو «١٬٢٥٠٫٧٥» أو «$120»
  /// أو نصاً فيه مسافات/رموز عملة — كلها تُنظَّف إلى مبلغ صالح.
  static String sanitize(String raw) {
    if (raw.isEmpty) return '';
    // ١) توحيد الأرقام العربية-الهندية والفارسية إلى لاتينية.
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    final sb = StringBuffer();
    for (final rune in raw.runes) {
      final ch = String.fromCharCode(rune);
      final ai = arabicDigits.indexOf(ch);
      final pi = persianDigits.indexOf(ch);
      if (ai >= 0) {
        sb.write(ai);
      } else if (pi >= 0) {
        sb.write(pi);
      } else {
        sb.write(ch);
      }
    }
    // ٢) توحيد الفواصل. الفاصل العربي «٬» فاصل آلاف دائماً (يُحذف)،
    //    والفاصل العربي «٫» فاصل عشري دائماً (يصبح نقطة). أما الفاصلة
    //    اللاتينية/العربية المعتادة فتُحسم بالسياق أدناه.
    final normalized =
        sb.toString().replaceAll('٬', '').replaceAll('٫', '.');
    final hasDot = normalized.contains('.');
    // نمط الأعداد بفواصل آلاف: 1,250 أو 1,250,000 — الفواصل زخرفية.
    final groupedThousands =
        RegExp(r'^\s*\d{1,3}([,،]\d{3})+\s*$').hasMatch(normalized);
    var text = (hasDot || groupedThousands)
        ? normalized.replaceAll(RegExp(r'[,،]'), '')
        : normalized.replaceAll(RegExp(r'[,،]'), '.');
    // ٣) حذف كل ما ليس رقماً أو نقطة (رموز العملة، الفراغات، الفواصل الألفية).
    text = text.replaceAll(RegExp(r'[^\d.]'), '');
    if (text.isEmpty) return '';
    // ٤) إبقاء نقطة عشرية واحدة: أول نقطة تفصل، وما بعدها يُلحق ككسور.
    final firstDot = text.indexOf('.');
    if (firstDot >= 0) {
      final intPart = text.substring(0, firstDot);
      final frac = text.substring(firstDot + 1).replaceAll('.', '');
      text = frac.isEmpty ? intPart : '$intPart.$frac';
    }
    if (text.isEmpty) return '';
    if (text.startsWith('.')) text = '0$text';
    // ٥) خانتان عشريتان كحد أقصى.
    final dot = text.indexOf('.');
    if (dot >= 0 && text.length - dot - 1 > 2) {
      text = text.substring(0, dot + 3);
    }
    // ملاحظة: لا نقصّ الخانات الصحيحة هنا — قصّ المبلغ يغيّر قيمته بصمت.
    // القيمة الأطول من المسموح يرفضها المقيّد ويُبقي القيمة السابقة.
    return text;
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = sanitize(newValue.text);
    if (text.isEmpty) {
      return newValue.copyWith(text: '');
    }
    if (!_valid.hasMatch(text)) {
      // الإدخال غير صالح بعد التنظيف: نُبقي آخر قيمة مقبولة بدل إسقاط المؤشر.
      return oldValue;
    }
    if (text == newValue.text &&
        newValue.selection.end == text.length) {
      return newValue;
    }
    return newValue.copyWith(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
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
              decoration: BoxDecoration(
                color: AppColors.secondaryContainerFor(context),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.add_shopping_cart,
                  color: AppColors.primaryTextFor(context), size: 20),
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
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13),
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
          color: AppColors.secondaryContainerFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        ),
        child: Icon(icon, color: AppColors.primaryTextFor(context), size: 28),
      ),
    );
  }
}

/// نافذة إدخال الكمية عند مسح باركود وحدة فرعية (علبة/كرتونة…).
///
/// تعرض الوحدة المطابقة ومعامل التحويل والكمية المكافئة بالوحدة الأساسية
/// حتى يتحقق الكاشير من الخصم الصحيح من المخزون.
class _UnitQuantityDialog extends StatefulWidget {
  const _UnitQuantityDialog({
    required this.productName,
    required this.unitName,
    required this.factor,
    required this.price,
    this.unitId,
  });

  final String productName;
  final String unitName;
  final Decimal factor;
  final String price;
  final int? unitId;

  @override
  State<_UnitQuantityDialog> createState() => _UnitQuantityDialogState();
}

class _UnitQuantityDialogState extends State<_UnitQuantityDialog> {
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
    final baseQty = qty * widget.factor;
    final unitLabel = widget.unitName.isEmpty ? 'وحدة' : widget.unitName;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.secondaryContainerFor(context),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.qr_code_scanner,
                  color: AppColors.primaryTextFor(context), size: 20),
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
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.secondaryContainerFor(context),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'الوحدة: $unitLabel  •  معامل التحويل: ${formatMoney(widget.factor)}',
                style: TextStyle(
                    color: AppColors.primaryTextFor(context),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${formatMoney(price)} لكل $unitLabel',
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13),
            ),
            const SizedBox(height: 16),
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
                        fontSize: 28, fontWeight: FontWeight.w900),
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
            const SizedBox(height: 12),
            Text(
              'ما يُخصم من المخزون: ${formatMoney(baseQty)} (وحدة أساسية)',
              style: TextStyle(
                  color: AppColors.textMutedFor(context),
                  fontSize: 12,
                  height: 1.5),
              textAlign: TextAlign.center,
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
            onPressed: () => Navigator.pop(context, <String, dynamic>{
              'quantity': qty.toString(),
              'unit_id': widget.unitId,
              'unit_name': unitLabel,
            }),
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
        width: 48,
        height: 48,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: AppColors.secondaryContainerFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        ),
        child: Icon(icon, color: AppColors.primaryTextFor(context), size: 26),
      ),
    );
  }
}

/// حالة فارغة للسلة عند عدم وجود أصناف.
class _EmptyCart extends StatelessWidget {
  const _EmptyCart();

  @override
  Widget build(BuildContext context) {
    // ألوان من السمة حتى تبقى مقروءة في الوضعين الفاتح والداكن.
    final primaryText = Theme.of(context).colorScheme.onSurface;
    final muted = AppColors.textMutedFor(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.shopping_cart_outlined, size: 56, color: muted),
          const SizedBox(height: 12),
          Text('السلة فارغة',
              style: TextStyle(
                  color: primaryText,
                  fontSize: 15,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('اختر منتجاً من القائمة لإضافته',
              style: TextStyle(color: muted, fontSize: 12)),
        ],
      ),
    );
  }
}
