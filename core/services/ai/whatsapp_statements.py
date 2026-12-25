# core/services/ai/whatsapp_statements.py
"""
YAseen ERP — قوالب كشف الحساب عبر واتساب
=========================================

مولّد نصوص جاهزة للإرسال إلى العميل عبر واتساب، بثلاثة قوالب عربية:
المختصر الرسمي، التفصيلي، والتذكير الودّي.

المبدأ الحاكم: **الأرقام من قاعدة البيانات فقط**
-----------------------------------------------
لا يُحسب أي رقم هنا تقديراً ولا يُستدعى نموذج لغوي. كل مبلغ يأتي من
``invoices`` و``payments`` عبر مجموع دقيق بـ ``Decimal``، ثم يُنسَّق
بعدد المنازل العشرية وعملة المنشأة من الإعدادات.

للضمان الرياضي: منطق الحساب هنا **مطابق لمنطق كشف الحساب المعتمد** في
``api_routers/customers.py::customer_statement``:

    الرصيد المستحق = مجموع الفواتير المرحّلة
                   − مجموع دفعات القبض غير الملغاة
                   − مرتجعات (فواتير مرحّلة بمبلغ سالب)
                   + الرصيد الافتتاحي قبل تاريخ البداية

ولذلك يطابق رقم واتساب رقم شاشة كشف الحساب بالقرش الواحد.

بلا إنترنت، بلا OpenCode
------------------------
هذه الوحدة لا تتصل بأي مزوّد ذكاء اصطناعي ولا بالشبكة إطلاقاً. رابط
``wa.me`` يُبنى نصّياً، وفتحه يتمّ في الواجهة عبر المتصفّح/واتساب المكتبي.
لو غاب رقم العميل أو فشل فتح الرابط، تعود الواجهة برسالة عربية واضحة
دون أي استثناء تقني.
"""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import quote

logger = logging.getLogger(__name__)

# =============================================================================
# ثوابت
# =============================================================================

#: أنواع القوالب المعتمدة.
TEMPLATE_BRIEF = "brief"   # القالب المختصر الرسمي
TEMPLATE_DETAIL = "detail"  # القالب التفصيلي
TEMPLATE_REMINDER = "reminder"  # قالب التذكير الودّي

TEMPLATE_ORDER: Tuple[str, ...] = (TEMPLATE_BRIEF, TEMPLATE_DETAIL, TEMPLATE_REMINDER)

TEMPLATE_LABELS_AR: Dict[str, str] = {
    TEMPLATE_BRIEF: "مختصر رسمي",
    TEMPLATE_DETAIL: "تفصيلي",
    TEMPLATE_REMINDER: "تذكير ودّي",
}

TEMPLATE_DESCRIPTIONS_AR: Dict[str, str] = {
    TEMPLATE_BRIEF: "إجمالي الفواتير والدفعات والرصيد المستحق — رسالة رسمية قصيرة.",
    TEMPLATE_DETAIL: "الرصيد السابق، آخر الحركات بالتاريخ والمستند، والرصيد النهائي.",
    TEMPLATE_REMINDER: "تذكير مهذّب بالرصيد المستحق حتى تاريخ اليوم وطلب إشعار التحويل.",
}

#: حالات الدفعات المستبعدة من الرصيد (ملغاة أو مرفوضة).
PAYMENT_EXCLUDED_STATUSES: Tuple[str, ...] = ("cancelled", "rejected")

#: حالات الفاتورة المعتمدة في الرصيد.
INVOICE_POSTED_STATUS = "posted"
INVOICE_CANCELLED_STATUS = "cancelled"

#: أقصى عدد حركات يُدرَج في القالب التفصيلي — يبقي الرسالة مقروءة.
MAX_DETAIL_MOVEMENTS = 12

#: أقصى عدد فروع تُفصّل في الرسالة.
MAX_BRANCH_LINES = 8

#: أسماء الأشهر العربية (ميلادية) — لتنسيق التاريخ بصيغة مقروءة.
_AR_MONTHS: Tuple[str, ...] = (
    "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو",
    "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر",
)

