"""
YAseen ERP — سياق المحاسبة للذكاء الاصطناعي
=============================================

يبني «حزمة سياق خفيفة» تُرسل مع كل طلب إلى النموذج، بحيث يعمل النموذج
داخل واقع المنشأة لا في فراغ:

- العملة الأساسية وعدد المنازل العشرية.
- قاموس التسميات النشط من الإعدادات (العميل/المستفيد/المريض، الصنف/الخدمة...).
- نوع النشاط، والعملاء والموردون والأصناف **المطابَقون فعلياً** في نص المستخدم،
  بأسمائهم ومعرّفاتهم الحقيقية وأسعارهم.
- دليل الحسابات المتاح للقيود اليدوية.

فلسفة «السياق الخفيف»
--------------------
لا نرسل قاعدة البيانات إلى النموذج. نرسل فقط ما يخصّ الطلب:
- مطابقة اسمية ذكية (تطبيع عربي: تشكيل، تاء مربوطة، ألف همزة، مسافات).
- حدّ أعلى صارم للكيانات المُدرَجة كي لا تتضخم الطلبية.
- الأسعار الحقيقية من قاعدة البيانات، حتى لا يخترع النموذج سعراً.

هذا يجعل المسودة **مرتبطة بالواقع** وقابلة للمراجعة، لا نصاً تخمينياً.
"""

from __future__ import annotations

import logging
import re
import unicodedata
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, Dict, List, Optional, Tuple

logger = logging.getLogger(__name__)

#: سقف الكيانات المُدرَجة في السياق لكل نوع — يبقي الطلبية صغيرة وسريعة.
MAX_MATCHES_PER_KIND = 12
#: سقف بنود دليل الحسابات المُرسَل.
MAX_ACCOUNTS_IN_CONTEXT = 60

#: حروف عربية تُطبَّع قبل المطابقة (اختلافات الكتابة الشائعة).
_ARABIC_FOLD = {
    "أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا",
    "ى": "ي", "ئ": "ي", "ؤ": "و",
    "ة": "ه",
    "گ": "ك", "ک": "ك",
    "ژ": "ز", "پ": "ب", "چ": "ج", "ڤ": "ف",
}

#: كلمات عربية شائعة لا تفيد في المطابقة — تُستبعد كي لا يطابق «فاتورة» صنفاً.
_STOPWORDS = {
    "من", "الى", "إلى", "على", "في", "عن", "مع", "ال", "و", "او", "أو",
    "فاتورة", "فواتير", "مبيعات", "مشتريات", "شراء", "بيع", "قيد", "يومية",
    "سجل", "اصنع", "أنشئ", "انشئ", "اعمل", "اضف", "أضف", "اكتب", "سوي",
    "صنف", "اصناف", "أصناف", "خدمة", "خدمات", "عميل", "عميلا", "مورد",
    "بسعر", "بكمية", "كمية", "سعر", "دولار", "ليرة", "دينار", "اليوم",
    "تاريخ", "بدون", "ضريبة", "خصم", "اجمالي", "إجمالي", "له", "لها",
    "عليه", "منه", "منها", "هذا", "هذه", "ذلك", "التي", "الذي", "وعلى",
    "وتم", "ثم", "قد", "كل", "بعض", "غير", "بين", "عند", "لدي", "لدينا",
}

_AR_DIACRITICS = re.compile(r"[\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06ED]")
_NON_WORD = re.compile(r"[^\w\u0600-\u06FF]+", re.UNICODE)


def normalize_ar(text: str) -> str:
    """تطبيع نص عربي للمطابقة: بلا تشكيل، موحّد الحروف، مسافات مفردة."""

    if not text:
        return ""
    out = unicodedata.normalize("NFKC", str(text))
    out = _AR_DIACRITICS.sub("", out)
    out = "".join(_ARABIC_FOLD.get(ch, ch) for ch in out)
    return out.lower().strip()


def tokenize(text: str) -> List[str]:
    """يستخرج الكلمات المعتبرة من نص المستخدم."""

    return [
        t
        for t in _NON_WORD.split(normalize_ar(text))
        if len(t) >= 2 and t not in _STOPWORDS
    ]


