// ============================================================================
// ProjectTemplatePicker — اختيار قالب مشروع مع معاينة وقفل استحقاق
// ============================================================================
// ثلاث مراحل في حوار واحد:
//   1. التصفح: بحث + تبويبات قطاعية + شارة «مقفل» للقوالب المدفوعة.
//   2. المعاينة: ماذا سيُولَّد بالضبط (مراكز/بنود/وحدات/تصاميم) قبل الالتزام.
//   3. الإرجاع: `TemplateDraft` جاهزة للتعديل في نموذج المشروع.
//
// ⚠️ لا يحفظ هذا الحوار شيئاً ولا يتصل بالشبكة: يُرجع مسودة فقط.
// المستدعي (`projects_screen`) هو من يطبّق ويحفظ.
//
// 🔒 القالب المقفل: يُسمح بالمعاينة ويُمنع الاعتماد، ويعرض حوار ترقية باسم
// الباقة. القرار كله من `TemplateEntitlementService` لا من هنا.
// ============================================================================

import 'package:flutter/material.dart';

import '../../../services/templates/template_entitlement_service.dart';
import '../../../services/templates/template_factory.dart';
import '../../../services/templates/template_registry.dart';
import '../../../theme/app_colors.dart';

/// حوار اختيار قالب مشروع.
///
/// يُرجع `TemplateDraft` عند الاعتماد، أو `null` عند الإلغاء.
Future<TemplateDraft?> showProjectTemplatePicker(
  BuildContext context, {
  TemplateEntitlementService entitlements = TemplateEntitlementService.none,
  Set<String> existingCodes = const <String>{},
}) {
  return showDialog<TemplateDraft>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ProjectTemplatePicker(
      entitlements: entitlements,
      existingCodes: existingCodes,
    ),
  );
}

class _ProjectTemplatePicker extends StatefulWidget {
  const _ProjectTemplatePicker({
    required this.entitlements,
    required this.existingCodes,
  });

  final TemplateEntitlementService entitlements;
  final Set<String> existingCodes;

  @override
  State<_ProjectTemplatePicker> createState() => _ProjectTemplatePickerState();
}

class _ProjectTemplatePickerState extends State<_ProjectTemplatePicker> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  String _category = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<AppTemplate> get _filtered {
    var list = TemplateRegistry.search(_query, kind: TemplateKind.project);
    if (_category.isNotEmpty) {
      list = list.where((t) => t.category == _category).toList();
    }
    return list;
  }

  Future<void> _upgrade(AppTemplate t, TemplateAccessDecision d) async {
    final pack = d.packTitle.isEmpty ? 'باقة إضافية' : d.packTitle;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: <Widget>[
            Icon(Icons.lock_outline, color: AppColors.primaryFor(ctx)),
            const SizedBox(width: 8),
            Expanded(child: Text(pack)),
          ],
        ),
        content: Text(
          TemplateEntitlementService.upgradeMessage(d),
          style: const TextStyle(height: 1.6),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('لاحقاً'),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'التفعيل يتم عبر إدارة الترخيص. تواصل مع المورّد لتفعيل الباقة.',
                  ),
                ),
              );
            },
            icon: const Icon(Icons.workspace_premium_outlined),
            label: const Text('كيف أفعّل؟'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = TemplateRegistry.categoriesFor(TemplateKind.project);
    final items = _filtered;

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(Icons.dashboard_customize_outlined,
              color: AppColors.primaryFor(context)),
          const SizedBox(width: 8),
          const Expanded(child: Text('قوالب المشاريع')),
          IconButton(
            tooltip: 'إغلاق',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      content: SizedBox(
        width: 760,
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _search,
              decoration: InputDecoration(
                hintText: 'ابحث عن قالب… (بياض، لاحم، صيدلية…)',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: <Widget>[
                  _chip('الكل', _category.isEmpty, () {
                    setState(() => _category = '');
                  }),
                  for (final c in categories)
                    _chip(c, _category == c, () {
                      setState(() => _category = c);
                    }),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: items.isEmpty
                  ? const Center(child: Text('لا قوالب تطابق البحث'))
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (_, i) {
                        final t = items[i];
                        final d = widget.entitlements.evaluate(t);
                        return _TemplateTile(
                          template: t,
                          decision: d,
                          onPreview: () => _preview(t, d),
                          onApply: () => _apply(t, d),
                          onUpgrade: () => _upgrade(t, d),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
      ],
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => onTap(),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  void _apply(AppTemplate t, TemplateAccessDecision d) {
    if (!d.canApply) {
      _upgrade(t, d);
      return;
    }
    final draft = TemplateFactory.build(t, existingCodes: widget.existingCodes);
    Navigator.pop(context, draft);
  }

  Future<void> _preview(AppTemplate t, TemplateAccessDecision d) async {
    final draft = TemplateFactory.build(t, existingCodes: widget.existingCodes);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('معاينة: ${t.titleAr}'),
        content: SizedBox(
          width: 640,
          height: 460,
          child: _PreviewPane(template: t, draft: draft, decision: d),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('رجوع'),
          ),
          if (d.canApply)
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pop(context, draft);
              },
              icon: const Icon(Icons.check),
              label: const Text('استخدام هذا القالب'),
            )
          else
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _upgrade(t, d);
              },
              icon: const Icon(Icons.lock_outline),
              label: Text(d.packTitle.isEmpty ? 'ترقية' : 'تفعيل ${d.packTitle}'),
            ),
        ],
      ),
    );
  }
}

