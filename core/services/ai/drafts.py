"""
YAseen ERP — عقد المسودات الذكية
=================================

هذا الملف هو **الجدار الفاصل** بين الذكاء الاصطناعي والمحاسبة.

النموذج يقترح، والنظام يتحقق. لا شيء يُرحَّل تلقائياً:

    نص المستخدم → النموذج (JSON) → التحقق والتطبيع → مسودة قابلة للمراجعة
                                                       ↓
                                          المستخدم يفتحها ويحفظها يدوياً

لماذا التحقق ضروري؟
-------------------
النماذج اللغوية تخطئ في:
- المعرّفات (تخترع uuid غير موجود).
- الحسابات غير المتوازنة (مدين ≠ دائن).
- التواريخ (تنسيقات مختلفة، تواريخ مستقبلية).
- الأسعار (تخترع سعراً غير موجود في القاعدة).
- الأصناف (تسمية غير مطابقة تماماً).

لذلك :func:`normalize_draft` يصلح ما يمكن إصلاحه، ويُسجّل **تحذيرات صريحة**
في ``draft.warnings`` يعرضها المستخدم قبل الحفظ. ولا يُرفض الطلب إلا إذا
استحال بناؤه (نص فارغ بلا JSON مثلاً).
"""

from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from typing import Any, Dict, List, Optional

logger = logging.getLogger(__name__)

#: الأنواع المدعومة من المسودات.
DRAFT_INVOICE_SALES = "sales_invoice"
DRAFT_INVOICE_PURCHASE = "purchase_invoice"
DRAFT_JOURNAL = "journal_entry"

#: النوايا التي يفهمها المساعد.
INTENT_CREATE_SALES_INVOICE = "create_sales_invoice"
INTENT_CREATE_PURCHASE_INVOICE = "create_purchase_invoice"
INTENT_CREATE_JOURNAL_ENTRY = "create_journal_entry"
INTENT_EXPLAIN_FINANCIAL = "explain_financial"
INTENT_GENERAL_HELP = "general_help"

VALID_INTENTS = {
    INTENT_CREATE_SALES_INVOICE,
    INTENT_CREATE_PURCHASE_INVOICE,
    INTENT_CREATE_JOURNAL_ENTRY,
    INTENT_EXPLAIN_FINANCIAL,
    INTENT_GENERAL_HELP,
}

#: خريطة النية إلى نوع المسودة.
INTENT_TO_DRAFT = {
    INTENT_CREATE_SALES_INVOICE: DRAFT_INVOICE_SALES,
    INTENT_CREATE_PURCHASE_INVOICE: DRAFT_INVOICE_PURCHASE,
    INTENT_CREATE_JOURNAL_ENTRY: DRAFT_JOURNAL,
}


@dataclass
class DraftLine:
    """بند في مسودة فاتورة."""

    product_id: str = ""
    product_code: str = ""
    product_name: str = ""
    quantity: float = 0.0
    unit_price: float = 0.0
    total: float = 0.0
    unit: str = ""
    notes: str = ""

    def to_dict(self) -> Dict[str, Any]:
        return {
            "product_id": self.product_id,
            "product_code": self.product_code,
            "product_name": self.product_name,
            "quantity": self.quantity,
            "unit_price": self.unit_price,
            "total": self.total,
            "unit": self.unit,
            "notes": self.notes,
        }


@dataclass
class JournalSide:
    """طرف في مسودة قيد يومية."""

    account_code: str = ""
    account_name: str = ""
    debit: float = 0.0
    credit: float = 0.0
    description: str = ""

    def to_dict(self) -> Dict[str, Any]:
        return {
            "account_code": self.account_code,
            "account_name": self.account_name,
            "debit": self.debit,
            "credit": self.credit,
            "description": self.description,
        }


@dataclass
class Draft:
    """مسودة كاملة قابلة للعرض والمراجعة والفتح في شاشة الفاتورة/القيد."""

    kind: str = ""
    intent: str = ""
    confidence: float = 0.0
    date: str = ""
    currency: str = "USD"
    party_id: str = ""
    party_name: str = ""
    party_kind: str = ""  # customer | supplier
    amount_total: float = 0.0
    lines: List[DraftLine] = field(default_factory=list)
    sides: List[JournalSide] = field(default_factory=list)
    notes: str = ""
    description: str = ""
    warnings: List[str] = field(default_factory=list)

    def recompute_total(self) -> None:
        if self.lines:
            self.amount_total = round(
                sum(line.total for line in self.lines), 2
            )

    def to_dict(self) -> Dict[str, Any]:
        return {
            "kind": self.kind,
            "intent": self.intent,
            "confidence": self.confidence,
            "date": self.date,
            "currency": self.currency,
            "party_id": self.party_id,
            "party_name": self.party_name,
            "party_kind": self.party_kind,
            "amount_total": self.amount_total,
            "lines": [line.to_dict() for line in self.lines],
            "sides": [side.to_dict() for side in self.sides],
            "notes": self.notes,
            "description": self.description,
            "warnings": self.warnings,
        }


