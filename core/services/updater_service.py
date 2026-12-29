"""
YAseen ERP — محرّك التحديث الآمن (Safe Update Engine)
=====================================================

العقد غير القابل للتفاوض
------------------------
1. **قاعدة البيانات لا تُلمس إلا بنسخة احتياطية قبلها.** أول خطوة في أي تحديث
   هي ``pg_dump`` إلى ``data/backups/pre_update_<الإصدار>_<الطابع>.db``.
   إن فشلت النسخة ⇒ يُلغى التحديث بالكامل ولا يُستبدل ملف واحد.
2. **ملفات العميل محصّنة.** لا يُكتب ولا يُحذف أي شيء داخل ``data/``
   (قاعدة البيانات، النسخ الاحتياطية، المرفقات، السجلات، الإعدادات المحلية)
   ولا ملفات الأسرار ``.env`` / ``.jwt_secret`` / ``credentials.json``.
   الفحص يتم على مستوى الحزمة **قبل** فك الضغط، ثم على مستوى كل ملف.
3. **التحقّق قبل التطبيق.** كل حزمة (مُنزّلة أو محلية) يجب أن تكون ZIP سليماً
   وأن يطابق بصمة ``SHA256`` إن قُدّمت.
4. **قابلية الرجوع.** قبل استبدال أي ملف تُنسخ نسخته القديمة إلى
   ``data/updates/rollback/<الإصدار>_<الطابع>/`` فيمكن الرجوع يدوياً.
5. **لا استثناء يتسرّب للمستخدم.** كل دالة عامة تُرجع ``dict`` أو ``str``
   عربية مفهومة عبر :class:`UpdateError`، ولا تُسقط الخادم.

المسار الكامل للتحديث
---------------------
``backup → verify → stage → snapshot → replace → record → restart → migrate``

ملاحظة على الصيغة
-----------------
ملف النسخة الاحتياطية يُسمّى ``*.db`` التزاماً بعقد الواجهة، لكن محتواه
مُفرَّغ بصيغة ``pg_dump -F c`` (قابل للاستعادة بـ ``pg_restore``).
"""

from __future__ import annotations

import hashlib
import os
import platform
import shutil
import subprocess
import sys
import time
import zipfile
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse

from core import paths as rt

# =============================================================================
# الإصدار الحالي للتطبيق
# =============================================================================
#: إصدار التطبيق الحالي. يقرأ من متغير البيئة ``YASEEN_APP_VERSION`` إن وُجد
#: الثابت هنا كان ``1.1.0`` بينما الخادم والمثبّت على ``3.0.0``، فكان فحص
#: التحديث يقارن إصداراً لا يطابق ما يراه المستخدم. المواضع الأربعة اليوم على
#: الرقم نفسه: هذا الملف، ``api_routers/shared/config.py``،
#: ``tools/build_installer.py``، و``installer/YAseenERP.iss`` (وفي الواجهة
#: ``frontend/lib/utils/app_version.dart``).
APP_VERSION: str = (os.getenv("YASEEN_APP_VERSION") or "3.0.0").strip()

#: تاريخ بناء هذا الإصدار (ثابت مقصود: لا يتغيّر بتغيّر وقت التشغيل)
BUILD_DATE: str = (os.getenv("YASEEN_BUILD_DATE") or "2026-12-02").strip()

#: أقصى مدة لطلب فحص التحديث (ثوانٍ) — الاتصال قد يكون ضعيفاً
MANIFEST_TIMEOUT_SECONDS: int = 8

#: أقصى مدة لتنزيل الحزمة
DOWNLOAD_TIMEOUT_SECONDS: int = 180

#: أقصى حجم مسموح لحزمة تحديث (150 ميجابايت)
MAX_PACKAGE_BYTES: int = 150 * 1024 * 1024

#: أقصى عدد ملفات داخل الحزمة
MAX_PACKAGE_ENTRIES: int = 20000

#: مجلدات تُستثنى دائماً من الاستبدال حتى لو جاءت داخل الحزمة
_NEVER_TOUCH_PARTS: Tuple[str, ...] = (
    "data",
    "backups",
    "attachments",
    "logs",
    ".git",
    ".env",
    ".jwt_secret",
)


