# core/application/accounting/recurring_service.py
"""
خدمة القيود الدورية المجدولة - Recurring Entries Service

تتولى توليد القيود المحاسبية تلقائياً عند استحقاقها:

  - ``process_due_recurring_entries`` : تُستدعى عند الإقلاع ويدوياً من الشاشة
  - ``compute_next_run``              : تحسب موعد التنفيذ القادم حسب التكرار

ضمانات السلامة:
  * لا يُولَّد أكثر من قيد واحد لنفس القيد الدوري في نفس الدورة
    (لأن ``next_run_date`` يُقدَّم فور الإنشاء داخل نفس المعاملة).
  * استخدام ``Decimal`` حصراً في كل المبالغ.
"""

from __future__ import annotations

import json
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Dict, List, Optional

from core.infrastructure.db.models.recurring_entry_model import (
    RecurringEntryModel,
)


# ---------------------------------------------------------------------------
# أدوات التاريخ
# ---------------------------------------------------------------------------


def _as_datetime(value: Any) -> Optional[datetime]:
    """تحويل تاريخ أو نص إلى datetime واعٍ بالمنطقة الزمنية (UTC)."""
    if value is None:
        return None
    if isinstance(value, datetime):
        return value if value.tzinfo else value.replace(tzinfo=timezone.utc)
    if isinstance(value, date):
        return datetime(value.year, value.month, value.day, tzinfo=timezone.utc)
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return None
        try:
            parsed = datetime.fromisoformat(text.replace("Z", "+00:00"))
        except ValueError:
            try:
                parsed = datetime.strptime(text[:10], "%Y-%m-%d")
            except ValueError:
                return None
        return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)
    return None


def _clamp_day(year: int, month: int, day: int) -> date:
    """إرجاع أول يوم صالح داخل الشهر (حماية من 30/31 فبراير)."""
    for candidate in range(day, 0, -1):
        try:
            return date(year, month, candidate)
        except ValueError:
            continue
    return date(year, month, 1)


def compute_next_run(
    current: datetime,
    frequency: str,
    day_of_month: int = 1,
) -> datetime:
    """
    حساب موعد التنفيذ التالي بعد ``current``.

    monthly   : الشهر القادم بنفس اليوم
    quarterly : بعد ثلاثة أشهر
    yearly    : نفس اليوم من السنة القادمة
    """
    base = _as_datetime(current) or datetime.now(timezone.utc)
    freq = (frequency or "monthly").lower()
    step_months = {"monthly": 1, "quarterly": 3, "yearly": 12}.get(freq, 1)

    total_months = (base.year * 12 + (base.month - 1)) + step_months
    year = total_months // 12
    month = total_months % 12 + 1

    safe_day = _clamp_day(year, month, int(day_of_month or base.day))
    return datetime(
        safe_day.year,
        safe_day.month,
        safe_day.day,
        tzinfo=timezone.utc,
    )


def first_run_date(start_date: Any, day_of_month: int = 1) -> datetime:
    """أول موعد تنفيذ: أول يوم مطابق داخل/بعد تاريخ البداية."""
    start = _as_datetime(start_date) or datetime.now(timezone.utc)
    candidate = _clamp_day(start.year, start.month, int(day_of_month or start.day))
    if candidate < start.date():
        nxt = compute_next_run(
            datetime(candidate.year, candidate.month, candidate.day,
                     tzinfo=timezone.utc),
            "monthly",
            day_of_month,
        )
        return nxt
    return datetime(candidate.year, candidate.month, candidate.day,
                    tzinfo=timezone.utc)


# ---------------------------------------------------------------------------
# قراءة الخطوط
# ---------------------------------------------------------------------------


def parse_lines(raw: Any) -> List[Dict[str, Any]]:
    """قراءة خطوط القيد من ``lines_json`` بأمان مع إرجاع قائمة دائماً."""
    if raw is None:
        return []
    data = raw
    if isinstance(raw, str):
        text = raw.strip()
        if not text:
            return []
        try:
            data = json.loads(text)
        except (ValueError, TypeError):
            return []
    if not isinstance(data, list):
        return []

    lines: List[Dict[str, Any]] = []
    for item in data:
        if not isinstance(item, dict):
            continue
        code = str(item.get("account_code") or "").strip()
        if not code:
            continue
        lines.append(
            {
                "account_code": code,
                "account_name": item.get("account_name") or "",
                "debit": Decimal(str(item.get("debit") or 0)),
                "credit": Decimal(str(item.get("credit") or 0)),
                "description": item.get("description") or "",
            }
        )
    return lines


def total_amount_of(lines: List[Dict[str, Any]]) -> Decimal:
    """إجمالي القيد = مجموع المدين."""
    return sum((line["debit"] for line in lines), Decimal("0"))


# ---------------------------------------------------------------------------
# المعالجة
# ---------------------------------------------------------------------------


