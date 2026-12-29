import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:decimal/decimal.dart';
import '../../../services/api_service.dart';
import '../../../services/api_client.dart';
import '../../../services/pdf_journal_entry_service.dart';
import '../../../services/print_dispatch.dart';
import '../../../utils/error_utils.dart';
import '../../../utils/error_logger.dart';
import '../../../utils/money_utils.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../widgets/loading_state.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/status_chip.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/ai_explain_button.dart';
import '../../widgets/entry_context_bar.dart';
import '../../../presentation/widgets/app_table.dart';

class JournalEntryDetailScreen extends StatefulWidget {
  final String entryId;

  const JournalEntryDetailScreen({super.key, required this.entryId});

  @override
  State<JournalEntryDetailScreen> createState() => _JournalEntryDetailScreenState();
}

class _JournalEntryDetailScreenState extends State<JournalEntryDetailScreen> {
  final ApiService _api = ApiService();
  Map<String, dynamic>? _entry;
  bool _isLoading = true;
  String? _error;
  String _currencySymbol = ApiService.defaultBaseCurrencySymbol;
  String _baseCurrencySymbol = ApiService.defaultBaseCurrencySymbol;
  bool _isPrinting = false;

  @override
  void initState() {
    super.initState();
    _loadBaseCurrency();
    _loadEntry();
  }

  Future<void> _loadBaseCurrency() async {
    try {
      final res = await _api.get('currency/base');
      final data = res['data'];
      if (data is Map && mounted) {
        final symbol = '${data['symbol'] ?? ApiService.defaultBaseCurrencySymbol}';
        setState(() {
          _currencySymbol = symbol;
          _baseCurrencySymbol = symbol;
        });
      }
    } catch (_) {}
  }

  /// طباعة سند القيد عبر خدمة PDF ثم `PrintDispatch` (المسار الموحَّد للطباعة).
  ///
  /// لا نستدعي `Printing.layoutPdf` هنا مباشرة: `PrintDispatch` يحترم
  /// «الطابعة الافتراضية» المحفوظة في الإعدادات ويرجع إلى حوار النظام عند
  /// غيابها أو تعذّرها.
  Future<void> _printEntry() async {
    final entry = _entry;
    if (entry == null || _isPrinting) return;
    setState(() => _isPrinting = true);
    try {
      Map<String, dynamic> settings = const {};
      try {
        settings = await _api.getSettings();
      } catch (_) {
        // تجاهل: نطبع بحوار النظام إن تعذّرت قراءة الإعدادات.
      }
      final bytes = await PdfJournalEntryService.buildJournalEntryPdf(
        entry: entry,
        currencySymbol: _currencySymbol,
      );
      await PrintDispatch.send(
        bytes: bytes,
        documentName: 'journal-entry-${entry['number'] ?? widget.entryId}',
        preferredPrinter: PrintDispatch.preferredFrom(settings),
      );
    } catch (e, s) {
      await ErrorLogger.log('journal_entry_print', e, s);
      if (!mounted) return;
      AppToast.error(
        context,
        'تعذّرت طباعة القيد',
        details: ErrorUtils.sanitize(e),
      );
    } finally {
      if (mounted) setState(() => _isPrinting = false);
    }
  }