@dataclass
class AssistantReply:
    """رد المساعد الكامل: نص عربي + مسودة اختيارية."""

    intent: str = INTENT_GENERAL_HELP
    explanation_ar: str = ""
    draft: Optional[Draft] = None
    confidence: float = 0.0
    warnings: List[str] = field(default_factory=list)
    model_id: str = ""
    provider_id: str = ""
    latency_ms: int = 0
    raw_text: str = ""
    #: المزوّد الذي أنتج الردّ فعلاً (قد يختلف عن المطلوب عند الاحتياط).
    used_provider_id: str = ""
    #: هل استُخدم مزوّد بديل بعد فشل المزوّد المختار؟
    fallback_used: bool = False

    def to_dict(self) -> Dict[str, Any]:
        return {
            "intent": self.intent,
            "explanation_ar": self.explanation_ar,
            "draft": self.draft.to_dict() if self.draft else None,
            "confidence": self.confidence,
            "warnings": self.warnings,
            "model_id": self.model_id,
            "provider_id": self.provider_id,
            "latency_ms": self.latency_ms,
            "used_provider_id": self.used_provider_id or self.provider_id,
            "fallback_used": self.fallback_used,
        }


# =============================================================================
# أدوات تحليل آمنة
# =============================================================================

_JSON_FENCE = re.compile(r"```(?:json)?\s*(.*?)```", re.S | re.I)


def extract_json(text: str) -> Optional[Dict[str, Any]]:
    """يستخرج أول كائن JSON من نص النموذج (يتعامل مع أسوار Markdown)."""

    if not text or not text.strip():
        return None

    candidates: List[str] = []
    fence = _JSON_FENCE.search(text)
    if fence:
        candidates.append(fence.group(1).strip())
    candidates.append(text.strip())

    for candidate in candidates:
        # محاولة مباشرة
        try:
            obj = json.loads(candidate)
            if isinstance(obj, dict):
                return obj
        except ValueError:
            pass
        # أول { ... } متوازن
        depth = 0
        start = -1
        for idx, ch in enumerate(candidate):
            if ch == "{":
                if depth == 0:
                    start = idx
                depth += 1
            elif ch == "}":
                if depth > 0:
                    depth -= 1
                    if depth == 0 and start >= 0:
                        chunk = candidate[start : idx + 1]
                        try:
                            obj = json.loads(chunk)
                        except ValueError:
                            start = -1
                            continue
                        if isinstance(obj, dict):
                            return obj
                        start = -1
    return None


def _to_float(value: Any, default: float = 0.0) -> float:
    """تحويل رقمي آمن: يتعامل مع النصوص، الفواصل، والعملات."""

    if value is None or value == "":
        return default
    if isinstance(value, bool):
        return default
    if isinstance(value, (int, float, Decimal)):
        try:
            return float(value)
        except (TypeError, ValueError, InvalidOperation):
            return default
    text = str(value)
    # إزالة رموز العملة والنسب والمسافات، مع توحيد الفاصلة العشرية.
    text = re.sub(r"[^\d.,\-]", "", text)
    if not text:
        return default
    if text.count(",") == 1 and "." not in text:
        text = text.replace(",", ".")
    else:
        text = text.replace(",", "")
    try:
        return float(text)
    except ValueError:
        return default


def _to_date(value: Any, *, fallback: str = "") -> str:
    """تطبيع التاريخ إلى ``YYYY-MM-DD``؛ يرجع البديل عند الفشل."""

    if not value:
        return fallback or date.today().isoformat()
    if isinstance(value, (date, datetime)):
        return value.strftime("%Y-%m-%d")
    text = str(value).strip()
    for fmt in ("%Y-%m-%d", "%d/%m/%Y", "%d-%m-%Y", "%Y/%m/%d", "%d.%m.%Y"):
        try:
            return datetime.strptime(text, fmt).strftime("%Y-%m-%d")
        except ValueError:
            continue
    return fallback or date.today().isoformat()


