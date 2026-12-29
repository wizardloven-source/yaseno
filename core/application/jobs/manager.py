# core/application/jobs/manager.py
"""
مدير المهام الخلفية — Background Job Manager

المشكلة التي يحلّها هذا الملف
------------------------------
كانت القيود الدورية المستحقة تُنفَّذ من مكانين لا ثالث لهما:

  * عند إقلاع الخادم فقط (``core/bootstrap/startup.py``) — فمن يُبقي
    الخادم يعمل أسبوعاً بلا إعادة تشغيل لا تُولَّد له أي قيد دوري.
  * زر يدوي في الشاشة (``POST /api/accounting/recurring/run-due``).

أي عمل دوري جديد كان يحتاج كوداً مكرّراً: فتح جلسة، وتشغيل، وcommit،
والتقاط الأخطاء. هذا الملف يجمع ذلك في سجلّ مهام موحّد:

  * سجلّ مهام مسمّاة (``JOBS``) كل واحدة دالة تستقبل الجلسة وناقل الأوامر
    وتعيد قاموس إحصاءات.
  * نقطة دخول واحدة (``run_job`` / ``run_all_jobs``) تفتح جلسة خاصة
    بالمهمة، وتُنفّذ، وتعمل commit، وتجمع الأخطاء بدل رفعها.
  * إعادة التشغيل آمنة (idempotent): القيود الدورية تُقدّم ``next_run_date``
    داخل نفس المعاملة، فتشغيل المهمة مرتين لا يولّد قيدين.

ملاحظة: لا يوجد جدولة زمنية في هذه الحزمة — المُشغِّل (cron أو خدمة
نظام) يستدعي ``run_all_jobs`` دورياً، والإقلاع يستدعيها مرة واحدة.
"""

from __future__ import annotations

import logging
from typing import Any, Callable, Dict, Optional

logger = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# تعريف المهمة
# ---------------------------------------------------------------------------


class JobResult:
    """نتيجة تشغيل مهمة واحدة — تُحوَّل إلى قاموس للعرض في الـ API."""

    def __init__(self, name: str, stats: Dict[str, Any], error: Optional[str] = None):
        self.name = name
        self.stats = stats or {}
        self.error = error

    @property
    def success(self) -> bool:
        return self.error is None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "job": self.name,
            "success": self.success,
            "error": self.error,
            "stats": self.stats,
        }


# ---------------------------------------------------------------------------
# المهام المتاحة
# ---------------------------------------------------------------------------


def _job_due_recurring(session, command_bus) -> Dict[str, Any]:
    """
    توليد وترحيل القيود الدورية المستحقة.

    الدالة نفسها المستخدمة في مسار الإقلاع والزر اليدوي — لا نسخة ثانية
    من المنطق حتى لا تختلف السلوكيات بين المسارات.
    """
    from core.application.accounting.recurring_service import (
        process_due_recurring_entries,
    )

    return process_due_recurring_entries(session, command_bus=command_bus)


#: سجلّ المهام: الاسم → (الدالة، وصف عربي للعرض)
JOBS: Dict[str, Dict[str, Any]] = {
    "due_recurring_entries": {
        "runner": _job_due_recurring,
        "description": "توليد وترحيل القيود الدورية المستحقة",
    },
}


def job_names() -> list:
    """أسماء المهام المسجّلة — للاستخدام في وصف الـ API والاختبارات."""
    return sorted(JOBS.keys())


# ---------------------------------------------------------------------------
# المشغّل
# ---------------------------------------------------------------------------


def run_job(
    name: str,
    session_factory,
    command_bus=None,
) -> JobResult:
    """
    تشغيل مهمة واحدة بجلسة مستقلة.

    الأخطاء تُجمع في النتيجة ولا تُرفع: فشل مهمة خلفية يجب ألا يُسقط
    الإقلاع ولا يُفشل تشغيل بقية المهام.
    """
    spec = JOBS.get(name)
    if spec is None:
        return JobResult(name, {}, error=f"Unknown job: {name}")

    session = None
    try:
        session = session_factory.create_session()
        stats = spec["runner"](session, command_bus)
        session.commit()
        return JobResult(name, dict(stats or {}))
    except Exception as e:  # noqa: BLE001 — الحدود الخارجية للمهمة
        logger.warning(f"[JOBS] {name} failed: {e}")
        if session is not None:
            try:
                session.rollback()
            except Exception:  # noqa: BLE001
                logger.debug("تعذّر التراجع عن جلسة المهمة", exc_info=True)
        return JobResult(name, {}, error=str(e))
    finally:
        if session is not None:
            try:
                session.close()
            except Exception:  # noqa: BLE001
                logger.debug("تعذّر إغلاق جلسة المهمة", exc_info=True)


def run_all_jobs(
    session_factory,
    command_bus=None,
    only: Optional[list] = None,
) -> Dict[str, Any]:
    """
    تشغيل كل المهام المسجّلة (أو القائمة المطلوبة فقط).

    يعيد قاموساً واحداً يجمع نتائج كل مهمة:
        {"ran": 2, "failed": 0, "results": {...}}
    """
    names = list(only) if only else job_names()
    results: Dict[str, Any] = {}
    failed = 0

    for name in names:
        result = run_job(name, session_factory, command_bus)
        results[name] = result.to_dict()
        if not result.success:
            failed += 1

    summary = {"ran": len(names), "failed": failed, "results": results}
    if failed:
        logger.warning(f"[JOBS] {failed} of {len(names)} jobs failed")
    else:
        logger.info(f"[JOBS] {len(names)} job(s) completed")
    return summary
