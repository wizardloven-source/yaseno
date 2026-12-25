// ============================================================================
// PayrollRunDetailScreen — تفاصيل مسير الرواتب وقسائم الرواتب (RTL)
// ============================================================================
// تجلب GET /api/payroll/runs/{run_id}/items وتُظهر:
//   • مؤشرات: إجمالي الاستحقاق، مجمع الاستقطاعات، صافي المسير، عدد الموظفين.
//   • جدول بنود المسير لكل موظف مع أزرار طباعة القسيمة.
//   • اعتماد المسير (POST /api/payroll/runs/{run_id}/approve) عند الحاجة.
// ============================================================================

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../../services/api_service.dart';
import '../../../services/pdf_payslip_service.dart';
import '../../../services/print_dispatch.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/money_utils.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_table.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_state.dart';

class PayrollRunDetailScreen extends StatefulWidget {
  final String runId;

  const PayrollRunDetailScreen({super.key, required this.runId});

  @override
  State<PayrollRunDetailScreen> createState() => _PayrollRunDetailScreenState();
}

class _PayrollRunDetailScreenState extends State<PayrollRunDetailScreen> {
  final _api = ApiService();
  final _searchController = TextEditingController();

  bool _loading = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _run;
  List<Map<String, dynamic>> _items = const [];
  String _query = '';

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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _api.get('payroll/runs/${widget.runId}/items');
      final data = res['data'];
      if (data is! Map) throw Exception('استجابة غير متوقعة من النظام');
      final map = Map<String, dynamic>.from(data);
      final raw = map['items'];
      final items = raw is List
          ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _run = map;
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _items;
    return _items.where((i) {
      final name = (i['employee_name'] ?? '').toString().toLowerCase();
      final code = (i['employee_code'] ?? '').toString().toLowerCase();
      return name.contains(q) || code.contains(q);
    }).toList();
  }

  Decimal get _totalGross =>
      _items.fold(Decimal.zero, (a, i) => a + parseMoneyOrZero(i['gross_pay']));
  Decimal get _totalNet =>
      _items.fold(Decimal.zero, (a, i) => a + parseMoneyOrZero(i['net_pay']));
  Decimal get _totalDeduct => _items.fold(
      Decimal.zero, (a, i) => a + parseMoneyOrZero(i['total_deductions']));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.scaffoldFor(context),
      body: _loading
          ? const Padding(padding: EdgeInsets.all(AppDimens.s4), child: LoadingState(skeletonLines: 4, message: 'جارٍ تحميل تفاصيل المسير...'))
          : _error != null
              ? _buildError()
              : _buildContent(context),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.s5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined,
                size: 40, color: AppColors.dangerFor(context)),
            const SizedBox(height: AppDimens.s3),
            Text('تعذّر تحميل المسير',
                style: AppTextStyles.titleSmallFor(context)
                    .copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: AppDimens.s2),
            Text(_error!,
                style: AppTextStyles.bodySmallFor(context),
                textAlign: TextAlign.center),
            const SizedBox(height: AppDimens.s4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: () => context.go('/payroll'),
                  icon: const Icon(Icons.arrow_forward, size: 17),
                  label: const Text('العودة للرواتب'),
                ),
                const SizedBox(width: AppDimens.s2),
                FilledButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh, size: 17),
                  label: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final run = _run!;
    final status = (run['status'] ?? '').toString();
    final canApprove = status != 'posted' && status != 'approved';

    return Column(
      children: [
        _buildHeader(context, run, status, canApprove),
        Expanded(
          child: _items.isEmpty
              ? EmptyState(
                  icon: Icons.receipt_long_outlined,
                  title: 'المسير لا يحتوي بنوداً',
                  message:
                      'لم تُولَّد بنود هذا المسير بعد. ارجع لشاشة الرواتب وولّد '
                      'المسير للفترة المطلوبة.',
                  actionLabel: 'العودة للرواتب',
                  onAction: () => context.go('/payroll'),
                )
              : _buildBody(context, run),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context, Map<String, dynamic> run,
      String status, bool canApprove) {
    final auth = context.watch<AuthProvider>();
    final canPost = auth.isSuperAdmin ||
        auth.hasPermission('payroll.approve') ||
        auth.hasPermission('view_payroll');

    return Container(
      padding: const EdgeInsets.fromLTRB(
          AppDimens.s5, AppDimens.s4, AppDimens.s5, AppDimens.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'رجوع',
                onPressed: () => context.canPop()
                    ? context.pop()
                    : context.go('/payroll'),
                icon: const Icon(Icons.arrow_forward, size: 20),
              ),
              const SizedBox(width: AppDimens.s2),
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.isDark(context)
                      ? AppColors.darkPrimaryContainer
                      : AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                ),
                child: Icon(Icons.receipt_long_outlined,
                    size: 20, color: AppColors.primaryTextFor(context)),
              ),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            (run['payrun_number'] ?? 'مسير رواتب').toString(),
                            style: AppTextStyles.headlineSmallFor(context)
                                .copyWith(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: AppDimens.s2),
                        _statusPill(context, status),
                      ],
                    ),
                    Text(
                      'الفترة ${run['period'] ?? '—'} · ${_items.length} موظفاً',
                      style: AppTextStyles.bodySmallFor(context),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: _items.isEmpty ? null : () => _printAll(run),
                icon: const Icon(Icons.print_outlined, size: 17),
                label: const Text('طباعة الكشف'),
              ),
              if (canApprove && canPost) ...[
                const SizedBox(width: AppDimens.s2),
                FilledButton.icon(
                  onPressed: _busy ? null : () => _approve(run),
                  icon: _busy
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.check_circle_outline, size: 17),
                  label: const Text('اعتماد المسير'),
                ),
              ],
              const SizedBox(width: AppDimens.s2),
              IconButton(
                tooltip: 'تحديث',
                onPressed: _busy ? null : _load,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          Row(
            children: [
              Expanded(
                  child: _kpi(context, 'إجمالي الاستحقاق',
                      formatMoneyCurrency(_totalGross),
                      Icons.payments_outlined, AppColors.primaryTextFor(context))),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                  child: _kpi(context, 'إجمالي الاستقطاعات',
                      formatMoneyCurrency(_totalDeduct),
                      Icons.remove_circle_outline,
                      AppColors.dangerFor(context))),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                  child: _kpi(context, 'صافي المسير',
                      formatMoneyCurrency(_totalNet),
                      Icons.account_balance_wallet_outlined,
                      AppColors.successFor(context))),
              const SizedBox(width: AppDimens.s3),
              Expanded(
                  child: _kpi(
                      context,
                      'عدد الموظفين',
                      '${_items.length}',
                      Icons.groups_outlined,
                      AppColors.textMutedFor(context))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, Map<String, dynamic> run) {
    return Padding(
      padding:
          const EdgeInsets.fromLTRB(AppDimens.s5, 0, AppDimens.s5, AppDimens.s4),
      child: Column(
        children: [
          AppTableToolbar(
            searchController: _searchController,
            searchHint: 'بحث بالموظف أو الرقم الوظيفي...',
            onSearchChanged: (v) => setState(() => _query = v),
            onPrint: () => _printAll(run),
            actions: [
              OutlinedButton.icon(
                onPressed: () => _printAll(run),
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                label: const Text('كشف PDF'),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s3),
          Expanded(
            child: AppTable<Map<String, dynamic>>(
              expand: true,
              columns: const [
                AppTableColumn(label: 'الرقم الوظيفي', key: 'code', width: 130),
                AppTableColumn(label: 'الموظف', key: 'name', flex: 3),
                AppTableColumn(
                    label: 'الأساسي', key: 'basic', flex: 1, numeric: true),
                AppTableColumn(
                    label: 'البدلات', key: 'allow', flex: 1, numeric: true),
                AppTableColumn(
                    label: 'المكافآت', key: 'bonus', flex: 1, numeric: true),
                AppTableColumn(
                    label: 'السلف', key: 'adv', flex: 1, numeric: true),
                AppTableColumn(
                    label: 'خصومات', key: 'other', flex: 1, numeric: true),
                AppTableColumn(
                    label: 'الصافي', key: 'net', flex: 1, numeric: true),
                AppTableColumn(label: 'قسيمة', key: 'actions', width: 76),
              ],
              rows: _filtered,
              emptyPlaceholder: Text('لا يوجد موظفون مطابقون لـ «$_query»',
                  style: AppTextStyles.bodySmallFor(context)),
              cells: (row, col) {
                switch (col.key) {
                  case 'code':
                    return Text((row['employee_code'] ?? '—').toString(),
                        style: AppTextStyles.bodySmallFor(context));
                  case 'name':
                    return Text(
                      (row['employee_name'] ?? row['employee_code'] ?? '—')
                          .toString(),
                      style: AppTextStyles.bodyMediumFor(context)
                          .copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    );
                  case 'basic':
                    return Text(formatMoney(row['basic_salary'] ?? 0),
                        style: AppTextStyles.moneyCellFor(context));
                  case 'allow':
                    return Text(formatMoney(row['allowances_amount'] ?? 0),
                        style: AppTextStyles.moneyCellFor(context));
                  case 'bonus':
                    return Text(formatMoney(row['bonus_amount'] ?? 0),
                        style: AppTextStyles.moneyCellFor(context));
                  case 'adv':
                    return Text(formatMoney(row['advances_deducted'] ?? 0),
                        style: AppTextStyles.moneyCellFor(context)
                            .copyWith(color: AppColors.warningFor(context)));
                  case 'other':
                    return Text(formatMoney(row['other_deductions'] ?? 0),
                        style: AppTextStyles.moneyCellFor(context)
                            .copyWith(color: AppColors.dangerFor(context)));
                  case 'net':
                    return Text(
                      formatMoney(row['net_pay'] ?? 0),
                      style: AppTextStyles.moneyCellFor(context).copyWith(
                          fontWeight: FontWeight.w700,
                          color: AppColors.successFor(context)),
                    );
                  case 'actions':
                    return Tooltip(
                      message: 'طباعة قسيمة الراتب',
                      child: IconButton(
                        iconSize: 17,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _printOne(run, row),
                        icon: const Icon(Icons.print_outlined, size: 17),
                      ),
                    );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpi(BuildContext context, String label, String value, IconData icon,
      Color color) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label,
                    style: AppTextStyles.labelSmall.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMutedFor(context)),
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(value,
                style: AppTextStyles.moneyCellFor(context).copyWith(
                    fontSize: 15, fontWeight: FontWeight.w700, color: color)),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(BuildContext context, String status) {
    final (Color bg, Color fg, String label) = switch (status) {
      'posted' => (
          AppColors.successContainerFor(context),
          AppColors.successFor(context),
          'مُرحّل'
        ),
      'approved' => (
          AppColors.successContainerFor(context),
          AppColors.successFor(context),
          'معتمد'
        ),
      'draft' => (
          AppColors.warningContainerFor(context),
          AppColors.warningFor(context),
          'مسودة'
        ),
      _ => (
          AppColors.isDark(context)
              ? AppColors.darkSurfaceElevated
              : const Color(0xFFF1F5F9),
          AppColors.textMutedFor(context),
          status.isEmpty ? 'غير محدّد' : status
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Text(label,
          style: AppTextStyles.labelSmall
              .copyWith(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg)),
    );
  }

  // ─────────────────────────── الطباعة ───────────────────────────

  /// هوية المنشأة لترويسة القسيمة (تُحمَّل مرة لكل عملية طباعة).
  ///
  /// فشل الجلب لا يمنع الطباعة: تعود القسيمة بالاسم الافتراضي.
  Future<Map<String, String>> _companyInfo() async {
    try {
      final res = await _api.getSettings();
      final data = res['data'];
      final flat = <String, dynamic>{
        if (data is Map) ...Map<String, dynamic>.from(data),
        ...res,
      };
      String pick(String key) => '${flat[key] ?? ''}'.trim();
      return <String, String>{
        'name': pick('company_name'),
        'phone': pick('company_phone'),
        'address': pick('company_address'),
        'tax_number': pick('tax_number'),
        'logo': pick('company_logo'),
        'currency': pick('currency_code'),
        'printer': pick('print_printer_name'),
      };
    } catch (_) {
      return const <String, String>{};
    }
  }

  Future<void> _printOne(
      Map<String, dynamic> run, Map<String, dynamic> item) async {
    try {
      final company = await _companyInfo();
      final bytes = await PdfPayslipService.instance
          .generatePayslip(run: run, item: item, company: company);
      await PrintDispatch.send(
        bytes: bytes,
        documentName: 'payslip-${item['employee_code'] ?? 'employee'}',
        preferredPrinter: PrintDispatch.preferredFrom(company),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, 'تعذّرت طباعة القسيمة',
          details: ErrorUtils.sanitize(e));
    }
  }

  Future<void> _printAll(Map<String, dynamic> run) async {
    try {
      final company = await _companyInfo();
      final bytes = await PdfPayslipService.instance
          .generateAllPayslips(run: run, items: _filtered, company: company);
      await PrintDispatch.send(
        bytes: bytes,
        documentName: 'payroll-${run['payrun_number'] ?? 'run'}',
        preferredPrinter: PrintDispatch.preferredFrom(company),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(context, 'تعذّرت طباعة كشف الرواتب',
          details: ErrorUtils.sanitize(e));
    }
  }

  // ─────────────────────────── الاعتماد ───────────────────────────

  Future<void> _approve(Map<String, dynamic> run) async {
    final ok = await AppDialog.confirmPost(
      context,
      title: 'اعتماد مسير الرواتب',
      message: 'سيُعتمد المسير ${run['payrun_number'] ?? ''} وتُرحّل قيوده '
          'المحاسبية. تأكد من مراجعة الاستحقاقات والاستقطاعات أولاً.',
      confirmLabel: 'اعتماد وترحيل',
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final res = await _api.post('payroll/runs/${widget.runId}/approve', data: {
        'approved_by': 'ui',
      });
      if (!mounted) return;
      setState(() => _busy = false);
      if (res['success'] == true) {
        AppToast.success(
            context, res['message']?.toString() ?? 'تم اعتماد المسير');
        _load();
      } else {
        AppToast.error(context, res['message']?.toString() ?? 'فشل الاعتماد',
            details: (res['errors'] is List && (res['errors'] as List).isNotEmpty)
                ? (res['errors'] as List).first.toString()
                : null);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppToast.error(context, 'تعذّر اعتماد المسير',
          details: ErrorUtils.sanitize(e));
    }
  }
}

/// تنسيق تاريخ مختصر يُستخدم في الترويسة عند الحاجة.
String formatRunDate(dynamic v) {
  if (v == null) return '—';
  try {
    return DateFormat('yyyy/MM/dd').format(DateTime.parse(v.toString()));
  } catch (_) {
    return v.toString();
  }
}