def _norm_intent(value: Any) -> str:
    """يقبل النية كما هي أو بصيغ قريبة، وإلا يرجع ``general_help``."""

    raw = str(value or "").strip().lower()
    if raw in VALID_INTENTS:
        return raw
    aliases = {
        "sales": INTENT_CREATE_SALES_INVOICE,
        "sales_invoice": INTENT_CREATE_SALES_INVOICE,
        "invoice_sales": INTENT_CREATE_SALES_INVOICE,
        "بيع": INTENT_CREATE_SALES_INVOICE,
        "purchase": INTENT_CREATE_PURCHASE_INVOICE,
        "purchase_invoice": INTENT_CREATE_PURCHASE_INVOICE,
        "invoice_purchase": INTENT_CREATE_PURCHASE_INVOICE,
        "شراء": INTENT_CREATE_PURCHASE_INVOICE,
        "journal": INTENT_CREATE_JOURNAL_ENTRY,
        "journal_entry": INTENT_CREATE_JOURNAL_ENTRY,
        "entry": INTENT_CREATE_JOURNAL_ENTRY,
        "قيد": INTENT_CREATE_JOURNAL_ENTRY,
        "explain": INTENT_EXPLAIN_FINANCIAL,
        "explanation": INTENT_EXPLAIN_FINANCIAL,
        "شرح": INTENT_EXPLAIN_FINANCIAL,
        "help": INTENT_GENERAL_HELP,
        "general": INTENT_GENERAL_HELP,
    }
    return aliases.get(raw, INTENT_GENERAL_HELP)


# =============================================================================
# بناء المسودة من رد النموذج
# =============================================================================


def build_reply(
    raw_text: str,
    *,
    default_currency: str = "USD",
    base_currency: str = "USD",
) -> AssistantReply:
    """يحوّل نص النموذج إلى :class:`AssistantReply` مضمون السلامة.

    لا يرفع استثناءً أبداً — الرد النصي وحده مقبول كحلّ احتياطي.
    """

    reply = AssistantReply(raw_text=raw_text or "")
    payload = extract_json(raw_text)

    if payload is None:
        # لا JSON: رد حواري خالص.
        reply.intent = INTENT_GENERAL_HELP
        reply.explanation_ar = (raw_text or "").strip()
        reply.confidence = 0.5 if reply.explanation_ar else 0.0
        if not reply.explanation_ar:
            reply.warnings.append("لم يُرجع النموذج أي نص قابل للعرض.")
        return reply

    reply.intent = _norm_intent(payload.get("intent"))
    reply.explanation_ar = str(payload.get("explanation_ar") or "").strip()
    reply.confidence = max(0.0, min(1.0, _to_float(payload.get("confidence"), 0.7)))

    raw_warnings = payload.get("warnings") or []
    if isinstance(raw_warnings, str):
        raw_warnings = [raw_warnings]
    if isinstance(raw_warnings, list):
        reply.warnings.extend(str(w).strip() for w in raw_warnings if str(w).strip())

    draft_payload = payload.get("draft_payload") or payload.get("draft")
    kind = INTENT_TO_DRAFT.get(reply.intent)

    if kind and isinstance(draft_payload, dict):
        reply.draft = normalize_draft(
            draft_payload,
            kind=kind,
            intent=reply.intent,
            default_currency=default_currency,
            base_currency=base_currency,
        )
        reply.draft.confidence = reply.confidence
        reply.warnings.extend(reply.draft.warnings)
        reply.draft.warnings = list(dict.fromkeys(reply.warnings))

    if not reply.explanation_ar and reply.draft is None:
        reply.explanation_ar = (raw_text or "").strip()

    return reply


def normalize_draft(
    payload: Dict[str, Any],
    *,
    kind: str,
    intent: str,
    default_currency: str = "USD",
    base_currency: str = "USD",
) -> Draft:
    """يطبّع مسودة النموذج ويُصلح ما يمكن إصلاحه تلقائياً."""

    draft = Draft(kind=kind, intent=intent)
    draft.currency = str(
        payload.get("currency") or default_currency or base_currency or "USD"
    ).strip().upper()[:3]
    if len(draft.currency) != 3:
        draft.currency = base_currency or "USD"
        draft.warnings.append(
            f"عملة غير صالحة في رد النموذج؛ استُخدمت العملة الأساسية {draft.currency}."
        )

    draft.date = _to_date(payload.get("date"))
    draft.notes = str(payload.get("notes") or payload.get("note") or "").strip()
    draft.description = str(
        payload.get("description") or payload.get("explanation") or ""
    ).strip()

    if kind == DRAFT_JOURNAL:
        _fill_journal(draft, payload, base_currency)
    else:
        _fill_invoice(draft, payload, kind)

    return draft


