// ============================================================================
// ProjectAccountingScreen — مساحة محاسبة المشروع (لوحة / التكاليف / الفوترة)
// ============================================================================
// • التحميل بالتوازي (Future.wait) بدل ثلاث رحلات متتابعة.
// • كل فشل يُعرض بموضعه: اللوحة ← ErrorState مع إعادة محاولة، والتبويبان
//   الآخران يعرضان سببهما داخل التبويب دون إسقاط الشاشة كلها.
// • إشعارات الفشل حمراء (كانت خضراء بالخطأ).
// • الأرقام والعملات باتجاه LTR + أرقام جدولية، والنسب بلا فواصل آلاف.
// • الرموز الإنجليزية (source_type / cost_category / status) تُترجم للعربية.
// ============================================================================

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/loading_state.dart';

/// مساحة عمل محاسبة المشروع.
/// التبويبات:
///  * لوحة: مؤشرات من `/api/projects/{id}/dashboard`.
///  * التكاليف: قيود من `/api/projects/{id}/costs` + نموذج تسجيل.
///  * الفوترة: `/api/projects/{id}/billing-schedule` + إجراء الفوترة.
class ProjectAccountingScreen extends StatefulWidget {
  const ProjectAccountingScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<ProjectAccountingScreen> createState() =>
      _ProjectAccountingScreenState();
}

