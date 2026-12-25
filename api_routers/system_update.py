"""
YAseen ERP — نظام التحديث الآمن (Safe Update Manager) — طبقة الـ API
=====================================================================

نقاط النهاية
-------------
``GET  /api/system/version``              معلومات الإصدار ومسارات البيانات المحمية.
``POST /api/system/check-update``         فحص وجود تحديث من ملف بيان (manifest).
``POST /api/system/apply-update``         تحديث عبر الإنترنت (تنزيل + تحقّق + تثبيت).
``POST /api/system/apply-local-update``   تحديث من ملف محلي ``.zip`` (عمل دون إنترنت).
``GET  /api/system/update-history``       سجل آخر عمليات التحديث.
``GET  /api/system/isolation-info``       مواضع البيانات المحصّنة من التحديث.

قواعد السلامة غير القابلة للتفاوض
----------------------------------
1. **نسخة احتياطية إلزامية أولاً**: لا يُستبدل أي ملف قبل نجاح ``pg_dump`` إلى
   ``data/backups/pre_update_<version>_<timestamp>.db``. فشلها ⇒ إلغاء التحديث.
2. **بيانات العميل محصّنة**: ``data/`` و ``backups/`` و ``attachments/``
   والإعدادات المحلية و ``.env`` / ``.jwt_secret`` لا تُكتب ولا تُحذف أبداً —
   يُفحص ذلك على مستوى الحزمة قبل فك الضغط وعلى مستوى كل ملف على حدة.
3. **تحقّق قبل التطبيق**: الحزمة يجب أن تكون ZIP سليماً ومطابقة لبصمة SHA256
   إن قُدّمت البصمة.
4. **لا خطأ تقني يُعرض للمستخدم**: انقطاع الإنترنت يُعالج بهدوء
   (``online=False`` + رسالة عربية بشرية)، وكل نقطة نهاية تُرجع ``ApiResponse``
   ولا ترفع استثناء (500) أبداً.

ملاحظة مالية/تشغيلية: هذه النقاط لا تمسّ أي قيد أو رصيد؛ فهي تتحكم بملفات
التطبيق فقط، وقاعدة البيانات تُترك كما هي بعد الشبكة الآمنة.
"""

from __future__ import annotations

import logging
import os
import shutil
import tempfile
from datetime import datetime
from pathlib import Path
from typing import Any, Dict, Optional

from fastapi import APIRouter, Depends, File, Form, UploadFile
from pydantic import BaseModel, Field

from api_routers.shared import ApiResponse, get_current_user

logger = logging.getLogger(__name__)

router = APIRouter(prefix="", tags=["system-update"])

#: مفاتيح سياسة التحديث في جدول الإعدادات (فئة ``advanced``).
_UPDATE_SETTING_KEYS = (
    "sys_update_manifest_url",
    "sys_update_auto_check",
    "sys_update_channel",
    "sys_update_allow_prerelease",
    "sys_update_keep_backups",
    "sys_update_last_checked_at",
    "sys_update_last_version",
)

#: القيم الافتراضية — لا عنوان مُدخل مسبقاً حتى لا يبدو النظام متصلاً زوراً.
_UPDATE_DEFAULTS: Dict[str, str] = {
    "sys_update_manifest_url": "",
    "sys_update_auto_check": "true",
    "sys_update_channel": "stable",
    "sys_update_allow_prerelease": "false",
    "sys_update_keep_backups": "5",
    "sys_update_last_checked_at": "",
    "sys_update_last_version": "",
}


# =============================================================================
# نماذج الطلبات
# =============================================================================


class CheckUpdateRequest(BaseModel):
    """طلب فحص التحديث — الرابط اختياري ويُقرأ من الإعدادات عند غيابه."""

    manifest_url: Optional[str] = Field(
        None, description="رابط ملف التحديثات (version.json) — يتجاوز المحفوظ"
    )


class ApplyUpdateRequest(BaseModel):
    """طلب تحديث عبر الإنترنت — كل الحقول اختيارية."""

    manifest_url: Optional[str] = Field(None, description="رابط ملف التحديثات")
    download_url: Optional[str] = Field(None, description="رابط حزمة ZIP مباشرة")
    sha256: Optional[str] = Field(None, description="بصمة الحزمة المتوقّعة")
    target_version: Optional[str] = Field(None, description="الإصدار الهدف")
    release_notes_ar: Optional[str] = Field(None, description="ملاحظات الإصدار")


class LocalApplyRequest(BaseModel):
    """بيانات مرافقة للتحديث المحلي (تُرسل كحقول نموذج مع الملف)."""

    sha256: Optional[str] = Field(None, description="بصمة الحزمة إن عُرفت")
    target_version: Optional[str] = Field(None, description="الإصدار الهدف")


