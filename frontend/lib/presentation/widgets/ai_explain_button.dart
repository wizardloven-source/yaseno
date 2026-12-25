// ============================================================================
// AiExplainButton — زر «اشرح بالذكاء الاصطناعي» لشاشات التفاصيل والتقارير
// ============================================================================
// الفكرة المعمارية:
//   • الزر لا يعرف شيئاً عن OpenCode ولا عن أي مزوّد — يستدعي فقط
//     AiService.explainRecord(...) الذي يتحدث مع /api/ai/explain-record.
//   • كل شاشة تمرّر ملخّصاً نصياً بسيطاً (Map) من بياناتها الحقيقية؛
//     لا تُرسل كائنات النموذج كاملة، ولا تُشارك أي شيء غير الملخّص.
//   • فشل الاتصال لا يكسر الشاشة: يظهر حوار برسالة عربية واضحة فقط.
//   • لا يكتب أي شيء في قاعدة البيانات — قراءة وشرح فقط.
//
// الاستخدام:
//   AiExplainButton(
//     recordKind: 'invoice',
//     recordId: inv.id,
//     summaryBuilder: () => {'number': inv.number, 'total': inv.total},
//   )
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/ai_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_text_styles.dart';
import 'app_toast.dart';

class AiExplainButton extends StatefulWidget {
  const AiExplainButton({
    super.key,
    required this.recordKind,
    required this.summaryBuilder,
    this.recordId = '',
    this.label = 'اشرح بالذكاء الاصطناعي',
    this.question = '',
    this.compact = false,
  });

  /// نوع السجل: invoice | journal_entry | report | customer | item …
  final String recordKind;

  /// معرّف السجل (اختياري — يُستخدم للسياق فقط).
  final String recordId;

  /// يُبنى عند الضغط فقط، حتى لا يُجمَّع الملخّص بلا داعٍ.
  final Map<String, dynamic> Function() summaryBuilder;

  final String label;
  final String question;

  /// ضغط الزر إلى أيقونة فقط (لمساحات الإجراءات الضيقة).
  final bool compact;

  @override
  State<AiExplainButton> createState() => _AiExplainButtonState();
}

class _AiExplainButtonState extends State<AiExplainButton> {
  bool _busy = false;

  Future<void> _explain() async {
    if (_busy) return;
    setState(() => _busy = true);
    String text;
    try {
      text = await AiService.instance.explainRecord(
        recordKind: widget.recordKind,
        recordId: widget.recordId,
        summary: widget.summaryBuilder(),
        question: widget.question,
      );
    } catch (_) {
      text = 'تعذّر توليد الشرح الآن. يمكنك مراجعة تفاصيل السجل مباشرة.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    await _showExplanation(text);
  }

  Future<void> _showExplanation(String text) async {
    final textColor = AppColors.textFor(context);
    final accent = AppColors.totalAccentFor(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(AppDimens.s5),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 640),
          child: Padding(
            padding: const EdgeInsets.all(AppDimens.s5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.auto_awesome, size: 20, color: accent),
                    const SizedBox(width: AppDimens.s2),
                    Expanded(
                      child: Text(
                        'شرح المساعد الذكي',
                        style: AppTextStyles.titleSmallFor(context).copyWith(
                          fontWeight: FontWeight.w800,
                          color: textColor,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
                Divider(color: AppColors.borderFor(context), height: 1),
                const SizedBox(height: AppDimens.s3),
                Flexible(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      text,
                      style: AppTextStyles.bodyMediumFor(context).copyWith(
                        height: 1.75,
                        color: textColor,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppDimens.s3),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'شرح توليدي — راجع الأرقام في السجل قبل الاعتماد عليه.',
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: text));
                        Navigator.of(dialogContext).pop();
                        AppToast.success(context, 'تم نسخ الشرح');
                      },
                      icon: const Icon(Icons.copy_all_outlined, size: 16),
                      label: const Text('نسخ'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      return IconButton(
        tooltip: widget.label,
        onPressed: _busy ? null : _explain,
        icon: _busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.auto_awesome, size: 18),
      );
    }
    return TextButton.icon(
      onPressed: _busy ? null : _explain,
      icon: _busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.auto_awesome, size: 17),
      label: Text(widget.label),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.totalAccentFor(context),
        textStyle: AppTextStyles.bodySmallFor(context).copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
