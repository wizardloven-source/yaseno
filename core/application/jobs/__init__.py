# core/application/jobs/__init__.py
"""حزمة المهام الخلفية — تصدير الواجهة العامة لمدير المهام."""

from core.application.jobs.manager import (  # noqa: F401
    JOBS,
    JobResult,
    job_names,
    run_all_jobs,
    run_job,
)

__all__ = ["JOBS", "JobResult", "job_names", "run_all_jobs", "run_job"]