# =============================================================================
# قراءة الإعدادات — لا ترفع استثناء أبداً
# =============================================================================


def _read_update_settings() -> Dict[str, Any]:
    """قراءة سياسة التحديث من جدول الإعدادات مع القيم الافتراضية."""
    merged: Dict[str, Any] = dict(_UPDATE_DEFAULTS)
    try:
        from core.infrastructure.db.postgres.settings_repository import (
            SettingsRepository,
        )

        stored = SettingsRepository().get_all(category="advanced") or {}
        for key in _UPDATE_SETTING_KEYS:
            if key in stored and stored[key] is not None:
                merged[key] = stored[key]
    except Exception:  # noqa: BLE001 - الإعدادات لا تُسقط النظام
        logger.warning("system_update.settings.read_failed", exc_info=True)

    return {
        "manifest_url": str(merged.get("sys_update_manifest_url") or "").strip(),
        "auto_check": _as_bool(merged.get("sys_update_auto_check"), True),
        "channel": str(merged.get("sys_update_channel") or "stable"),
        "allow_prerelease": _as_bool(merged.get("sys_update_allow_prerelease"), False),
        "keep_backups": _as_int(merged.get("sys_update_keep_backups"), 5),
        "last_checked_at": str(merged.get("sys_update_last_checked_at") or ""),
        "last_version": str(merged.get("sys_update_last_version") or ""),
    }


def _as_bool(value: Any, default: bool) -> bool:
    if value is None:
        return default
    text = str(value).strip().lower()
    if text in ("1", "true", "yes", "on", "نعم"):
        return True
    if text in ("0", "false", "no", "off", "لا"):
        return False
    return default


def _as_int(value: Any, default: int) -> int:
    try:
        return int(str(value).strip())
    except Exception:  # noqa: BLE001
        return default


def _remember_check(checked_at: str, latest: str) -> None:
    """حفظ وقت آخر فحص وآخر إصدار معروف (تجميلي، لا يُسقط أي طلب)."""
    try:
        from core.infrastructure.db.postgres.settings_repository import (
            SettingsRepository,
        )

        SettingsRepository().set_bulk(
            {
                "sys_update_last_checked_at": checked_at or "",
                "sys_update_last_version": latest or "",
            },
            category="advanced",
        )
    except Exception:  # noqa: BLE001
        logger.debug("system_update.settings.remember_failed", exc_info=True)


def _engine():
    """استيراد محرّك التحديث عند الحاجة فقط (لا يبطئ بدء التشغيل)."""
    from core.services import updater_service

    return updater_service


# =============================================================================
# 1) معلومات الإصدار
# =============================================================================


@router.get("/api/system/version", response_model=ApiResponse)
async def system_version(current_user: dict = Depends(get_current_user)):
    """الإصدار الحالي + مواضع البيانات المحمية — لا يفشل أبداً."""
    try:
        engine = _engine()
        info = engine.version_info()
        policy = _read_update_settings()
        info["settings"] = {
            "manifest_url": policy["manifest_url"],
            "auto_check": policy["auto_check"],
            "channel": policy["channel"],
            "keep_backups": policy["keep_backups"],
            "last_checked_at": policy["last_checked_at"],
            "last_version": policy["last_version"],
            "configured": bool(policy["manifest_url"]),
        }
        info["history"] = engine.update_history(limit=5)
        return ApiResponse(
            success=True,
            message="تم جلب معلومات الإصدار بنجاح",
            data=info,
        )
    except Exception as exc:  # noqa: BLE001 - لا 500 أبداً
        logger.error("system_update.version.failed: %s", exc, exc_info=True)
        return ApiResponse(
            success=False,
            message="تعذّر جلب معلومات الإصدار",
            errors=[str(exc)],
        )


# =============================================================================
# 2) فحص وجود تحديث (Online)
# =============================================================================


@router.post("/api/system/check-update", response_model=ApiResponse)
async def system_check_update(
    request: CheckUpdateRequest,
    current_user: dict = Depends(get_current_user),
):
    """فحص وجود تحديث — انقطاع الإنترنت يُعالج بهدوء دون رسالة تقنية."""
    try:
        engine = _engine()
        policy = _read_update_settings()
        url = (request.manifest_url or "").strip() or policy["manifest_url"]

        result = engine.check_for_update(url)
        if result.get("checked_at"):
            _remember_check(result["checked_at"], result.get("latest_version") or "")

        # رسالة موحّدة للمستخدم: لا مصطلحات شبكة ولا رموز أخطاء.
        if result.get("update_available"):
            message = result.get("message") or "يتوفّر إصدار أحدث"
        elif result.get("ok"):
            message = "النظام محدَّث بالكامل — لا يوجد إصدار أحدث."
        else:
            message = result.get("message") or "تعذّر التحقق من التحديثات الآن"

        return ApiResponse(success=bool(result.get("ok")), message=message, data=result)
    except Exception as exc:  # noqa: BLE001
        logger.error("system_update.check.failed: %s", exc, exc_info=True)
        return ApiResponse(
            success=False,
            message="تعذّر التحقق من التحديثات الآن. يمكنك التحديث من ملف محلي (.zip).",
            data={"online": False, "update_available": False},
            errors=[str(exc)],
        )