@dataclass
class MatchedEntity:
    """كيان مطابَق من قاعدة البيانات — يحمل المعرّف الحقيقي."""

    kind: str  # customer | supplier | item | account
    id: str
    name: str
    code: str = ""
    price: float = 0.0
    currency: str = "USD"
    unit: str = ""
    extra: Dict[str, Any] = field(default_factory=dict)

    def to_prompt_line(self) -> str:
        parts = [f'"{self.name}"']
        if self.code:
            parts.append(f"code={self.code}")
        parts.append(f"id={self.id}")
        if self.price:
            parts.append(f"price={self.price:g}")
        if self.unit:
            parts.append(f"unit={self.unit}")
        item_kind = self.extra.get("item_kind")
        if item_kind:
            parts.append(f"kind={item_kind}")
        return f"- {self.kind}: " + ", ".join(parts)


@dataclass
class AccountingContext:
    """حزمة السياق الكاملة المرسلة إلى النموذج."""

    base_currency: str = "USD"
    decimals: int = 2
    labels: Dict[str, str] = field(default_factory=dict)
    business_type: str = ""
    company_name: str = ""
    customers: List[MatchedEntity] = field(default_factory=list)
    suppliers: List[MatchedEntity] = field(default_factory=list)
    items: List[MatchedEntity] = field(default_factory=list)
    accounts: List[MatchedEntity] = field(default_factory=list)
    today: str = ""

    # ------------------------------------------------------------------ عرض
    def label(self, key: str, fallback: str) -> str:
        """التسمية النشطة للمنشأة (العميل/المستفيد/المريض...)."""

        value = (self.labels.get(key) or "").strip()
        return value or fallback

    def to_prompt_text(self) -> str:
        """يحوّل السياق إلى كتلة نصية موجزة تُدرج في رسالة النظام."""

        lines: List[str] = []
        if self.company_name:
            lines.append(f"المنشأة: {self.company_name}")
        if self.business_type:
            lines.append(f"نوع النشاط: {self.business_type}")
        lines.append(f"العملة الأساسية: {self.base_currency} (منازل عشرية: {self.decimals})")
        if self.today:
            lines.append(f"تاريخ اليوم: {self.today}")

        label_pairs = [
            (self.label("term_customer", "العميل"), "العميل"),
            (self.label("term_supplier", "المورد"), "المورد"),
            (self.label("term_item", "الصنف"), "الصنف"),
            (self.label("term_invoice", "الفاتورة"), "الفاتورة"),
        ]
        distinct = {a for a, _ in label_pairs}
        if len(distinct) == 4:
            lines.append(
                "مصطلحات المنشأة: "
                f"العميل = «{label_pairs[0][0]}»، "
                f"المورد = «{label_pairs[1][0]}»، "
                f"الصنف = «{label_pairs[2][0]}»، "
                f"الفاتورة = «{label_pairs[3][0]}»"
            )
        elif len(distinct) == 1:
            lines.append(f"مصطلحات المنشأة: «{label_pairs[0][0]}»")

        for title, entities in (
            ("العملاء المطابَقون", self.customers),
            ("الموردون المطابَقون", self.suppliers),
            ("الأصناف/الخدمات المطابَقة", self.items),
            ("حسابات الدليل المتاحة", self.accounts),
        ):
            if not entities:
                continue
            lines.append(f"\n{title}:")
            lines.extend(e.to_prompt_line() for e in entities)

        return "\n".join(lines)

    def to_public_dict(self) -> Dict[str, Any]:
        """نسخة للواجهة (قائمة «ما فهمه المساعد») — بلا نصوص برومبت."""

        return {
            "base_currency": self.base_currency,
            "business_type": self.business_type,
            "company_name": self.company_name,
            "labels": dict(self.labels),
            "customers": [self._public(e) for e in self.customers],
            "suppliers": [self._public(e) for e in self.suppliers],
            "items": [self._public(e) for e in self.items],
            "accounts": [self._public(e) for e in self.accounts],
        }

    @staticmethod
    def _public(e: MatchedEntity) -> Dict[str, Any]:
        return {
            "id": e.id,
            "name": e.name,
            "code": e.code,
            "price": e.price,
            "currency": e.currency,
            "unit": e.unit,
            "item_kind": e.extra.get("item_kind", ""),
        }


