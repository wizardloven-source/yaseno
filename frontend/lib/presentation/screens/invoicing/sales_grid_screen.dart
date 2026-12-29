import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_table.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/status_chip.dart';

/// «ورقة المبيعات السريعة» — وضع الشبكة (Grid Mode).
///
/// القوانين المطبَّقة في هذه الشاشة (مرآة لقوانين الخادم حرفياً):
///   1. صفوف مكدّسة رأسياً بأعمدة ثابتة + شريط تصفية سريع (تاريخ/عميل/فرع/حالة)
///      + تحميل تدريجي (`limit`/`offset`) كي تبقى الأجهزة المتوسطة سريعة.
///   2. قوانين التعديل حسب الحالة والفترة:
///      - فترة مقفلة ⇒ «للقراءة فقط» بصرامة.
///      - مسودة   ⇒ الكمية/السعر/الخصم/البيان قابلة للتعديل مع إعادة حساب فورية.
///      - مرحّلة  ⇒ الحقول الوصفية فقط (البيان/المرجع/اسم الصنف) بلا أثر مالي،
///                  وأي تعديل مالي يُرفض في الواجهة ويُسوّى على الخادم بقيد تسوية.
///   3. اسم الصنف تعديل تعريفي: لا قيد عكسي، ويُنذَر المستخدم إن كان الصنف
///      مستخدماً في فواتير أخرى (تحذير مشتق من البيانات المحمّلة).
///   4. لا كتابة لقاعدة البيانات عند كل ضغطة مفتاح: الخلية المعدّلة تُلوَّن بهدوء،
///      ويظهر عدّاد تعديلات معلّقة مع «حفظ التعديلات» و«تراجع عن التعديلات»،
///      ومغادرة الشاشة بتعديلات غير محفوظة تتطلب تأكيداً صريحاً.
///   5. سلامة الحساب والعملات: إجمالي كل سطر يُحسب من مصدر واحد ويُعاد التحقق منه
///      على الخادم؛ ولا تُدمج العملات أبداً — إجمالي منفصل لكل عملة.
///   6. كل تعديل يُسجَّل في سجل التدقيق على الخادم (مستخدم/وقت/سطر/حقل/قديم/جديد)
///      والسجل غير قابل للحذف أو التعديل من الواجهة.
class SalesGridScreen extends StatefulWidget {
  const SalesGridScreen({super.key});

  @override
  State<SalesGridScreen> createState() => _SalesGridScreenState();
}

class _SalesGridScreenState extends State<SalesGridScreen> {
  final ApiService _api = ApiService();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _rows = [];
  List<Map<String, dynamic>> _totalsByCurrency = [];

  /// تعديلات معلّقة غير محفوظة، مفتاحها `line_id`.
  final Map<String, _PendingLine> _pending = {};

  /// متحكّمات خلايا التحرير، مفتاحها `'<line_id>:<field>'`.
  final Map<String, TextEditingController> _editors = {};

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  int _offset = 0;
  Object? _error;

  /// شاشة تأكيد واحدة كافية؛ تُضبط قبل الخروج بعد التأكيد.
  bool _confirmedExit = false;

  String _query = '';
  String _statusFilter = 'all';
  String? _customerId;
  String? _branchId;
  DateTime? _fromDate;
  DateTime? _toDate;

  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _branches = [];

  static const int _pageSize = 100;