# =============================================================================
# 3) تحديث عبر الإنترنت
# =============================================================================


@router.post("/api/system/apply-update", response_model=ApiResponse)
async def system_apply_update(
    request: ApplyUpdateRequest,
    current_user: dict = Depends(get_current_user),
):
    """تنزيل الحزمة ثم تثبيتها بأمان (نسخة احتياطية أولاً).

    الترتيب الإلزامي: تنزيل ⇒ تحقّق SHA256 ⇒ **نسخة احتياطية** ⇒ استبدال الملفات.
    """
    try:
        engine = _engine()
        policy = _read_update_settings()
        manifest_url = (request.manifest_url or "").strip() or policy["manifest_url"]

        download_url = (request.download_url or "").strip()
        sha256_expected = (request.sha256 or "").strip().lower()
        target_version = (request.target_version or "").strip()
        notes = (request.release_notes_ar or "").strip()

        # إن لم تُقدَّم تفاصيل الحزمة، نقرأها من ملف البيان أولاً.
        if not download_url:
            check = engine.check_for_update(manifest_url)
            if not check.get("ok"):
                return ApiResponse(
                    success=False,
                    message=check.get("message")
                    or "تعذّر الوصول إلى حزمة التحديث. استخدم التحديث من ملف محلي.",
                    data=check,
                )
            if not check.get("update_available"):
                return ApiResponse(
                    success=True,
                    message="النظام محدَّث بالكامل — لا حاجة إلى تثبيت أي تحديث.",
                    data=check,
                )
            download_url = check.get("download_url") or ""
            sha256_expected = sha256_expected or (check.get("sha256") or "")
            target_version = target_version or (check.get("latest_version") or "")
            notes = notes or (check.get("release_notes_ar") or "")

        if not download_url:
            return ApiResponse(
                success=False,
                message="ملف التحديثات لا يحتوي رابط حزمة صالح. "
                "استخدم «تحديث من ملف محلي (.zip)».",
            )

        downloaded = engine.download_package(download_url, sha256_expected)
        package_path = Path(downloaded["path"])

        result = engine.apply_package(
            package_path,
            expected_sha256=sha256_expected,
            source="online",
            target_version=target_version,
            notes_ar=notes,
        )
        result["cleanup"] = _cleanup_oldBackups(policy["keep_backups"])
        return ApiResponse(
            success=True,
            message=result.get("message") or "تم تثبيت التحديث بنجاح",
            data=result,
        )
    except Exception as exc:  # noqa: BLE001
        return _failure(exc, "system_update.apply")


# =============================================================================
# 4) تحديث من ملف محلي (يعمل بلا إنترنت)
# =============================================================================


@router.post("/api/system/apply-local-update", response_model=ApiResponse)
async def system_apply_local_update(
    file: UploadFile = File(..., description="حزمة التحديث (.zip)"),
    sha256: Optional[str] = Form(None, description="بصمة SHA256 إن عُرفت"),
    target_version: Optional[str] = Form(None, description="الإصدار الهدف"),
    current_user: dict = Depends(get_current_user),
):
    """تثبيت تحديث من ملف ``.zip`` محلي — الخيار المعتمد للفروع بلا إنترنت.

    الملف يُكتب في منطقة مؤقتة معزولة، ويُحذف في كل الحالات بعد التطبيق.
    """
    engine = _engine()
    temp_dir = Path(tempfile.mkdtemp(prefix="yaseen_update_"))
    saved_path: Optional[Path] = None
    try:
        filename = (file.filename or "update.zip").strip() or "update.zip"
        safe_name = "".join(ch for ch in Path(filename).name if ch.isalnum() or ch in ".-_") or "update.zip"
        if not safe_name.lower().endswith(".zip"):
            safe_name += ".zip"
        saved_path = temp_dir / safe_name

        with open(saved_path, "wb") as handle:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                handle.write(chunk)

        await file.close()

        result = engine.apply_package(
            saved_path,
            expected_sha256=(sha256 or "").strip().lower(),
            source="local",
            target_version=(target_version or "").strip(),
            notes_ar="تحديث من ملف محلي",
        )
        policy = _read_update_settings()
        result["cleanup"] = _cleanup_oldBackups(policy["keep_backups"])
        return ApiResponse(
            success=True,
            message=result.get("message") or "تم تثبيت التحديث من الملف المحلي بنجاح",
            data=result,
        )
    except Exception as exc:  # noqa: BLE001
        return _failure(exc, "system_update.apply_local")
    finally:
        try:
            shutil.rmtree(temp_dir, ignore_errors=True)
        except Exception:  # noqa: BLE001
            pass