#: رموز العملات المعروفة عند غياب الرمز من قاعدة البيانات.
_CURRENCY_SYMBOLS: Dict[str, str] = {
    "USD": "$",
    "EUR": "€",
    "GBP": "£",
    "SAR": "ر.س",
    "AED": "د.إ",
    "EGP": "ج.م",
    "IQD": "د.ع",
    "SYP": "ل.س",
    "LBP": "ل.ل",
    "JOD": "د.أ",
    "KWD": "د.ك",
    "QAR": "ر.ق",
    "OMR": "ر.ع",
    "BHD": "د.ب",
    "YER": "ر.ي",
    "TRY": "₺",
    "TRY2": "₺",
}


# =============================================================================
# أدوات عامة
# =============================================================================


class StatementError(Exception):
    """خطأ مفهوم للمستخدم — يُترجم إلى رسالة عربية في الواجهة."""

    def __init__(self, message_ar: str, code: str = "statement_error") -> None:
        super().__init__(message_ar)
        self.message_ar = message_ar
        self.code = code


def _dec(value: Any) -> Decimal:
    """تحويل آمن إلى ``Decimal`` بلا استثناء."""

    if value is None:
        return Decimal("0")
    if isinstance(value, Decimal):
        return value
    try:
        return Decimal(str(value))
    except (InvalidOperation, ValueError, TypeError):
        return Decimal("0")


def _as_date(value: Any) -> Optional[date]:
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if isinstance(value, str) and value.strip():
        text = value.strip()[:10]
        try:
            return date.fromisoformat(text)
        except ValueError:
            return None
    return None


def format_date_ar(value: Any) -> str:
    """تنسيق تاريخ عربي مقروء: 2026-12-02 → 2 ديسمبر 2026."""

    day = _as_date(value)
    if day is None:
        return ""
    return f"{day.day} {_AR_MONTHS[day.month - 1]} {day.year}"


def _currency_symbol(code: str) -> str:
    token = (code or "").strip().upper()
    if not token:
        return ""
    return _CURRENCY_SYMBOLS.get(token, token)


def format_amount(value: Any, decimals: int = 2, currency: str = "") -> str:
    """مبلغ منسّق بـ ``Decimal`` مع فاصل آلاف ورمز العملة."""

    amount = _dec(value)
    places = decimals if isinstance(decimals, int) and 0 <= decimals <= 6 else 2
    quant = Decimal(1).scaleb(-places)
    try:
        rounded = amount.quantize(quant)
    except (InvalidOperation, ValueError):
        rounded = Decimal("0")
    text = f"{rounded:,.{places}f}"
    symbol = _currency_symbol(currency)
    return f"{text} {symbol}".strip() if symbol else text


def normalize_phone(raw: Any) -> str:
    """
    تجهيز رقم الهاتف لرابط واتساب: أرقام فقط بلا ``+`` ولا مسافات.

    يعيد نصاً فارغاً عند غياب الرقم أو عند كونه غير صالح — فتتعامل الواجهة
    مع الحالة برسالة عربية واضحة.
    """

    if raw is None:
        return ""
    text = str(raw).strip()
    if not text:
        return ""
    digits = re.sub(r"[^\d]", "", text)
    if not digits:
        return ""
    # 00 كبديل عن +  (مثال: 00964... → 964...)
    if digits.startswith("00"):
        digits = digits[2:]
    if digits.startswith("0") and len(digits) <= 11:
        # رقم محلي بادئته صفر وليس فيه رمز دولة — لا نستطيع تخمين الدولة.
        return ""
    if not (8 <= len(digits) <= 15):
        return ""
    return digits


def build_whatsapp_link(phone: str, text: str) -> str:
    """رابط واتساب مع نص مُرمَّز بأمان (بلا أي حرف مكسور)."""

    digits = normalize_phone(phone)
    body = quote(text or "", safe="")
    if digits:
        return f"https://wa.me/{digits}?text={body}"
    # بلا رقم: رابط مشاركة عام — الواجهة تشرح للمستخدم اختيار جهة الاتصال.
    return f"https://wa.me/?text={body}"


# =============================================================================
# النماذج
# =============================================================================


@dataclass
class BranchTotal:
    """إجمالي فرع واحد من فروع العميل."""

    branch_id: str = ""
    branch_name: str = ""
    branch_code: str = ""
    invoices_total: Decimal = Decimal("0")
    payments_total: Decimal = Decimal("0")
    balance: Decimal = Decimal("0")

    def to_dict(self, decimals: int, currency: str) -> Dict[str, Any]:
        return {
            "branch_id": self.branch_id,
            "branch_name": self.branch_name,
            "branch_code": self.branch_code,
            "invoices_total": float(self.invoices_total),
            "payments_total": float(self.payments_total),
            "balance": float(self.balance),
            "invoices_text": format_amount(self.invoices_total, decimals, currency),
            "payments_text": format_amount(self.payments_total, decimals, currency),
            "balance_text": format_amount(self.balance, decimals, currency),
        }