def process_due_recurring_entries(
    session,
    *,
    command_bus=None,
    today: Optional[date] = None,
    auto_post_override: Optional[bool] = None,
) -> Dict[str, Any]:
    """
    تنفيذ كل القيود الدورية المستحقة اليوم أو قبل اليوم.

    المعامل ``session`` هو جلسة SQLAlchemy (تُمرَّر من ``bootstrap.uow()``
    أو من ``SessionFactory`` عند الإقلاع). ``command_bus`` هو ناقل الأوامر
    من الحاوية؛ إن لم يُمرَّر فلا يمكن توليد القيود وسيُبلَّغ عن ذلك.
    """
    from sqlalchemy import select

    # تاريخ العمل المحلي، ونهايته محوّلة إلى لحظة UTC واعية — لأن
    # next_run_date من نوع timestamptz، فالحدّ الساذج أو المصنّف خطأً
    # كـ UTC يُسقط أو يُدخل قيوداً في غير موعدها.
    from core.domain.shared.clock import business_today

    run_day = today or business_today()
    cutoff = datetime(run_day.year, run_day.month, run_day.day,
                      23, 59, 59).astimezone(timezone.utc)

    stats: Dict[str, Any] = {
        "processed": 0,
        "generated": 0,
        "skipped": 0,
        "failed": 0,
        "entries": [],
        "errors": [],
    }

    due_entries = session.execute(
        select(RecurringEntryModel).where(
            RecurringEntryModel.is_active.is_(True),
            RecurringEntryModel.next_run_date <= cutoff,
        ).order_by(RecurringEntryModel.next_run_date)
    ).scalars().all()

    if not due_entries:
        return stats

    if command_bus is None:
        stats["skipped"] = len(due_entries)
        stats["errors"].append(
            "ناقل الأوامر غير متاح — لم يتم توليد القيود المستحقة"
        )
        return stats

    for rec in due_entries:
        stats["processed"] += 1

        end_dt = _as_datetime(rec.end_date)
        if end_dt is not None and _as_datetime(rec.next_run_date) > end_dt:
            rec.is_active = False
            stats["skipped"] += 1
            stats["errors"].append(
                f"{rec.title}: تجاوز تاريخ الانتهاء — أُوقف القيد الدوري"
            )
            continue

        lines = parse_lines(rec.lines_json)
        if len(lines) < 2:
            stats["skipped"] += 1
            stats["errors"].append(f"{rec.title}: لا توجد خطوط صالحة")
            continue

        run_date = _as_datetime(rec.next_run_date) or datetime.now(timezone.utc)
        should_post = (
            rec.auto_post if auto_post_override is None else auto_post_override
        )

        try:
            from core.application.accounting.commands import (
                CreateJournalEntryCommand,
            )

            command = CreateJournalEntryCommand(
                date=run_date.date(),
                description=f"{rec.title}"
                + (f" — {rec.description}" if rec.description else ""),
                lines=[
                    {
                        "account_code": line["account_code"],
                        "debit": line["debit"],
                        "credit": line["credit"],
                        "description": line["description"] or rec.title,
                        "currency": rec.currency or "USD",
                    }
                    for line in lines
                ],
                transaction_type="recurring",
                reference_id=None,
                created_by=rec.created_by or "SYSTEM",
            )
            entry_id = _dispatch_create(command_bus, command)
            if should_post and entry_id:
                _post_entry(command_bus, entry_id)

            rec.last_run_date = run_date
            rec.run_count = int(rec.run_count or 0) + 1
            rec.next_run_date = compute_next_run(
                run_date, rec.frequency, rec.day_of_month
            )

            stats["generated"] += 1
            stats["entries"].append(
                {
                    "recurring_id": rec.id,
                    "title": rec.title,
                    "journal_entry_id": str(entry_id) if entry_id else None,
                    "reference": next_period_key(run_date, rec.frequency),
                    "run_date": run_date.date().isoformat(),
                    "posted": bool(should_post),
                    "amount": str(total_amount_of(lines)),
                }
            )
        except Exception as exc:  # noqa: BLE001 - تُجمَّع الأخطاء وتُعرض للمستخدم
            stats["failed"] += 1
            stats["errors"].append(f"{rec.title}: {exc}")

    return stats


def _dispatch_create(command_bus, command) -> Optional[str]:
    """إنشاء القيد عبر ناقل الأوامر وإرجاع معرّفه."""
    result = command_bus.dispatch(command)
    entry_id = getattr(result, "id", None)
    if entry_id is None and isinstance(result, dict):
        entry_id = result.get("id") or result.get("entry_id")
    if entry_id is None and result is not None:
        entry_id = str(result)
    return str(entry_id) if entry_id else None


def _post_entry(command_bus, entry_id: str) -> None:
    """ترحيل القيد المُولَّد إلى دفتر الأستاذ."""
    from core.application.accounting.commands import PostJournalEntryCommand

    command_bus.dispatch(PostJournalEntryCommand(entry_id=str(entry_id)))


def next_period_key(run_date: datetime, frequency: str) -> str:
    """مفتاح الدورة لمنع التكرار (مثال: 2026-01 أو 2026-Q1 أو 2026)."""
    freq = (frequency or "monthly").lower()
    if freq == "yearly":
        return f"{run_date.year}"
    if freq == "quarterly":
        return f"{run_date.year}-Q{(run_date.month - 1) // 3 + 1}"
    return f"{run_date.year}-{run_date.month:02d}"
