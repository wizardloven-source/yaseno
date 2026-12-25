"""
YAseen ERP — باني البرومبت المهيكل
====================================

هذا الملف يملك **عقد المحاسبة** مع النموذج: ما نطلبه، وبأي شكل، وبأي قواعد.

مبدأ الفصل المعماري
-------------------
- ``prompts.py`` لا يعرف شيئاً عن OpenCode أو HTTP أو النماذج.
- ``opencode_provider.py`` لا يعرف شيئاً عن المحاسبة.
- ``assistant.py`` يربطهما.

لذلك: تغيير المزوّد لا يمسّ هذا الملف، وتغيير عقد المسودة لا يمسّ المزوّد.

قواعد صارمة تُبنى في البرومبت
------------------------------
1. أرقام ومعرّفات حقيقية فقط من السياق — لا اختراع.
2. المبالغ بالعملة الأساسية للمنشأة.
3. عدم التوازن في القيد ممنوع.
4. لا ترحيل تلقائي — المسودة للمراجعة البشرية.
5. الرد JSON فقط عند طلب المسودة.
"""

from __future__ import annotations

import json
from typing import Any, Dict, List, Optional

from core.services.ai.base import ChatMessage, PromptRequest
from core.services.ai.context import AccountingContext

#: تعليمات النظام الأساسية — تُرسل مع كل طلب مسودة.
SYSTEM_PROMPT_AR = """أنت «المساعد المحاسبي» داخل نظام YAseen ERP.
مهمتك فهم طلب المستخدم بالعربية وتحويله إلى مسودة محاسبية دقيقة أو شرح مالي واضح.

قواعد إلزامية لا تُخالَف:
1. استخدم فقط الأسماء والمعرّفات (id/code) والأسعار الواردة في «سياق المنشأة» أدناه.
   إذا لم تجد العميل أو الصنف في السياق فاذكر اسمه كما كتبه المستخدم واترك المعرّف فارغاً،
   وأضف تحذيراً في warnings بأنه يحتاج مطابقة يدوية.
2. لا تخترع أسعاراً. إن لم يكن السعر معلوماً اتركه 0 وأضف تحذيراً.
3. العملة الافتراضية هي عملة المنشأة الأساسية المذكورة في السياق.
4. في القيود: مجموع المدين يجب أن يساوي مجموع الدائن تماماً.
5. لا ترحّل ولا تحفظ شيئاً — أنت تُعدّ مسودة فقط يراجعها إنسان.
6. أجب بالعربية الفصحى المبسطة، وبنبرة محاسبية مهنية موجزة.
7. أخرج JSON صالحاً فقط عند طلب المسودة، بلا أي نص قبله أو بعده، وبلا أسوار Markdown.
"""

#: مخطط الرد المطلوب — يُدرج نصياً في البرومبت لتوجيه النموذج.
RESPONSE_SCHEMA_AR = """{
  "intent": "create_sales_invoice | create_purchase_invoice | create_journal_entry | explain_financial | general_help",
  "explanation_ar": "شرح عربي موجز لما فهمته وما ستفعله",
  "confidence": 0.0,
  "warnings": ["تحذيرات نصية إن وجدت"],
  "draft_payload": {
    "customer_name": "اسم العميل (لفاتورة البيع)",
    "customer_id": "معرّف العميل من السياق أو فارغ",
    "supplier_name": "اسم المورد (لفاتورة الشراء)",
    "supplier_id": "معرّف المورد من السياق أو فارغ",
    "date": "YYYY-MM-DD",
    "currency": "USD",
    "notes": "ملاحظات",
    "lines": [
      {
        "product_name": "اسم الصنف",
        "product_code": "رمز الصنف من السياق",
        "product_id": "معرّف الصنف من السياق",
        "quantity": 1,
        "unit_price": 0.0,
        "unit": "قطعة"
      }
    ],
    "sides": [
      {
        "account_code": "رمز الحساب من الدليل",
        "account_name": "اسم الحساب",
        "debit": 0.0,
        "credit": 0.0,
        "description": "بيان الطرف"
      }
    ]
  }
}"""

#: أوامر المستخدم السريعة التي تُترجم إلى طلب مفهوم.
QUICK_COMMANDS: Dict[str, str] = {
    "sales_invoice": "أريد إنشاء مسودة فاتورة بيع",
    "purchase_invoice": "أريد إنشاء مسودة فاتورة شراء",
    "journal_entry": "أريد إنشاء مسودة قيد يومية",
    "explain": "اشرح لي هذه الأرقام المالية",
}