@dataclass
class Movement:
    """حركة واحدة في كشف الحساب."""

    date: Any
    kind: str  # invoice | payment | return | cancel
    reference: str = ""
    description: str = ""
    debit: Decimal = Decimal("0")
    credit: Decimal = Decimal("0")
    branch_name: str = ""

    @property
    def amount(self) -> Decimal:
        return self.debit - self.credit

    def to_dict(self, decimals: int, currency: str) -> Dict[str, Any]:
        return {
            "date": _as_date(self.date).isoformat() if _as_date(self.date) else "",
            "date_text": format_date_ar(self.date),
            "kind": self.kind,
            "reference": self.reference,
            "description": self.description,
            "debit": float(self.debit),
            "credit": float(self.credit),
            "amount": float(self.amount),
            "amount_text": format_amount(abs(self.amount), decimals, currency),
            "branch_name": self.branch_name,
        }


@dataclass
class StatementFigures:
    """الأرقام الدقيقة المستخرجة من قاعدة البيانات."""

    customer_id: str = ""
    customer_name: str = ""
    customer_code: str = ""
    customer_phone: str = ""
    currency: str = ""
    decimals: int = 2
    company_name: str = ""
    from_date: Optional[date] = None
    to_date: Optional[date] = None
    opening_balance: Decimal = Decimal("0")
    invoices_total: Decimal = Decimal("0")
    payments_total: Decimal = Decimal("0")
    returns_total: Decimal = Decimal("0")
    closing_balance: Decimal = Decimal("0")
    invoices_count: int = 0
    payments_count: int = 0
    returns_count: int = 0
    branches: List[BranchTotal] = field(default_factory=list)
    movements: List[Movement] = field(default_factory=list)
    labels: Dict[str, str] = field(default_factory=dict)

    # ------------------------------------------------------------------ عرض
    def label(self, key: str, fallback: str) -> str:
        value = (self.labels.get(key) or "").strip()
        return value or fallback

    def money(self, value: Any) -> str:
        return format_amount(value, self.decimals, self.currency)

    def to_dict(self) -> Dict[str, Any]:
        return {
            "customer_id": self.customer_id,
            "customer_name": self.customer_name,
            "customer_code": self.customer_code,
            "customer_phone": self.customer_phone,
            "currency": self.currency,
            "decimals": self.decimals,
            "company_name": self.company_name,
            "from_date": self.from_date.isoformat() if self.from_date else None,
            "to_date": self.to_date.isoformat() if self.to_date else None,
            "opening_balance": float(self.opening_balance),
            "invoices_total": float(self.invoices_total),
            "payments_total": float(self.payments_total),
            "returns_total": float(self.returns_total),
            "closing_balance": float(self.closing_balance),
            "invoices_count": self.invoices_count,
            "payments_count": self.payments_count,
            "returns_count": self.returns_count,
            "opening_balance_text": self.money(self.opening_balance),
            "invoices_total_text": self.money(self.invoices_total),
            "payments_total_text": self.money(self.payments_total),
            "returns_total_text": self.money(self.returns_total),
            "closing_balance_text": self.money(self.closing_balance),
            "branches": [b.to_dict(self.decimals, self.currency) for b in self.branches],
            "movements": [m.to_dict(self.decimals, self.currency) for m in self.movements],
        }


@dataclass
class StatementResult:
    """نتيجة التوليد: نص جاهز + رابط + أرقام + تحذيرات عربية."""

    ok: bool
    template: str
    template_label_ar: str
    text: str = ""
    whatsapp_url: str = ""
    figures: Optional[StatementFigures] = None
    warnings_ar: List[str] = field(default_factory=list)
    message_ar: str = ""

    def to_dict(self) -> Dict[str, Any]:
        payload: Dict[str, Any] = {
            "ok": self.ok,
            "template": self.template,
            "template_label_ar": self.template_label_ar,
            "text": self.text,
            "whatsapp_url": self.whatsapp_url,
            "warnings_ar": list(self.warnings_ar),
            "message_ar": self.message_ar,
            "templates": [
                {
                    "key": key,
                    "label_ar": TEMPLATE_LABELS_AR[key],
                    "description_ar": TEMPLATE_DESCRIPTIONS_AR[key],
                }
                for key in TEMPLATE_ORDER
            ],
        }
        if self.figures is not None:
            payload["figures"] = self.figures.to_dict()
        return payload


