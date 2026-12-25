# core/bootstrap/logging_setup.py
"""
تهيئة السجل — أول bootstrap للتسجيل في المشروع
================================================

قبل هذا الملف لم يكن في المشروع أي إعداد لتسجيل الملفات: كل ``logging``
كان يذهب إلى stderr وحده، فيضيع سبب فشل الاتصال بالمساعد الذكي بمجرّد
إغلاق نافذة الطرفية. هذا الملف يضيف:

1. معالج ملف دوّار داخل ``paths.LOGS_DIR`` (مجلد ``data/logs`` المحمي).
2. مستوى أعلى لسجلات التطبيق، ومستوى أهدأ لمكتبات الطرف الثالث.
3. إخفاء الأسرار قبل الكتابة (توكنات ومفاتيح) — السجل قد يُرسَل للدعم.

قاعدة صارمة: **لا يرفع استثناءً أبداً ولا يُسقط الإقلاع**. إن تعذّر إنشاء
المجلد أو فتح الملف (صلاحيات، قرص ممتلئ، تشغيل للقراءة فقط) نكمل بالتسجيل
إلى stderr فقط، لأن تعطيل النظام بسبب سجل غير قابل للكتابة أسوأ من فقدانه.

ملاحظة اختبارية: نقرأ ``core.paths`` وقت الاستدعاء لا وقت الاستيراد، لأن
بعض الاختبارات تستبدل ``paths.LOCAL_SETTINGS_FILE`` و``LOGS_DIR`` مؤقتاً.
"""

from __future__ import annotations

import logging
import logging.handlers
import os
import sys
from pathlib import Path
from typing import Optional

#: اسم الملف داخل ``paths.LOGS_DIR``.
LOG_FILE_NAME = "server.log"

#: الحجم الأقصى للملف الواحد (5 ميغابايت) وعدد النسخ المحفوظة.
_MAX_BYTES = 5 * 1024 * 1024
_BACKUP_COUNT = 5

#: صيغة السطر: وقت ← مستوى ← وحدة ← نص.
_FORMAT = "%(asctime)s | %(levelname)-8s | %(name)s | %(message)s"

#: مستويات مكتبات الطرف الثالث — ضجيجها لا يفيد التشخيص العربي.
_NOISY_LOGGERS = {
    "urllib3": logging.WARNING,
    "httpx": logging.WARNING,
    "httpcore": logging.WARNING,
    "sqlalchemy.engine": logging.WARNING,
    "asyncio": logging.WARNING,
    "multipart": logging.WARNING,
}

_configured = False


def _secret_filters() -> list:
    """مرشّحات تُخفي التوكنات والمفاتيح من نصّ السجل.

    نُخفي القيم فقط، ونُبقي أسماء المفاتيح كي يبقى السطر مفهوماً للدعم.
    """

    class _RedactSecrets(logging.Filter):
        _KEYS = (
            "access_token",
            "refresh_token",
            "password",
            "secret",
            "api_key",
            "authorization",
        )

        def filter(self, record: logging.LogRecord) -> bool:
            try:
                message = record.getMessage()
            except Exception:  # noqa: BLE001 — سطر مشوّه لا يُسقط التسجيل
                return True
            lowered = message.lower()
            if not any(key in lowered for key in self._KEYS):
                return True
            redacted = message
            for key in self._KEYS:
                marker = f"{key}="
                start = 0
                while True:
                    index = redacted.lower().find(marker, start)
                    if index < 0:
                        break
                    value_start = index + len(marker)
                    # القيمة تنتهي بمسافة أو فاصلة أو علامة اقتباس.
                    value_end = value_start
                    while (
                        value_end < len(redacted)
                        and redacted[value_end] not in " \t,;\"'&}"
                    ):
                        value_end += 1
                    redacted = (
                        redacted[:value_start] + "***" + redacted[value_end:]
                    )
                    start = value_start + 3
            record.msg = redacted
            record.args = ()
            return True

    return [_RedactSecrets()]


