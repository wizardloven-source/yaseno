/// YAseen ERP — جسر تمرير المسودات
/// =================================
///
/// عند الضغط على «فتح كمسودة ومراجعتها» في شاشة المساعد الذكي، تُودَع المسودة
/// هنا ثم يُنتقل إلى شاشة الفاتورة/القيد. تلك الشاشة تسحب المسودة مرة واحدة
/// في `initState` وتعبّئ حقولها، ثم يبقى الحفظ يدوياً بيد المستخدم.
///
/// هذا الجسر **لا يكتب في قاعدة البيانات** ولا يُرحّل شيئاً؛ مجرد قناة تمرير
/// في الذاكرة بين شاشتين.
library;

import '../data/models/ai/ai_models.dart';

class AiDraftBridge {
  AiDraftBridge._();
  static final AiDraftBridge instance = AiDraftBridge._();

  AiDraft? _pending;

  /// هل توجد مسودة بانتظار الفتح؟
  bool get hasPending => _pending != null;

  /// يُودِع مسودة للشاشة التالية.
  void push(AiDraft draft) => _pending = draft;

  /// يسحب المسودة ويُفرغ الجسر (لا تتكرر التعبئة).
  AiDraft? take() {
    final draft = _pending;
    _pending = null;
    return draft;
  }

  /// يُلغي أي مسودة معلّقة.
  void clear() => _pending = null;
}