# =============================================================================
# استخراج الأرقام من قاعدة البيانات
# =============================================================================


def _read_org_settings() -> Dict[str, Any]:
    """إعدادات المنشأة (العملة، المنازل العشرية، الاسم، التسميات) بلا استثناء."""

    try:
        from core.services.ai.context import AccountingContextBuilder

        ctx = AccountingContextBuilder().build("", uow=None)
        return {
            "company_name": ctx.company_name,
            "currency": ctx.base_currency,
            "decimals": ctx.decimals,
            "labels": dict(ctx.labels or {}),
        }
    except Exception:  # noqa: BLE001 — الإعدادات إثراء لا شرط
        logger.warning("whatsapp.settings_unavailable", exc_info=True)
        return {
            "company_name": "",
            "currency": "USD",
            "decimals": 2,
            "labels": {
                "term_customer": "العميل",
                "term_supplier": "المورد",
                "term_item": "الصنف",
                "term_invoice": "الفاتورة",
            },
        }


def _currency_decimals(session: Any, currency: str, default: int = 2) -> int:
    """منازل عشرية حسب العملة إن كان العمود موجوداً، وإلا الافتراضي."""

    if session is None or not currency:
        return default
    try:
        from sqlalchemy import text

        row = session.execute(
            text(
                "SELECT decimal_places FROM currencies WHERE code = :code LIMIT 1"
            ),
            {"code": currency},
        ).first()
        if row and row[0] is not None:
            value = int(row[0])
            if 0 <= value <= 6:
                return value
    except Exception:  # noqa: BLE001 — الجدول أو العمود قد لا يُوجد
        logger.debug("whatsapp.currency_decimals_unavailable", exc_info=True)
    return default