def _fill_invoice(draft: Draft, payload: Dict[str, Any], kind: str) -> None:
    """يملأ مسودة فاتورة بيع/شراء ويضيف تحذيرات الدقة."""

    if kind == DRAFT_INVOICE_SALES:
        draft.party_kind = "customer"
        draft.party_id = str(
            payload.get("customer_id") or payload.get("party_id") or ""
        ).strip()
        draft.party_name = str(
            payload.get("customer_name") or payload.get("party_name") or ""
        ).strip()
    else:
        draft.party_kind = "supplier"
        draft.party_id = str(
            payload.get("supplier_id") or payload.get("party_id") or ""
        ).strip()
        draft.party_name = str(
            payload.get("supplier_name") or payload.get("party_name") or ""
        ).strip()

    if not draft.party_name:
        draft.warnings.append("لم يُحدَّد اسم الطرف (العميل أو المورد) في المسودة.")
    if not draft.party_id:
        draft.warnings.append(
            "معرّف الطرف غير محدد — ستُطابق الاسم يدوياً عند فتح المسودة."
        )

    raw_lines = payload.get("lines") or payload.get("items") or []
    if not isinstance(raw_lines, list):
        raw_lines = []

    for idx, raw in enumerate(raw_lines, start=1):
        if not isinstance(raw, dict):
            continue
        qty = _to_float(raw.get("quantity", raw.get("qty")), 0.0)
        price = _to_float(raw.get("unit_price", raw.get("price")), 0.0)
        total = _to_float(raw.get("total"), 0.0)
        if total == 0.0 and qty and price:
            total = round(qty * price, 2)
        name = str(
            raw.get("product_name") or raw.get("item_name") or raw.get("name") or ""
        ).strip()
        if not name:
            draft.warnings.append(f"البند {idx} بلا اسم صنف.")
        if qty <= 0:
            draft.warnings.append(f"كمية البند «{name or idx}» غير صحيحة ({qty:g}).")
        line = DraftLine(
            product_id=str(raw.get("product_id") or "").strip(),
            product_code=str(raw.get("product_code") or raw.get("code") or "").strip(),
            product_name=name,
            quantity=qty,
            unit_price=price,
            total=total,
            unit=str(raw.get("unit") or "").strip(),
            notes=str(raw.get("notes") or "").strip(),
        )
        draft.lines.append(line)

    if not draft.lines:
        draft.warnings.append("المسودة لا تحتوي أي بنود.")

    declared_total = _to_float(payload.get("amount_total", payload.get("total")), 0.0)
    draft.recompute_total()
    if declared_total and draft.lines:
        if abs(declared_total - draft.amount_total) > 0.01:
            draft.warnings.append(
                "الإجمالي المذكور في رد النموذج "
                f"({declared_total:g}) لا يساوي مجموع البنود ({draft.amount_total:g})."
            )
    elif declared_total and not draft.lines:
        draft.amount_total = declared_total


def _fill_journal(draft: Draft, payload: Dict[str, Any], base_currency: str) -> None:
    """يملأ مسودة قيد ويضمن التوازن أو يحذّر صراحةً."""

    draft.party_name = ""
    raw_sides = (
        payload.get("sides")
        or payload.get("lines")
        or payload.get("entries")
        or []
    )
    if not isinstance(raw_sides, list):
        raw_sides = []

    for idx, raw in enumerate(raw_sides, start=1):
        if not isinstance(raw, dict):
            continue
        debit = _to_float(raw.get("debit"), 0.0)
        credit = _to_float(raw.get("credit"), 0.0)
        code = str(raw.get("account_code") or raw.get("code") or "").strip()
        name = str(raw.get("account_name") or raw.get("name") or "").strip()
        if not code and not name:
            draft.warnings.append(f"الطرف {idx} بلا حساب محدد.")
        if debit > 0 and credit > 0:
            draft.warnings.append(
                f"الطرف «{name or code or idx}» يحمل مديناً ودائناً معاً — تحقق منه."
            )
        if debit == 0 and credit == 0:
            draft.warnings.append(f"الطرف «{name or code or idx}» بلا مبلغ.")
        draft.sides.append(
            JournalSide(
                account_code=code,
                account_name=name,
                debit=debit,
                credit=credit,
                description=str(raw.get("description") or "").strip(),
            )
        )

    if not draft.sides:
        draft.warnings.append("القيد لا يحتوي أي أطراف.")

    total_debit = round(sum(s.debit for s in draft.sides), 2)
    total_credit = round(sum(s.credit for s in draft.sides), 2)
    draft.amount_total = total_debit
    if draft.sides and abs(total_debit - total_credit) > 0.01:
        draft.warnings.append(
            f"القيد غير متوازن: مدين {total_debit:g} مقابل دائن {total_credit:g}."
        )

    # يكمل الوصف من النص إن غاب.
    if not draft.description and draft.notes:
        draft.description = draft.notes


__all__ = [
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
    "VALID_INTENTS",
    "build_reply",
    "extract_json",
    "normalize_draft",
]