# =============================================================================
# الباني
# =============================================================================


class AccountingContextBuilder:
    """يبني :class:`AccountingContext` من قاعدة البيانات وإعدادات المنشأة."""

    # ------------------------------------------------------------ الإعدادات
    @staticmethod
    def _read_settings() -> Dict[str, Any]:
        """قراءة الإعدادات المحفوظة بلا استثناء (تعمل ولو كان الجدول غائباً)."""

        try:
            from core.infrastructure.db.postgres.settings_repository import (
                SettingsRepository,
            )

            repo = SettingsRepository()
            merged: Dict[str, Any] = {}
            merged.update(repo.get_all(category="system") or {})
            merged.update(repo.get_all(category="advanced") or {})
            return merged
        except Exception:  # noqa: BLE001 — الإعدادات إثراء لا شرط
            logger.warning("ai.context.settings_unavailable", exc_info=True)
            return {}

    # ------------------------------------------------------------------ بناء
    def build(self, user_text: str, uow: Any = None) -> AccountingContext:
        """يبني السياق؛ ``uow`` اختياري — بدونها يقلّ السياق إلى الإعدادات."""

        from datetime import date

        saved = self._read_settings()
        ctx = AccountingContext(
            base_currency=str(saved.get("accounting_base_currency") or "USD"),
            decimals=_safe_int(saved.get("accounting_decimals"), 2),
            business_type=str(saved.get("company_activity") or ""),
            company_name=str(saved.get("company_name") or ""),
            today=date.today().isoformat(),
        )
        ctx.labels = {
            "term_customer": str(saved.get("term_customer") or "العميل"),
            "term_supplier": str(saved.get("term_supplier") or "المورد"),
            "term_item": str(saved.get("term_item") or "صنف"),
            "term_invoice": str(saved.get("term_invoice") or "فاتورة"),
        }

        if uow is None:
            return ctx

        tokens = tokenize(user_text)
        if not tokens:
            # لا مطابقة ممكنة، لكن نرسل عيّنة صغيرة كي يعرف النموذج الأسماء المتاحة.
            ctx.customers = self._sample_customers(uow, limit=5)
            ctx.items = self._sample_items(uow, limit=5)
            return ctx

        try:
            ctx.customers = self._match_customers(uow, tokens)
        except Exception:  # noqa: BLE001
            logger.warning("ai.context.customers_failed", exc_info=True)
        try:
            ctx.suppliers = self._match_suppliers(uow, tokens)
        except Exception:  # noqa: BLE001
            logger.warning("ai.context.suppliers_failed", exc_info=True)
        try:
            ctx.items = self._match_items(uow, tokens)
        except Exception:  # noqa: BLE001
            logger.warning("ai.context.items_failed", exc_info=True)
        try:
            ctx.accounts = self._match_accounts(uow, tokens)
        except Exception:  # noqa: BLE001
            logger.warning("ai.context.accounts_failed", exc_info=True)

        return ctx

    # ------------------------------------------------------------- المطابقة
    @staticmethod
    def _score(name: str, code: str, tokens: List[str]) -> int:
        """درجة تطابق: 0 = لا تطابق. الاسم المطابق كاملاً يتفوّق."""

        norm_name = normalize_ar(name)
        norm_code = normalize_ar(code)
        score = 0
        for tok in tokens:
            if tok == norm_name or tok == norm_code:
                score += 100
            elif len(tok) >= 3 and tok in norm_name:
                score += 40
            elif len(tok) >= 3 and tok in norm_code:
                score += 25
            elif len(tok) >= 4 and norm_name and norm_name in tok:
                score += 20
        return score

    def _match_entities(
        self,
        rows: List[Any],
        tokens: List[str],
        *,
        kind: str,
        name_getter,
        code_getter,
        limit: int = MAX_MATCHES_PER_KIND,
    ) -> List[MatchedEntity]:
        scored: List[Tuple[int, Any]] = []
        for row in rows:
            name = name_getter(row) or ""
            code = code_getter(row) or ""
            s = self._score(str(name), str(code), tokens)
            if s > 0:
                scored.append((s, row))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [self._to_entity(r, kind) for _, r in scored[:limit]]

    @staticmethod
    def _to_entity(row: Any, kind: str) -> MatchedEntity:
        """يحوّل صفاً (كيان أو قاموس) إلى :class:`MatchedEntity`."""

        def get(*keys, default=None):
            if isinstance(row, dict):
                for k in keys:
                    if row.get(k) is not None:
                        return row[k]
                return default
            for k in keys:
                v = getattr(row, k, None)
                if v is not None:
                    return v
            return default

        price = get("unit_price", "sale_price", "price", default=0)
        # ``Product.unit_price`` كائن ``Money`` (amount + currency) لا رقم.
        price_currency = get("currency", default="") or ""
        if hasattr(price, "amount"):
            price_currency = price_currency or getattr(price, "currency", "") or ""
            price = getattr(price, "amount", 0)
        try:
            price_f = float(price or 0)
        except (TypeError, ValueError):
            price_f = 0.0
        extra: Dict[str, Any] = {}
        if kind == "item":
            # نوع الصنف مفيد للنموذج (صنف مخزني / خدمة) بلا حقل مخصّص في الـ ERP.
            category = str(get("category", default="") or "").strip().lower()
            stock = get("stock_quantity", default=None)
            if category in ("service", "services", "خدمة", "خدمات"):
                item_kind = "service"
            elif stock is not None:
                try:
                    item_kind = "stock" if float(stock) > 0 else "consumable"
                except (TypeError, ValueError):
                    item_kind = "stock"
            else:
                item_kind = "stock"
            extra["item_kind"] = item_kind
        return MatchedEntity(
            kind=kind,
            id=str(get("id", default="") or ""),
            name=str(get("name", default="") or ""),
            code=str(get("code", default="") or ""),
            price=price_f,
            currency=str(price_currency or "USD"),
            unit=str(get("base_unit", "unit", default="") or ""),
            extra=extra,
        )

    # ------------------------------------------------------------- الاستعلامات
    def _match_customers(self, uow: Any, tokens: List[str]) -> List[MatchedEntity]:
        rows = uow.customers.list_all(limit=500, offset=0)
        return self._match_entities(
            rows, tokens, kind="customer",
            name_getter=lambda r: getattr(r, "name", ""),
            code_getter=lambda r: getattr(r, "code", ""),
        )

    def _match_suppliers(self, uow: Any, tokens: List[str]) -> List[MatchedEntity]:
        rows = uow.suppliers.list_all(limit=500, offset=0)
        return self._match_entities(
            rows, tokens, kind="supplier",
            name_getter=lambda r: getattr(r, "name", ""),
            code_getter=lambda r: getattr(r, "code", ""),
        )

    def _match_items(self, uow: Any, tokens: List[str]) -> List[MatchedEntity]:
        rows = uow.products.list_all(limit=500, offset=0)
        return self._match_entities(
            rows, tokens, kind="item",
            name_getter=lambda r: getattr(r, "name", ""),
            code_getter=lambda r: getattr(r, "code", ""),
        )

    def _match_accounts(self, uow: Any, tokens: List[str]) -> List[MatchedEntity]:
        repo = getattr(uow, "accounts", None)
        if repo is None or not hasattr(repo, "list_all"):
            return []
        try:
            rows = repo.list_all(limit=500)
        except TypeError:
            rows = repo.list_all()
        entities = self._match_entities(
            rows, tokens, kind="account",
            name_getter=lambda r: getattr(r, "name", ""),
            code_getter=lambda r: getattr(r, "code", ""),
            limit=MAX_ACCOUNTS_IN_CONTEXT,
        )
        return entities

    def _sample_customers(self, uow: Any, limit: int) -> List[MatchedEntity]:
        try:
            rows = uow.customers.list_all(limit=limit, offset=0)
        except Exception:  # noqa: BLE001
            return []
        return [self._to_entity(r, "customer") for r in rows]

    def _sample_items(self, uow: Any, limit: int) -> List[MatchedEntity]:
        try:
            rows = uow.products.list_all(limit=limit, offset=0)
        except Exception:  # noqa: BLE001
            return []
        return [self._to_entity(r, "item") for r in rows]


def _safe_int(value: Any, default: int) -> int:
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return default


__all__ = [
    "AccountingContext",
    "AccountingContextBuilder",
    "MatchedEntity",
    "normalize_ar",
    "tokenize",
]