def collect_figures(
    customer_id: str,
    session: Any,
    *,
    from_date: Optional[date] = None,
    to_date: Optional[date] = None,
    detail_limit: int = MAX_DETAIL_MOVEMENTS,
) -> StatementFigures:
    """
    يقرأ الأرقام الدقيقة للعميل من ``invoices`` و``payments``.

    ``session`` جلسة SQLAlchemy مفتوحة (من ``bootstrap.uow()``) — لا تُغلق هنا.
    يرفع :class:`StatementError` برسالة عربية إذا لم يوجد العميل.
    """

    from sqlalchemy import text

    if not customer_id or not str(customer_id).strip():
        raise StatementError("لم يتم تحديد العميل المطلوب.", "missing_customer")

    today = date.today()
    end = to_date or today
    start = from_date

    org = _read_org_settings()
    figures = StatementFigures(
        customer_id=str(customer_id),
        currency=str(org.get("currency") or "USD"),
        decimals=int(org.get("decimals") or 2),
        company_name=str(org.get("company_name") or ""),
        from_date=start,
        to_date=end,
        labels=dict(org.get("labels") or {}),
    )

    row = session.execute(
        text(
            "SELECT id, code, name, phone, mobile, currency FROM customers "
            "WHERE id::text = :cid LIMIT 1"
        ),
        {"cid": str(customer_id)},
    ).mappings().first()
    if row is None:
        raise StatementError("العميل غير موجود في قاعدة البيانات.", "customer_not_found")

    figures.customer_code = str(row.get("code") or "")
    figures.customer_name = str(row.get("name") or "")
    figures.customer_phone = str(row.get("phone") or row.get("mobile") or "")
    row_currency = str(row.get("currency") or "").strip()
    if row_currency:
        figures.currency = row_currency
    figures.decimals = _currency_decimals(session, figures.currency, figures.decimals)

    # ── الفواتير: المرحّلة فقط (الموجبة دين، السالبة مرتجع) ────────────────
    inv_rows = session.execute(
        text(
            "SELECT number, invoice_date, status, total_amount, "
            "COALESCE(customer_branch_id, '') AS branch_id, "
            "COALESCE(customer_branch_name, '') AS branch_name, "
            "COALESCE(customer_branch_code, '') AS branch_code "
            "FROM invoices WHERE customer_id = :cid AND invoice_date::date <= :to "
            "ORDER BY invoice_date, number"
        ),
        {"cid": str(customer_id), "to": end},
    ).mappings().all()

    # ── الدفعات: قبض فقط، بلا الملغاة/المرفوضة ──────────────────────────────
    pay_rows = session.execute(
        text(
            "SELECT code, payment_date, amount, status, "
            "COALESCE(customer_branch_id, '') AS branch_id, "
            "COALESCE(customer_branch_name, '') AS branch_name, "
            "COALESCE(customer_branch_code, '') AS branch_code "
            "FROM payments WHERE customer_id = :cid AND payment_type = 'receive' "
            "AND payment_date::date <= :to ORDER BY payment_date, code"
        ),
        {"cid": str(customer_id), "to": end},
    ).mappings().all()

    movements: List[Movement] = []
    branch_index: Dict[str, BranchTotal] = {}

    def branch_for(branch_id: str, branch_name: str, branch_code: str) -> Optional[BranchTotal]:
        token = (branch_id or "").strip()
        name = (branch_name or "").strip()
        if not token and not name:
            return None
        key = token or name
        entry = branch_index.get(key)
        if entry is None:
            entry = BranchTotal(
                branch_id=token,
                branch_name=name or "فرع غير مسمّى",
                branch_code=(branch_code or "").strip(),
            )
            branch_index[key] = entry
        return entry

    for inv in inv_rows:
        status = str(inv.get("status") or "").lower()
        if status == INVOICE_CANCELLED_STATUS:
            movements.append(
                Movement(
                    date=inv.get("invoice_date"),
                    kind="cancel",
                    reference=str(inv.get("number") or ""),
                    description=f"إلغاء {figures.label('term_invoice', 'فاتورة')} "
                    f"{inv.get('number') or ''}",
                    credit=Decimal("0"),
                    branch_name=str(inv.get("branch_name") or ""),
                )
            )
            continue
        if status != INVOICE_POSTED_STATUS:
            continue
        amount = _dec(inv.get("total_amount"))
        if amount == 0:
            continue
        branch = branch_for(
            str(inv.get("branch_id") or ""),
            str(inv.get("branch_name") or ""),
            str(inv.get("branch_code") or ""),
        )
        if amount > 0:
            figures.invoices_total += amount
            figures.invoices_count += 1
            if branch is not None:
                branch.invoices_total += amount
            movements.append(
                Movement(
                    date=inv.get("invoice_date"),
                    kind="invoice",
                    reference=str(inv.get("number") or ""),
                    description=f"{figures.label('term_invoice', 'فاتورة')} "
                    f"{inv.get('number') or ''}",
                    debit=amount,
                    branch_name=str(inv.get("branch_name") or ""),
                )
            )
        else:
            credit = abs(amount)
            figures.returns_total += credit
            figures.returns_count += 1
            # المرتجع يخفّض مديونية العميل: يُحتسب دائناً في الرصيد.
            if branch is not None:
                branch.invoices_total -= credit
            movements.append(
                Movement(
                    date=inv.get("invoice_date"),
                    kind="return",
                    reference=str(inv.get("number") or ""),
                    description=f"مرتجع {figures.label('term_invoice', 'فاتورة')} "
                    f"{inv.get('number') or ''}",
                    credit=credit,
                    branch_name=str(inv.get("branch_name") or ""),
                )
            )

    for pay in pay_rows:
        status = str(pay.get("status") or "").lower()
        if status in PAYMENT_EXCLUDED_STATUSES:
            continue
        amount = _dec(pay.get("amount"))
        if amount == 0:
            continue
        figures.payments_total += amount
        figures.payments_count += 1
        branch = branch_for(
            str(pay.get("branch_id") or ""),
            str(pay.get("branch_name") or ""),
            str(pay.get("branch_code") or ""),
        )
        if branch is not None:
            branch.payments_total += amount
        movements.append(
            Movement(
                date=pay.get("payment_date"),
                kind="payment",
                reference=str(pay.get("code") or ""),
                description=f"دفعة {pay.get('code') or ''}",
                credit=amount,
                branch_name=str(pay.get("branch_name") or ""),
            )
        )

    movements.sort(key=lambda m: (_as_date(m.date) or date.min, m.reference))

    # ── الرصيد الافتتاحي قبل تاريخ البداية ─────────────────────────────────
    if start is not None:
        for item in movements:
            when = _as_date(item.date)
            if when is not None and when < start:
                figures.opening_balance += item.debit - item.credit
        period_movements = [
            m for m in movements if (_as_date(m.date) or date.min) >= start
        ]
    else:
        period_movements = list(movements)

    period_net = sum((m.debit - m.credit for m in period_movements), Decimal("0"))
    figures.closing_balance = figures.opening_balance + period_net
    figures.movements = period_movements[-detail_limit:] if detail_limit else []

    # ── تفصيل الفروع: الأرصدة المفتوحة فقط ────────────────────────────────
    for entry in branch_index.values():
        entry.balance = entry.invoices_total - entry.payments_total
    figures.branches = sorted(
        [b for b in branch_index.values() if b.balance != 0 or b.invoices_total != 0],
        key=lambda b: (-abs(b.balance), b.branch_name),
    )[:MAX_BRANCH_LINES]

    return figures