class UpdateError(Exception):
    """خطأ تحديث برسالة عربية جاهزة للعرض — لا يكسر الخادم."""

    def __init__(self, message_ar: str, *, code: str = "update_error", details: Optional[str] = None):
        super().__init__(message_ar)
        self.message_ar = message_ar
        self.code = code
        self.details = details

    def to_dict(self) -> Dict[str, Any]:
        return {
            "code": self.code,
            "message": self.message_ar,
            "details": self.details or "",
        }


# =============================================================================
# 1) معلومات الإصدار
# =============================================================================

def _installed_record() -> Dict[str, Any]:
    """بصمة الإصدار المثبَّت (تحدّثها عملية التحديث، لا التشغيل العادي)."""
    raw = rt.read_json(rt.INSTALLED_VERSION_FILE, default={}) or {}
    return raw if isinstance(raw, dict) else {}


def current_version() -> str:
    """الإصدار الفعلي: ما ثُبِّت آخر مرة، وإلا إصدار الكود الحالي."""
    record = _installed_record()
    installed = str(record.get("version") or "").strip()
    if installed and _compare(installed, APP_VERSION) >= 0:
        return installed
    return APP_VERSION


def version_info() -> Dict[str, Any]:
    """لوحة معلومات الإصدار + مواضع البيانات المحمية (تُعرض في الواجهة)."""
    record = _installed_record()
    backups = _safe_list_dir(rt.BACKUPS_DIR)
    return {
        "app_version": current_version(),
        "code_version": APP_VERSION,
        "build_date": str(record.get("build_date") or BUILD_DATE),
        "installed_at": str(record.get("installed_at") or ""),
        "previous_version": str(record.get("previous_version") or ""),
        "last_update_source": str(record.get("source") or ""),
        "app_root": str(rt.APP_ROOT),
        "data_dir": str(rt.DATA_DIR),
        "backups_dir": str(rt.BACKUPS_DIR),
        "backups_count": len(backups),
        "attachments_dir": str(rt.ATTACHMENTS_DIR),
        "logs_dir": str(rt.LOGS_DIR),
        "python_version": platform.python_version(),
        "platform": f"{platform.system()} {platform.release()}",
        "frozen": bool(getattr(sys, "frozen", False)),
        "protected_paths": rt.protected_summary(),
        "pending_restart": _pending_restart(),
    }


def _safe_int(value: Any, default: int = 0) -> int:
    """تحويل آمن إلى عدد صحيح (ملف بيان قد يحتوي نصاً أو فراغاً)."""
    try:
        if value is None:
            return default
        return int(float(str(value).strip()))
    except Exception:  # noqa: BLE001
        return default


def _safe_list_dir(path: Path) -> List[str]:
    try:
        return [p.name for p in Path(path).iterdir() if p.is_file()]
    except Exception:  # noqa: BLE001
        return []


# =============================================================================
# 2) مقارنة الإصدارات
# =============================================================================

def _version_parts(version: str) -> Tuple[int, ...]:
    """'1.2.3-beta' → (1, 2, 3). أي جزء غير رقمي يُهمل."""
    parts: List[int] = []
    for chunk in str(version or "").strip().lstrip("vV").split("."):
        digits = ""
        for char in chunk:
            if char.isdigit():
                digits += char
            else:
                break
        parts.append(int(digits) if digits else 0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:4])


def _compare(left: str, right: str) -> int:
    """1 إذا كان left أحدث، -1 إذا كان أقدم، 0 إذا تساوى."""
    a, b = _version_parts(left), _version_parts(right)
    size = max(len(a), len(b))
    a = a + (0,) * (size - len(a))
    b = b + (0,) * (size - len(b))
    if a > b:
        return 1
    if a < b:
        return -1
    return 0


def is_newer(candidate: str, base: Optional[str] = None) -> bool:
    return _compare(candidate, base or current_version()) > 0


# =============================================================================
# 3) فحص وجود تحديث (Online)
# =============================================================================