/// صفّ قالب واحد.
class _TemplateTile extends StatelessWidget {
  const _TemplateTile({
    required this.template,
    required this.decision,
    required this.onPreview,
    required this.onApply,
    required this.onUpgrade,
  });

  final AppTemplate template;
  final TemplateAccessDecision decision;
  final VoidCallback onPreview;
  final VoidCallback onApply;
  final VoidCallback onUpgrade;

  @override
  Widget build(BuildContext context) {
    final locked = !decision.canApply;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: AppColors.primaryFor(context).withValues(alpha: 0.12),
          child: Icon(
            locked ? Icons.lock_outline : Icons.check_circle_outline,
            color: AppColors.primaryFor(context),
          ),
        ),
        title: Row(
          children: <Widget>[
            Flexible(child: Text(template.titleAr)),
            const SizedBox(width: 6),
            if (locked)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.warningFor(context),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'مقفل',
                  style: TextStyle(fontSize: 10, color: Colors.white),
                ),
              ),
          ],
        ),
        subtitle: Text(
          '${template.category} · ${template.descriptionAr}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Wrap(
          spacing: 6,
          children: <Widget>[
            IconButton(
              tooltip: 'معاينة',
              icon: const Icon(Icons.description_outlined),
              onPressed: onPreview,
            ),
            if (locked)
              IconButton(
                tooltip: 'تفعيل الباقة',
                icon: const Icon(Icons.workspace_premium_outlined),
                onPressed: onUpgrade,
              )
            else
              IconButton(
                tooltip: 'استخدام',
                icon: const Icon(Icons.arrow_forward),
                onPressed: onApply,
              ),
          ],
        ),
      ),
    );
  }
}

/// لوحة المعاينة: ما سيُولَّد بالضبط.
class _PreviewPane extends StatelessWidget {
  const _PreviewPane({
    required this.template,
    required this.draft,
    required this.decision,
  });

  final AppTemplate template;
  final TemplateDraft draft;
  final TemplateAccessDecision decision;

  @override
  Widget build(BuildContext context) {
    final invoice = TemplateRegistry.byId(draft.invoiceDesignId);
    final report = TemplateRegistry.byId(draft.reportDesignId);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!decision.canApply)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.warningFor(context).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.info_outline, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'معاينة فقط — الاعتماد يتطلب ${decision.packTitle.isEmpty ? "باقة" : decision.packTitle}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          _section(context, 'مراكز الكلفة', draft.costCenters.length,
              drafts: draft.costCenters
                  .map((c) => '${c.isProfit ? "ربح" : "كلفة"} · ${c.code} — ${c.name}')
                  .toList()),
          _section(context, 'بنود الإيراد والمصروف', draft.lineItems.length,
              drafts: draft.lineItems
                  .map((l) =>
                      '${l.isRevenue ? "إيراد" : "مصروف"} · ${l.name}${l.unit.isEmpty ? "" : " (${l.unit})"}')
                  .toList()),
          _section(context, 'وحدات القياس', draft.units.length,
              drafts: draft.units.map((u) => u.name).toList()),
          const SizedBox(height: 8),
          Text('العملة الافتراضية: ${draft.currency}',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              if (invoice != null)
                Chip(
                  avatar: const Icon(Icons.receipt_long_outlined, size: 16),
                  label: Text('فاتورة: ${invoice.titleAr}'),
                ),
              if (report != null)
                Chip(
                  avatar: const Icon(Icons.table_chart_outlined, size: 16),
                  label: Text('تقرير: ${report.titleAr}'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    int count, {
    required List<String> drafts,
  }) {
    return ExpansionTile(
      initiallyExpanded: count <= 8,
      tilePadding: EdgeInsets.zero,
      title: Text(
        '$title ($count)',
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
      ),
      childrenPadding: const EdgeInsets.only(bottom: 8),
      children: <Widget>[
        Align(
          // اتجاهيّ: نقطة بداية القائمة هي بداية السطر في لغة الواجهة.
          alignment: AlignmentDirectional.centerStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final line in drafts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• $line', style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