# =============================================================================
# القوالب النصية
# =============================================================================


def _greeting(figures: StatementFigures, formal: bool = True) -> str:
    customer = figures.label("term_customer", "العميل")
    name = figures.customer_name or customer
    if formal:
        return f"السيد/ {name} المحترم"
    return f"أهلاً {name}"


def _signature(figures: StatementFigures) -> str:
    if figures.company_name:
        return f"مع التقدير،\n{figures.company_name}"
    return "مع التقدير،\nإدارة الحسابات"


def render_brief(figures: StatementFigures) -> str:
    """القالب المختصر الرسمي: أرقام أساسية + تفصيل الفروع."""

    invoice_label = figures.label("term_invoice", "فاتورة")
    lines: List[str] = []
    if figures.company_name:
        lines.append(f"*{figures.company_name}*")
        lines.append("*كشف حساب*")
    else:
        lines.append("*كشف حساب*")
    lines.append("")
    lines.append(_greeting(figures, formal=True))
    lines.append("")
    lines.append(f"التاريخ: {format_date_ar(figures.to_date)}")
    if figures.from_date:
        lines.append(f"عن الفترة: من {format_date_ar(figures.from_date)} "
                     f"إلى {format_date_ar(figures.to_date)}")
    lines.append("")
    lines.append(f"إجمالي الفواتير: {figures.money(figures.invoices_total)}")
    lines.append(f"إجمالي الدفعات: {figures.money(figures.payments_total)}")
    if figures.returns_total:
        lines.append(f"المرتجعات: {figures.money(figures.returns_total)}")
    if figures.opening_balance:
        lines.append(f"الرصيد السابق: {figures.money(figures.opening_balance)}")
    lines.append(f"*الرصيد المستحق: {figures.money(figures.closing_balance)}*")

    if figures.branches:
        lines.append("")
        lines.append("*تفصيل الفروع:*")
        for branch in figures.branches:
            name = branch.branch_name
            if branch.branch_code:
                name = f"{name} ({branch.branch_code})"
            lines.append(f"• {name}: {figures.money(branch.balance)}")

    lines.append("")
    if figures.invoices_count or figures.payments_count:
        lines.append(
            f"عدد المستندات: {figures.invoices_count} {invoice_label} "
            f"و {figures.payments_count} دفعة."
        )
    lines.append("في حال وجود أي ملاحظة على هذه الأرقام، يسعدنا تواصلكم معنا.")
    lines.append("")
    lines.append(_signature(figures))
    return "\n".join(lines).strip()


