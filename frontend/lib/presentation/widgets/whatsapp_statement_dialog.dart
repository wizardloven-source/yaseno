/// YAseen ERP — نافذة كشف الحساب عبر واتساب
/// =========================================
///
/// نافذة واحدة تُستخدم من بطاقة العميل وقائمة العملاء وشاشة كشف الحساب،
/// حتى تبقى التجربة واحدة في كل مكان. **ليست أداة في نافذة المساعد الذكي**:
/// أُخرجت منها لأنها ليست محادثة ولا تحليلاً. تبقى دالة
/// `showWhatsAppStatementPicker` (الاختيار ثم النافذة) للتوافق الخلفي.
///
///   • ثلاثة قوالب: مختصر رسمي / تفصيلي / تذكير ودّي.
///   • الأرقام كلها من الخادم (قاعدة البيانات) — لا حساب تقديري هنا.
///   • «نسخ النص» و«فتح واتساب» بزرّين واضحين.
///   • عند غياب رقم الهاتف أو تعذّر فتح الرابط: رسالة عربية واضحة تشرح
///     البديل (نسخ النص وإرساله يدوياً) — بلا أي خطأ تقني.
///
/// تعمل بلا إنترنت: كل فشل يظهر كرسالة عربية هادئة، ولا تُعطّل الشاشة.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/models/customer_model.dart';
import '../../data/repositories/customer_repository.dart';
import '../../services/whatsapp_statement_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import 'app_toast.dart';
import 'app_widgets.dart';

/// يفتح نافذة كشف الحساب عبر واتساب.
Future<void> showWhatsAppStatementDialog(
  BuildContext context, {
  required String customerId,
  String customerName = '',
  String? fromDate,
  String? toDate,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => WhatsAppStatementDialog(
      customerId: customerId,
      customerName: customerName,
      fromDate: fromDate,
      toDate: toDate,
    ),
  );
}

/// يفتح اختيار عميل ثم نافذة كشف الحساب عبر واتساب.
///
/// حين لا يكون العميل محدَّداً مسبقاً (استدعاء برمجي/توافق خلفي)؛ الواجهة
/// الرسمية تفتح النافذة من بطاقة العميل أو شاشة كشف الحساب مباشرة.
Future<void> showWhatsAppStatementPicker(BuildContext context) async {
  final picked = await showDialog<Customer>(
    context: context,
    builder: (_) => const _CustomerPickerDialog(),
  );
  if (picked == null || !context.mounted) return;
  await showWhatsAppStatementDialog(
    context,
    customerId: picked.id,
    customerName: picked.name,
  );
}

/// اختيار عميل من القائمة — بحث بالاسم أو الرمز، ويعمل بلا اتصال بالشبكة
/// بعد تحميل القائمة.
class _CustomerPickerDialog extends StatefulWidget {
  const _CustomerPickerDialog();

  @override
  State<_CustomerPickerDialog> createState() => _CustomerPickerDialogState();
}