def _resolve_logs_dir() -> Optional[Path]:
    """مجلد السجلات — يُقرأ من ``core.paths`` وقت الاستدعاء.

    يعيد ``None`` عند تعذّر الوصول، كي نكمل بلا ملف.
    """

    try:
        from core import paths

        candidate = Path(paths.LOGS_DIR)
    except Exception:  # noqa: BLE001 — الإقلاع أهم من السجل
        return None

    if not candidate.is_absolute():
        try:
            candidate = candidate.resolve()
        except Exception:  # noqa: BLE001
            return None
    return candidate


def configure_logging(
    *,
    level: Optional[str] = None,
    force: bool = False,
) -> Optional[Path]:
    """يُهيّئ التسجيل إلى ``paths.LOGS_DIR/server.log`` ويعيد مسار الملف.

    آمن للاستدعاء المتكرّر: لا يضيف معالجاً ثانياً في كل إقلاع (وإلّا
    تكرّر كل سطر خمس مرات مع ``reload``). يعيد ``None`` إن تعذّر الملف.
    """

    global _configured
    if _configured and not force:
        return getattr(configure_logging, "_path", None)

    resolved_level = (level or os.getenv("LOG_LEVEL") or "INFO").strip().upper()
    numeric_level = getattr(logging, resolved_level, logging.INFO)

    formatter = logging.Formatter(_FORMAT)
    root = logging.getLogger()
    root.setLevel(numeric_level)

    # 0) نُزيل معالج الملف القديم فقط (لا نمسّ stderr الذي يلتقطه المشرف).
    for handler in list(root.handlers):
        if getattr(handler, "_yaseen_file", False):
            try:
                root.removeHandler(handler)
                handler.close()
            except Exception:  # noqa: BLE001
                pass

    # 1) stderr — يبقى كي تظهر الرسائل في الطرفية أثناء التطوير.
    if not any(
        isinstance(h, logging.StreamHandler) and not getattr(h, "_yaseen_file", False)
        for h in root.handlers
    ):
        stream = logging.StreamHandler(stream=sys.stderr)
        stream.setFormatter(formatter)
        stream.setLevel(numeric_level)
        root.addHandler(stream)

    # 2) الملف الدوّار داخل مجلد السجلات المحمي.
    log_path: Optional[Path] = None
    logs_dir = _resolve_logs_dir()
    if logs_dir is not None:
        try:
            logs_dir.mkdir(parents=True, exist_ok=True)
            log_path = logs_dir / LOG_FILE_NAME
            file_handler = logging.handlers.RotatingFileHandler(
                log_path,
                maxBytes=_MAX_BYTES,
                backupCount=_BACKUP_COUNT,
                encoding="utf-8",
                delay=False,
            )
            file_handler.setFormatter(formatter)
            file_handler.setLevel(numeric_level)
            # علامة تميّز معالجنا عن أي معالج يُضيفه uvicorn لاحقاً.
            file_handler._yaseen_file = True  # type: ignore[attr-defined]
            for flt in _secret_filters():
                file_handler.addFilter(flt)
            root.addHandler(file_handler)
        except Exception:  # noqa: BLE001 — نكمل بـ stderr فقط
            log_path = None

    # 3) تهدئة ضجيج المكتبات.
    for name, logger_level in _NOISY_LOGGERS.items():
        try:
            logging.getLogger(name).setLevel(logger_level)
        except Exception:  # noqa: BLE001
            pass

    _configured = True
    configure_logging._path = log_path  # type: ignore[attr-defined]

    logging.getLogger(__name__).info(
        "logging.configured | file=%s | level=%s",
        str(log_path) if log_path else "stderr-only",
        resolved_level,
    )
    return log_path


def current_log_file() -> Optional[Path]:
    """مسار ملف السجل الحالي — للعرض في تبويب الإعدادات ورسائل الخطأ."""

    configured = getattr(configure_logging, "_path", None)
    if configured:
        return Path(configured)
    logs_dir = _resolve_logs_dir()
    return (logs_dir / LOG_FILE_NAME) if logs_dir else None