def render_detail(figures: StatementFigures) -> str:
    """القالب التفصيلي: الرصيد السابق + آخر الحركات + الرصيد النهائي."""

    invoice_label = figures.label("term_invoice", "فاتورة")
    lines: List[str] = []
    if figures.company_name:
        lines.append(f"*{figures.company_name}*")
    lines.append("*كشف حساب تفصيلي*")
    lines.append("")
    lines.append(_greeting(figures, formal=True))
    lines.append("")
    period = f"حتى {format_date_ar(figures.to_date)}"
    if figures.from_date:
        period = (f"من {format_date_ar(figures.from_date)} "
                  f"إلى {format_date_ar(figures.to_date)}")
    lines.append(f"الفترة: {period}")
    if figures.customer_code:
        lines.append(f"رمز الحساب: {figures.customer_code}")
    lines.append("")
    lines.append(f"الرصيد السابق: {figures.money(figures.opening_balance)}")

    if figures.movements:
        lines.append("")
        lines.append("*آخر الحركات:*")
        for item in figures.movements:
            sign = "−" if item.credit > item.debit else "+"
            amount = abs(item.amount)
            descriptor = item.description or item.reference
            if item.kind == "payment":
                descriptor = f"سند قبض {item.reference}".strip()
            lines.append(
                f"• {format_date_ar(item.date)} | {descriptor} | "
                f"{sign}{figures.money(amount)}"
            )
    else:
        lines.append("")
        lines.append("لا توجد حركات مسجّلة في هذه الفترة.")

    lines.append("")
    lines.append(f"إجمالي الفواتير: {figures.money(figures.invoices_total)}")
    lines.append(f"إجمالي الدفعات: {figures.money(figures.payments_total)}")
    if figures.returns_total:
        lines.append(f"المرتجعات: {figures.money(figures.returns_total)}")
    lines.append(f"*الرصيد النهائي المستحق: {figures.money(figures.closing_balance)}*")

    if figures.branches:
        lines.append("")
        lines.append("*توزيع الرصيد على الفروع:*")
        for branch in figures.branches:
            name = branch.branch_name
            if branch.branch_code:
                name = f"{name} ({branch.branch_code})"
            lines.append(f"• {name}: {figures.money(branch.balance)}")

    lines.append("")
    lines.append(
        f"عدد المستندات في الفترة: {figures.invoices_count} {invoice_label} "
        f"و {figures.payments_count} دفعة."
    )
    lines.append("")
    lines.append(_signature(figures))
    return "\n".join(lines).strip()


def render_reminder(figures: StatementFigures) -> str:
    """قالب التذكير الودّي: رصيد مستحق حتى اليوم + طلب إشعار التحويل."""

    lines: List[str] = []
    lines.append(_greeting(figures, formal=False))
    lines.append("")
    if figures.company_name:
        lines.append(f"معكم {figures.company_name} — تذكير ودّي بخصوص حسابكم.")
    else:
        lines.append("تذكير ودّي بخصوص حسابكم.")
    lines.append("")
    lines.append(
        f"بحسب سجلاتنا حتى تاريخ {format_date_ar(figures.to_date)}، "
        f"يبلغ الرصيد المستحق على حسابكم:"
    )
    lines.append(f"*{figures.money(figures.closing_balance)}*")
    if figures.opening_balance:
        lines.append("")
        lines.append(f"الرصيد السابق: {figures.money(figures.opening_balance)}")
    lines.append("")
    lines.append(
        "نرجو التكرّم بالتحويل في أقرب وقت مناسب لكم. وإذا كنتم قد أرسلتم "
        "الدفعة مؤخراً، فيسعدنا أن ترسلوا لنا إشعار التحويل (صورة أو رقم "
        "الحوالة) لنحدّث حسابكم فوراً."
    )
    if figures.branches:
        lines.append("")
        lines.append("*تفصيل الرصيد:*")
        for branch in figures.branches:
            name = branch.branch_name
            if branch.branch_code:
                name = f"{name} ({branch.branch_code})"
            lines.append(f"• {name}: {figures.money(branch.balance)}")
    lines.append("")
    lines.append("شاكرين تعاونكم، ونتطلع لخدمتكم دائماً.")
    lines.append("")
    lines.append(_signature(figures))
    return "\n".join(lines).strip()


_RENDERERS = {
    TEMPLATE_BRIEF: render_brief,
    TEMPLATE_DETAIL: render_detail,
    TEMPLATE_REMINDER: render_reminder,
}


def normalize_template(template: Any) -> str:
    """توحيد اسم القالب مع تقبّل الأسماء العربية والمرادفات."""

    raw = str(template or "").strip().lower()
    if not raw:
        return TEMPLATE_BRIEF
    aliases = {
        "brief": TEMPLATE_BRIEF,
        "short": TEMPLATE_BRIEF,
        "summary": TEMPLATE_BRIEF,
        "formal": TEMPLATE_BRIEF,
        "مختصر": TEMPLATE_BRIEF,
        "مختصر رسمي": TEMPLATE_BRIEF,
        "رسمي": TEMPLATE_BRIEF,
        "detail": TEMPLATE_DETAIL,
        "detailed": TEMPLATE_DETAIL,
        "full": TEMPLATE_DETAIL,
        "تفصيلي": TEMPLATE_DETAIL,
        "مفصل": TEMPLATE_DETAIL,
        "reminder": TEMPLATE_REMINDER,
        "friendly": TEMPLATE_REMINDER,
        "soft": TEMPLATE_REMINDER,
        "تذكير": TEMPLATE_REMINDER,
        "تذكير ودي": TEMPLATE_REMINDER,
        "تذكير ودّي": TEMPLATE_REMINDER,
        "ودي": TEMPLATE_REMINDER,
        "ودّي": TEMPLATE_REMINDER,
    }
    if raw in aliases:
        return aliases[raw]
    for key in TEMPLATE_ORDER:
        if key in raw:
            return key
    return TEMPLATE_BRIEF


