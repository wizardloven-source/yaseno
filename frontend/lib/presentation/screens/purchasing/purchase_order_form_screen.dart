import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:decimal/decimal.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../../../services/api_service.dart';
import '../../../services/pdf_purchase_order_service.dart';
import '../../../utils/money_utils.dart';
import '../../../utils/currency_helper.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/status_chip.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/error_logger.dart';

/// شاشة أمر الشراء — إنشاء / تعديل / عرض.
///
/// البنية: ترويسة (المورد، التاريخ، العملة، المرجع، التسليم المتوقع، شروط الدفع)
/// ثم جدول البنود، ثم ملخّص الإجماليات بعملة واحدة، ثم شريط الأزرار.
class PurchaseOrderFormScreen extends StatefulWidget {
  final String? orderId;
  final bool readOnly;

  const PurchaseOrderFormScreen({super.key, this.orderId, this.readOnly = false});

  @override
  State<PurchaseOrderFormScreen> createState() => _PurchaseOrderFormScreenState();
}

class _PurchaseOrderFormScreenState extends State<PurchaseOrderFormScreen> {
  final ApiService _api = ApiService();
  final _formKey = GlobalKey<FormState>();

  final _supplierNameController = TextEditingController();
  final _referenceController = TextEditingController();
  final _notesController = TextEditingController();

  List<_OrderLine> _lines = [];
  bool _isLoading = false;
  bool _isSaving = false;
  bool _busy = false;
  bool _dirty = false;
  bool _invalidInput = false;
  String? _error;

  String _currency = 'USD';
  String _paymentTerms = 'net_30';
  String _status = 'draft';
  String? _supplierId;
  String? _number;
  DateTime _date = DateTime.now();
  DateTime? _expectedDate;
  double _receivedPercentage = 0;

  bool get _isEdit => widget.orderId != null;
  bool get _isDraft => _status == 'draft';
  bool get _editable => !widget.readOnly && (!_isEdit || _isDraft);
  bool get _canReceive => _status == 'posted' || _status == 'partially_received';

  /// صلاحية الاستلام — يطابق الخادم (`purchasing.receive_order`).
  bool get _canReceiveFromAuth {
    final auth = context.watch<AuthProvider>();
    return auth.isSuperAdmin || auth.hasPermission('purchasing.receive_order');
  }

  int get _currencyScale => currencyDecimals(_currency);

  @override
  void initState() {
    super.initState();
    for (final c in _allControllers()) {
      c.addListener(_markDirty);
    }
    if (_isEdit) {
      _loadOrder();
    } else {
      _loadDefaults();
    }
  }

  List<TextEditingController> _allControllers() => [
        _supplierNameController,
        _referenceController,
        _notesController,
        for (final l in _lines) ...l.controllers,
      ];

  /// يُعطّل تتبّع «تغييرات غير محفوظة» أثناء التعبئة البرمجية للحقول.
  bool _suppressDirty = false;

  void _markDirty() {
    if (_suppressDirty || _dirty) return;
    _dirty = true;
    if (mounted) setState(() {});
  }

  // ─────────────────────────────────────────────────────────────────────
  // التحميل
  // ─────────────────────────────────────────────────────────────────────

  Future<void> _loadDefaults() async {
    try {
      await CurrencyHelper.load();
      final base = await ApiService.getBaseCurrencyCode();
      if (mounted) {
        setState(() {
          _currency = base.isNotEmpty ? base : 'USD';
          _dirty = false;
        });
      }
    } catch (_) {}
  }

  String _messageOf(Map<String, dynamic> res, String fallback) {
    final message = (res['message'] ?? '').toString().trim();
    if (message.isNotEmpty) return message;
    final errors = res['errors'];
    if (errors is List && errors.isNotEmpty) {
      final joined = errors
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .join(' · ');
      if (joined.isNotEmpty) return joined;
    }
    return fallback;
  }