  @override
  void initState() {
    super.initState();
    _loadAllCustomers();
    _load(reset: true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    for (final c in _editors.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ── البيانات ───────────────────────────────────────────────────────────

  String _isoDate(DateTime? value) {
    if (value == null) return '';
    final m = value.month.toString().padLeft(2, '0');
    final d = value.day.toString().padLeft(2, '0');
    return '${value.year}-$m-$d';
  }

  Future<void> _loadAllCustomers() async {
    try {
      final response =
          await _api.get('customers', queryParameters: {'limit': 500});
      final items = response['items'] ?? [];
      if (items is List && mounted) {
        setState(() => _customers = items.cast<Map<String, dynamic>>());
      }
    } catch (_) {
      // التصفية بالعميل اختيارية؛ تعذّر تحميلها لا يعطّل الورقة.
    }
  }

  Future<void> _loadBranches(String customerId) async {
    try {
      final response = await _api.get('customers/$customerId/branches');
      final items = response['items'] ?? [];
      if (items is List && mounted) {
        setState(() => _branches = items.cast<Map<String, dynamic>>());
      }
    } catch (_) {
      if (mounted) setState(() => _branches = []);
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoading = true;
        _error = null;
        _offset = 0;
      });
    } else {
      setState(() => _isLoadingMore = true);
    }

    try {
      final data = await _api.getSalesGrid(
        customerId: _customerId,
        branchId: _branchId,
        status: _statusFilter,
        fromDate: _isoDate(_fromDate),
        toDate: _isoDate(_toDate),
        search: _query,
        limit: _pageSize,
        offset: reset ? 0 : _offset,
      );
      if (!mounted) return;

      final rawRows = (data['rows'] as List? ?? []);
      final rows = rawRows
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
      final totals = (data['totals_by_currency'] as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(growable: false);

      setState(() {
        _rows = reset ? rows : [..._rows, ...rows];
        _totalsByCurrency = totals;
        _hasMore = data['has_more'] == true;
        // الخادم يُرقّم الفواتير لا السطور؛ تخطّي عدد السطور يكرّر/يقفز.
        final invoicesInPage =
            (data['invoices_in_page'] as num?)?.toInt() ?? 0;
        _offset = (reset ? 0 : _offset) + invoicesInPage;
        _isLoading = false;
        _isLoadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _isLoadingMore = false;
        if (reset) _error = e;
      });
      if (!reset) AppToast.error(context, ErrorUtils.sanitize(e));
    }
  }

  void _applyFilters() {
    _discardEdits();
    _load(reset: true);
  }

  // ── التعديلات المعلّقة ─────────────────────────────────────────────────

  bool get _hasPending => _pending.values.any((p) => !p.isEmpty);

  int get _pendingCount =>
      _pending.values.fold<int>(0, (sum, p) => sum + p.count);

  TextEditingController _editor(
      Map<String, dynamic> row, String field, String initial) {
    final key = '${row['line_id']}:$field';
    final existing = _editors[key];
    if (existing != null) return existing;
    final controller = TextEditingController(text: initial);
    _editors[key] = controller;
    return controller;
  }

  String _current(Map<String, dynamic> row, String field) {
    final pending = _pending[row['line_id']];
    final edited = pending?.valueOf(field);
    if (edited != null) return edited;
    return _raw(row, field);
  }

  String _raw(Map<String, dynamic> row, String field) {
    final value = row[field];
    if (value == null) return '';
    if (value is String) return value;
    return _fmtNum(value);
  }

  String _fmtNum(dynamic value) {
    if (value == null) return '0';
    final d = value is num ? value.toDouble() : double.tryParse('$value');
    if (d == null) return '$value';
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }

  void _edit(Map<String, dynamic> row, String field, String value) {
    final lineId = row['line_id'].toString();
    final pending = _pending.putIfAbsent(lineId, () => _PendingLine());
    final isSame = value.trim() == _raw(row, field).trim();
    if (isSame) {
      pending.clear(field);
      if (pending.isEmpty) _pending.remove(lineId);
    } else {
      pending.set(field, value);
    }
    setState(() {});
  }

  /// إرجاع كل خلية إلى قيمتها المحفوظة دون التخلّص من المتحكّمات، لأنها
  /// ما زالت مربوطة بالأشجار الحالية؛ التخلّص يتم في `dispose()` فقط.
  void _discardEdits() {
    for (final entry in _editors.entries) {
      final parts = entry.key.split(':');
      if (parts.length != 2) continue;
      final row = _rowById(parts[0]);
      if (row == null) continue;
      entry.value.text = _raw(row, parts[1]);
    }
    _pending.clear();
    if (mounted) setState(() {});
  }

  /// اسم الصنف تعديل تعريفي لا مالي — لكن يجب أن يعرف المستخدم أن الصنف
  /// مستخدم في فواتير أخرى قبل أن يُغيّر تعريفه.
  List<String> _renameWarnings() {
    final warnings = <String>[];
    // نفس الصنف قد يكون مُعدّلاً في عدة أسطر معلّقة، فيتكرر التحذير
    // حرفياً ويُربك المستخدم — نُبقيه مرة واحدة لكل رمز صنف.
    final seenCodes = <String>{};
    for (final entry in _pending.entries) {
      final rename = entry.value.productName;
      if (rename == null) continue;
      final row = _rowById(entry.key);
      if (row == null) continue;
      final code = _raw(row, 'product_code');
      if (code.isEmpty) continue;
      if (!seenCodes.add(code)) continue;
      final others = _rows.where((r) =>
          _raw(r, 'product_code') == code &&
          r['invoice_id'] != row['invoice_id']);
      if (others.isNotEmpty) {
        final name = _raw(row, 'product_name');
        warnings.add(
            'الصنف «$name» مستخدم في ${others.length} سطر آخر من فواتير مختلفة؛ إعادة التسمية تعريفية وتُسجَّل في سجل التدقيق دون أثر مالي.');
      }
    }
    return warnings;
  }

  Map<String, dynamic>? _rowById(String lineId) {
    for (final row in _rows) {
      if (row['line_id'].toString() == lineId) return row;
    }
    return null;
  }

  // ── الحفظ ──────────────────────────────────────────────────────────────

  Future<bool> _confirmRename(List<String> warnings) async {
    if (warnings.isEmpty) return true;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تنبيه تعديل اسم الصنف'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: AppDimens.s2),
                child: Text(w, style: AppTextStyles.bodySmallFor(context)),
              ),
            const SizedBox(height: AppDimens.s2),
            Text('هل تريد المتابعة؟',
                style: AppTextStyles.bodyMediumFor(context)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('متابعة'),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _save() async {
    if (_isSaving || !_hasPending) return;

    if (!await _confirmRename(_renameWarnings())) return;
    if (!mounted) return;

    setState(() => _isSaving = true);
    var saved = 0;
    final failures = <String>[];

    for (final entry in _pending.entries.toList()) {
      final lineId = entry.key;
      final pending = entry.value;
      final row = _rowById(lineId);
      if (row == null || pending.isEmpty) continue;

      final editableFinancial = row['editable_financial'] == true;
      try {
        await _api.updateInvoiceLine(
          row['invoice_id'].toString(),
          lineId,
          // كود الصنف مطلوب في الخادم — نرسله كما هو من السطر المحفوظ؛
          // تغييره مالي لا تعريفي، فلا يُعدَّل من الشبكة.
          productCode: _raw(row, 'product_code'),
          // العملة تُعاد كما هي؛ إغفالها يجعل الخادم يفترض «USD» ويرفض
          // أي سطر بعملة أخرى بسبب حارس تطابق العملة.
          currency: _raw(row, 'currency'),
          // الكمية والسعر مطلوبان دائماً في الطلب؛ نرسل القيم السارية
          // (المعدّلة إن وُجدت) فلا يتغيّر شيء لم يعدّله المستخدم.
          quantity: _current(row, 'quantity'),
          unitPrice: _current(row, 'unit_price'),
          // البيان يُرسل دائماً لأن الخادم يستبدله كاملاً؛ إغفاله يمحو القيمة.
          notes: _current(row, 'notes'),
          reference: _current(row, 'reference'),
          productName: _current(row, 'product_name'),
          // الخصم مالي: لا يُرسل إلا حين يكون السطر قابلاً للتعديل المالي.
          discountAmount: editableFinancial ? pending.discountAmount : null,
        );
        saved++;
      } catch (e) {
        failures.add('السطر ${_raw(row, 'invoice_number')}: ${ErrorUtils.sanitize(e)}');
      }
    }

    if (!mounted) return;
    setState(() => _isSaving = false);

    if (failures.isEmpty) {
      AppToast.success(context, 'تم حفظ $saved تعديلاً بنجاح');
    } else {
      AppToast.error(
        context,
        'تعذّر حفظ ${failures.length} تعديلاً',
        details: failures.take(3).join('\n'),
      );
    }

    _discardEdits();
    await _load(reset: true);
  }

  Future<void> _confirmDiscard() async {
    final count = _pendingCount;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديلات غير محفوظة'),
        content: Text(
          'لديك $count تعديلاً لم يُحفظ. لو غادرت الآن ستُفقد هذه التعديلات.',
          style: AppTextStyles.bodyMediumFor(context),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('البقاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('مغادرة دون حفظ'),
          ),
        ],
      ),
    );
    if (result == true) _discardEdits();
  }

  Future<void> _exit() async {
    if (_hasPending) {
      await _confirmDiscard();
      if (!mounted || _hasPending) return;
    }
    setState(() => _confirmedExit = true);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/invoices');
    }
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: (isFrom ? _fromDate : _toDate) ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
      helpText: isFrom ? 'تاريخ البداية' : 'تاريخ النهاية',
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _fromDate = picked;
      } else {
        _toDate = picked;
      }
    });
    _applyFilters();
  }

  // ── البناء ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _confirmedExit || !_hasPending,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _confirmDiscard();
        if (!mounted || _hasPending) return;
        setState(() => _confirmedExit = true);
        if (this.context.canPop()) this.context.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('ورقة المبيعات السريعة'),
          centerTitle: true,
          automaticallyImplyLeading: false,
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'تحديث البيانات',
              onPressed: _hasPending
                  ? () => AppToast.warning(
                      context, 'احفظ التعديلات أو تراجع عنها قبل التحديث')
                  : () => _load(reset: true),
            ),
            IconButton(
              icon: const Icon(Icons.arrow_forward),
              tooltip: 'العودة إلى قائمة الفواتير',
              onPressed: _exit,
            ),
          ],
        ),
        body: Column(
          children: [
            _buildFilterBar(),
            if (_error != null)
              MaterialBanner(
                content: Text(ErrorUtils.sanitize(_error)),
                leading: const Icon(Icons.wifi_off, color: AppColors.warning),
                actions: [
                  TextButton(
                    onPressed: () => _load(reset: true),
                    child: const Text('إعادة المحاولة'),
                  ),
                ],
                backgroundColor: AppColors.warningContainer,
              ),
            if (_totalsByCurrency.isNotEmpty) _buildTotalsStrip(),
            if (_hasPending) _buildPendingBar(),
            Expanded(
              child: _isLoading
                  ? const LoadingState()
                  : _rows.isEmpty
                      ? EmptyState(
                          icon: Icons.grid_on_outlined,
                          title: 'لا توجد سطور مطابقة',
                          message:
                              'جرّب توسيع الفترة أو تغيير العميل أو الحالة.',
                          actionLabel: 'مسح التصفية',
                          onAction: () {
                            _searchController.clear();
                            setState(() {
                              _query = '';
                              _statusFilter = 'all';
                              _customerId = null;
                              _branchId = null;
                              _fromDate = null;
                              _toDate = null;
                              _branches = [];
                            });
                            _applyFilters();
                          },
                        )
                      : _buildGrid(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar() {
    final canEdit = _canEdit();
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        border: Border(
          bottom: BorderSide(color: AppColors.borderFor(context)),
        ),
      ),
      child: Wrap(
        spacing: AppDimens.s2,
        runSpacing: AppDimens.s2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 260,
            height: AppDimens.inputHeight,
            child: TextField(
              controller: _searchController,
              textInputAction: TextInputAction.search,
              onSubmitted: (value) {
                setState(() => _query = value);
                _applyFilters();
              },
              decoration: InputDecoration(
                hintText: 'بحث برقم الفاتورة أو الصنف أو العميل…',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  tooltip: 'مسح البحث',
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                    _applyFilters();
                  },
                ),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                ),
              ),
            ),
          ),
          SizedBox(
            height: AppDimens.inputHeight,
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _statusFilter,
                borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('كل الحالات')),
                  DropdownMenuItem(value: 'draft', child: Text('مسودة')),
                  DropdownMenuItem(value: 'posted', child: Text('مرحّلة')),
                  DropdownMenuItem(value: 'cancelled', child: Text('ملغاة')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _statusFilter = value);
                  _applyFilters();
                },
              ),
            ),
          ),
          SizedBox(
            width: 190,
            height: AppDimens.inputHeight,
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _customerId,
                isExpanded: true,
                borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                hint: const Text('كل العملاء'),
                items: [
                  const DropdownMenuItem<String>(
                      value: null, child: Text('كل العملاء')),
                  for (final c in _customers)
                    DropdownMenuItem<String>(
                      value: (c['id'] ?? c['_id']).toString(),
                      child: Text(
                        _raw(c, 'name'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  setState(() {
                    _customerId = value;
                    _branchId = null;
                    _branches = [];
                  });
                  if (value != null && value.isNotEmpty) {
                    _loadBranches(value);
                  }
                  _applyFilters();
                },
              ),
            ),
          ),
          if (_branches.isNotEmpty)
            SizedBox(
              width: 170,
              height: AppDimens.inputHeight,
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _branchId,
                  isExpanded: true,
                  borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                  hint: const Text('كل الفروع'),
                  items: [
                    const DropdownMenuItem<String>(
                        value: null, child: Text('كل الفروع')),
                    for (final b in _branches)
                      DropdownMenuItem<String>(
                        value: (b['id'] ?? b['_id']).toString(),
                        child: Text(
                          _raw(b, 'name'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    setState(() => _branchId = value);
                    _applyFilters();
                  },
                ),
              ),
            ),
          OutlinedButton.icon(
            onPressed: () => _pickDate(isFrom: true),
            icon: const Icon(Icons.event, size: 18),
            label: Text(_fromDate == null ? 'من تاريخ' : _isoDate(_fromDate)),
          ),
          OutlinedButton.icon(
            onPressed: () => _pickDate(isFrom: false),
            icon: const Icon(Icons.event_available, size: 18),
            label: Text(_toDate == null ? 'إلى تاريخ' : _isoDate(_toDate)),
          ),
          if (_fromDate != null || _toDate != null)
            IconButton(
              icon: const Icon(Icons.filter_alt_off_outlined),
              tooltip: 'إزالة تصفية التاريخ',
              onPressed: () {
                setState(() {
                  _fromDate = null;
                  _toDate = null;
                });
                _applyFilters();
              },
            ),
          Tooltip(
            message: canEdit
                ? 'التعديل متاح: الصفوف المسودة وغير المقفلة فقط'
                : 'تصفح فقط — لا تملك صلاحية تعديل الفواتير',
            child: Icon(
              canEdit ? Icons.edit_outlined : Icons.lock_outline,
              size: 18,
              color: canEdit
                  ? AppColors.primaryTextFor(context)
                  : AppColors.textMutedFor(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalsStrip() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.totalContainerFor(context),
        border: Border(
          bottom: BorderSide(color: AppColors.borderFor(context)),
        ),
      ),
      child: Wrap(
        spacing: AppDimens.s4,
        runSpacing: AppDimens.s2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.functions,
                  size: 16, color: AppColors.totalAccentFor(context)),
              const SizedBox(width: AppDimens.s1),
              Text('الإجماليات',
                  style: AppTextStyles.labelMediumFor(context).copyWith(
                      color: AppColors.totalAccentFor(context),
                      fontWeight: FontWeight.w700)),
            ],
          ),
          for (final bucket in _totalsByCurrency)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${bucket['currency']}',
                    style: AppTextStyles.labelMediumFor(context).copyWith(
                        color: AppColors.totalAccentFor(context),
                        fontWeight: FontWeight.w700)),
                const SizedBox(width: AppDimens.s1),
                Text(
                  formatMoneyCurrency(bucket['net'],
                      currency: bucket['currency']?.toString()),
                  style: AppTextStyles.moneyMediumFor(context).copyWith(
                      color: AppColors.totalAccentFor(context)),
                ),
                const SizedBox(width: AppDimens.s1),
                Text(
                  '(${bucket['lines'] ?? 0} سطر)',
                  style: AppTextStyles.bodySmallFor(context),
                ),
              ],
            ),
          if (_hasPending)
            Text(
              '* الإجماليات لا تعكس التعديلات غير المحفوظة',
              style: AppTextStyles.bodySmallFor(context).copyWith(
                  color: AppColors.warningFor(context),
                  fontWeight: FontWeight.w600),
            ),
        ],
      ),
    );
  }

  Widget _buildPendingBar() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3, vertical: AppDimens.s2),
      color: AppColors.surfaceFor(context),
      child: Row(
        children: [
          Icon(Icons.pending_actions,
              size: 18, color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              'يوجد $_pendingCount تعديلاً معلّقاً لم يُحفظ بعد',
              style: AppTextStyles.bodySmallFor(context).copyWith(
                  color: AppColors.warningFor(context),
                  fontWeight: FontWeight.w600),
            ),
          ),
          TextButton.icon(
            onPressed: _isSaving
                ? null
                : () {
                    _discardEdits();
                    AppToast.info(context, 'تم التراجع عن التعديلات');
                  },
            icon: const Icon(Icons.undo, size: 18),
            label: const Text('تراجع عن التعديلات'),
          ),
          const SizedBox(width: AppDimens.s2),
          ElevatedButton.icon(
            onPressed: _isSaving ? null : _save,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, AppDimens.minTouchTarget),
            ),
            icon: _isSaving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.save_outlined, size: 18),
            label: const Text('حفظ التعديلات'),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid() {
    final canEdit = _canEdit();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s3, AppDimens.s2, AppDimens.s3, AppDimens.s2),
      child: Column(
        children: [
          Expanded(
            child: AppTable<Map<String, dynamic>>(
              expand: true,
              columns: const [
                AppTableColumn(
                    label: 'الفاتورة',
                    key: 'invoice_number',
                    flex: 2,
                    tooltip: 'رقم الفاتورة'),
                AppTableColumn(
                    label: 'التاريخ',
                    key: 'invoice_date',
                    flex: 2,
                    tooltip: 'تاريخ الفاتورة'),
                AppTableColumn(
                    label: 'العميل',
                    key: 'customer_name',
                    flex: 3,
                    tooltip: 'اسم العميل'),
                AppTableColumn(
                    label: 'الفرع',
                    key: 'branch_name',
                    flex: 2,
                    tooltip: 'فرع العميل'),
                AppTableColumn(
                    label: 'الصنف',
                    key: 'product_name',
                    flex: 4,
                    tooltip: 'اسم الصنف — تعديل تعريفي يُسجَّل في سجل التدقيق'),
                AppTableColumn(
                    label: 'المرجع',
                    key: 'reference',
                    flex: 2,
                    tooltip: 'مرجع السطر الإداري — بلا أثر مالي'),
                AppTableColumn(
                    label: 'الكمية',
                    key: 'quantity',
                    flex: 2,
                    numeric: true,
                    tooltip: 'الكمية — لا تُقبل صفراً أو أقل'),
                AppTableColumn(
                    label: 'السعر',
                    key: 'unit_price',
                    flex: 2,
                    numeric: true,
                    tooltip: 'سعر الوحدة بعملة الفاتورة'),
                AppTableColumn(
                    label: 'الخصم',
                    key: 'discount_amount',
                    flex: 2,
                    numeric: true,
                    tooltip: 'خصم السطر — لا يتجاوز إجمالي السطر'),
                AppTableColumn(
                    label: 'الصافي',
                    key: 'net',
                    flex: 2,
                    numeric: true,
                    tooltip: 'صافي السطر بعد الخصم'),
                AppTableColumn(
                    label: 'البيان',
                    key: 'notes',
                    flex: 3,
                    tooltip: 'بيان السطر — بلا أثر مالي'),
                AppTableColumn(
                    label: 'الحالة', key: 'status', width: 96, tooltip: 'حالة الفاتورة'),
              ],
              rows: _rows,
              cells: (row, column) => _buildCell(row, column, canEdit),
            ),
          ),
          if (_hasMore)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.s2),
              child: TextButton.icon(
                onPressed: _isLoadingMore
                    ? null
                    : () => _load(reset: false),
                icon: _isLoadingMore
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.expand_more, size: 18),
                label: Text(_isLoadingMore
                    ? 'جارٍ التحميل…'
                    : 'تحميل سطور إضافية (${_rows.length} معروض)'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCell(
      Map<String, dynamic> row, AppTableColumn column, bool canEdit) {
    final key = column.key;
    final isPosted = row['is_posted'] == true;
    final periodClosed = row['period_closed'] == true;
    final editableFinancial = canEdit && row['editable_financial'] == true;

    switch (key) {
      case 'invoice_number':
        final status = _statusOf(row);
        return Row(
          children: [
            Flexible(
              child: Text(
                _raw(row, 'invoice_number'),
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.bodySmallFor(context)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (periodClosed) ...[
              const SizedBox(width: AppDimens.s1),
              Tooltip(
                message: 'الفترة المحاسبية مقفلة — للقراءة فقط',
                child: Icon(Icons.lock_outline,
                    size: 13, color: AppColors.textMutedFor(context)),
              ),
            ] else if (isPosted) ...[
              const SizedBox(width: AppDimens.s1),
              Tooltip(
                message: 'فاتورة مرحّلة — التعديل المالي يُسوّى بقيد تسوية',
                child: Icon(Icons.verified_outlined,
                    size: 13, color: AppColors.primaryTextFor(context)),
              ),
            ] else
              if (status != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: AppDimens.s1),
                  child: Text('•',
                      style: AppTextStyles.bodySmallFor(context)),
                ),
          ],
        );

      case 'invoice_date':
        return _plainText(_dateLabel(row), column.numeric);

      case 'customer_name':
      case 'branch_name':
        return _plainText(_raw(row, key), column.numeric);

      case 'product_name':
        // تعديل تعريفي: متاح دائماً (editable_meta = True) حتى بعد الترحيل.
        return _editableText(row, 'product_name',
            enabled: canEdit, numeric: column.numeric);

      case 'reference':
        return _editableText(row, 'reference',
            enabled: canEdit, numeric: column.numeric);

      case 'notes':
        return _editableText(row, 'notes',
            enabled: canEdit, numeric: column.numeric);

      case 'quantity':
        return _editableNumber(row, 'quantity',
            enabled: editableFinancial, numeric: true);

      case 'unit_price':
        return _editableNumber(row, 'unit_price',
            enabled: editableFinancial, numeric: true);

      case 'discount_amount':
        return _editableNumber(row, 'discount_amount',
            enabled: editableFinancial, numeric: true);

      case 'net':
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: Text(
                formatMoneyCurrency(row['net'],
                    currency: row['currency']?.toString()),
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.moneyCellFor(context).copyWith(
                    color: AppColors.totalAccentFor(context),
                    fontWeight: FontWeight.w700),
              ),
            ),
          ],
        );

      case 'status':
        final status = _statusOf(row);
        if (status == null) {
          return Text(_raw(row, 'invoice_status'),
              style: AppTextStyles.bodySmallFor(context));
        }
        return Align(
          // اتجاهيّ: شريحة الحالة تبدأ من طرف السطر في لغة الواجهة.
          alignment: AlignmentDirectional.centerStart,
          child: StatusChip(status: status.code, dense: true),
        );

      default:
        return _plainText(_raw(row, key), column.numeric);
    }
  }

  AppStatus? _statusOf(Map<String, dynamic> row) {
    final raw = row['invoice_status']?.toString();
    if (raw == null || raw.isEmpty) return null;
    for (final status in AppStatus.values) {
      if (status.code == raw) return status;
    }
    return null;
  }

  String _dateLabel(Map<String, dynamic> row) {
    final raw = row['invoice_date']?.toString() ?? '';
    if (raw.length >= 10) return raw.substring(0, 10).replaceAll('-', '/');
    return raw;
  }

  Widget _plainText(String text, bool numeric) {
    return Text(
      text.isEmpty ? '—' : text,
      overflow: TextOverflow.ellipsis,
      textAlign: numeric ? TextAlign.end : TextAlign.start,
      style: AppTextStyles.bodySmallFor(context),
    );
  }

  Widget _editableField({
    required Map<String, dynamic> row,
    required String field,
    required bool enabled,
    required bool numeric,
    required String initial,
  }) {
    final controller = _editor(row, field, initial);
    final pending = _pending[row['line_id']]?.valueOf(field) != null;
    return Container(
      decoration: BoxDecoration(
        // لون هادئ وواضح للخلية المعدّلة — لا صارخ ولا مبهم.
        color: pending ? AppColors.totalContainerFor(context) : null,
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(
          color: pending
              ? AppColors.primaryTextFor(context)
              : (enabled
                  ? AppColors.borderFor(context)
                  : Colors.transparent),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s1),
      child: TextField(
        controller: controller,
        enabled: enabled,
        keyboardType: numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        textAlign: numeric ? TextAlign.center : TextAlign.start,
        style: AppTextStyles.bodySmallFor(context).copyWith(
            color: AppColors.fieldTextFor(context),
            fontWeight: pending ? FontWeight.w700 : FontWeight.w400),
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(vertical: AppDimens.s2),
        ),
        onChanged: (value) => _edit(row, field, value),
      ),
    );
  }

  Widget _editableText(Map<String, dynamic> row, String field,
      {required bool enabled, required bool numeric}) {
    return _editableField(
      row: row,
      field: field,
      enabled: enabled,
      numeric: numeric,
      initial: _raw(row, field),
    );
  }

  Widget _editableNumber(Map<String, dynamic> row, String field,
      {required bool enabled, required bool numeric}) {
    if (!enabled) {
      // فترة مقفلة أو فاتورة مرحّلة ⇒ قراءة فقط بصرامة.
      final locked = row['period_closed'] == true || row['is_posted'] == true;
      return Tooltip(
        message: locked
            ? 'مالي مقفل — لا يمكن تعديل الكمية/السعر/الخصم'
            : 'لا تملك صلاحية التعديل',
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: Text(
                _raw(row, field),
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: AppTextStyles.moneyCellFor(context).copyWith(
                    color: AppColors.textMutedFor(context)),
              ),
            ),
            const SizedBox(width: AppDimens.s1),
            Icon(Icons.lock_outline,
                size: 12, color: AppColors.textMutedFor(context)),
          ],
        ),
      );
    }
    return _editableField(
      row: row,
      field: field,
      enabled: true,
      numeric: numeric,
      initial: _raw(row, field),
    );
  }

  bool _canEdit() {
    final auth = context.watch<AuthProvider>();
    return auth.isSuperAdmin ||
        auth.hasPermission('invoicing.edit_invoice') ||
        auth.hasPermission('modify_draft');
  }
}