class _CustomerPickerDialogState extends State<_CustomerPickerDialog> {
  List<Customer> _all = <Customer>[];
  String _query = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await CustomerRepository.getCustomers(limit: 500);
    if (!mounted) return;
    setState(() {
      _all = list;
      _loading = false;
    });
  }

  List<Customer> get _filtered {
    final q = _query.trim();
    if (q.isEmpty) return _all;
    return _all
        .where((c) =>
            c.name.contains(q) ||
            c.id.toLowerCase().contains(q.toLowerCase()) ||
            c.code.contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppDimens.s4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.person_search_outlined, size: 22,
                      color: AppColors.primaryTextFor(context)),
                  const SizedBox(width: AppDimens.s2),
                  Expanded(
                    child: Text(
                      'اختر العميل',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textFor(context),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    tooltip: 'إغلاق',
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: AppDimens.s2),
              TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: 'ابحث بالاسم أو الرمز…',
                  prefixIcon: Icon(Icons.search, size: 20),
                ),
              ),
              const SizedBox(height: AppDimens.s2),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : items.isEmpty
                        ? Center(
                            child: Text(
                              'لا يوجد عميل مطابق.',
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textMutedFor(context),
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: items.length,
                            itemBuilder: (_, i) {
                              final c = items[i];
                              return ListTile(
                                dense: true,
                                title: Text(
                                  c.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textFor(context),
                                  ),
                                ),
                                subtitle: c.code.isEmpty
                                    ? null
                                    : Text(
                                        c.code,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: AppColors.textMutedFor(context),
                                        ),
                                      ),
                                trailing: const Icon(Icons.chevron_left, size: 18),
                                onTap: () => Navigator.of(context).pop(c),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class WhatsAppStatementDialog extends StatefulWidget {
  const WhatsAppStatementDialog({
    super.key,
    required this.customerId,
    this.customerName = '',
    this.fromDate,
    this.toDate,
  });

  final String customerId;
  final String customerName;
  final String? fromDate;
  final String? toDate;

  @override
  State<WhatsAppStatementDialog> createState() =>
      _WhatsAppStatementDialogState();
}

class _WhatsAppStatementDialogState extends State<WhatsAppStatementDialog> {
  final WhatsAppStatementService _service = WhatsAppStatementService.instance;

  String _template = 'brief';
  bool _loading = true;
  String? _busyOpening;
  StatementResult? _result;
  String _errorAr = '';

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _errorAr = '';
    });
    final res = await _service.statement(
      customerId: widget.customerId,
      template: _template,
      fromDate: widget.fromDate,
      toDate: widget.toDate,
    );
    if (!mounted) return;
    setState(() {
      _result = res;
      _loading = false;
      _errorAr = res.ok && res.hasText ? '' : res.messageAr;
    });
  }

  Future<void> _copy() async {
    final text = _result?.text ?? '';
    if (text.trim().isEmpty) {
      AppToast.warning(context, 'لا يوجد نص لنسخه بعد.');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      AppToast.success(context, 'تم نسخ نص كشف الحساب');
    } catch (_) {
      if (!mounted) return;
      AppToast.warning(context, 'تعذّر النسخ. حدّد النص وانسخه يدوياً.');
    }
  }

  Future<void> _openWhatsApp() async {
    final result = _result;
    if (result == null || !result.hasText) {
      AppToast.warning(context, 'لا يوجد نص لإرساله بعد.');
      return;
    }
    setState(() => _busyOpening = 'wa');
    final url = result.whatsappUrl.trim().isNotEmpty
        ? result.whatsappUrl
        : _service.fallbackUrl(
            result.figures?.customerPhone ?? '',
            result.text,
          );
    final failure = await _service.openWhatsApp(url);
    if (!mounted) return;
    setState(() => _busyOpening = null);
    if (failure != null) {
      AppToast.warning(
        context,
        failure,
        actionLabel: 'نسخ النص',
        onAction: _copy,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final figures = result?.figures;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppDimens.s4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _header(),
              const SizedBox(height: AppDimens.s3),
              _templateSelector(),
              const SizedBox(height: AppDimens.s3),
              Expanded(child: _body(result, figures)),
              if (result != null && result.warningsAr.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppDimens.s2),
                _warnings(result.warningsAr),
              ],
              const SizedBox(height: AppDimens.s3),
              _footer(result),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Row(
      children: <Widget>[
        Icon(Icons.chat_outlined, size: 22, color: AppColors.primaryTextFor(context)),
        const SizedBox(width: AppDimens.s2),
        Expanded(
          child: Text(
            'كشف حساب عبر واتساب',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppColors.textFor(context),
            ),
          ),
        ),
        IconButton(
          onPressed: _loading ? null : _generate,
          tooltip: 'تحديث الأرقام',
          icon: const Icon(Icons.refresh, size: 20),
        ),
        IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'إغلاق',
          icon: const Icon(Icons.close, size: 20),
        ),
      ],
    );
  }

  Widget _templateSelector() {
    return Wrap(
      spacing: AppDimens.s2,
      runSpacing: AppDimens.s2,
      children: <Widget>[
        for (final template in _service.templates)
          Tooltip(
            message: template.descriptionAr,
            child: ChoiceChip(
              label: Text(
                template.labelAr,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: _template == template.key
                      ? Colors.white
                      : AppColors.fieldLabelFor(context),
                ),
              ),
              selected: _template == template.key,
              selectedColor: AppColors.primary,
              backgroundColor: AppColors.scaffoldFor(context),
              onSelected: _loading
                  ? null
                  : (selected) {
                      if (!selected) return;
                      setState(() => _template = template.key);
                      _generate();
                    },
            ),
          ),
      ],
    );
  }

  Widget _body(StatementResult? result, StatementFigures? figures) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_errorAr.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.info_outline, size: 34,
                  color: AppColors.warningFor(context)),
              const SizedBox(height: AppDimens.s2),
              Text(
                _errorAr,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textFor(context),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (result == null || !result.hasText) {
      return Center(
        child: Text(
          'لا يوجد نص جاهز.',
          style: TextStyle(
            fontSize: 13,
            color: AppColors.textMutedFor(context),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (figures != null) _figuresStrip(figures),
        const SizedBox(height: AppDimens.s3),
        Expanded(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppDimens.s3),
            decoration: BoxDecoration(
              color: AppColors.scaffoldFor(context),
              borderRadius: BorderRadius.circular(AppDimens.radiusCard),
              border: Border.all(color: AppColors.borderFor(context)),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                result.text,
                textAlign: TextAlign.start,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.7,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textFor(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _figuresStrip(StatementFigures figures) {
    final tiles = <Widget>[
      _figure('إجمالي الفواتير', figures.invoicesTotalText),
      _figure('إجمالي الدفعات', figures.paymentsTotalText),
      _figure('المرتجعات', figures.returnsTotalText),
      _figure('الرصيد المستحق', figures.closingBalanceText, strong: true),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 560;
        if (narrow) {
          return Column(
            children: <Widget>[
              for (final tile in tiles) ...<Widget>[
                tile,
                const SizedBox(height: AppDimens.s1),
              ],
            ],
          );
        }
        return Row(
          children: <Widget>[
            for (var i = 0; i < tiles.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: AppDimens.s2),
              Expanded(child: tiles[i]),
            ],
          ],
        );
      },
    );
  }

  Widget _figure(String label, String value, {bool strong = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.s2,
        vertical: AppDimens.s1,
      ),
      decoration: BoxDecoration(
        color: strong
            ? AppColors.totalContainerFor(context)
            : AppColors.scaffoldFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(
          color: strong
              ? AppColors.totalAccentFor(context)
              : AppColors.borderFor(context),
          width: strong ? 1.4 : 1,
        ),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textMutedFor(context),
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              // اتجاهيّ: القيمة تلتصق بطرف السطر (اليسار في العربية) عبر
              // الاتجاه الموروث لا بخاصية فيزيائية.
              alignment: AlignmentDirectional.centerEnd,
              child: Text(
                value.isEmpty ? '—' : value,
                style: TextStyle(
                  fontSize: strong ? 13.5 : 12.5,
                  fontWeight: FontWeight.w800,
                  color: strong
                      ? AppColors.totalAccentFor(context)
                      : AppColors.textFor(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _warnings(List<String> warnings) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimens.s2),
      decoration: BoxDecoration(
        color: AppColors.warningContainerFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
        border: Border.all(color: AppColors.warningFor(context)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.info_outline, size: 16,
              color: AppColors.warningFor(context)),
          const SizedBox(width: AppDimens.s2),
          Expanded(
            child: Text(
              warnings.join(' · '),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.warningFor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(StatementResult? result) {
    final ready = result != null && result.hasText;
    return Row(
      children: <Widget>[
        Expanded(
          child: AppButton(
            label: 'نسخ النص',
            icon: Icons.copy_all_outlined,
            variant: AppButtonVariant.secondary,
            onPressed: ready ? _copy : null,
          ),
        ),
        const SizedBox(width: AppDimens.s2),
        Expanded(
          child: AppButton(
            label: 'فتح واتساب',
            icon: Icons.send_outlined,
            loading: _busyOpening != null,
            onPressed: ready && _busyOpening == null ? _openWhatsApp : null,
          ),
        ),
      ],
    );
  }
}