  Future<void> _loadOrder() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.getPurchaseOrder(widget.orderId!);
      final data = response['data'] ?? response;
      if (response['success'] == false || data is! Map) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _error = _messageOf(response, 'تعذّر تحميل أمر الشراء');
        });
        return;
      }
      await CurrencyHelper.load();

      final loadedLines = (data['lines'] as List? ?? [])
          .map((l) => _OrderLine(
                lineId: (l['line_id'] ?? '').toString(),
                productCode: (l['product_code'] ?? '').toString(),
                productName: (l['product_name'] ?? '').toString(),
                quantity: parseMoney(l['quantity']) ?? Decimal.one,
                unitPrice: parseMoney(l['unit_price']) ?? Decimal.zero,
                notes: (l['notes'] ?? '').toString(),
                receivedQuantity: parseMoney(l['received_quantity']) ?? Decimal.zero,
              ))
          .toList();

      if (!mounted) {
        for (final l in loadedLines) {
          l.dispose();
        }
        return;
      }

      for (final l in _lines) {
        l.dispose();
      }

      // التعبئة البرمجية للحقول تُطلق مستمعي `_markDirty`؛ نُعطّلهم
      // مؤقتاً حتى لا تُعلَّم الشاشة كـ«تغييرات غير محفوظة» عند التحميل.
      _suppressDirty = true;
      setState(() {
        _number = (data['number'] ?? '').toString();
        _supplierId = (data['supplier_id'] ?? '').toString().isEmpty
            ? null
            : data['supplier_id'].toString();
        _supplierNameController.text = (data['supplier_name'] ?? '').toString();
        _referenceController.text = (data['reference'] ?? '').toString();
        _notesController.text = (data['notes'] ?? '').toString();
        _currency = (data['currency'] ?? 'USD').toString();
        _paymentTerms = (data['payment_terms'] ?? 'net_30').toString();
        _status = (data['status'] ?? 'draft').toString();
        _receivedPercentage =
            (parseMoney(data['received_percentage']) ?? Decimal.zero).toDouble();
        _date = _parseDate(data['date']) ?? DateTime.now();
        _expectedDate = _parseDate(data['expected_delivery_date']);
        _lines = loadedLines;
        _isLoading = false;
        _dirty = false;
        _error = null;
      });
      _suppressDirty = false;
      // البنود المحمّلة تأتي بمتحكّمات جديدة — تربطها بتتبّع التغييرات.
      for (final l in _lines) {
        l.attachDirtyListener(_markDirty);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = ErrorUtils.sanitize(e);
        });
      }
    }
  }

  DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  String _dateOnly(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ─────────────────────────────────────────────────────────────────────
  // الحسابات
  // ─────────────────────────────────────────────────────────────────────

  Decimal _lineQty(_OrderLine l) => parseMoneyOrZero(l._qtyController.text);
  Decimal _linePrice(_OrderLine l) => parseMoneyOrZero(l._priceController.text);
  Decimal _lineTotal(_OrderLine l) => _lineQty(l) * _linePrice(l);

  Decimal get _totalQuantity =>
      _lines.fold(Decimal.zero, (sum, l) => sum + _lineQty(l));

  Decimal get _totalAmount =>
      _lines.fold(Decimal.zero, (sum, l) => sum + _lineTotal(l));

  /// المبلغ الإجمالي لا يُجمع إلا بعملة واحدة — عملة الأمر نفسها.
  String get _currencyLabel {
    for (final c in CurrencyHelper.dropdownItems) {
      if (c.code == _currency) {
        return c.symbol.isNotEmpty ? '${c.code} — ${c.symbol}' : c.code;
      }
    }
    return _currency;
  }

  String _formatAmount(Decimal v) => formatMoneyCurrency(v, currency: _currency);

  String _numText(Decimal d) {
    var s = d.toString();
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      s = s.replaceFirst(RegExp(r'\.$'), '');
    }
    return s.isEmpty ? '0' : s;
  }

  // ─────────────────────────────────────────────────────────────────────
  // البنود
  // ─────────────────────────────────────────────────────────────────────

  void _addLine() {
    if (!_editable) return;
    setState(() {
      _lines.add(_OrderLine(
        productCode: '',
        productName: '',
        quantity: Decimal.one,
        unitPrice: Decimal.zero,
      )..attachDirtyListener(_markDirty));
      _dirty = true;
    });
  }

  void _addLineAndFocus() {
    if (!_editable) return;
    _addLine();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _lines.isEmpty) return;
      _lines.last.focusAt(0).requestFocus();
    });
  }

  void _removeLine(int index) {
    if (!_editable) return;
    setState(() {
      _lines.removeAt(index).dispose();
      _dirty = true;
    });
  }

  // ─────────────────────────────────────────────────────────────────────
  // الحفظ
  // ─────────────────────────────────────────────────────────────────────

  Map<String, dynamic> _buildPayload() {
    return {
      'supplier_id': _supplierId ?? '',
      'supplier_name': _supplierNameController.text.trim(),
      'currency': _currency,
      'reference': _referenceController.text.trim(),
      'order_date': _dateOnly(_date),
      'expected_delivery_date':
          _expectedDate == null ? null : _dateOnly(_expectedDate!),
      'payment_terms': _paymentTerms,
      'notes': _notesController.text.trim().isEmpty
          ? null
          : _notesController.text.trim(),
      'lines': _lines
          .map((l) => {
                'product_code': l._codeController.text.trim(),
                'product_name': l._nameController.text.trim(),
                'quantity': _numText(_lineQty(l)),
                'unit_price': _numText(_linePrice(l)),
                if (l._notesController.text.trim().isNotEmpty)
                  'notes': l._notesController.text.trim(),
              })
          .toList(),
    };
  }

  String? _validateLines() {
    if (_lines.isEmpty) return 'أضف سطراً واحداً على الأقل';
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      final name = l._nameController.text.trim();
      final code = l._codeController.text.trim();
      if (name.isEmpty && code.isEmpty) return 'البند ${i + 1}: أدخل اسم المنتج';
      if (_lineQty(l) <= Decimal.zero) {
        return 'البند ${i + 1}: الكمية يجب أن تكون أكبر من صفر';
      }
      if (_linePrice(l) < Decimal.zero) return 'البند ${i + 1}: السعر لا يكون سالباً';
    }
    return null;
  }

  Future<void> _save() async {
    if (!_editable || _isSaving) return;
    if (!(_formKey.currentState?.validate() ?? true)) return;
    final problem = _validateLines();
    if (problem != null) {
      AppToast.warning(context, problem);
      return;
    }

    setState(() => _isSaving = true);
    try {
      final res = _isEdit
          ? await _api.updatePurchaseOrder(widget.orderId!, _buildPayload())
          : await _api.createPurchaseOrder(_buildPayload());
      if (!mounted) return;
      if (res['success'] == false) {
        AppToast.error(context, _messageOf(res, 'تعذّر حفظ أمر الشراء'));
        return;
      }
      _dirty = false;
      AppToast.success(
          context, _isEdit ? 'تم تحديث أمر الشراء' : 'تم إنشاء أمر الشراء');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _post() async {
    if (!_isEdit || _busy) return;
    final confirmed = await _confirm(
      title: 'اعتماد أمر الشراء',
      message: 'سيُنشأ قيد محاسبي وحركات مخزون بناءً على هذا الأمر. '
          'لا يمكن التراجع بعد الاعتماد إلا بالمرتجع.',
      confirmLabel: 'اعتماد',
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      final res = await _api.postPurchaseOrder(widget.orderId!);
      if (!mounted) return;
      if (res['success'] == true) {
        _dirty = false;
        AppToast.success(context, 'تم اعتماد أمر الشراء');
        Navigator.pop(context, true);
      } else {
        AppToast.error(context, _messageOf(res, 'تعذّر اعتماد أمر الشراء'));
      }
    } catch (e) {
      if (mounted) AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelOrder() async {
    if (!_isEdit || _busy) return;
    final confirmed = await _confirm(
      title: 'إلغاء أمر الشراء',
      message: 'سيُعلَّم أمر الشراء كملغي ولن يبقى قابلاً للتعديل.',
      confirmLabel: 'إلغاء الأمر',
      danger: true,
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      final res = await _api.cancelPurchaseOrder(widget.orderId!);
      if (!mounted) return;
      if (res['success'] == true) {
        _dirty = false;
        AppToast.success(context, 'تم إلغاء أمر الشراء');
        Navigator.pop(context, true);
      } else {
        AppToast.error(context, _messageOf(res, 'تعذّر إلغاء أمر الشراء'));
      }
    } catch (e) {
      if (mounted) AppToast.error(context, ErrorUtils.sanitize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
    bool danger = false,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع'),
          ),
          AppButton(
            label: confirmLabel,
            variant: danger ? AppButtonVariant.danger : AppButtonVariant.success,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
  }

  /// تأكيد تغيير العملة عندما تكون هناك أسعار مُدخلة بالفعل.
  Future<void> _onCurrencyChanged(String value) async {
    if (value == _currency) return;
    final hasPrices = _lines.any((l) => _linePrice(l) != Decimal.zero);
    if (hasPrices) {
      final ok = await _confirm(
        title: 'تغيير عملة الأمر',
        message: 'الأسعار المُدخلة ستُفسَّر بالعملة الجديدة ($value) '
            'ولن تُحوَّل تلقائياً. هل تريد المتابعة؟',
        confirmLabel: 'تغيير العملة',
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _currency = value;
      _dirty = true;
    });
  }

  // ─────────────────────────────────────────────────────────────────────
  // اختيار المورد
  // ─────────────────────────────────────────────────────────────────────

  Future<void> _pickSupplier() async {
    if (!_editable) return;
    final picked = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _SupplierPickerDialog(api: _api),
    );
    if (picked != null && mounted) {
      final id = (picked['id'] ?? '').toString();
      setState(() {
        _supplierId = id.isEmpty ? null : id;
        _supplierNameController.text = (picked['name'] ?? '').toString();
        _dirty = true;
      });
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // الطباعة والاستلام
  // ─────────────────────────────────────────────────────────────────────

  Future<void> _printOrder() async {
    if (!_isEdit) {
      AppToast.info(context, 'احفظ أمر الشراء أولاً لطباعته');
      return;
    }
    final lines = _lines
        .map((l) => <String, dynamic>{
              'product_code': l._codeController.text.trim(),
              'product_name': l._nameController.text.trim(),
              'quantity': _numText(_lineQty(l)),
              'unit_price': _numText(_linePrice(l)),
              'total': _numText(_lineTotal(l)),
              'received_quantity': _numText(l.receivedQuantity),
            })
        .toList();

    String? companyName;
    String? companyAddress;
    String? companyPhone;
    String? companyTaxNumber;
    String? companyLogo;
    Map<String, dynamic> settingsForPrint = const <String, dynamic>{};
    try {
      final settings = await _api.getSettings();
      settingsForPrint = settings;
      // الحقول مسطّحة في الجذر وأيضاً داخل `data`؛ ندمج الاثنين.
      final data = settings['data'];
      final flat = <String, dynamic>{
        if (data is Map) ...Map<String, dynamic>.from(data),
        ...settings,
      };
      String pick(List<String> keys) {
        for (final k in keys) {
          final v = '${flat[k] ?? ''}'.trim();
          if (v.isNotEmpty) return v;
        }
        return '';
      }

      companyName = pick(['company_name', 'name']);
      companyAddress = pick(['company_address', 'address']);
      companyPhone = pick(['company_phone', 'phone']);
      companyTaxNumber = pick(['company_tax_number', 'tax_number']);
      companyLogo = pick(['company_logo']);
    } catch (_) {}

    try {
      await PurchaseOrderPdf.exportOrder(
        order: {
          'number': _number ?? '',
          'date': _dateOnly(_date),
          'supplier_name': _supplierNameController.text.trim(),
          'currency': _currency,
          'reference': _referenceController.text.trim(),
          'expected_delivery_date':
              _expectedDate == null ? null : _dateOnly(_expectedDate!),
        },
        lines: lines,
        companyName: companyName,
        companyAddress: companyAddress,
        companyPhone: companyPhone,
        companyTaxNumber: companyTaxNumber,
        companyLogo: companyLogo,
        settings: settingsForPrint,
      );
    } catch (e, s) {
      ErrorLogger.log('po_print', e, s);
      if (mounted) {
        AppToast.error(context, 'تعذّرت طباعة أمر الشراء: ${ErrorUtils.sanitize(e)}');
      }
    }
  }

  void _openGrn() {
    if (!_isEdit) return;
    context.push('/purchase/grn?orderId=${widget.orderId}');
  }

  bool get _canEditFromAuth {
    final auth = context.watch<AuthProvider>();
    return auth.isSuperAdmin ||
        auth.hasPermission('purchasing.create_order') ||
        auth.hasPermission('modify_draft');
  }

  // ─────────────────────────────────────────────────────────────────────
  // الواجهة
  // ─────────────────────────────────────────────────────────────────────

  @override
  void dispose() {
    _supplierNameController.dispose();
    _referenceController.dispose();
    _notesController.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  String get _title {
    if (widget.readOnly) return 'تفاصيل أمر الشراء';
    if (_isEdit) return 'تعديل أمر الشراء';
    return 'أمر شراء جديد';
  }

  String _paymentTermsLabel(String value) {
    switch (value) {
      case 'cash':
        return 'دفع فوري';
      case 'net_15':
        return 'صافي ١٥ يوماً';
      case 'net_30':
        return 'صافي ٣٠ يوماً';
      case 'net_45':
        return 'صافي ٤٥ يوماً';
      case 'net_60':
        return 'صافي ٦٠ يوماً';
      default:
        return 'صافي ٣٠ يوماً';
    }
  }

  Future<void> _confirmDiscard() async {
    final ok = await _confirm(
      title: 'تغييرات غير محفوظة',
      message: 'لديك تعديلات لم تُحفظ على أمر الشراء. هل تريد الخروج دون حفظ؟',
      confirmLabel: 'خروج دون حفظ',
      danger: true,
    );
    if (ok == true && mounted) {
      _dirty = false;
      if (context.canPop()) context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editable || !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _confirmDiscard();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
            if (_editable) _save();
          },
          const SingleActivator(LogicalKeyboardKey.keyA,
              control: true, shift: true): () {
            if (_editable) _addLineAndFocus();
          },
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(_title),
            centerTitle: true,
            actions: [
              if (_isEdit && (_number ?? '').isNotEmpty)
                IconButton(
                  tooltip: 'طباعة أمر الشراء',
                  icon: const Icon(Icons.print_outlined),
                  onPressed: _printOrder,
                ),
              if (_isEdit)
                IconButton(
                  tooltip: 'تحديث',
                  icon: const Icon(Icons.refresh),
                  onPressed: _loadOrder,
                ),
              if (_isEdit && (_number ?? '').isNotEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: AppDimens.s4),
                  child: Center(
                    child: Text(
                      _number!,
                      style: AppTextStyles.labelLargeFor(context)
                          .copyWith(color: AppColors.textMutedFor(context)),
                    ),
                  ),
                ),
            ],
          ),
          body: _isLoading
              ? const LoadingState(skeleton: false)
              : _error != null
                  ? _buildError()
                  : Form(
                      key: _formKey,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth >= 820;
                          return ListView(
                            padding: const EdgeInsets.all(AppDimens.s4),
                            children: [
                              _buildHeaderCard(constraints.maxWidth),
                              const SizedBox(height: AppDimens.s4),
                              _buildLinesTable(wide),
                              const SizedBox(height: AppDimens.s4),
                              _buildTotals(),
                              const SizedBox(height: AppDimens.s4),
                              _buildNotesCard(),
                              const SizedBox(height: AppDimens.s5),
                              _buildActions(),
                              const SizedBox(height: AppDimens.s6),
                            ],
                          );
                        },
                      ),
                    ),
        ),
      ),
    );
  }

  Widget _buildError() {
    final danger = AppColors.dangerFor(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 44, color: danger),
            const SizedBox(height: AppDimens.s3),
            Text(
              _error ?? 'تعذّر تحميل أمر الشراء',
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMediumFor(context).copyWith(color: danger),
            ),
            const SizedBox(height: AppDimens.s4),
            FilledButton.icon(
              onPressed: _loadOrder,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }

  // ── الترويسة ───────────────────────────────────────────────────────────

  Widget _buildHeaderCard(double maxWidth) {
    const gap = AppDimens.s3;
    final colWidth = maxWidth >= 1000
        ? (maxWidth - gap * 2) / 3
        : (maxWidth >= 640 ? (maxWidth - gap) / 2 : maxWidth);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.receipt_long_outlined,
                    size: 20, color: AppColors.primaryFor(context)),
                const SizedBox(width: AppDimens.s2),
                Flexible(
                  child: Text('بيانات أمر الشراء',
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.titleMediumFor(context)
                          .copyWith(fontWeight: FontWeight.w700)),
                ),
                const Spacer(),
                _buildStatusChip(),
              ],
            ),
            const SizedBox(height: AppDimens.s3),
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: (colWidth - 52).clamp(160.0, double.infinity),
                  child: TextFormField(
                    controller: _supplierNameController,
                    enabled: _editable,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'المورد',
                      border: OutlineInputBorder(),
                      isDense: true,
                      prefixIcon: Icon(Icons.storefront_outlined, size: 20),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'اختر المورد أو اكتب اسمه'
                        : null,
                  ),
                ),
                SizedBox(
                  width: 52,
                  child: SizedBox(
                    height: AppDimens.inputHeight,
                    child: OutlinedButton(
                      onPressed: _editable ? _pickSupplier : null,
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        side: BorderSide(color: AppColors.borderFor(context)),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusInput),
                        ),
                      ),
                      child: const Icon(Icons.search, size: 20),
                    ),
                  ),
                ),
                SizedBox(width: colWidth, child: _buildDateField()),
                SizedBox(width: colWidth, child: _buildCurrencyField()),
                SizedBox(width: colWidth, child: _buildReferenceField()),
                SizedBox(width: colWidth, child: _buildExpectedDateField()),
                SizedBox(width: colWidth, child: _buildPaymentTermsField()),
              ],
            ),
            const SizedBox(height: AppDimens.s2),
            Row(
              children: [
                Icon(Icons.info_outline,
                    size: 14, color: AppColors.infoFor(context)),
                const SizedBox(width: AppDimens.s1),
                Expanded(
                  child: Text(
                    'العملة $_currency — تُعرض المبالغ بـ $_currencyScale '
                    'خانة عشرية. لا تُجمع عملات مختلفة في أمر واحد.',
                    style: AppTextStyles.bodySmallFor(context)
                        .copyWith(color: AppColors.textMutedFor(context)),
                  ),
                ),
              ],
            ),
            if (_status == 'partially_received' || _status == 'fully_received') ...[
              const SizedBox(height: AppDimens.s3),
              _buildReceivedBar(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatusChip() {
    return StatusChip(status: _status);
  }

  Widget _buildReceivedBar() {
    final pct = _receivedPercentage.clamp(0, 100).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('نسبة الاستلام',
                style: AppTextStyles.labelMediumFor(context)
                    .copyWith(color: AppColors.textMutedFor(context))),
            const Spacer(),
            Text('${pct.toStringAsFixed(0)}٪',
                style: AppTextStyles.labelLargeFor(context)
                    .copyWith(fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: AppDimens.s1),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          child: LinearProgressIndicator(
            value: (pct / 100).toDouble(),
            minHeight: 6,
            backgroundColor: AppColors.borderFor(context).withValues(alpha: 0.35),
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.successFor(context)),
          ),
        ),
      ],
    );
  }

  InputDecoration _decor(String label, {IconData? icon}) => InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
        prefixIcon: icon == null ? null : Icon(icon, size: 20),
      );

  Widget _buildDateField() {
    return InkWell(
      onTap: _editable ? _pickDate : null,
      borderRadius: BorderRadius.circular(AppDimens.radiusInput),
      child: InputDecorator(
        decoration: _decor('تاريخ الأمر', icon: Icons.event_outlined),
        child: Text(_dateOnly(_date),
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.end,
            style: AppTextStyles.bodyMediumFor(context)),
      ),
    );
  }

  Widget _buildExpectedDateField() {
    return InkWell(
      onTap: _editable ? _pickExpectedDate : null,
      borderRadius: BorderRadius.circular(AppDimens.radiusInput),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: 'التسليم المتوقع',
          border: const OutlineInputBorder(),
          isDense: true,
          prefixIcon: const Icon(Icons.local_shipping_outlined, size: 20),
          suffixIcon: _editable && _expectedDate != null
              ? IconButton(
                  tooltip: 'مسح التاريخ',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() {
                    _expectedDate = null;
                    _dirty = true;
                  }),
                )
              : null,
        ),
        child: Text(
          _expectedDate == null ? 'غير محدد' : _dateOnly(_expectedDate!),
          textDirection: _expectedDate == null ? null : TextDirection.ltr,
          textAlign: _expectedDate == null ? TextAlign.start : TextAlign.end,
          style: AppTextStyles.bodyMediumFor(context).copyWith(
            color: _expectedDate == null ? AppColors.textMutedFor(context) : null,
          ),
        ),
      ),
    );
  }

  Widget _buildCurrencyField() {
    final items = CurrencyHelper.dropdownItems;
    final codes = items.map((e) => e.code).toList();
    if (!codes.contains(_currency)) codes.add(_currency);
    return DropdownButtonFormField<String>(
      initialValue: _currency,
      isExpanded: true,
      decoration: _decor('العملة', icon: Icons.payments_outlined),
      items: codes
          .map((code) => DropdownMenuItem<String>(
                value: code,
                child: Text(code,
                    textDirection: TextDirection.ltr,
                    overflow: TextOverflow.ellipsis),
              ))
          .toList(),
      onChanged: _editable
          ? (v) {
              if (v != null) _onCurrencyChanged(v);
            }
          : null,
    );
  }

  Widget _buildPaymentTermsField() {
    const options = ['cash', 'net_15', 'net_30', 'net_45', 'net_60'];
    return DropdownButtonFormField<String>(
      initialValue: options.contains(_paymentTerms) ? _paymentTerms : 'net_30',
      isExpanded: true,
      decoration: _decor('شروط الدفع', icon: Icons.schedule_outlined),
      items: options
          .map((v) => DropdownMenuItem<String>(
                value: v,
                child:
                    Text(_paymentTermsLabel(v), overflow: TextOverflow.ellipsis),
              ))
          .toList(),
      onChanged: _editable
          ? (v) {
              if (v != null) {
                setState(() {
                  _paymentTerms = v;
                  _dirty = true;
                });
              }
            }
          : null,
    );
  }

  Widget _buildReferenceField() {
    return TextFormField(
      controller: _referenceController,
      enabled: _editable,
      textInputAction: TextInputAction.next,
      maxLength: 100,
      buildCounter: (_,
              {required currentLength, required isFocused, maxLength}) =>
          null,
      decoration: _decor('المرجع', icon: Icons.tag_outlined),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2101),
    );
    if (picked != null && mounted) {
      setState(() {
        _date = picked;
        _dirty = true;
      });
    }
  }

  Future<void> _pickExpectedDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _expectedDate ?? _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2101),
    );
    if (picked != null && mounted) {
      setState(() {
        _expectedDate = picked;
        _dirty = true;
      });
    }
  }

  // ── جدول البنود ────────────────────────────────────────────────────────

  static const double _minTableWidth = 860;

  bool get _showReceipt =>
      _status == 'posted' ||
      _status == 'partially_received' ||
      _status == 'fully_received' ||
      _lines.any((l) => l.receivedQuantity > Decimal.zero);

  Widget _buildLinesTable(bool wide) {
    final headerBg = AppColors.isDark(context)
        ? AppColors.darkSurfaceElevated
        : AppColors.primaryContainer;
    final headerFg = AppColors.primaryTextFor(context);
    final showReceipt = _showReceipt;

    final table = Column(
      children: [
        Container(
          color: headerBg,
          padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s2, vertical: AppDimens.s3),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                child: Text('#', style: _hStyle(headerFg)),
              ),
              Expanded(flex: 3, child: Text('كود المنتج', style: _hStyle(headerFg))),
              Expanded(flex: 5, child: Text('اسم المنتج', style: _hStyle(headerFg))),
              Expanded(
                  flex: 2,
                  child: Text('الكمية',
                      style: _hStyle(headerFg), textAlign: TextAlign.center)),
              Expanded(
                  flex: 2,
                  child: Text('السعر',
                      style: _hStyle(headerFg), textAlign: TextAlign.center)),
              if (showReceipt) ...[
                Expanded(
                    flex: 2,
                    child: Text('المستلم',
                        style: _hStyle(headerFg), textAlign: TextAlign.center)),
                Expanded(
                    flex: 2,
                    child: Text('المتبقي',
                        style: _hStyle(headerFg), textAlign: TextAlign.center)),
              ],
              Expanded(
                  flex: 3,
                  child: Text('الإجمالي',
                      style: _hStyle(headerFg), textAlign: TextAlign.center)),
              const SizedBox(width: 36),
            ],
          ),
        ),
        if (_invalidInput)
          Container(
            width: double.infinity,
            color: AppColors.warningContainerFor(context),
            padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.s3, vertical: AppDimens.s2),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded,
                    size: 16, color: AppColors.warningFor(context)),
                const SizedBox(width: AppDimens.s1),
                Expanded(
                  child: Text(
                    'قيمة غير صالحة في أحد البنود — استخدم أرقاماً فقط، '
                    'وبحد أقصى $_currencyScale خانة عشرية.',
                    style: AppTextStyles.bodySmallFor(context)
                        .copyWith(color: AppColors.warningFor(context)),
                  ),
                ),
              ],
            ),
          ),
        if (_lines.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppDimens.s6),
            child: Column(
              children: [
                Icon(Icons.playlist_add,
                    size: 40, color: AppColors.textMutedFor(context)),
                const SizedBox(height: AppDimens.s2),
                Text('لا توجد بنود بعد',
                    style: AppTextStyles.bodyMediumFor(context)
                        .copyWith(color: AppColors.textMutedFor(context))),
                if (_editable) ...[
                  const SizedBox(height: AppDimens.s2),
                  TextButton.icon(
                    onPressed: _addLineAndFocus,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('إضافة أول بند'),
                  ),
                ],
              ],
            ),
          )
        else
          ..._lines.asMap().entries.map((entry) => _buildLineRow(
                entry.key,
                entry.value,
                showReceipt: showReceipt,
              )),
        if (_editable && _lines.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.s2, vertical: AppDimens.s2),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: _addLineAndFocus,
                icon: const Icon(Icons.add_circle_outline, size: 18),
                label: const Text('إضافة بند'),
              ),
            ),
          ),
      ],
    );

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
                AppDimens.s4, AppDimens.s3, AppDimens.s3, AppDimens.s2),
            child: Row(
              children: [
                Expanded(
                  child: Text('بنود أمر الشراء',
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.titleMediumFor(context)
                          .copyWith(fontWeight: FontWeight.w700)),
                ),
                if (_editable)
                  TextButton.icon(
                    onPressed: _addLineAndFocus,
                    icon: const Icon(Icons.add_circle_outline, size: 20),
                    label: const Text('إضافة بند'),
                  ),
              ],
            ),
          ),
          if (wide)
            table
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: _minTableWidth,
                child: table,
              ),
            ),
        ],
      ),
    );
  }

  TextStyle _hStyle(Color fg) =>
      AppTextStyles.tableHeaderFor(context).copyWith(color: fg, fontSize: 12);

  void _focusNextCell(int index, int field) {
    final line = _lines[index];
    if (field < 3) {
      line.focusAt(field + 1).requestFocus();
      return;
    }
    if (index + 1 < _lines.length) {
      _lines[index + 1].focusAt(0).requestFocus();
    } else if (_editable) {
      _addLineAndFocus();
    }
  }

  Widget _buildLineRow(int index, _OrderLine line, {required bool showReceipt}) {
    final total = _lineTotal(line);
    final qty = _lineQty(line);
    final remaining = qty - line.receivedQuantity;
    final rowsBg =
        index.isEven ? Colors.transparent : AppColors.tableRowAltFor(context);

    return Container(
      color: rowsBg,
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s2, vertical: AppDimens.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 30,
            child: Text('${index + 1}',
                style: AppTextStyles.bodySmallFor(context)
                    .copyWith(color: AppColors.textMutedFor(context))),
          ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: AppDimens.s1),
              child: _cellField(
                controller: line._codeController,
                focusNode: line._codeFocus,
                hint: 'الكود',
                onSubmitted: (_) => _focusNextCell(index, 0),
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: AppDimens.s1),
              child: _cellField(
                controller: line._nameController,
                focusNode: line._nameFocus,
                hint: 'اسم المنتج',
                onSubmitted: (_) => _focusNextCell(index, 1),
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: AppDimens.s1),
              child: _cellField(
                controller: line._qtyController,
                focusNode: line._qtyFocus,
                hint: '0',
                numeric: true,
                align: TextAlign.center,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _focusNextCell(index, 2),
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: AppDimens.s1),
              child: _cellField(
                controller: line._priceController,
                focusNode: line._priceFocus,
                hint: '0',
                numeric: true,
                align: TextAlign.center,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _focusNextCell(index, 3),
              ),
            ),
          ),
          if (showReceipt) ...[
            Expanded(
              flex: 2,
              child: Center(
                child: Text(
                  _numText(line.receivedQuantity),
                  textDirection: TextDirection.ltr,
                  style: AppTextStyles.moneyCellFor(context)
                      .copyWith(color: AppColors.successFor(context)),
                ),
              ),
            ),
            Expanded(
              flex: 2,
              child: Center(
                child: Text(
                  _numText(remaining < Decimal.zero ? Decimal.zero : remaining),
                  textDirection: TextDirection.ltr,
                  style: AppTextStyles.moneyCellFor(context).copyWith(
                    color: remaining > Decimal.zero
                        ? AppColors.warningFor(context)
                        : AppColors.successFor(context),
                  ),
                ),
              ),
            ),
          ],
          Expanded(
            flex: 3,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text(
                _formatAmount(total),
                textDirection: TextDirection.ltr,
                style: AppTextStyles.moneyCellFor(context)
                    .copyWith(fontWeight: FontWeight.w700),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          SizedBox(
            width: 36,
            child: _editable
                ? IconButton(
                    tooltip: 'حذف البند',
                    onPressed: () => _removeLine(index),
                    icon: Icon(Icons.delete_outline,
                        size: 18, color: AppColors.dangerFor(context)),
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  void _reportInvalidInput() {
    if (_invalidInput) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_invalidInput) setState(() => _invalidInput = true);
    });
  }

  Widget _cellField({
    required TextEditingController controller,
    required String hint,
    FocusNode? focusNode,
    bool numeric = false,
    TextAlign align = TextAlign.start,
    ValueChanged<String>? onChanged,
    ValueChanged<String>? onSubmitted,
  }) {
    return SizedBox(
      height: AppDimens.inputHeight,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        enabled: _editable,
        textAlign: align,
        textDirection: numeric ? TextDirection.ltr : null,
        textInputAction: onSubmitted == null
            ? TextInputAction.done
            : TextInputAction.next,
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(decimal: true, signed: false)
            : TextInputType.text,
        inputFormatters: numeric
            ? [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                _DecimalTextFormatter(
                  decimals: _currencyScale,
                  onRejected: _reportInvalidInput,
                ),
              ]
            : null,
        onChanged: (v) {
          if (_invalidInput) _invalidInput = false;
          onChanged?.call(v);
        },
        onSubmitted: onSubmitted,
        style: AppTextStyles.bodyMediumFor(context),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s2, vertical: AppDimens.s2),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          ),
        ),
      ),
    );
  }

  // ── الإجماليات ─────────────────────────────────────────────────────────

  Widget _buildTotals() {
    final accent = AppColors.totalAccentFor(context);
    final container = AppColors.totalContainerFor(context);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.calculate_outlined, size: 20, color: accent),
                const SizedBox(width: AppDimens.s2),
                Text('ملخّص الإجماليات',
                    style: AppTextStyles.titleMediumFor(context)
                        .copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: AppDimens.s3),
            _totalsRow('عدد البنود', '${_lines.length}'),
            _totalsRow('إجمالي الكميات', _numText(_totalQuantity)),
            Container(
              margin: const EdgeInsets.only(top: AppDimens.s2),
              padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.s3, vertical: AppDimens.s3),
              decoration: BoxDecoration(
                color: container,
                borderRadius: BorderRadius.circular(AppDimens.radiusCard),
              ),
              child: Row(
                children: [
                  Text('الإجمالي',
                      style: AppTextStyles.titleMediumFor(context)
                          .copyWith(fontWeight: FontWeight.w700, color: accent)),
                  const Spacer(),
                  Flexible(
                    child: Text(
                      _formatAmount(_totalAmount),
                      textDirection: TextDirection.ltr,
                      style: AppTextStyles.moneyLargeFor(context).copyWith(
                          fontWeight: FontWeight.w800, color: accent, fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppDimens.s2),
            Text(
              'كل المبالغ بعملة واحدة: $_currencyLabel — لا تُجمع عملات مختلفة في أمر واحد.',
              style: AppTextStyles.bodySmallFor(context)
                  .copyWith(color: AppColors.textMutedFor(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _totalsRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.s1),
      child: Row(
        children: [
          Text(label,
              style: AppTextStyles.bodyMediumFor(context)
                  .copyWith(color: AppColors.textMutedFor(context))),
          const Spacer(),
          Text(value,
              textDirection: TextDirection.ltr,
              style: AppTextStyles.moneyCellFor(context)
                  .copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // ── الملاحظات ──────────────────────────────────────────────────────────

  Widget _buildNotesCard() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('ملاحظات',
                style: AppTextStyles.titleMediumFor(context)
                    .copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: AppDimens.s2),
            TextFormField(
              controller: _notesController,
              enabled: _editable,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'ملاحظات أو شروط إضافية على أمر الشراء',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── الأزرار ────────────────────────────────────────────────────────────

  Widget _buildActions() {
    final actions = <Widget>[];
    final busy = _isSaving || _busy;

    if (_editable) {
      actions.add(AppButton(
        onPressed: busy ? null : _save,
        loading: _isSaving,
        icon: Icons.save_outlined,
        label: _isEdit ? 'حفظ التعديلات' : 'حفظ أمر الشراء',
        variant: AppButtonVariant.success,
      ));
    }

    if (!widget.readOnly && _isEdit && _isDraft) {
      actions.add(AppButton(
        onPressed: busy ? null : _post,
        loading: _busy,
        icon: Icons.verified_outlined,
        label: 'اعتماد',
        variant: AppButtonVariant.primary,
      ));
      actions.add(AppButton(
        onPressed: busy ? null : _cancelOrder,
        icon: Icons.cancel_outlined,
        label: 'إلغاء الأمر',
        variant: AppButtonVariant.danger,
      ));
    }

    if (widget.readOnly && _isEdit && _isDraft && _canEditFromAuth) {
      actions.add(AppButton(
        icon: Icons.edit_outlined,
        label: 'تعديل',
        variant: AppButtonVariant.secondary,
        onPressed: () async {
          final changed = await context
              .push('/purchase-orders/${widget.orderId}/edit');
          if (changed == true && mounted) _loadOrder();
        },
      ));
    }

    // «استلام» يظهر في وضع القراءة أيضاً: شاشة التفاصيل هي المسار الافتراضي
    // لأوامر الشراء المُعتمدة، وهي للقراءة فقط، فربط الظهور بـ`!readOnly`
    // كان يُخفي الاستلام حيث يحتاجه المستخدم فعلياً.
    if (_isEdit && _canReceive && _canReceiveFromAuth) {
      actions.add(AppButton(
        icon: Icons.inventory_2_outlined,
        label: 'استلام',
        variant: AppButtonVariant.secondary,
        onPressed: _openGrn,
      ));
    }

    if (_isEdit) {
      actions.add(AppButton(
        icon: Icons.print_outlined,
        label: 'طباعة',
        variant: AppButtonVariant.primary,
        onPressed: _printOrder,
      ));
    }

    actions.add(AppButton(
      onPressed: () {
        if (_editable && _dirty) {
          _confirmDiscard();
        } else {
          Navigator.pop(context);
        }
      },
      icon: Icons.arrow_back,
      label: 'رجوع',
      variant: AppButtonVariant.cancel,
    ));

    return Wrap(
      spacing: AppDimens.s3,
      runSpacing: AppDimens.s2,
      alignment: WrapAlignment.end,
      children: actions,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// سطر أمر الشراء
// ═══════════════════════════════════════════════════════════════════════════

class _OrderLine {
  final String lineId;
  final Decimal receivedQuantity;

  final TextEditingController _codeController;
  final TextEditingController _nameController;
  final TextEditingController _qtyController;
  final TextEditingController _priceController;
  final TextEditingController _notesController;

  final FocusNode _codeFocus = FocusNode();
  final FocusNode _nameFocus = FocusNode();
  final FocusNode _qtyFocus = FocusNode();
  final FocusNode _priceFocus = FocusNode();

  _OrderLine({
    this.lineId = '',
    String productCode = '',
    String productName = '',
    Decimal? quantity,
    Decimal? unitPrice,
    String notes = '',
    Decimal? receivedQuantity,
  })  : receivedQuantity = receivedQuantity ?? Decimal.zero,
        _codeController = TextEditingController(text: productCode),
        _nameController = TextEditingController(text: productName),
        _qtyController = TextEditingController(text: _num(quantity ?? Decimal.one)),
        _priceController =
            TextEditingController(text: _num(unitPrice ?? Decimal.zero)),
        _notesController = TextEditingController(text: notes);

  List<TextEditingController> get controllers => [
        _codeController,
        _nameController,
        _qtyController,
        _priceController,
        _notesController,
      ];

  FocusNode focusAt(int field) {
    switch (field) {
      case 0:
        return _codeFocus;
      case 1:
        return _nameFocus;
      case 2:
        return _qtyFocus;
      default:
        return _priceFocus;
    }
  }

  void attachDirtyListener(void Function() listener) {
    for (final c in controllers) {
      c.addListener(listener);
    }
  }

  static String _num(Decimal d) {
    var s = d.toString();
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      s = s.replaceFirst(RegExp(r'\.$'), '');
    }
    return s.isEmpty ? '0' : s;
  }

  void dispose() {
    _codeController.dispose();
    _nameController.dispose();
    _qtyController.dispose();
    _priceController.dispose();
    _notesController.dispose();
    _codeFocus.dispose();
    _nameFocus.dispose();
    _qtyFocus.dispose();
    _priceFocus.dispose();
  }
}

/// يقبل أرقاماً عشرية بعدد المنازل الذي تسمح به العملة الحالية.
class _DecimalTextFormatter extends TextInputFormatter {
  _DecimalTextFormatter({this.decimals = 2, this.onRejected});

  final int decimals;
  final VoidCallback? onRejected;

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final text = newValue.text.replaceAll(',', '.');
    if (text.isEmpty) return newValue.copyWith(text: '');
    final pattern = RegExp('^\\d{0,12}(\\.\\d{0,$decimals})?\$');
    if (pattern.hasMatch(text)) return newValue.copyWith(text: text);
    onRejected?.call();
    return oldValue;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// نافذة اختيار المورد
// ═══════════════════════════════════════════════════════════════════════════

class _SupplierPickerDialog extends StatefulWidget {
  final ApiService api;

  const _SupplierPickerDialog({required this.api});

  @override
  State<_SupplierPickerDialog> createState() => _SupplierPickerDialogState();
}

class _SupplierPickerDialogState extends State<_SupplierPickerDialog> {
  final _searchController = TextEditingController();
  List<Map<String, dynamic>> _suppliers = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    _searchController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await widget.api.getSuppliersForPicker();
      if (!mounted) return;
      setState(() {
        _suppliers = items;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = ErrorUtils.sanitize(e);
      });
    }
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _searchController.text.trim().toLowerCase();
    if (q.isEmpty) return _suppliers;
    return _suppliers.where((s) {
      final name = (s['name'] ?? '').toString().toLowerCase();
      final code = (s['code'] ?? '').toString().toLowerCase();
      final phone = (s['phone'] ?? '').toString().toLowerCase();
      return name.contains(q) || code.contains(q) || phone.contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context).size;
    final width = media.width < 520 ? media.width - 40 : 460.0;
    final height = media.height < 560 ? media.height - 80 : 440.0;

    return AlertDialog(
      titlePadding: const EdgeInsetsDirectional.fromSTEB(
          AppDimens.s4, AppDimens.s4, AppDimens.s4, AppDimens.s2),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppDimens.s4),
      title: Text('اختيار المورد',
          style: AppTextStyles.titleMediumFor(context)
              .copyWith(fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: width,
        height: height,
        child: Column(
          children: [
            TextField(
              controller: _searchController,
              autofocus: true,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'بحث بالاسم أو الكود أو الهاتف',
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => _searchController.clear(),
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                ),
              ),
            ),
            const SizedBox(height: AppDimens.s3),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
      ],
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState(skeleton: false);
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline,
                size: 32, color: AppColors.dangerFor(context)),
            const SizedBox(height: AppDimens.s2),
            Text(_error!,
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySmallFor(context)
                    .copyWith(color: AppColors.dangerFor(context))),
            const SizedBox(height: AppDimens.s3),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      );
    }

    final items = _filtered;
    if (items.isEmpty) {
      return Center(
        child: Text(
          _suppliers.isEmpty ? 'لا يوجد موردون مسجّلون' : 'لا يوجد موردون مطابقون',
          style: AppTextStyles.bodyMediumFor(context)
              .copyWith(color: AppColors.textMutedFor(context)),
        ),
      );
    }

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, __) => Divider(
        height: 1,
        color: AppColors.borderFor(context).withValues(alpha: 0.4),
      ),
      itemBuilder: (context, i) {
        final s = items[i];
        final name = (s['name'] ?? '').toString();
        final code = (s['code'] ?? '').toString();
        final phone = (s['phone'] ?? '').toString();
        final subtitle = [code, phone].where((e) => e.trim().isNotEmpty).join(' · ');
        return ListTile(
          dense: true,
          leading: Icon(Icons.storefront_outlined,
              size: 20, color: AppColors.primaryFor(context)),
          title: Text(name, overflow: TextOverflow.ellipsis),
          subtitle: subtitle.isEmpty
              ? null
              : Text(subtitle, overflow: TextOverflow.ellipsis),
          onTap: () => Navigator.pop(context, s),
        );
      },
    );
  }
}