/// تعديلات معلّقة لسطر واحد. كل حقل يبقى `null` ما لم يعدّله المستخدم فعلاً.
class _PendingLine {
  String? quantity;
  String? unitPrice;
  String? discountAmount;
  String? notes;
  String? reference;
  String? productName;

  bool get isEmpty =>
      quantity == null &&
      unitPrice == null &&
      discountAmount == null &&
      notes == null &&
      reference == null &&
      productName == null;

  int get count {
    var total = 0;
    for (final value in [quantity, unitPrice, discountAmount, notes, reference, productName]) {
      if (value != null) total++;
    }
    return total;
  }

  String? valueOf(String field) {
    switch (field) {
      case 'quantity':
        return quantity;
      case 'unit_price':
        return unitPrice;
      case 'discount_amount':
        return discountAmount;
      case 'notes':
        return notes;
      case 'reference':
        return reference;
      case 'product_name':
        return productName;
      default:
        return null;
    }
  }

  void set(String field, String value) {
    switch (field) {
      case 'quantity':
        quantity = value;
        break;
      case 'unit_price':
        unitPrice = value;
        break;
      case 'discount_amount':
        discountAmount = value;
        break;
      case 'notes':
        notes = value;
        break;
      case 'reference':
        reference = value;
        break;
      case 'product_name':
        productName = value;
        break;
    }
  }

  void clear(String field) {
    switch (field) {
      case 'quantity':
        quantity = null;
        break;
      case 'unit_price':
        unitPrice = null;
        break;
      case 'discount_amount':
        discountAmount = null;
        break;
      case 'notes':
        notes = null;
        break;
      case 'reference':
        reference = null;
        break;
      case 'product_name':
        productName = null;
        break;
    }
  }
}