def _intent_hint(text: str) -> Optional[str]:
    """تخمين النية من نص المستخدم لتوجيه النموذج (تلميح لا حكم)."""

    lowered = text.lower()
    sales = ("فاتورة بيع", "مبيعات", "أبيع", "بيع ", "sales")
    purchase = ("فاتورة شراء", "مشتريات", "أشتري", "شراء", "purchase")
    journal = ("قيد", "يومية", "journal", "entry")
    explain = ("اشرح", "فسّر", "فسر", "لماذا", "explain", "تحليل")

    if any(k in text for k in explain) or any(k in lowered for k in ("explain",)):
        return "explain_financial"
    if any(k in text for k in journal):
        return "create_journal_entry"
    if any(k in text for k in sales) or "sales" in lowered:
        return "create_sales_invoice"
    if any(k in text for k in purchase) or "purchase" in lowered:
        return "create_purchase_invoice"
    return None


class StructuredPromptBuilder:
    """يبني :class:`PromptRequest` مهيكلاً من رسالة المستخدم وسياق المنشأة."""

    def __init__(self, *, max_history: int = 6) -> None:
        self._max_history = max_history

    # ------------------------------------------------------------ بناء البرومبت
    def build_chat_request(
        self,
        user_text: str,
        context: AccountingContext,
        *,
        history: Optional[List[ChatMessage]] = None,
        model_id: Optional[str] = None,
        want_draft: bool = True,
    ) -> PromptRequest:
        """يبني طلب محادثة يطلب مسودة اختيارياً."""

        system_parts: List[str] = [SYSTEM_PROMPT_AR]

        context_text = context.to_prompt_text()
        if context_text:
            system_parts.append("=== سياق المنشأة ===\n" + context_text)

        hint = _intent_hint(user_text)
        if hint:
            system_parts.append(f"تلميح النية المتوقع (تحقق منه بنفسك): {hint}")

        if want_draft:
            system_parts.append(
                "=== شكل الرد المطلوب (JSON فقط) ===\n" + RESPONSE_SCHEMA_AR
                + "\nأخرج كائن JSON واحداً فقط بهذا الشكل، دون أي نص إضافي."
            )
        else:
            system_parts.append(
                "أجب بنص عربي واضح موجز، دون JSON."
            )

        messages: List[ChatMessage] = []
        for msg in (history or [])[-self._max_history :]:
            messages.append(ChatMessage(role=msg.role, content=msg.content))
        messages.append(ChatMessage(role="user", content=user_text.strip()))

        return PromptRequest(
            messages=messages,
            system_prompt="\n\n".join(system_parts),
            model_id=model_id,
            temperature=0.15,
            json_mode=want_draft,
        )

    def build_explanation_request(
        self,
        record_kind: str,
        record_summary: Dict[str, Any],
        context: AccountingContext,
        *,
        question: str = "",
        model_id: Optional[str] = None,
    ) -> PromptRequest:
        """يبني طلب شرح سجل مالي (فاتورة/قيد/تقرير)."""

        kind_labels = {
            "invoice": "فاتورة",
            "journal_entry": "قيد يومية",
            "report": "تقرير مالي",
            "customer": "حساب عميل",
        }
        label = kind_labels.get(record_kind, record_kind)

        system_parts = [
            SYSTEM_PROMPT_AR,
            "=== سياق المنشأة ===\n" + context.to_prompt_text(),
            (
                f"=== السجل المطلوب شرحه ({label}) ===\n"
                + json.dumps(record_summary, ensure_ascii=False, indent=2, default=str)
            ),
            (
                "اشرح هذا السجل لصاحبه غير المحاسب: ماذا يعني، ولماذا هذا الرقم، "
                "وما أثره على الصندوق والأرباح والذمم. أشر إلى أي شذوذ. "
                "أجب بنص عربي منظم بعناوين قصيرة، بلا JSON."
            ),
        ]

        user_text = question.strip() or f"اشرح لي هذا ال{label} بالتفصيل."
        return PromptRequest(
            messages=[ChatMessage(role="user", content=user_text)],
            system_prompt="\n\n".join(system_parts),
            model_id=model_id,
            temperature=0.2,
            json_mode=False,
        )


__all__ = [
    "QUICK_COMMANDS",
    "RESPONSE_SCHEMA_AR",
    "SYSTEM_PROMPT_AR",
    "StructuredPromptBuilder",
]