class _ProjectAccountingScreenState extends State<ProjectAccountingScreen>
    with SingleTickerProviderStateMixin {
  static const String _permViewCosts = 'project.view_costs';
  static const String _permRecognize = 'project.recognize_revenue';
  static const String _permInvoice = 'project.generate_invoice';

  static const Map<String, String> _sourceTypeLabels = {
    'expense': 'مصروف',
    'purchase': 'شراء',
    'payroll': 'رواتب',
    'inventory': 'مخزون',
    'misc': 'أخرى',
  };

  static const Map<String, String> _categoryLabels = {
    'labour': 'عمالة',
    'material': 'مواد',
    'overhead': 'تكاليف عامة',
    'misc': 'متنوع',
  };

  static const Map<String, String> _statusLabels = {
    'planning': 'تخطيط',
    'active': 'نشط',
    'on_hold': 'معلّق',
    'completed': 'مكتمل',
    'cancelled': 'ملغي',
    'archived': 'مؤرشف',
  };

  static const Map<String, String> _milestoneStatusLabels = {
    'pending': 'بالانتظار',
    'ready': 'جاهزة للفوترة',
    'billed': 'مفوترة',
    'paid': 'مدفوعة',
    'cancelled': 'ملغاة',
  };

  final ApiService _api = ApiService();
  late final TabController _tab;

  Map<String, dynamic>? _dashboard;
  List<Map<String, dynamic>> _costs = [];
  Map<String, dynamic>? _billing;
  String? _dashboardError;
  String? _costsError;
  String? _billingError;
  bool _isLoading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 3, vsync: this)..addListener(_onTabChanged);
    _load();
  }

  @override
  void dispose() {
    _tab.removeListener(_onTabChanged);
    _tab.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    // شريط الإجراء العائم يتبع التبويب (كان لا يتحدّث عند السحب).
    if (mounted) setState(() {});
  }

  // =========================================================================
  // الصلاحيات
  // =========================================================================

  bool _can(String permission) {
    try {
      final auth = context.read<AuthProvider>();
      if (auth.user == null) return true;
      return auth.isSuperAdmin || auth.hasPermission(permission);
    } catch (_) {
      return true;
    }
  }

  // =========================================================================
  // التحميل
  // =========================================================================

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _dashboardError = null;
      _costsError = null;
      _billingError = null;
    });

    final id = widget.projectId;

    // الثلاثة بالتوازي — كل واحد يعزل خطأه حتى لا يُسقط الآخرين.
    final results = await Future.wait<Object?>([
      _fetch(() => _api.get('projects/$id/dashboard')),
      _fetch(() => _api.get('projects/$id/costs')),
      _fetch(() => _api.get('projects/$id/billing-schedule')),
    ]);

    if (!mounted) return;

    final dash = results[0];
    final costs = results[1];
    final billing = results[2];

    setState(() {
      if (dash is Map) {
        _dashboard = Map<String, dynamic>.from(dash);
      } else if (dash is String) {
        _dashboardError = dash;
      }

      if (costs is Map) {
        final items = costs['items'];
        _costs = items is List
            ? items
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];
      } else if (costs is String) {
        _costsError = costs;
      }

      if (billing is Map) {
        _billing = Map<String, dynamic>.from(billing);
      } else if (billing is String) {
        _billingError = billing;
      }

      _isLoading = false;
    });
  }

  /// يعيد الخريطة عند النجاح، أو نص الخطأ المُنقّى عند الفشل.
  Future<Object?> _fetch(Future<Map<String, dynamic>> Function() call) async {
    try {
      final response = await call();
      final data = response['data'] ?? response;
      if (data is Map) return Map<String, dynamic>.from(data);
      return data?.toString() ?? '';
    } catch (e) {
      return ErrorUtils.sanitize(e);
    }
  }

  // =========================================================================
  // القيم المساعدة
  // =========================================================================

  double _num(dynamic v) =>
      v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);

  String _money(dynamic value) {
    try {
      return formatMoney(value);
    } catch (_) {
      return '0';
    }
  }

  /// النسبة بلا فواصل آلاف حتى لا تُقرأ كمبلغ.
  String _pct(dynamic value) =>
      '${formatMoney(value ?? 0, decimals: 1, grouping: false)}%';

  String _sourceLabel(dynamic code) =>
      _sourceTypeLabels['${code ?? ''}'] ?? '${code ?? '—'}';

  String _categoryLabel(dynamic code) =>
      _categoryLabels['${code ?? ''}'] ?? '${code ?? '—'}';

  String _statusLabel(dynamic code) =>
      _statusLabels['${code ?? ''}'] ?? '${code ?? '—'}';

  String _milestoneStatus(dynamic code) =>
      _milestoneStatusLabels['${code ?? ''}'] ?? '${code ?? '—'}';

  String _dateOf(dynamic raw) {
    final value = '${raw ?? ''}'.split('T').first;
    return value.isEmpty || value == 'null' ? '—' : value;
  }

  Widget _numeric(
    String value, {
    TextStyle? style,
    TextAlign? align,
    int maxLines = 1,
  }) {
    return Text(
      value,
      textDirection: TextDirection.ltr,
      textAlign: align ?? TextAlign.start,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style ?? AppTextStyles.moneyCellFor(context),
    );
  }

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      AppToast.error(context, message);
    } else {
      AppToast.success(context, message);
    }
  }

  // =========================================================================
  // تسجيل تكلفة
  // =========================================================================

  Future<void> _captureCost() async {
    final sourceCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    final descriptionCtrl = TextEditingController();
    String sourceType = 'expense';
    String category = 'misc';

    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('تسجيل تكلفة على المشروع'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: sourceType,
                  decoration: const InputDecoration(labelText: 'المصدر'),
                  items: _sourceTypeLabels.entries
                      .map((e) => DropdownMenuItem(
                          value: e.key, child: Text(e.value)))
                      .toList(),
                  onChanged: (v) =>
                      setDlg(() => sourceType = v ?? 'expense'),
                ),
                const SizedBox(height: AppDimens.s3),
                TextField(
                  controller: sourceCtrl,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'معرّف المستند المصدر',
                    helperText: 'رقم المصروف أو أمر الشراء المرتبط',
                  ),
                ),
                const SizedBox(height: AppDimens.s3),
                TextField(
                  controller: amountCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'المبلغ'),
                ),
                const SizedBox(height: AppDimens.s3),
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(labelText: 'فئة التكلفة'),
                  items: _categoryLabels.entries
                      .map((e) => DropdownMenuItem(
                          value: e.key, child: Text(e.value)))
                      .toList(),
                  onChanged: (v) => setDlg(() => category = v ?? 'misc'),
                ),
                const SizedBox(height: AppDimens.s3),
                TextField(
                  controller: descriptionCtrl,
                  decoration:
                      const InputDecoration(labelText: 'وصف (اختياري)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textMutedFor(ctx),
              ),
              child: const Text('إلغاء'),
            ),
            AppButton(
              label: 'تسجيل',
              variant: AppButtonVariant.success,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ),
    );

    final sourceId = sourceCtrl.text.trim();
    final amountText = amountCtrl.text.trim();
    final description = descriptionCtrl.text.trim();
    sourceCtrl.dispose();
    amountCtrl.dispose();
    descriptionCtrl.dispose();

    if (submitted != true || !mounted) return;
    final amount = double.tryParse(amountText.replaceAll(',', '')) ?? 0;
    if (amount <= 0 || sourceId.isEmpty) {
      _snack('أدخل معرّف مستند ومبلغاً موجباً', isError: true);
      return;
    }

    setState(() => _busy = true);
    try {
      await _api.post('projects/${widget.projectId}/costs', data: {
        'source_type': sourceType,
        'source_id': sourceId,
        'amount': amount,
        'cost_category': category,
        if (description.isNotEmpty) 'description': description,
      });
      if (!mounted) return;
      _snack('تم تسجيل التكلفة');
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack(ErrorUtils.sanitize(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // =========================================================================
  // الفوترة
  // =========================================================================

  Future<void> _bill(Map<String, dynamic> ms) async {
    final invCtrl = TextEditingController();
    String? validationError;

    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('فوترة: ${ms['name'] ?? ''}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'النسبة: ${_pct(ms['billing_percent'])} · '
                'المبلغ: ${_money(_num(ms['billing_amount']))}',
                style: AppTextStyles.bodySmallFor(ctx),
              ),
              const SizedBox(height: AppDimens.s3),
              TextField(
                controller: invCtrl,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'رقم الفاتورة',
                  errorText: validationError,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.textMutedFor(ctx),
              ),
              child: const Text('إلغاء'),
            ),
            AppButton(
              label: 'فوترة',
              variant: AppButtonVariant.success,
              onPressed: () {
                if (invCtrl.text.trim().isEmpty) {
                  setDlg(() => validationError = 'رقم الفاتورة مطلوب');
                  return;
                }
                Navigator.pop(ctx, true);
              },
            ),
          ],
        ),
      ),
    );

    final invoice = invCtrl.text.trim();
    invCtrl.dispose();

    if (submitted != true || invoice.isEmpty || !mounted) return;

    setState(() => _busy = true);
    try {
      await _api.post(
        'projects/${widget.projectId}/milestones/${ms['id']}/bill',
        data: {'invoice_number': invoice},
      );
      if (!mounted) return;
      _snack('تمت الفوترة');
      await _load();
    } catch (e) {
      if (!mounted) return;
      _snack(ErrorUtils.sanitize(e), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // =========================================================================
  // البناء
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    final canCapture = _can(_permViewCosts);
    return Scaffold(
      appBar: AppBar(
        title: const Text('محاسبة المشروع'),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'تحديث البيانات',
            icon: const Icon(Icons.refresh),
            onPressed: _isLoading ? null : _load,
          ),
        ],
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
      floatingActionButton: (_tab.index == 1 && canCapture)
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _captureCost,
              icon: const Icon(Icons.add),
              label: const Text('تكلفة'),
              tooltip: 'تسجيل تكلفة على المشروع',
            )
          : null,
    );
  }

  Widget _buildBody() {
    if (_isLoading && _dashboard == null) return const LoadingState();
    if (_dashboardError != null && _dashboard == null) {
      return ErrorState(
        title: 'تعذّر تحميل لوحة المشروع',
        message: _dashboardError,
        hint: 'تحقق من الاتصال ثم أعد المحاولة.',
        onRetry: _load,
      );
    }
    return TabBarView(
      controller: _tab,
      children: [_dashboardTab(), _costsTab(), _billingTab()],
    );
  }

  /// شريط خطأ داخلي للتبويبات — يوضّح السبب دون إسقاط بقية الشاشة.
  Widget _inlineError(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.s3),
      padding: const EdgeInsets.all(AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.dangerContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline,
              size: 18, color: AppColors.dangerFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              message,
              style: AppTextStyles.bodySmallFor(context)
                  .copyWith(color: AppColors.dangerFor(context)),
            ),
          ),
          TextButton(
            onPressed: _isLoading ? null : _load,
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- dashboard
  Widget _dashboardTab() {
    final d = _dashboard ?? {};
    final proj = (d['project'] as Map?) ?? const {};
    final breakdown = ((d['cost_breakdown'] as List?) ?? [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final currency = '${proj['budget_currency'] ?? ''}';

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          Text(
            '${proj['name'] ?? ''} (${proj['code'] ?? ''})',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.titleMediumFor(context)
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('الحالة: ', style: AppTextStyles.bodySmallFor(context)),
              Text(
                _statusLabel(proj['status']),
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textFor(context),
                ),
              ),
              if (currency.isNotEmpty) ...[
                const SizedBox(width: AppDimens.s2),
                Text('· العملة: ',
                    style: AppTextStyles.bodySmallFor(context)),
                _numeric(
                  currency,
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.textFor(context),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Row(children: [
            _kpi('قيمة العقد', _money(_num(d['contract_amount'])),
                currency: currency),
            _kpi('المُنفق', _money(_num(d['incurred_cost'])),
                currency: currency, color: AppColors.warningFor(context)),
          ]),
          const SizedBox(height: AppDimens.s2),
          Row(children: [
            _kpi('قيد التنفيذ (WIP)', _money(_num(d['wip_balance'])),
                currency: currency, color: AppColors.infoFor(context)),
            _kpi('مفوتر حتى الآن', _money(_num(d['billed_to_date'])),
                currency: currency, color: AppColors.successFor(context)),
          ]),
          const SizedBox(height: AppDimens.s2),
          Row(children: [
            _kpi('متبقي الفوترة', _money(_num(d['billing_remaining'])),
                currency: currency, color: AppColors.warningFor(context)),
            _kpi('تكاليف مسجّلة', '${breakdown.length}',
                hint: 'فئة'),
          ]),
          const Divider(height: 24),
          Row(
            children: [
              const Expanded(
                child: Text('تفصيل التكاليف',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              if (breakdown.isNotEmpty)
                Text(
                  'المعروض ${breakdown.length}',
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontFeatures: kTabularFigures,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (breakdown.isEmpty)
            EmptyState(
              icon: Icons.receipt_long,
              title: 'لا توجد تكاليف',
              message: 'لم تُسجَّل تكاليف على هذا المشروع بعد. '
                  'سجّلها من تبويب «التكاليف».',
              actionLabel: _can(_permViewCosts) ? 'تسجيل تكلفة' : null,
              onAction: _can(_permViewCosts) ? _captureCost : null,
            ),
          ...breakdown.map((b) => Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.s3, vertical: AppDimens.s2),
                  child: Row(
                    children: [
                      Icon(Icons.receipt_outlined,
                          size: 18, color: AppColors.warningFor(context)),
                      const SizedBox(width: AppDimens.s2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _categoryLabel(b['cost_category']),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodyMediumFor(context)
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                            Text(
                              '${_sourceLabel(b['source_type'])} · '
                              'عدد القيود: ${b['count'] ?? 0}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodySmallFor(context),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppDimens.s2),
                      _numeric(
                        '${_money(_num(b['total']))}'
                        '${currency.isEmpty ? '' : ' $currency'}',
                        align: TextAlign.end,
                        style: AppTextStyles.moneyCellFor(context),
                      ),
                    ],
                  ),
                ),
              )),
        ],
      ),
    );
  }

  Widget _kpi(
    String label,
    String value, {
    Color? color,
    String? hint,
    String currency = '',
  }) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: AppDimens.s2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmallFor(context).copyWith(
                fontSize: 11,
                color: AppColors.textMutedFor(context),
              ),
            ),
            const SizedBox(height: 4),
            _numeric(
              currency.isEmpty ? (hint == null ? value : '$value $hint') :
                  '$value $currency',
              style: AppTextStyles.moneyCellFor(context).copyWith(
                fontSize: 13,
                color: color ?? AppColors.textFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- costs
  Widget _costsTab() {
    if (_costsError != null && _costs.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _inlineError('تعذّر تحميل قيود التكلفة: $_costsError'),
        ],
      );
    }
    if (_costs.isEmpty) {
      return EmptyState(
        icon: Icons.payments,
        title: 'لا توجد قيود تكلفة',
        message: 'سجّل تكلفة من الزر أسفل الشاشة لربطها بهذا المشروع.',
        actionLabel: _can(_permViewCosts) ? 'تسجيل تكلفة' : null,
        onAction: _can(_permViewCosts) ? _captureCost : null,
      );
    }

    // الأحدث أولاً (الخادم يعيدها بحسب تاريخ القيد تصاعدياً).
    final rows = List<Map<String, dynamic>>.of(_costs)
      ..sort((a, b) {
        final da = DateTime.tryParse('${a['transaction_date'] ?? ''}');
        final db = DateTime.tryParse('${b['transaction_date'] ?? ''}');
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return db.compareTo(da);
      });
    final total = rows.fold<double>(0, (sum, c) => sum + _num(c['amount']));

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 96, top: 8),
        itemCount: rows.length + 1,
        itemBuilder: (ctx, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Text(
                    'إجمالي القيود: ',
                    style: AppTextStyles.bodySmallFor(context),
                  ),
                  _numeric(
                    _money(total),
                    style: AppTextStyles.moneyCellFor(context),
                  ),
                  const Spacer(),
                  Text(
                    'المعروض ${rows.length}',
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontFeatures: kTabularFigures,
                      color: AppColors.textMutedFor(context),
                    ),
                  ),
                ],
              ),
            );
          }

          final c = rows[i - 1];
          return ListTile(
            dense: true,
            leading: Icon(Icons.arrow_downward,
                size: 18, color: AppColors.warningFor(context)),
            title: Text(
              '${_categoryLabel(c['cost_category'])} · '
              '${_sourceLabel(c['source_type'])}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodyMediumFor(context).copyWith(fontSize: 13),
            ),
            subtitle: Text(
              '${_dateOf(c['transaction_date'])} · مستند: '
              '${c['source_id'] ?? '—'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySmallFor(context).copyWith(fontSize: 11),
            ),
            trailing: _numeric(
              _money(_num(c['amount'])),
              align: TextAlign.end,
              style: AppTextStyles.moneyCellFor(context),
            ),
            onTap: () => _showCostDetails(c),
          );
        },
      ),
    );
  }

  /// تفاصيل قيد التكلفة — إتاحة الوصول للمستند المرتبط دون مغادرة الشاشة.
  void _showCostDetails(Map<String, dynamic> cost) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تفاصيل قيد التكلفة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _row(ctx, 'الفئة', _categoryLabel(cost['cost_category'])),
            _row(ctx, 'المصدر', _sourceLabel(cost['source_type'])),
            _row(ctx, 'المستند', '${cost['source_id'] ?? '—'}'),
            _row(ctx, 'المبلغ', _money(_num(cost['amount']))),
            _row(ctx, 'التاريخ', _dateOf(cost['transaction_date'])),
            if (cost['description'] != null)
              _row(ctx, 'الوصف', '${cost['description']}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textMutedFor(ctx),
            ),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext ctx, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: AppTextStyles.bodySmallFor(ctx)
                  .copyWith(color: AppColors.textMutedFor(ctx)),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: AppTextStyles.bodyMediumFor(ctx)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- billing
  Widget _billingTab() {
    final b = _billing ?? {};
    final currency = '${(_dashboard?['project'] as Map?)?['budget_currency'] ?? ''}';
    final milestones = ((b['milestones'] as List?) ?? [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final canBill = _can(_permRecognize) || _can(_permInvoice);

    if (_billingError != null && _billing == null) {
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _inlineError('تعذّر تحميل جدول الفوترة: $_billingError'),
        ],
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          Row(children: [
            _kpi('قيمة العقد', _money(_num(b['contract_amount'])),
                currency: currency),
            _kpi('مفوتر حتى الآن', _money(_num(b['billed_to_date'])),
                currency: currency, color: AppColors.successFor(context)),
            _kpi('المتبقي', _money(_num(b['remaining'])),
                currency: currency, color: AppColors.warningFor(context)),
          ]),
          const Divider(height: 24),
          if (milestones.isEmpty)
            const EmptyState(
              icon: Icons.flag,
              title: 'لا توجد محطات فوترة',
              message: 'أضف محطات لجدول الفوترة لتتمكّن من إصدار الفواتير.',
            ),
          ...milestones.map((m) {
            final status = '${m['status'] ?? ''}';
            final billed = status == 'billed' || status == 'paid';
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              child: ListTile(
                dense: true,
                leading: Icon(
                  billed ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 20,
                  color: billed
                      ? AppColors.successFor(context)
                      : AppColors.textMutedFor(context),
                ),
                title: Text(
                  '${m['name'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyMediumFor(context).copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _numeric(
                          '${_pct(m['billing_percent'])} · '
                          '${_money(_num(m['billing_amount']))}',
                          style:
                              AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 11,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _milestoneStatus(status),
                          style:
                              AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 11,
                            color: billed
                                ? AppColors.successFor(context)
                                : AppColors.textMutedFor(context),
                          ),
                        ),
                      ],
                    ),
                    if (billed && '${m['invoice_number'] ?? ''}'.isNotEmpty)
                      Text(
                        'فاتورة: ${m['invoice_number']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySmallFor(context)
                            .copyWith(fontSize: 11),
                      ),
                  ],
                ),
                trailing: billed || !canBill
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