def check_for_update(manifest_url: str) -> Dict[str, Any]:
    """فحص وجود تحديث من ملف بيان (manifest).

    لا يرفع استثناء أبداً:
      • لا يوجد اتصال  ⇒ ``online=False`` ورسالة هادئة بلا مصطلحات تقنية.
      • رابط غير مضبوط ⇒ ``configured=False``.
      • بيان غير صالح  ⇒ ``ok=False`` برسالة عربية.
    """
    url = (manifest_url or "").strip()
    now = datetime.now().isoformat(timespec="seconds")
    result: Dict[str, Any] = {
        "ok": False,
        "configured": bool(url),
        "online": False,
        "update_available": False,
        "current_version": current_version(),
        "latest_version": "",
        "release_notes_ar": "",
        "release_date": "",
        "download_url": "",
        "sha256": "",
        "file_size": 0,
        "mandatory": False,
        "checked_at": now,
        "message": "",
    }

    if not url:
        result["message"] = (
            "لم يُضبط رابط ملف التحديثات بعد. "
            "أضف الرابط في هذا الحقل ثم اضغط «التحقق من وجود تحديثات»، "
            "أو استخدم «تحديث من ملف محلي» دون إنترنت."
        )
        return result

    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        result["message"] = "رابط ملف التحديثات يجب أن يبدأ بـ http:// أو https://"
        return result

    try:
        manifest = _fetch_manifest(url)
    except UpdateError as exc:
        result["online"] = exc.code != "offline"
        result["message"] = exc.message_ar
        result["error_code"] = exc.code
        return result
    except Exception:  # noqa: BLE001
        result["online"] = False
        result["message"] = (
            "لا يوجد اتصال بالإنترنت حالياً. "
            "يمكنك تحديث النظام من ملف محلي (.zip) دون أي مشكلة."
        )
        result["error_code"] = "offline"
        return result

    latest = str(manifest.get("latest_version") or manifest.get("version") or "").strip()
    if not latest:
        result["online"] = True
        result["message"] = "ملف التحديثات لا يحتوي على رقم إصدار صالح."
        result["error_code"] = "bad_manifest"
        return result

    download_url = str(
        manifest.get("download_url") or manifest.get("url") or manifest.get("zip_url") or ""
    ).strip()
    if download_url and download_url.startswith("/"):
        base = f"{parsed.scheme}://{parsed.netloc}"
        download_url = base + download_url
    elif download_url and not download_url.startswith(("http://", "https://")):
        base_dir = url.rsplit("/", 1)[0]
        download_url = f"{base_dir}/{download_url}"

    result.update(
        {
            "ok": True,
            "online": True,
            "update_available": is_newer(latest),
            "latest_version": latest,
            "release_notes_ar": str(
                manifest.get("release_notes_ar") or manifest.get("notes") or manifest.get("release_notes") or ""
            ),
            "release_date": str(manifest.get("release_date") or manifest.get("date") or ""),
            "download_url": download_url,
            "sha256": str(manifest.get("sha256") or "").strip().lower(),
            "file_size": _safe_int(manifest.get("file_size") or manifest.get("size")),
            "mandatory": bool(manifest.get("mandatory") or False),
            "min_version": str(manifest.get("min_version") or ""),
        }
    )
    if result["update_available"]:
        result["message"] = f"يتوفّر إصدار أحدث: {latest}"
    else:
        result["message"] = "النظام محدَّث بالكامل — لا يوجد إصدار أحدث."
    return result


