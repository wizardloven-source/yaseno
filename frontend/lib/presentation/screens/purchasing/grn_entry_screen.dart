import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';

/// M3.3 — GRN entry (استلام البضاعة).
/// Pick a posted / partially-received PO, enter received quantities per line,
/// POST `/api/grns` (validates over-receipt server-side, writes grn_items +
/// stock movements + accrual JE), then show recent GRN lines from `/api/grns`.
///
/// يمكن فتح الشاشة مباشرة على أمر شراء محدّد عبر `orderId`
/// (من زر «بدء استلام» في شاشة أمر الشراء).
class GrnEntryScreen extends StatefulWidget {
  /// معرّف أمر الشراء المطلوب استلامه مسبقاً (اختياري).
  final String? orderId;

  const GrnEntryScreen({super.key, this.orderId});

  @override
  State<GrnEntryScreen> createState() => _GrnEntryScreenState();
}

class _GrnEntryScreenState extends State<GrnEntryScreen> {
  final ApiService _api = ApiService();

  List<Map<String, dynamic>> _purchaseOrders = [];
  List<Map<String, dynamic>> _recentGrns = [];
  Map<String, dynamic>? _selectedPo;
  List<Map<String, dynamic>> _poLines = [];

  /// المفاتيح بمعرّف البند (`line_id`) لا بكود المنتج، لأن الكود قد يتكرر
  /// في أكثر من بند فيتلاصق حقلان على المتحكّم نفسه.
  final Map<String, TextEditingController> _qtyControllers = {};

  /// مفاتيح التركيز لبنود الاستلام — تتيح الانتقال بـ Tab بين الحقول.
  final Map<String, FocusNode> _qtyFocusNodes = {};

