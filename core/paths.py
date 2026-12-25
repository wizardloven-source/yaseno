"""
YAseen ERP — مسارات التشغيل المعزولة (Runtime Paths / Data Isolation)
=====================================================================

الهدف المعماري
--------------
فصل **بيانات العميل** عن **ملفات التطبيق** فصلاً تامّاً، بحيث يمكن استبدال
ملفات التطبيق والخادم أثناء التحديث **دون أن تلمس** قاعدة البيانات ولا
النسخ الاحتياطية ولا المرفقات ولا الإعدادات المحلية.

    <جذر التطبيق>/
        api.py, api_routers/, core/, frontend/ ...   ← ملفات التطبيق (قابلة للاستبدال)
        data/                                        ← بيانات العميل (لا تُلمس أبداً)
            backups/      النسخ الاحتياطية (ومنها نسخة ما قبل التحديث)
            attachments/  المرفقات والصور والمستندات
            logs/         سجلات التشغيل
            updates/      حزم التحديث ونُقَل الاسترجاع (Rollback)
            installed_version.json   بصمة الإصدار المثبَّت
            local_settings.json      إعدادات محلية لا تخصّ قاعدة البيانات

قاعدة التصميم
-------------
- :func:`data_root` هو المصدر الوحيد للحقيقة لمسار البيانات.
- :data:`PROTECTED_DIR_NAMES` و :data:`PROTECTED_FILE_NAMES` هما القائمة
  التي يمنعها محرّك التحديث من الكتابة أو الحذف.
- الدوال هنا لا ترفع استثناءً عند الاستيراد، وإنشاء المجلدات Idempotent.

متغيرات البيئة الاختيارية
------------------------
- ``YASEEN_APP_ROOT``  جذر ملفات التطبيق (افتراضياً: جذر المشروع).
- ``YASEEN_DATA_DIR``  جذر بيانات العميل (افتراضياً: ``<app_root>/data``).
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

__all__ = [
    "APP_ROOT",
    "DATA_DIR",
    "BACKUPS_DIR",
    "ATTACHMENTS_DIR",
    "LOGS_DIR",
    "UPDATES_DIR",
    "STAGING_DIR",
    "ROLLBACK_DIR",
    "INSTALLED_VERSION_FILE",
    "LOCAL_SETTINGS_FILE",
    "PENDING_RESTART_FILE",
    "PROTECTED_DIR_NAMES",
    "PROTECTED_FILE_NAMES",
    "PROTECTED_SUFFIXES",
    "app_root",
    "data_root",
    "backups_dir",
    "attachments_dir",
    "logs_dir",
    "updates_dir",
    "staging_dir",
    "rollback_dir",
    "ensure_runtime_dirs",
    "is_protected_path",
    "relative_to_app_root",
    "read_json",
    "write_json",
]


# =============================================================================
# 1) جذر التطبيق
# =============================================================================

def app_root() -> Path:
    """جذر ملفات التطبيق (المكان الذي تُستبدل فيه الملفات عند التحديث)."""
    override = (os.getenv("YASEEN_APP_ROOT") or "").strip()
    if override:
        return Path(override).expanduser().resolve()
    # نسخة مضمّنة (PyInstaller / launcher): جذر التنفيذ هو مجلد الـ exe
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    # تشغيل من المصدر: core/paths.py → .. → جذر المشروع
    return Path(__file__).resolve().parent.parent


def data_root() -> Path:
    """جذر بيانات العميل — لا يُلمس أبداً أثناء التحديث."""
    override = (os.getenv("YASEEN_DATA_DIR") or "").strip()
    if override:
        return Path(override).expanduser().resolve()
    return app_root() / "data"


# =============================================================================
# 2) المسارات القياسية
# =============================================================================

APP_ROOT: Path = app_root()
DATA_DIR: Path = data_root()

BACKUPS_DIR: Path = DATA_DIR / "backups"
ATTACHMENTS_DIR: Path = DATA_DIR / "attachments"
LOGS_DIR: Path = DATA_DIR / "logs"
UPDATES_DIR: Path = DATA_DIR / "updates"
STAGING_DIR: Path = UPDATES_DIR / "staging"
ROLLBACK_DIR: Path = UPDATES_DIR / "rollback"

INSTALLED_VERSION_FILE: Path = DATA_DIR / "installed_version.json"
LOCAL_SETTINGS_FILE: Path = DATA_DIR / "local_settings.json"
PENDING_RESTART_FILE: Path = UPDATES_DIR / "pending_restart.json"
UPDATE_HISTORY_FILE: Path = UPDATES_DIR / "history.json"


# =============================================================================
# 3) قائمة الحماية — ما لا يجوز لأي تحديث أن يكتبه أو يحذفه
# =============================================================================

#: مجلدات (بأي عمق) تُستثنى كاملة من التحديث.
PROTECTED_DIR_NAMES: frozenset = frozenset(
    {
        "data",
        "backups",
        "attachments",
        "logs",
        ".git",
        ".hg",
        ".svn",
        ".venv",
        "venv",
        "env",
        "node_modules",
        "__pycache__",
        ".pytest_cache",
        ".mypy_cache",
        ".ruff_cache",
        ".review-backup",
        ".idea",
        ".vscode",
    }
)

#: ملفات بأسماك محدّدة لا يجوز استبدالها (أسرار/بيئة/إعدادات محلية).
PROTECTED_FILE_NAMES: frozenset = frozenset(
    {
        ".env",
        ".env.local",
        ".jwt_secret",
        "credentials.json",
        "token.json",
        "local_settings.json",
        "installed_version.json",
        "history.json",
        "pending_restart.json",
        "desktop.ini",
        "thumbs.db",
    }
)

#: امتدادات لا يجوز استبدالها (قواعد بيانات محلية/أسرار).
PROTECTED_SUFFIXES: tuple = (
    ".db",
    ".sqlite",
    ".sqlite3",
    ".db-journal",
    ".db-wal",
    ".dump",
    ".pem",
    ".key",
    ".pfx",
    ".p12",
)


# =============================================================================
# 4) دوال المسارات
# =============================================================================

def backups_dir() -> Path:
    """مجلد النسخ الاحتياطية داخل منطقة البيانات المعزولة."""
    return BACKUPS_DIR


def attachments_dir() -> Path:
    return ATTACHMENTS_DIR


def logs_dir() -> Path:
    return LOGS_DIR


def updates_dir() -> Path:
    return UPDATES_DIR


def staging_dir() -> Path:
    return STAGING_DIR


def rollback_dir() -> Path:
    return ROLLBACK_DIR


def ensure_runtime_dirs() -> Dict[str, str]:
    """إنشاء مجلدات التشغيل إن لم تكن موجودة (Idempotent، لا ترفع استثناء)."""
    created: Dict[str, str] = {}
    for label, path in (
        ("data", DATA_DIR),
        ("backups", BACKUPS_DIR),
        ("attachments", ATTACHMENTS_DIR),
        ("logs", LOGS_DIR),
        ("updates", UPDATES_DIR),
        ("staging", STAGING_DIR),
        ("rollback", ROLLBACK_DIR),
    ):
        try:
            path.mkdir(parents=True, exist_ok=True)
            created[label] = str(path)
        except Exception:  # noqa: BLE001 - لا نُسقط الخادم بسبب مجلد
            created[label] = ""
    return created


# =============================================================================
# 5) الحماية
# =============================================================================

def _is_within(child: Path, parent: Path) -> bool:
    try:
        child.resolve().relative_to(parent.resolve())
        return True
    except Exception:  # noqa: BLE001
        return False


def is_protected_path(target: Path) -> bool:
    """هل هذا المسار محمي من التحديث (بيانات عميل أو سر أو قاعدة بيانات)؟"""
    try:
        target = Path(target)
        root = app_root()
        data = data_root()

        # 1) أي شيء داخل منطقة البيانات المعزولة
        if _is_within(target, data):
            return True
        # 2) النسخ الاحتياطية القديمة خارج data/ تُحمى أيضاً
        if _is_within(target, root / "backups"):
            return True
        # 3) أي اسم مجلد محمي في أي مستوى تحت جذر التطبيق
        try:
            parts = target.resolve().relative_to(root.resolve()).parts
        except Exception:  # noqa: BLE001
            parts = target.parts
        for part in parts[:-1]:
            if part.lower() in PROTECTED_DIR_NAMES:
                return True
        name = parts[-1].lower() if parts else ""
        if name in PROTECTED_FILE_NAMES:
            return True
        if name.endswith(PROTECTED_SUFFIXES):
            return True
        # 4) ملفات بيئة ثانوية مثل .env.production
        if name.startswith(".env"):
            return True
        return False
    except Exception:  # noqa: BLE001 - الشك ⇒ حماية
        return True


def relative_to_app_root(path: Path) -> str:
    """مسار نسبي لجذر التطبيق (للعرض في السجل)، أو المسار الكامل عند الفشل."""
    try:
        return str(Path(path).resolve().relative_to(app_root().resolve()))
    except Exception:  # noqa: BLE001
        return str(path)


# =============================================================================
# 6) JSON محلي (لا يخصّ قاعدة البيانات)
# =============================================================================

def read_json(path: Path, default: Optional[Any] = None) -> Any:
    try:
        if not Path(path).exists():
            return default
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except Exception:  # noqa: BLE001
        return default


def write_json(path: Path, payload: Any) -> bool:
    try:
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(path.suffix + ".tmp")
        with open(tmp, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2, default=str)
        os.replace(tmp, path)
        return True
    except Exception:  # noqa: BLE001
        return False


# =============================================================================
# 7) التهيئة عند الاستيراد — إنشاء منطقة البيانات مرة واحدة فقط
# =============================================================================
try:  # pragma: no cover - يحدث مرة واحدة عند أول استيراد
    ensure_runtime_dirs()
except Exception:  # noqa: BLE001
    pass


def protected_summary() -> List[str]:
    """ملخّص بشري للمناطق المحمية (يُعرض في الواجهة)."""
    return [
        f"بيانات العميل: {DATA_DIR}",
        f"النسخ الاحتياطية: {BACKUPS_DIR}",
        f"المرفقات: {ATTACHMENTS_DIR}",
        f"السجلات: {LOGS_DIR}",
        "ملفات الأسرار: .env / .jwt_secret / credentials.json",
    ]