def render_statement(figures: StatementFigures, template: Any = TEMPLATE_BRIEF) -> str:
    """يبني نص القالب المطلوب من الأرقام الجاهزة."""

    key = normalize_template(template)
    renderer = _RENDERERS.get(key, render_brief)
    return renderer(figures)


def build_statement(
    session: Any,
    customer_id: str,
    *,
    template: Any = TEMPLATE_BRIEF,
    from_date: Optional[date] = None,
    to_date: Optional[date] = None,
    include_link: bool = True,
) -> StatementResult:
    """
    المسار الكامل: قراءة الأرقام → بناء النص → بناء رابط واتساب.

    لا يرفع استثناءات تقنية: أي خطأ متوقّع يعود كـ ``StatementResult``
    بـ ``ok=False`` ورسالة عربية مفهومة للمستخدم.
    """

    key = normalize_template(template)
    label = TEMPLATE_LABELS_AR.get(key, "مختصر رسمي")

    try:
        figures = collect_figures(
            customer_id,
            session,
            from_date=from_date,
            to_date=to_date,
        )
        text = render_statement(figures, key)
        warnings: List[str] = []
        phone = normalize_phone(figures.customer_phone)
        if not figures.customer_phone:
            warnings.append(
                "لا يوجد رقم هاتف مسجّل لهذا العميل — انسخ النص وأرسله يدوياً."
            )
        elif not phone:
            warnings.append(
                "رقم الهاتف المسجّل غير صالح للإرسال الدولي — انسخ النص "
                "وأرسله يدوياً، أو حدّث الرقم في بطاقة العميل."
            )
        url = build_whatsapp_link(figures.customer_phone if include_link else "", text)
        return StatementResult(
            ok=True,
            template=key,
            template_label_ar=label,
            text=text,
            whatsapp_url=url,
            figures=figures,
            warnings_ar=warnings,
            message_ar=f"تم توليد كشف الحساب ({label}) بنجاح.",
        )
    except StatementError as exc:
        logger.info("whatsapp.statement.rejected", extra={"code": exc.code})
        return StatementResult(
            ok=False,
            template=key,
            template_label_ar=label,
            message_ar=exc.message_ar,
        )
    except Exception:  # noqa: BLE001 — لا نسرّب استثناءً تقنياً للمستخدم
        logger.exception("whatsapp.statement.failed")
        return StatementResult(
            ok=False,
            template=key,
            template_label_ar=label,
            message_ar="تعذّر توليد كشف الحساب الآن. حاول مرة أخرى بعد لحظات.",
        )


def template_catalog() -> List[Dict[str, str]]:
    """قائمة القوالب للواجهة — بلا قاعدة بيانات، تعمل دون اتصال."""

    return [
        {
            "key": key,
            "label_ar": TEMPLATE_LABELS_AR[key],
            "description_ar": TEMPLATE_DESCRIPTIONS_AR[key],
        }
        for key in TEMPLATE_ORDER
    ]


__all__ = [
    "MAX_DETAIL_MOVEMENTS",
    "PAYMENT_EXCLUDED_STATUSES",
    "TEMPLATE_BRIEF",
    "TEMPLATE_DESCRIPTIONS_AR",
    "TEMPLATE_DETAIL",
    "TEMPLATE_LABELS_AR",
    "TEMPLATE_ORDER",
    "TEMPLATE_REMINDER",
    "BranchTotal",
    "Movement",
    "StatementError",
    "StatementFigures",
    "StatementResult",
    "build_statement",
    "build_whatsapp_link",
    "collect_figures",
    "format_amount",
    "format_date_ar",
    "normalize_phone",
    "normalize_template",
    "render_brief",
    "render_detail",
    "render_reminder",
    "render_statement",
    "template_catalog",
]