  bool _isLoading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _disposeQtyControllers();
    super.dispose();
  }

  void _disposeQtyControllers() {
    for (final c in _qtyControllers.values) {
      c.dispose();
    }
    _qtyControllers.clear();
    for (final f in _qtyFocusNodes.values) {
      f.dispose();
    }
    _qtyFocusNodes.clear();
  }

  String _lineKey(Map<String, dynamic> ln, int index) {
    final id = (ln['line_id'] ?? '').toString();
    return id.isNotEmpty ? id : 'idx-$index';
  }

  /// يتحقّق من نجاح الاستجابة ويعرض رسالة الخادم الحقيقية عند الفشل.
  bool _isOk(Map<String, dynamic> resp) => resp['success'] == true;

  String _messageOf(Map<String, dynamic> resp, String fallback) {
    final msg = (resp['message'] ?? '').toString().trim();
    if (msg.isNotEmpty) return msg;
    final errors = resp['errors'];
    if (errors is List && errors.isNotEmpty) {
      return errors.map((e) => '$e').join(' · ');
    }
    return fallback;
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      // المسودات لا تُستلم، والمؤكّد نهائياً لا يحتاج استلاماً.
      final posResp = await _api.get('purchase-orders',
          queryParameters: {'status': 'posted', 'limit': 200});
      if (!_isOk(posResp)) {
        if (!mounted) return;
        setState(() {
          _error = _messageOf(posResp, 'تعذّر تحميل أوامر الشراء');
          _isLoading = false;
        });
        return;
      }
      final posData = posResp['items'] ?? posResp['data']?['items'] ?? [];

      final partialResp = await _api.get('purchase-orders',
          queryParameters: {'status': 'partially_received', 'limit': 200});
      final partialData = partialResp['items'] ??
          partialResp['data']?['items'] ??
          const <dynamic>[];

      final grnResp = await _api.get('grns', queryParameters: {'limit': 30});
      final grnData = _isOk(grnResp)
          ? (grnResp['items'] ?? grnResp['data']?['items'] ?? const [])
          : const [];

      final combined = <Map<String, dynamic>>[
        ...(posData as List).cast<Map<String, dynamic>>(),
        ...(partialData as List).cast<Map<String, dynamic>>(),
      ];

      if (!mounted) return;
      setState(() {
        _purchaseOrders = combined;
        _recentGrns = (grnData as List).cast<Map<String, dynamic>>();
        _isLoading = false;
      });

      // فتح مباشر على أمر شراء محدد قادم من شاشة أمر الشراء.
      final targetId = widget.orderId;
      if (targetId != null && targetId.isNotEmpty) {
        final match = combined.where(
            (po) => (po['id'] ?? '').toString() == targetId);
        if (match.isNotEmpty) {
          await _selectPo(match.first);
        } else {
          await _selectPoById(targetId);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _selectPoById(String id) async {
    setState(() => _selectedPo = {'id': id, 'number': ''});
    await _loadLinesFor(id);
  }

  Future<void> _selectPo(Map<String, dynamic> po) async {
    final id = po['id'];
    if (id == null) return;
    setState(() {
      _selectedPo = po;
      _poLines = [];
    });
    await _loadLinesFor('$id');
  }

  Future<void> _loadLinesFor(String id) async {
    try {
      final resp = await _api.get('purchase-orders/$id');
      if (!_isOk(resp)) {
        if (!mounted) return;
        AppToast.error(context, _messageOf(resp, 'تعذّر تحميل بنود أمر الشراء'));
        return;
      }
      final data = resp['data'] is Map ? resp['data'] as Map : resp;
      final lines = (data['lines'] as List?)?.cast<Map<String, dynamic>>() ?? [];

      _disposeQtyControllers();

      for (var i = 0; i < lines.length; i++) {
        final key = _lineKey(lines[i], i);
        final ordered = _num(lines[i]['quantity']);
        final received = _num(lines[i]['received_quantity']);
        final remaining = ordered - received;
        _qtyControllers[key] = TextEditingController(
            text: remaining > 0 ? _plainNum(remaining) : '0');
        _qtyFocusNodes[key] = FocusNode();
      }

      if (!mounted) return;
      setState(() {
        _poLines = lines;
        // تحديث الترويسة بالبيانات الكاملة (رقم الأمر/المورد/العملة).
        final current = _selectedPo;
        if (current != null) {
          _selectedPo = {
            ...current,
            'id': data['id'] ?? current['id'],
            'number': data['number'] ?? current['number'],
            'supplier_name': data['supplier_name'] ?? current['supplier_name'],
            'currency': data['currency'] ?? current['currency'],
            'total': data['total'] ?? current['total'],
            'status': data['status'] ?? current['status'],
          };
        }
      });
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  Future<void> _submit() async {
    final poNumber = _selectedPo?['number'];
    if (poNumber == null || '$poNumber'.isEmpty) {
      AppToast.info(context, 'اختر أمر شراء أولاً');
      return;
    }
    final lines = <Map<String, dynamic>>[];
    for (var i = 0; i < _poLines.length; i++) {
      final key = _lineKey(_poLines[i], i);
      final qty = parseMoneyOrZero(_qtyControllers[key]?.text ?? '');
      if (qty > Decimal.zero) {
        lines.add({
          'product_code': '${_poLines[i]['product_code']}',
          'qty': qty.toDouble(),
        });
      }
    }
    if (lines.isEmpty) {
      AppToast.info(context, 'أدخل كمية استلام موجبة لبند واحد على الأقل');
      return;
    }
    setState(() => _submitting = true);
    try {
      final resp = await _api.post('grns', data: {
        'po_number': poNumber,
        'lines': lines,
      });
      if (!mounted) return;
      if (!_isOk(resp)) {
        AppToast.error(context, _messageOf(resp, 'تعذّر تسجيل الاستلام'));
        return;
      }
      final data = resp['data'] is Map ? resp['data'] as Map : resp;
      AppToast.success(
        context,
        'تم الاستلام: ${data['grn_number'] ?? ''} '
        '(${data['movement_count'] ?? lines.length} حركة)',
      );
      _disposeQtyControllers();
      setState(() {
        _selectedPo = null;
        _poLines = [];
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  String _plainNum(double v) {
    if (v == v.roundToDouble()) return v.toStringAsFixed(0);
    var s = v.toString();
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      s = s.replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('إشعار استلام البضاعة (GRN)'),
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
      floatingActionButton: _selectedPo == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.check),
              label: const Text('تسجيل الاستلام'),
            ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline,
                  size: 40, color: AppColors.dangerFor(context)),
              const SizedBox(height: AppDimens.s3),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMediumFor(context)
                    .copyWith(color: AppColors.dangerFor(context)),
              ),
              const SizedBox(height: AppDimens.s3),
              FilledButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(AppDimens.s3),
        children: [
          Text('اختر أمر شراء مُعتمداً أو مستلماً جزئياً',
              style: AppTextStyles.bodySmallFor(context)
                  .copyWith(color: AppColors.textMutedFor(context))),
          const SizedBox(height: AppDimens.s2),
          if (_purchaseOrders.isEmpty)
            const EmptyState(
                icon: Icons.receipt_long,
                title: 'لا توجد أوامر شراء قابلة للاستلام',
                message: 'أنشئ أمر شراء واعتمده أولاً'),
          ..._purchaseOrders.map(_poChip),
          if (_selectedPo != null) ...[
            const SizedBox(height: AppDimens.s4),
            _buildReceiptCard(),
            const SizedBox(height: AppDimens.s7),
          ],
          const Divider(height: AppDimens.s6),
          Text('آخر إشعارات الاستلام',
              style: AppTextStyles.titleMediumFor(context)
                  .copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: AppDimens.s2),
          if (_recentGrns.isEmpty)
            const EmptyState(
                icon: Icons.inventory_2,
                title: 'لا توجد إشعارات استلام',
                message: 'ستظهر هنا بعد تسجيل أول GRN'),
          ..._recentGrns.map(_grnRow),
        ],
      ),
    );
  }

  Widget _poChip(Map<String, dynamic> po) {
    final selected = _selectedPo?['id'] == po['id'];
    final status = (po['status'] ?? '').toString();
    return Card(
      margin: const EdgeInsets.symmetric(vertical: AppDimens.s1),
      color: selected ? AppColors.primaryContainer : null,
      child: ListTile(
        dense: true,
        leading: Icon(
          Icons.receipt_long_outlined,
          color: selected
              ? AppColors.primaryTextFor(context)
              : AppColors.textMutedFor(context),
        ),
        title: Text('${po['number'] ?? '—'}',
            style: AppTextStyles.bodyMediumFor(context)
                .copyWith(fontWeight: FontWeight.w600)),
        subtitle: Text(
          '${po['supplier_name'] ?? ''} · '
          '${formatMoney(parseMoneyOrZero(po['total']))} ${po['currency'] ?? ''}',
          style: AppTextStyles.bodySmallFor(context)
              .copyWith(color: AppColors.textMutedFor(context)),
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (status == 'partially_received')
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.warningContainerFor(context),
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                ),
                child: Text('مستلم جزئياً',
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                        fontSize: 11,
                        color: AppColors.warningFor(context),
                        fontWeight: FontWeight.w700)),
              ),
            const SizedBox(width: AppDimens.s1),
            Icon(Icons.chevron_left,
                color: AppColors.textMutedFor(context), size: 18),
          ],
        ),
        onTap: () => _selectPo(po),
      ),
    );
  }

  Widget _buildReceiptCard() {
    final po = _selectedPo!;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.inventory_2_outlined,
                    size: 20, color: AppColors.successFor(context)),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    'استلام — ${po['number'] ?? ''} '
                    '(${po['supplier_name'] ?? ''})',
                    style: AppTextStyles.titleMediumFor(context)
                        .copyWith(fontWeight: FontWeight.w700),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.s3),
            if (_poLines.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppDimens.s4),
                child: Center(
                  child: Text('لا توجد بنود في هذا الأمر',
                      style: AppTextStyles.bodySmallFor(context).copyWith(
                          color: AppColors.textMutedFor(context))),
                ),
              )
            else ...[
              _buildLineHeader(),
              const Divider(height: AppDimens.s3),
              ..._poLines.asMap().entries.map((e) => _lineRow(e.key, e.value)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLineHeader() {
    final style = AppTextStyles.tableHeaderFor(context)
        .copyWith(fontSize: 12, fontWeight: FontWeight.w700);
    return Row(
      children: [
        Expanded(flex: 4, child: Text('المنتج', style: style)),
        Expanded(
            flex: 2,
            child: Text('مطلوب', style: style, textAlign: TextAlign.center)),
        Expanded(
            flex: 2,
            child: Text('مستلم', style: style, textAlign: TextAlign.center)),
        Expanded(
            flex: 2,
            child: Text('متبقٍ', style: style, textAlign: TextAlign.center)),
        Expanded(
            flex: 3,
            child: Text('كمية الاستلام',
                style: style, textAlign: TextAlign.center)),
      ],
    );
  }

  Widget _lineRow(int index, Map<String, dynamic> ln) {
    final key = _lineKey(ln, index);
    final ordered = _num(ln['quantity']);
    final received = _num(ln['received_quantity']);
    final remaining = ordered - received;
    final ctrl = _qtyControllers[key];
    final isEven = index.isEven;

    return Container(
      color: isEven ? null : AppColors.tableRowAltFor(context),
      padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${ln['product_name'] ?? ln['product_code'] ?? ''}',
                  style: AppTextStyles.bodyMediumFor(context)
                      .copyWith(fontWeight: FontWeight.w600, fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${ln['product_code'] ?? ''}',
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 11, color: AppColors.textMutedFor(context)),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _plainNum(ordered),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: AppTextStyles.moneyCellFor(context).copyWith(fontSize: 13),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _plainNum(received),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: AppTextStyles.moneyCellFor(context).copyWith(
                  fontSize: 13, color: AppColors.successFor(context)),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _plainNum(remaining < 0 ? 0 : remaining),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: AppTextStyles.moneyCellFor(context).copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: remaining > 0
                      ? AppColors.warningFor(context)
                      : AppColors.textMutedFor(context)),
            ),
          ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: AppDimens.s1),
              child: SizedBox(
                height: AppDimens.inputHeight,
                child: TextField(
                  controller: ctrl,
                  focusNode: _qtyFocusNodes[key],
                  enabled: !_submitting,
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  textInputAction: index == _poLines.length - 1
                      ? TextInputAction.done
                      : TextInputAction.next,
                  onSubmitted: (_) {
                    if (index == _poLines.length - 1) {
                      _submit();
                    } else {
                      _qtyFocusNodes[_lineKey(_poLines[index + 1], index + 1)]
                          ?.requestFocus();
                    }
                  },
                  style: AppTextStyles.moneyCellFor(context),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: remaining > 0 ? _plainNum(remaining) : '0',
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppDimens.s2, vertical: AppDimens.s2),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _grnRow(Map<String, dynamic> g) {
    return ListTile(
      dense: true,
      leading: Icon(Icons.arrow_downward,
          size: 18, color: AppColors.successFor(context)),
      title: Text(
        '${g['product_code']} × ${_plainNum(_num(g['received_quantity']))}',
        style: AppTextStyles.bodyMediumFor(context).copyWith(fontSize: 13),
      ),
      subtitle: Text(
        '${g['grn_number']} · ${g['purchase_order_number'] ?? ''}',
        style: AppTextStyles.bodySmallFor(context)
            .copyWith(fontSize: 12, color: AppColors.textMutedFor(context)),
      ),
      trailing: Text(
        formatMoney(parseMoneyOrZero(g['extended_cost'])),
        textDirection: TextDirection.ltr,
        style: AppTextStyles.moneyCellFor(context).copyWith(fontSize: 12),
      ),
    );
  }
}