def _fetch_manifest(url: str) -> Dict[str, Any]:
    """جلب ملف البيان (JSON) بمهلة قصيرة وتفسير أخطاء الشبكة بلغة بشرية."""
    import json as _json
    import urllib.error
    import urllib.request

    request = urllib.request.Request(
        url,
        headers={"Accept": "application/json", "User-Agent": f"YAseenERP/{current_version()}"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(request, timeout=MANIFEST_TIMEOUT_SECONDS) as response:
            raw = response.read(1024 * 512)
    except urllib.error.HTTPError as exc:
        raise UpdateError(
            f"خدمة التحديثات ردّت بخطأ ({exc.code}). تأكّد من الرابط لاحقاً.",
            code="http_error",
            details=str(exc),
        ) from exc
    except urllib.error.URLError as exc:
        raise UpdateError(
            "لا يوجد اتصال بالإنترنت حالياً. يمكنك تحديث النظام من ملف محلي (.zip) دون أي مشكلة.",
            code="offline",
            details=str(exc.reason),
        ) from exc
    except (TimeoutError, OSError) as exc:
        raise UpdateError(
            "الاتصال بخدمة التحديثات بطيء ولم يكتمل. أعد المحاولة لاحقاً أو استخدم ملفاً محلياً.",
            code="offline",
            details=str(exc),
        ) from exc

    try:
        payload = _json.loads(raw.decode("utf-8", errors="replace"))
    except Exception as exc:  # noqa: BLE001
        raise UpdateError(
            "ملف التحديثات غير صالح (لا يحتوي بيانات مفهومة).",
            code="bad_manifest",
            details=str(exc),
        ) from exc
    if isinstance(payload, dict) and isinstance(payload.get("data"), dict):
        payload = payload["data"]
    if not isinstance(payload, dict):
        raise UpdateError("ملف التحديثات غير صالح.", code="bad_manifest")
    return payload


# =============================================================================
# 4) أدوات PostgreSQL
# =============================================================================

_PG_SEARCH_DIRS: Tuple[str, ...] = (
    r"C:\Program Files\PostgreSQL\18\bin",
    r"C:\Program Files\PostgreSQL\17\bin",
    r"C:\Program Files\PostgreSQL\16\bin",
    r"C:\Program Files\PostgreSQL\15\bin",
    r"C:\Program Files\PostgreSQL\14\bin",
    r"C:\Program Files (x86)\PostgreSQL\16\bin",
    r"C:\Program Files (x86)\PostgreSQL\15\bin",
    "/usr/lib/postgresql/16/bin",
    "/usr/lib/postgresql/15/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/opt/homebrew/bin",
)


def resolve_pg_tool(tool_name: str) -> Optional[str]:
    """إيجاد ``pg_dump``/``pg_restore`` خارج PATH (شائع على ويندوز)."""
    exe = f"{tool_name}.exe" if os.name == "nt" else tool_name
    found = shutil.which(tool_name)
    if found:
        return found
    for directory in _PG_SEARCH_DIRS:
        candidate = Path(directory) / exe
        try:
            if candidate.is_file():
                return str(candidate)
        except Exception:  # noqa: BLE001
            continue
    return None


def _db_url() -> str:
    url = (os.getenv("DATABASE_URL") or "").strip()
    if not url:
        raise UpdateError(
            "لم يُضبط اتصال قاعدة البيانات (DATABASE_URL)، ولا يمكن أخذ نسخة احتياطية قبل التحديث.",
            code="no_database_url",
        )
    return url


def _parse_db_url(url: str) -> Dict[str, Any]:
    parsed = urlparse(url)
    if parsed.scheme.startswith("sqlite"):
        return {"kind": "sqlite", "path": parsed.path.lstrip("/") or url.split("///")[-1]}
    return {
        "kind": "postgres",
        "user": parsed.username or "",
        "password": parsed.password or "",
        "host": parsed.hostname or "localhost",
        "port": parsed.port or 5432,
        "dbname": (parsed.path or "").lstrip("/"),
    }


# =============================================================================
# 5) النسخة الاحتياطية الإلزامية قبل التحديث
# =============================================================================

def _backup_filename(version: str) -> str:
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    safe_version = "".join(ch for ch in str(version) if ch.isalnum() or ch in ".-_") or "unknown"
    return f"pre_update_{safe_version}_{stamp}.db"


def create_pre_update_backup(target_version: str = "") -> Dict[str, Any]:
    """نسخة احتياطية إلزامية **قبل** أي تغيير في الملفات.

    ترفع :class:`UpdateError` إذا لم تُنشأ نسخة صالحة — وهذا مقصود:
    لا تحديث بلا شبكة أمان.
    """
    rt.ensure_runtime_dirs()
    rt.BACKUPS_DIR.mkdir(parents=True, exist_ok=True)
    filename = _backup_filename(target_version or current_version())
    target = rt.BACKUPS_DIR / filename
    started = time.time()
    params = _parse_db_url(_db_url())

    if params["kind"] == "sqlite":
        source = Path(params.get("path") or "")
        if not source.is_file():
            raise UpdateError(
                "لم يُعثر على ملف قاعدة البيانات المطلوب نسخه، فأُلغي التحديث.",
                code="backup_failed",
                details=str(source),
            )
        try:
            shutil.copy2(source, target)
        except Exception as exc:  # noqa: BLE001
            raise UpdateError(
                "تعذّر إنشاء نسخة احتياطية من قاعدة البيانات، فأُلغي التحديث لحماية بياناتك.",
                code="backup_failed",
                details=str(exc),
            ) from exc
    else:
        pg_dump = resolve_pg_tool("pg_dump")
        if not pg_dump:
            raise UpdateError(
                "أداة النسخ الاحتياطي (pg_dump) غير متوفّرة على هذا الجهاز، "
                "فأُلغي التحديث حمايةً لبياناتك. ثبّت أدوات PostgreSQL ثم أعد المحاولة.",
                code="pg_dump_missing",
            )
        env = os.environ.copy()
        if params.get("password"):
            env["PGPASSWORD"] = str(params["password"])
        cmd = [
            pg_dump,
            "-h", str(params["host"]),
            "-p", str(params["port"]),
            "-U", str(params["user"]),
            "-d", str(params["dbname"]),
            "-F", "c",
            "--no-owner",
            "--no-privileges",
            "-f", str(target),
        ]
        try:
            completed = subprocess.run(
                cmd, env=env, capture_output=True, text=True, timeout=600
            )
        except subprocess.TimeoutExpired as exc:
            _remove_quietly(target)
            raise UpdateError(
                "انتهت مهلة النسخ الاحتياطي قبل التحديث، فأُلغي التحديث.",
                code="backup_timeout",
                details=str(exc),
            ) from exc
        except Exception as exc:  # noqa: BLE001
            _remove_quietly(target)
            raise UpdateError(
                "تعذّر تشغيل أداة النسخ الاحتياطي، فأُلغي التحديث حمايةً لبياناتك.",
                code="backup_failed",
                details=str(exc),
            ) from exc
        if completed.returncode != 0:
            _remove_quietly(target)
            raise UpdateError(
                "فشل أخذ نسخة احتياطية من قاعدة البيانات، فأُلغي التحديث حمايةً لبياناتك.",
                code="backup_failed",
                details=(completed.stderr or completed.stdout or "").strip()[:800],
            )

    size = target.stat().st_size if target.exists() else 0
    if size <= 0:
        _remove_quietly(target)
        raise UpdateError(
            "النسخة الاحتياطية خرجت فارغة، فأُلغي التحديث حمايةً لبياناتك.",
            code="backup_empty",
        )

    return {
        "filename": filename,
        "path": str(target),
        "size_bytes": size,
        "size_mb": round(size / (1024 * 1024), 2),
        "duration_seconds": round(time.time() - started, 2),
        "created_at": datetime.now().isoformat(timespec="seconds"),
        "verified": True,
        "database": params.get("dbname", params.get("path", "")),
    }


def _remove_quietly(path: Path) -> None:
    try:
        Path(path).unlink(missing_ok=True)
    except Exception:  # noqa: BLE001
        pass


# =============================================================================
# 6) التحقّق من الحزمة
# =============================================================================

def sha256_of(path: Path, chunk_size: int = 1024 * 1024) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(chunk_size)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def verify_package(package_path: Path, expected_sha256: str = "") -> Dict[str, Any]:
    """التحقق من سلامة الحزمة ومحتواها **قبل** أي فك ضغط أو كتابة."""
    path = Path(package_path)
    if not path.is_file():
        raise UpdateError(
            "ملف التحديث غير موجود. اختر ملف الحزمة (.zip) مرة أخرى.",
            code="package_missing",
            details=str(path),
        )
    size = path.stat().st_size
    if size <= 0:
        raise UpdateError("ملف التحديث فارغ.", code="package_empty")
    if size > MAX_PACKAGE_BYTES:
        raise UpdateError(
            f"حجم ملف التحديث أكبر من الحد المسموح "
            f"({round(MAX_PACKAGE_BYTES / (1024 * 1024))} ميجابايت).",
            code="package_too_large",
        )
    if path.suffix.lower() not in (".zip",):
        raise UpdateError(
            "صيغة الحزمة غير مدعومة. الحزمة يجب أن تكون ملف ZIP.",
            code="package_format",
            details=path.suffix,
        )
    if not zipfile.is_zipfile(path):
        raise UpdateError(
            "ملف التحديث تالف أو ليس ملف ZIP صالحاً.",
            code="package_corrupt",
        )

    actual_sha = sha256_of(path)
    expected = (expected_sha256 or "").strip().lower()
    if expected and actual_sha != expected:
        raise UpdateError(
            "بصمة ملف التحديث (SHA256) لا تطابق البصمة المتوقّعة. "
            "أُلغي التحديث لأن الملف قد يكون ناقصاً أو مُعدَّلاً.",
            code="checksum_mismatch",
            details=f"expected={expected} actual={actual_sha}",
        )

    entries: List[str] = []
    blocked: List[str] = []
    total_uncompressed = 0
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        if len(members) > MAX_PACKAGE_ENTRIES:
            raise UpdateError(
                "الحزمة تحتوي عدداً مفرطاً من الملفات، أُلغي التحديث.",
                code="package_too_many_entries",
            )
        for member in members:
            name = member.filename.replace("\\", "/")
            if name.endswith("/"):
                continue
            total_uncompressed += int(member.file_size or 0)
            normalized = _normalize_entry(name)
            if normalized is None:
                blocked.append(name)
                continue
            entries.append(normalized)

    if not entries:
        raise UpdateError(
            "الحزمة لا تحتوي أي ملف قابل للتطبيق.",
            code="package_empty_payload",
        )
    if total_uncompressed > MAX_PACKAGE_BYTES * 8:
        raise UpdateError(
            "المحتوى غير المضغوط للحزمة أكبر من الحد الآمن، أُلغي التحديث.",
            code="package_bomb",
        )

    return {
        "path": str(path),
        "filename": path.name,
        "size_bytes": size,
        "size_mb": round(size / (1024 * 1024), 2),
        "sha256": actual_sha,
        "checksum_verified": bool(expected),
        "entries_count": len(entries),
        "entries": entries,
        "blocked_entries": blocked[:200],
        "has_update_manifest": any(e == "version.json" or e.endswith("/version.json") for e in entries),
    }


def _normalize_entry(name: str) -> Optional[str]:
    """تطبيع مسار ملف داخل الحزمة، وإرجاع None إذا كان خطراً أو محمياً.

    يمنع: المسارات المطلقة، ``..``، ملفات الجهاز (Drive)، وأي مسار محمي.
    """
    cleaned = name.replace("\\", "/").strip()
    if not cleaned or cleaned.startswith("/") or ":" in cleaned.split("/")[0]:
        return None
    parts = [p for p in cleaned.split("/") if p not in ("", ".")]
    if not parts or any(p == ".." for p in parts):
        return None
    lowered = [p.lower() for p in parts]
    if any(part in _NEVER_TOUCH_PARTS or part in rt.PROTECTED_DIR_NAMES for part in lowered[:-1]):
        return None
    if lowered[-1] in rt.PROTECTED_FILE_NAMES or lowered[-1].startswith(".env"):
        return None
    if lowered[-1].endswith(rt.PROTECTED_SUFFIXES):
        return None
    # جذر الحزمة قد يكون مجلداً واحداً (yaseen-erp/) — يبقى كما هو ويُجرَّد لاحقاً
    return "/".join(parts)


def _strip_common_root(entries: List[str]) -> Tuple[List[str], str]:
    """إذا كانت كل الملفات داخل مجلد واحد (yaseen-erp/…) نُجرّده."""
    if not entries:
        return entries, ""
    roots = {e.split("/")[0] for e in entries}
    if len(roots) != 1:
        return entries, ""
    root = roots.pop()
    if any("/" not in e for e in entries):
        return entries, ""
    if (root.lower() in ("data", "backups", "attachments", "logs") or root.startswith(".")):
        return entries, ""
    return [e[len(root) + 1:] for e in entries], root


# =============================================================================
# 7) التطبيق
# =============================================================================

def apply_package(
    package_path: Path,
    *,
    expected_sha256: str = "",
    source: str = "local",
    target_version: str = "",
    notes_ar: str = "",
) -> Dict[str, Any]:
    """تطبيق حزمة تحديث بترتيب آمن: نسخة ⇒ تحقّق ⇒ لقطة ⇒ استبدال ⇒ تسجيل.

    لا يرفع استثناءً خارجياً: الأخطاء تُغلَّف في :class:`UpdateError` وتُترجم
    في طبقة الـ API إلى ``ApiResponse`` برسالة عربية.
    """
    started = time.time()
    rt.ensure_runtime_dirs()

    # ── 1) التحقّق من الحزمة أولاً (قراءة فقط، لا كتابة) ──────────────
    verified = verify_package(Path(package_path), expected_sha256)
    entries = verified["entries"]
    entries, stripped_root = _strip_common_root(entries)
    if not entries:
        raise UpdateError("الحزمة لا تحتوي ملفات صالحة بعد التحقق.", code="package_empty_payload")

    # ── 2) النسخة الاحتياطية الإلزامية — قبل أي لمسة على الملفات ─────
    backup = create_pre_update_backup(target_version or "")

    # ── 3) فك الضغط في منطقة مؤقتة داخل data/ (خارج ملفات التطبيق) ───
    stage = rt.STAGING_DIR / f"stage_{datetime.now().strftime('%Y%m%d_%H%M%S')}"
    try:
        extracted = _extract_to_stage(Path(package_path), stage, entries, stripped_root)
    except UpdateError:
        raise
    except Exception as exc:  # noqa: BLE001
        raise UpdateError(
            "تعذّر فك ضغط حزمة التحديث. لم يُغيَّر أي ملف، وبياناتك سليمة.",
            code="extract_failed",
            details=str(exc),
        ) from exc

    # ── 4) لقطة رجوع + استبدال ────────────────────────────────────────
    rollback_root = rt.ROLLBACK_DIR / f"{_safe_token(target_version or 'unknown')}_{datetime.now().strftime('%Y%m%d_%H%M%S')}"
    replaced: List[str] = []
    skipped_protected: List[str] = []
    failed: List[Dict[str, str]] = []

    for relative in extracted:
        destination = rt.APP_ROOT / relative
        if rt.is_protected_path(destination):
            skipped_protected.append(relative)
            continue
        try:
            destination.parent.mkdir(parents=True, exist_ok=True)
            if destination.exists() and destination.is_file():
                snapshot = rollback_root / relative
                snapshot.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(destination, snapshot)
            shutil.copy2(stage / relative, destination)
            replaced.append(relative)
        except Exception as exc:  # noqa: BLE001 - ملف مقفل (exe قيد التشغيل)
            failed.append({"path": relative, "reason": str(exc)[:300]})

    if not replaced:
        raise UpdateError(
            "لم يُستبدل أي ملف (قد تكون الملفات مقفلة لأن النظام يعمل). "
            "أغلق النظام ثم أعد المحاولة. بياناتك سليمة ولم تُلمس.",
            code="no_files_replaced",
            details="; ".join(f"{f['path']}: {f['reason']}" for f in failed[:5]),
        )

    # ── 5) تنظيف المنطقة المؤقتة ──────────────────────────────────────
    shutil.rmtree(stage, ignore_errors=True)

    # ── 6) تسجيل الإصدار المثبَّت ─────────────────────────────────────
    previous = current_version()
    new_version = (target_version or _read_staged_version(Path(package_path), stripped_root) or "").strip()
    if not new_version:
        new_version = previous
    installed_record = {
        "version": new_version,
        "previous_version": previous,
        "build_date": datetime.now().strftime("%Y-%m-%d"),
        "installed_at": datetime.now().isoformat(timespec="seconds"),
        "source": source,
        "package_sha256": verified["sha256"],
        "backup": backup["filename"],
        "notes_ar": notes_ar,
    }
    rt.write_json(rt.INSTALLED_VERSION_FILE, installed_record)
    rt.write_json(
        rt.PENDING_RESTART_FILE,
        {
            "restart_required": True,
            "from_version": previous,
            "to_version": new_version,
            "requested_at": datetime.now().isoformat(timespec="seconds"),
            "backup": backup["filename"],
        },
    )

    result = {
        "applied": True,
        "source": source,
        "from_version": previous,
        "to_version": new_version,
        "restart_required": True,
        "files_replaced": len(replaced),
        "files_skipped_protected": len(skipped_protected),
        "files_failed": failed[:50],
        "stripped_root": stripped_root,
        "package": {
            "filename": verified["filename"],
            "size_mb": verified["size_mb"],
            "sha256": verified["sha256"],
            "checksum_verified": verified["checksum_verified"],
            "entries_count": verified["entries_count"],
        },
        "backup": backup,
        "rollback_dir": str(rollback_root) if replaced else "",
        "duration_seconds": round(time.time() - started, 2),
        "data_dir": str(rt.DATA_DIR),
        "message": (
            f"تم تثبيت الإصدار {new_version} بنجاح. "
            "أُخذت نسخة احتياطية كاملة قبل التحديث، وبياناتك لم تُلمس. "
            "أعد تشغيل النظام لتفعيل التحديث."
        ),
    }
    _append_history(result)
    return result


def _safe_token(value: str) -> str:
    return "".join(ch for ch in str(value) if ch.isalnum() or ch in ".-_") or "unknown"


def _extract_to_stage(
    package: Path,
    stage: Path,
    entries: List[str],
    stripped_root: str,
) -> List[str]:
    """فك ضغط الملفات المسموح بها فقط إلى منطقة مؤقتة معزولة."""
    expected = set(entries)
    extracted: List[str] = []
    stage.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(package) as archive:
        for member in archive.infolist():
            raw = member.filename.replace("\\", "/")
            if raw.endswith("/"):
                continue
            normalized = _normalize_entry(raw)
            if normalized is None:
                continue
            if stripped_root and normalized.startswith(stripped_root + "/"):
                relative = normalized[len(stripped_root) + 1:]
            else:
                relative = normalized
            if relative not in expected:
                continue
            if rt.is_protected_path(rt.APP_ROOT / relative):
                continue
            destination = stage / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(member) as source, open(destination, "wb") as handle:
                shutil.copyfileobj(source, handle)
            extracted.append(relative)
    return extracted


def _read_staged_version(package: Path, stripped_root: str) -> str:
    """قراءة رقم الإصدار من ``version.json`` داخل الحزمة (إن وُجد)."""
    import json as _json

    try:
        with zipfile.ZipFile(package) as archive:
            for member in archive.infolist():
                raw = member.filename.replace("\\", "/")
                if raw.endswith("/"):
                    continue
                normalized = _normalize_entry(raw)
                if not normalized:
                    continue
                name = normalized.split("/")[-1]
                if name != "version.json":
                    continue
                with archive.open(member) as handle:
                    payload = _json.loads(handle.read(1024 * 64).decode("utf-8", errors="replace"))
                if isinstance(payload, dict):
                    value = payload.get("version") or payload.get("latest_version") or ""
                    if value:
                        return str(value).strip()
    except Exception:  # noqa: BLE001
        return ""
    return ""


def _append_history(entry: Dict[str, Any]) -> None:
    history = rt.read_json(rt.UPDATE_HISTORY_FILE, default=[]) or []
    if not isinstance(history, list):
        history = []
    history.insert(0, {k: v for k, v in entry.items() if k != "entries"})
    rt.write_json(rt.UPDATE_HISTORY_FILE, history[:50])


def update_history(limit: int = 10) -> List[Dict[str, Any]]:
    history = rt.read_json(rt.UPDATE_HISTORY_FILE, default=[]) or []
    if not isinstance(history, list):
        return []
    return history[: max(1, int(limit))]


def _pending_restart() -> Dict[str, Any]:
    raw = rt.read_json(rt.PENDING_RESTART_FILE, default={}) or {}
    return raw if isinstance(raw, dict) else {}


def clear_pending_restart() -> None:
    _remove_quietly(rt.PENDING_RESTART_FILE)


# =============================================================================
# 8) التنزيل (Online) ثم التطبيق
# =============================================================================

def download_package(url: str, expected_sha256: str = "") -> Dict[str, Any]:
    """تنزيل الحزمة إلى ``data/updates/`` مع تحقّق أثناء/بعد التنزيل."""
    import urllib.error
    import urllib.request

    link = (url or "").strip()
    if not link:
        raise UpdateError(
            "لا يوجد رابط حزمة في ملف التحديثات. استخدم التحديث من ملف محلي بدلاً منه.",
            code="no_download_url",
        )
    parsed = urlparse(link)
    if parsed.scheme not in ("http", "https"):
        raise UpdateError("رابط حزمة التحديث غير صالح.", code="bad_download_url")

    rt.UPDATES_DIR.mkdir(parents=True, exist_ok=True)
    raw_name = Path(parsed.path).name or f"yaseen_update_{int(time.time())}"
    stem = _safe_token(raw_name[:-4] if raw_name.lower().endswith(".zip") else raw_name)
    target = rt.UPDATES_DIR / f"{stem}.zip"

    request = urllib.request.Request(
        link, headers={"User-Agent": f"YAseenERP/{current_version()}"}, method="GET"
    )
    try:
        with urllib.request.urlopen(request, timeout=DOWNLOAD_TIMEOUT_SECONDS) as response, open(target, "wb") as handle:
            shutil.copyfileobj(response, handle)
    except urllib.error.URLError as exc:
        _remove_quietly(target)
        raise UpdateError(
            "تعذّر تنزيل حزمة التحديث (لا يوجد اتصال مستقر). "
            "يمكنك تنزيلها على جهاز آخر ونقلها ثم استخدام «تحديث من ملف محلي».",
            code="offline",
            details=str(getattr(exc, "reason", exc)),
        ) from exc
    except Exception as exc:  # noqa: BLE001
        _remove_quietly(target)
        raise UpdateError(
            "تعذّر تنزيل حزمة التحديث. لم يُغيَّر أي ملف.",
            code="download_failed",
            details=str(exc),
        ) from exc

    verified = verify_package(target, expected_sha256)
    return {"path": str(target), "verified": verified}