# =============================================================================
# 5) سجل التحديثات + معلومات العزل
# =============================================================================


@router.get("/api/system/update-history", response_model=ApiResponse)
async def system_update_history(
    limit: int = 20,
    current_user: dict = Depends(get_current_user),
):
    """سجل عمليات التحديث الأخيرة — للعرض في بطاقة الإعدادات."""
    try:
        engine = _engine()
        items = engine.update_history(limit=max(1, min(int(limit or 20), 50)))
        return ApiResponse(
            success=True,
            message="تم جلب سجل التحديثات بنجاح",
            data={"items": items, "total": len(items)},
        )
    except Exception as exc:  # noqa: BLE001
        logger.error("system_update.history.failed: %s", exc, exc_info=True)
        return ApiResponse(
            success=False,
            message="تعذّر جلب سجل التحديثات",
            data={"items": [], "total": 0},
            errors=[str(exc)],
        )


@router.get("/api/system/isolation-info", response_model=ApiResponse)
async def system_isolation_info(current_user: dict = Depends(get_current_user)):
    """مواضع البيانات المحصّنة من التحديث + عدد النسخ الاحتياطية المتاحة."""
    try:
        from core import paths as rt

        engine = _engine()
        info = engine.version_info()
        return ApiResponse(
            success=True,
            message="تم جلب معلومات عزل البيانات بنجاح",
            data={
                "app_root": info["app_root"],
                "data_dir": info["data_dir"],
                "backups_dir": info["backups_dir"],
                "backups_count": info["backups_count"],
                "attachments_dir": info["attachments_dir"],
                "logs_dir": info["logs_dir"],
                "protected_paths": info["protected_paths"],
                "protected_dirs": sorted(rt.PROTECTED_DIR_NAMES),
                "protected_files": sorted(rt.PROTECTED_FILE_NAMES),
                "guarantee_ar": "لا يكتب التحديث ولا يحذف أي ملف داخل مجلد البيانات "
                "أو النسخ الاحتياطية أو المرفقات أو ملفات الإعدادات المحلية.",
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.error("system_update.isolation.failed: %s", exc, exc_info=True)
        return ApiResponse(
            success=False,
            message="تعذّر جلب معلومات عزل البيانات",
            errors=[str(exc)],
        )


# =============================================================================
# أدوات داخلية
# =============================================================================


def _failure(exc: Exception, where: str) -> ApiResponse:
    """تحويل أي استثناء إلى ``ApiResponse`` عربي بلا تفاصيل تقنية للمستخدم."""
    engine = _engine()
    if isinstance(exc, engine.UpdateError):
        logger.warning("%s.cancelled code=%s: %s", where, exc.code, exc.details or exc.message_ar)
        return ApiResponse(
            success=False,
            message=exc.message_ar,
            data={"code": exc.code},
            errors=[exc.message_ar],
        )
    logger.error("%s.failed: %s", where, exc, exc_info=True)
    return ApiResponse(
        success=False,
        message="لم يكتمل التحديث. لم تُلمس بياناتك، ولا تزال النسخة الحالية تعمل.",
        data={"code": "unexpected_error"},
        errors=[str(exc)],
    )


def _cleanup_oldBackups(keep: int) -> Dict[str, Any]:
    """الاحتفاظ بآخر ``keep`` نسخة «ما قبل التحديث» وحذف الأقدم (لا يمسّ غيرها)."""
    try:
        from core import paths as rt

        keep = max(1, min(int(keep or 5), 50))
        folder = rt.BACKUPS_DIR
        if not folder.is_dir():
            return {"removed": [], "kept": 0}
        candidates = sorted(
            (p for p in folder.glob("pre_update_*.db") if p.is_file()),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        removed: list = []
        for old in candidates[keep:]:
            try:
                old.unlink()
                removed.append(old.name)
            except Exception:  # noqa: BLE001
                continue
        return {"removed": removed, "kept": min(len(candidates), keep)}
    except Exception:  # noqa: BLE001
        logger.debug("system_update.cleanup.failed", exc_info=True)
        return {"removed": [], "kept": 0}
