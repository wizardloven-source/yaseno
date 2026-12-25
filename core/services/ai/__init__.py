"""
YAseen ERP — طبقة تجريد مزوّدي الذكاء الاصطناعي
=================================================

الهدف المعماري
--------------
فصل **عقد العمل المحاسبي** (فهم الطلب، مطابقة الكيانات، توليد المسودات،
شرح القيود) عن **المزوّد والنموذج الفعلي** الذي ينفّذ الطلب.

بهذا الفصل يمكن إضافة مزوّد جديد (OpenCode اليوم، ومزوّد محلي أو سحابي
غداً) بتنفيذ الواجهة :class:`AIProvider` وتسجيلها في :class:`ProviderRegistry`
دون لمس شاشة المحادثة أو منطق المسودات أو أي ملف واجهة.

الطبقات
-------
- :class:`AIProvider`      — العقد المجرّد (اكتشاف، نماذج، إكمال نصي).
- :class:`ProviderRegistry` — سجل المزوّدين المتاحين + اختيار المزوّد النشط.
- :class:`ProviderInfo`/`ModelInfo` — بيانات وصفية موحّدة للعرض والحوكمة.
- :class:`AIConnectionError` — أخطاء موحّدة تلتقطها طبقة الـ API.

طبقة العمل المحاسبي
-------------------
- :class:`AccountingContextBuilder` — حزمة سياق خفيفة من قاعدة البيانات.
- :class:`StructuredPromptBuilder` — عقد المخرجات المهيكلة (JSON).
- :func:`build_reply`/:class:`Draft` — تحويل رد النموذج إلى مسودة مضمونة.
- :class:`AccountingAssistant` — المنسّق الذي يربط ذلك كله بلا استثناءات.

قاعدة التصميم: **لا استثناء يتسرّب إلى المستخدم، ولا تعطيل للنظام.**
كل فشل يتحوّل إلى حالة (`status`) وسبب (`error_reason`) يعرضه الواجهة.
"""

from core.services.ai.base import (
    AIConnectionError,
    AIModelError,
    AIProvider,
    AIProviderError,
    ChatMessage,
    CompletionResult,
    ModelInfo,
    ProviderInfo,
    PromptRequest,
    ProviderKind,
)
from core.services.ai.registry import ProviderRegistry, registry
from core.services.ai.context import (
    AccountingContext,
    AccountingContextBuilder,
    MatchedEntity,
    normalize_ar,
    tokenize,
)
from core.services.ai.drafts import (
    AssistantReply,
    DRAFT_INVOICE_PURCHASE,
    DRAFT_INVOICE_SALES,
    DRAFT_JOURNAL,
    Draft,
    DraftLine,
    INTENT_CREATE_JOURNAL_ENTRY,
    INTENT_CREATE_PURCHASE_INVOICE,
    INTENT_CREATE_SALES_INVOICE,
    INTENT_EXPLAIN_FINANCIAL,
    INTENT_GENERAL_HELP,
    INTENT_TO_DRAFT,
    VALID_INTENTS,
    JournalSide,
    build_reply,
    extract_json,
    normalize_draft,
)
from core.services.ai.prompts import StructuredPromptBuilder
from core.services.ai.assistant import (
    AccountingAssistant,
    assistant,
    error_message_ar,
)
from core.services.ai.whatsapp_statements import (
    TEMPLATE_BRIEF,
    TEMPLATE_DESCRIPTIONS_AR,
    TEMPLATE_DETAIL,
    TEMPLATE_LABELS_AR,
    TEMPLATE_ORDER,
    TEMPLATE_REMINDER,
    StatementFigures,
    StatementResult,
    build_statement,
    build_whatsapp_link,
    collect_figures,
    format_amount,
    normalize_phone,
    normalize_template,
    render_statement,
    template_catalog,
)

__all__ = [
    # ── العقد المجرّد ──────────────────────────────────────────
    "AIConnectionError",
    "AIModelError",
    "AIProvider",
    "AIProviderError",
    "ChatMessage",
    "CompletionResult",
    "ModelInfo",
    "PromptRequest",
    "ProviderInfo",
    "ProviderKind",
    "ProviderRegistry",
    "registry",
    # ── طبقة العمل المحاسبي ───────────────────────────────────
    "AccountingAssistant",
    "AccountingContext",
    "AccountingContextBuilder",
    "AssistantReply",
    "DRAFT_INVOICE_PURCHASE",
    "DRAFT_INVOICE_SALES",
    "DRAFT_JOURNAL",
    "Draft",
    "DraftLine",
    "INTENT_CREATE_JOURNAL_ENTRY",
    "INTENT_CREATE_PURCHASE_INVOICE",
    "INTENT_CREATE_SALES_INVOICE",
    "INTENT_EXPLAIN_FINANCIAL",
    "INTENT_GENERAL_HELP",
    "INTENT_TO_DRAFT",
    "JournalSide",
    "MatchedEntity",
    "StructuredPromptBuilder",
    "VALID_INTENTS",
    "assistant",
    "build_reply",
    "error_message_ar",
    "extract_json",
    "normalize_ar",
    "normalize_draft",
    "tokenize",
    # ── كشف الحساب عبر واتساب (أرقام من القاعدة فقط) ───────────
    "TEMPLATE_BRIEF",
    "TEMPLATE_DESCRIPTIONS_AR",
    "TEMPLATE_DETAIL",
    "TEMPLATE_LABELS_AR",
    "TEMPLATE_ORDER",
    "TEMPLATE_REMINDER",
    "StatementFigures",
    "StatementResult",
    "build_statement",
    "build_whatsapp_link",
    "collect_figures",
    "format_amount",
    "normalize_phone",
    "normalize_template",
    "render_statement",
    "template_catalog",
]