  Future<void> _loadEntry() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final response = await _api.get('journal-entries/${widget.entryId}');
      setState(() {
        _entry = response['data'] ?? response;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = ErrorUtils.sanitize(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _postEntry() async {
    try {
      await _api.post('journal-entries/${widget.entryId}/post');
      if (mounted) {
        AppToast.success(context, 'تم ترحيل القيد بنجاح');
        _loadEntry();
      }
    } catch (e) {
      if (mounted) {
        AppToast.info(context, ErrorUtils.sanitize(e));
      }
    }
  }

  Future<void> _reverseEntry() async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('عكس القيد'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'سبب العكس', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('عكس'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null) return;
    if (reason.isEmpty) {
      if (mounted) {
        AppToast.warning(context, 'الرجاء إدخال سبب العكس');
      }
      return;
    }
    try {
      final dio = ApiClient().dio;
      await dio.post(
        '/journal-entries/${widget.entryId}/reverse',
        queryParameters: {'reason': reason.trim()},
      );
      if (mounted) {
        AppToast.warning(context, 'تم عكس القيد بنجاح');
        _loadEntry();
      }
    } catch (e) {
      if (mounted) {
        AppToast.info(context, ErrorUtils.sanitize(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('تفاصيل القيد #${widget.entryId.length > 8 ? widget.entryId.substring(0, 8) : widget.entryId}'),
        centerTitle: true,
        actions: [
          if (_entry != null)
            AiExplainButton(
              compact: true,
              recordKind: 'journal_entry',
              recordId: widget.entryId,
              summaryBuilder: () {
                final entry = _entry!;
                final lines = (entry['lines'] as List? ?? const []);
                return <String, dynamic>{
                  'number': entry['number'] ?? '',
                  'date': entry['date'] ?? '',
                  'description': entry['description'] ?? '',
                  'notes': entry['notes'] ?? '',
                  'total_debit': formatMoney(entry['total_debit']),
                  'total_credit': formatMoney(entry['total_credit']),
                  'is_posted': entry['is_posted'] == true ? 'مُرحّل' : 'مسودة',
                  'lines_count': lines.length,
                  'lines': lines.take(15).map((raw) {
                    final line = raw is Map ? raw : const <String, dynamic>{};
                    return <String, dynamic>{
                      'account': line['account_name'] ?? line['account_code'] ?? '',
                      'debit': formatMoney(line['debit']),
                      'credit': formatMoney(line['credit']),
                      'description': line['description'] ?? '',
                    };
                  }).toList(),
                };
              },
            ),
          if (_entry != null && _entry!['is_posted'] == false) ...[
            IconButton(
              icon: const Icon(Icons.send, color: AppColors.success),
              onPressed: _postEntry,
              tooltip: 'ترحيل',
            ),
            IconButton(
              icon: const Icon(Icons.undo, color: AppColors.warning),
              onPressed: _reverseEntry,
              tooltip: 'عكس',
            ),
          ],
          if (_entry != null)
            IconButton(
              icon: _isPrinting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.print_outlined),
              onPressed: _isPrinting ? null : _printEntry,
              tooltip: 'طباعة / PDF',
            ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(ErrorUtils.sanitize(_error)),
              leading: const Icon(Icons.wifi_off, color: AppColors.warning),
              actions: [
                TextButton(onPressed: _loadEntry, child: const Text('إعادة المحاولة')),
              ],
              backgroundColor: AppColors.warningContainer,
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) return const LoadingState();
    if (_entry == null) {
      return const EmptyState(
      icon: Icons.receipt_long_outlined,
      title: 'القيد غير موجود',
    );
    }

    final lines = (_entry!['lines'] ?? []) as List;
    final totalDebit = parseMoney(_entry!['total_debit']) ?? Decimal.zero;
    final totalCredit = parseMoney(_entry!['total_credit']) ?? Decimal.zero;
    final isPosted = _entry!['is_posted'] ?? false;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppDimens.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EntryContextBar(
            currency: _currencySymbol,
            debit: totalDebit,
            credit: totalCredit,
            paymentState: isPosted == true
                ? EntryPaymentState.posted
                : EntryPaymentState.draft,
            currencyDifferent:
                _currencySymbol.isNotEmpty &&
                    _baseCurrencySymbol.isNotEmpty &&
                    _currencySymbol != _baseCurrencySymbol,
            baseCurrency: _baseCurrencySymbol,
            actions: _buildSmartActions(),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppDimens.s3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      StatusChip(status: isPosted ? 'posted' : 'draft'),
                      const Spacer(),
                      if (_entry!['number'] != null)
                        Text('#${_entry!['number']}', style: Theme.of(context).textTheme.titleMedium),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _infoRow('التاريخ', _entry!['date'] ?? ''),
                  _infoRow('الوصف', _entry!['description'] ?? ''),
                  if (_entry!['notes'] != null) _infoRow('ملاحظات', _entry!['notes']),
                  _infoRow('الإصدار', '${_entry!['version'] ?? 1}'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          const Text('بنود القيد', style: AppTextStyles.headlineSmall),
          const SizedBox(height: 8),
          Card(
            child: AppTableSurface(
child: DataTable(
              columns: const [
                DataColumn(label: Text('الحساب')),
                DataColumn(label: Text('الوصف'), numeric: false),
                DataColumn(label: Text('مدين'), numeric: true),
                DataColumn(label: Text('دائن'), numeric: true),
              ],
              rows: lines.map((line) {
                return DataRow(cells: [
                  DataCell(Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text('${line['account_code'] ?? ''}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      if (line['account_name'] != null && line['account_name'].toString().isNotEmpty)
                        Text('${line['account_name']}',
                            style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
                    ],
                  )),
                  DataCell(Text('${line['description'] ?? ''}', style: const TextStyle(fontSize: 12))),
                  DataCell(Text(
                    (parseMoney(line['debit']) ?? Decimal.zero) > Decimal.zero
                        ? formatMoneyCurrency(line['debit'], currency: _currencySymbol)
                        : '-',
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  )),
                  DataCell(Text(
                    (parseMoney(line['credit']) ?? Decimal.zero) > Decimal.zero
                        ? formatMoneyCurrency(line['credit'], currency: _currencySymbol)
                        : '-',
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  )),
                ]);
              }).toList(),
            ),
),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(AppDimens.radiusCard),
            ),
            child: Row(
              children: [
                Text('إجمالي مدين: ${formatMoneyCurrency(totalDebit, currency: _currencySymbol)}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('إجمالي دائن: ${formatMoneyCurrency(totalCredit, currency: _currencySymbol)}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(width: 12),
                Icon(
                  (totalDebit - totalCredit).abs() < Decimal.parse('0.01') ? Icons.check_circle : Icons.error,
                  color: (totalDebit - totalCredit).abs() < Decimal.parse('0.01') ? AppColors.success : AppColors.danger,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text('$label:', style: const TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w500)),
          ),
          Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w500))),
        ],
      ),
    );
  }

  /// الأزرار الذكية: تُعرض فقط عند وجود ارتباط فعلي في البيانات.
  ///
  /// الخادم يُعيد `linked_invoice` (معرّف الفاتورة ورقمها) عندما يكون القيد
  /// ناتجاً من ترحيل فاتورة، ويُرفق `product_code` فقط إذا كانت كل بنود تلك
  /// الفاتورة لصنف واحد معروف. لا نستنتج رابطاً من النص ولا نعرض زراً بلا
  /// هدف: غياب الرابط يعني غياب الزر.
  List<EntrySmartAction> _buildSmartActions() {
    final actions = <EntrySmartAction>[];
    final invoice = _entry?['linked_invoice'];
    if (invoice is! Map) return actions;

    final invoiceId = '${invoice['id'] ?? ''}'.trim();
    if (invoiceId.isNotEmpty) {
      actions.add(EntrySmartAction(
        label: 'الفاتورة',
        icon: Icons.receipt_long_outlined,
        onPressed: () => context.go('/invoices/$invoiceId'),
      ));
    }

    final productCode = '${invoice['product_code'] ?? ''}'.trim();
    if (productCode.isNotEmpty) {
      actions.add(EntrySmartAction(
        label: 'حركة الصنف',
        icon: Icons.inventory_2_outlined,
        onPressed: () =>
            context.go('/inventory/item-card?productId=$productCode'),
      ));
    }
    return actions;
  }
}
