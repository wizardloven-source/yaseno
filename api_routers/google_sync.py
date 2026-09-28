# api_routers/google_sync.py
"""
Google Drive Backup Sync Router - مزامنة نسخ احتياطية كاملة لقاعدة البيانات مع Google Drive.

يدعم OAuth عبر Authorization Code + PKCE (تطبيقات سطح المكتب) مع تحميل تلقائي
لـ credentials.json المضمّن في جذر التطبيق - لا حاجة لكل مشتري لرفع ملفه.
يبقى Device Flow كاحتياط لأجهزة TV/Limited Input.
ينشئ ملفا احتياطيا كاملا لقاعدة البيانات عبر pg_dump ثم يرفعه إلى مجلد مخصص في Drive.
"""
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import threading
import time
import urllib.parse
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, Optional
from glob import glob

import requests
from fastapi import APIRouter, Depends
from fastapi.responses import HTMLResponse
from pydantic import BaseModel

from api_routers.shared import bootstrap, logger, ApiResponse, get_current_user
from api_routers.shared.auth_deps import require_permission

router = APIRouter(prefix="/api/google-sync", tags=["google-sync"])

CATEGORY = "google_sync"
DRIVE_SCOPE = "https://www.googleapis.com/auth/drive.file"
TOKEN_URL = "https://oauth2.googleapis.com/token"
DEVICE_CODE_URL = "https://oauth2.googleapis.com/device/code"
AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
DRIVE_API = "https://www.googleapis.com/drive/v3"
UPLOAD_API = "https://www.googleapis.com/upload/drive/v3/files"
BACKUP_PREFIX = "yaseen_backup_"
BACKUP_FOLDER_NAME = "Yaseen ERP Backups"
FOLDER_MIME = "application/vnd.google-apps.folder"
DUMP_FILENAME_RE = re.compile(r"^yaseen_backup_(\d{8}_\d{6})\.backup$")

_lock = threading.Lock()

# عنوان الاسترجاع للـ PKCE - يعمل مع loopback (أي منفذ على localhost مسموح لعميل installed)
REDIRECT_URI = "http://localhost:8000/api/google-sync/callback"


# =============================================================================
# تخزين عبر إعدادات النظام (فئة google_sync)
# =============================================================================

def _get_repo():
    from core.infrastructure.db.postgres.settings_repository import SettingsRepository
    return SettingsRepository()


def _all() -> Dict[str, str]:
    return _get_repo().get_all(category=CATEGORY)


def _get(key: str, default: str = "") -> str:
    return _all().get(key, default)


def _set(key: str, value: Any) -> None:
    _get_repo().set_bulk({key: "" if value is None else str(value)}, category=CATEGORY)


def _parse_bool(value: Any, default: bool = False) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.lower() in ("true", "1", "yes", "on")
    return default


def _credentials_candidates() -> list[Path]:
    """مسارات البحث عن credentials.json المضمّن مع التطبيق."""
    here = Path(__file__).resolve()
    return [
        here.parent.parent / "credentials.json",  # yaseeno/credentials.json
        Path.cwd() / "credentials.json",
        here.parent / "credentials.json",
        Path("C:/Users/MTC/Desktop/yaseeno/credentials.json"),
    ]


def _ensure_credentials_from_file() -> bool:
    """حمّل credentials.json من الجذر تلقائياً إن لم تكن محفوظة في DB. يعيد True إن نجح."""
    if _get("client_id"):
        return False
    for p in _credentials_candidates():
        if not p.exists():
            continue
        try:
            raw = p.read_text(encoding="utf-8")
            info = _validate_credentials(raw)
            with _lock:
                _set("credentials_json", info["raw"])
                _set("client_id", info["client_id"])
                _set("client_secret", info["client_secret"])
            logger.info(f"google-sync: تم تحميل credentials.json تلقائياً من {p}")
            return True
        except Exception as e:
            logger.warning(f"google-sync: فشل تحميل {p}: {e}")
    return False


# =============================================================================
# مكتبة Google OAuth / Drive
# =============================================================================

def _validate_credentials(raw: str) -> Dict[str, str]:
    """تحقق من بنية ملف credentials.json (installed/web) واستخرج client_id/secret."""
    try:
        parsed = json.loads(raw)
    except Exception as e:
        raise ValueError(f"ملف credentials.json غير صالح كـ JSON: {e}")
    config = parsed.get("installed") or parsed.get("web")
    if not isinstance(config, dict):
        raise ValueError("يجب أن يحتوي الملف على مفتاح \"installed\" أو \"web\"")
    client_id = str(config.get("client_id", "") or "").strip()
    client_secret = str(config.get("client_secret", "") or "").strip()
    if not client_id or not client_secret:
        raise ValueError("الملف لا يحتوي على client_id أو client_secret")
    return {
        "client_id": client_id,
        "client_secret": client_secret,
        "raw": raw,
    }


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _pkce_pair() -> tuple[str, str]:
    verifier = _b64url(secrets.token_bytes(32))
    # verifier 43 chars; challenge = BASE64URL(SHA256(verifier))
    challenge = _b64url(hashlib.sha256(verifier.encode("ascii")).digest())
    return verifier, challenge


def _pkce_start() -> Dict[str, str]:
    """بدء Authorization Code + PKCE وإرجاع رابط التفويض لفتحه في المتصفح."""
    _ensure_credentials_from_file()
    all_data = _all()
    client_id = all_data.get("client_id", "")
    if not client_id:
        raise ValueError("لا توجد بيانات اعتماد. تأكد من وجود credentials.json في جذر التطبيق")
    verifier, challenge = _pkce_pair()
    state = secrets.token_urlsafe(16)
    with _lock:
        _set("pkce_verifier", verifier)
        _set("pkce_state", state)
        _set("auth_status", "pending")
        _set("auth_message", "")
    params = {
        "client_id": client_id,
        "redirect_uri": REDIRECT_URI,
        "response_type": "code",
        "scope": DRIVE_SCOPE,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
        "access_type": "offline",
        "prompt": "consent",
        "state": state,
    }
    auth_url = f"{AUTH_URL}?{urllib.parse.urlencode(params)}"
    return {"auth_url": auth_url, "state": state, "redirect_uri": REDIRECT_URI}


def _device_flow_start() -> Dict[str, str]:
    """بدء Device Flow والعودة برابط ودليل؛ مع بدء فحص خلفي للرموز."""
    _ensure_credentials_from_file()
    all_data = _all()
    client_id = all_data.get("client_id", "")
    client_secret = all_data.get("client_secret", "")
    if not client_id or not client_secret:
        raise ValueError("يجب رفع credentials.json أولاً أو وضعه في جذر التطبيق")

    resp = requests.post(
        DEVICE_CODE_URL,
        data={"client_id": client_id, "scope": DRIVE_SCOPE},
        timeout=15,
    )
    # إذا كان العميل من نوع Desktop (401) نعيد رسالة واضحة بدلاً من DioException غامضة
    if resp.status_code == 401:
        raise ValueError(
            "هذا العميل غير مخصص لـ Device Flow (401). استخدم تسجيل الدخول عبر المتصفح (PKCE) بدلاً من ذلك - اضغط تفويض مرة أخرى"
        )
    resp.raise_for_status()
    j = resp.json()
    device_code = j["device_code"]
    user_code = j["user_code"]
    verification_url = j.get("verification_url", "https://www.google.com/device")
    interval = int(j.get("interval", 5) or 5)
    expires_in = int(j.get("expires_in", 1800) or 1800)

    with _lock:
        _set("device_code", device_code)
        _set("device_expires_at", str(time.time() + expires_in))
        _set("auth_status", "pending")
        _set("auth_message", "")

    def _poll():
        try:
            while True:
                time.sleep(max(interval, 1))
                with _lock:
                    dev = _get("device_code")
                    status = _get("auth_status")
                    expires = float(_get("device_expires_at", "0") or 0)
                if not dev or status != "pending":
                    return
                if expires and time.time() > expires:
                    with _lock:
                        _set("auth_status", "expired")
                        _set("auth_message", "انتهت صلاحية رمز الاقتران")
                    return
                try:
                    r = requests.post(
                        TOKEN_URL,
                        data={
                            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                            "client_id": client_id,
                            "client_secret": client_secret,
                            "device_code": dev,
                        },
                        timeout=15,
                    )
                except Exception as e:
                    logger.error(f"google-sync poll error: {e}", exc_info=True)
                    continue
                j = r.json()
                if "access_token" in j:
                    access = j["access_token"]
                    with _lock:
                        _set("access_token", access)
                        _set("refresh_token", j.get("refresh_token", ""))
                        _set("token_expires_at", str(time.time() + int(j.get("expires_in", 3600) or 3600)))
                        _set("auth_status", "ready")
                        _set("auth_message", "")
                        _set("device_code", "")
                        _set("drive_account_email", _fetch_account_email(access))
                    return
                err = j.get("error")
                if err == "authorization_pending":
                    continue
                if err == "slow_down":
                    interval = int(j.get("interval", 0) or 0) or (interval + 5)
                    continue
                if err == "access_denied":
                    with _lock:
                        _set("auth_status", "error")
                        _set("auth_message", "تم رفض التفويض من المستخدم")
                    return
                if err == "expired_token":
                    with _lock:
                        _set("auth_status", "expired")
                        _set("auth_message", "انتهت صلاحية رمز الاقتران")
                    return
                with _lock:
                    _set("auth_status", "error")
                    _set("auth_message", f"خطأ من Google: {err}")
                return
        except Exception as e:
            logger.error(f"google-sync poll thread error: {e}", exc_info=True)
            with _lock:
                _set("auth_status", "error")
                _set("auth_message", str(e))

    threading.Thread(target=_poll, daemon=True).start()
    return {"verification_url": verification_url, "user_code": user_code}


def _get_access_token() -> str:
    """رموز وصول صالحة عبر التحديث إن لزم."""
    all_data = _all()
    client_id = all_data.get("client_id", "")
    client_secret = all_data.get("client_secret", "")
    access = all_data.get("access_token", "")
    expires_at = float(all_data.get("token_expires_at", "0") or 0)
    if access and expires_at and time.time() < expires_at - 60:
        return access
    refresh = all_data.get("refresh_token", "")
    if not refresh:
        raise ValueError("الحساب غير مفوَّض. يجب إكمال التفويض أولاً")
    r = requests.post(
        TOKEN_URL,
        data={
            "grant_type": "refresh_token",
            "client_id": client_id,
            "client_secret": client_secret,
            "refresh_token": refresh,
        },
        timeout=15,
    )
    if r.status_code != 200:
        raise ValueError(f"تعذّر تحديث رمز الوصول: {r.text[:200]}")
    j = r.json()
    with _lock:
        _set("access_token", j["access_token"])
        _set("token_expires_at", str(time.time() + int(j.get("expires_in", 3600) or 3600)))
        if not all_data.get("drive_account_email"):
            _set("drive_account_email", _fetch_account_email(j["access_token"]))
    return j["access_token"]


def _fetch_account_email(access_token: str) -> str:
    try:
        r = requests.get(
            DRIVE_API + "/about", params={"fields": "user(emailAddress)"},
            headers={"Authorization": f"Bearer {access_token}"}, timeout=15,
        )
        if r.status_code == 200:
            return (r.json().get("user") or {}).get("emailAddress", "")
    except Exception as e:
        logger.error(f"fetch account email error: {e}", exc_info=True)
    return ""


def _ensure_folder(access_token: str) -> str:
    existing = _all().get("drive_folder_id", "")
    if existing:
        return existing
    r = requests.post(
        DRIVE_API + "/files",
        headers={"Authorization": f"Bearer {access_token}"},
        json={"name": BACKUP_FOLDER_NAME, "mimeType": FOLDER_MIME},
        timeout=15,
    )
    r.raise_for_status()
    folder_id = r.json()["id"]
    with _lock:
        _set("drive_folder_id", folder_id)
    return folder_id


def _upload_file(access_token: str, folder_id: str, file_path: str, file_name: str) -> Dict[str, Any]:
    metadata = json.dumps({"name": file_name, "parents": [folder_id]})
    with open(file_path, "rb") as fh:
        files = {
            "metadata": (None, metadata, "application/json; charset=UTF-8"),
            "file": (file_name, fh, "application/octet-stream"),
        }
        r = requests.post(
            UPLOAD_API + "?uploadType=multipart",
            files=files,
            headers={"Authorization": f"Bearer {access_token}"},
            timeout=150,
        )
    r.raise_for_status()
    j = r.json()
    return {"id": j.get("id", ""), "name": j.get("name", file_name), "size": j.get("size", "0")}


def _cleanup_old(access_token: str, folder_id: str, keep_days: int) -> int:
    """حذف النسخ الأقدم من فترة الاحتفاظ (مع الاحتفاظ بنسخة واحدة على الأقل)."""
    r = requests.get(
        DRIVE_API + "/files",
        params={
            "q": f"'{folder_id}' in parents and name contains '{BACKUP_PREFIX}'",
            "fields": "files(id,name,createdTime)",
            "pageSize": 100,
        },
        headers={"Authorization": f"Bearer {access_token}"},
        timeout=15,
    )
    if r.status_code != 200:
        return 0
    files = (r.json().get("files") or []) if isinstance(r.json(), dict) else []
    if not files:
        return 0
    files.sort(key=lambda f: f.get("createdTime", ""), reverse=True)
    cutoff = datetime.now(timezone.utc) - timedelta(days=max(keep_days, 1))
    deleted = 0
    for i, f in enumerate(files):
        created = f.get("createdTime", "")
        try:
            dt = datetime.fromisoformat(created.replace("Z", "+00:00"))
        except Exception:
            dt = None
        if dt is not None and dt < cutoff and i > 0:
            try:
                requests.delete(
                    DRIVE_API + f"/files/{f['id']}",
                    headers={"Authorization": f"Bearer {access_token}"},
                    timeout=15,
                )
                deleted += 1
            except Exception as e:
                logger.error(f"cleanup delete error: {e}", exc_info=True)
    return deleted


# =============================================================================
# pg_dump
# =============================================================================

def _find_pg_dump() -> str:
    exe = shutil.which("pg_dump")
    if exe:
        return exe
    found = sorted(
        glob("C:/Program Files/PostgreSQL/*/bin/pg_dump.exe"),
        key=lambda p: int(re.search(r"PostgreSQL/(\d+)/", p).group(1)) if re.search(r"PostgreSQL/(\d+)/", p) else 0,
    )
    if found:
        return found[-1]
    raise RuntimeError("تعذّر العثور على pg_dump. ثبّت PostgreSQL أو أضِف مساره إلى PATH")


def _create_dump() -> str:
    exe = _find_pg_dump()
    host = os.getenv("DB_HOST", "127.0.0.1")
    port = os.getenv("DB_PORT", "5432")
    database = os.getenv("DB_NAME", "erpya")
    username = os.getenv("DB_USER", "postgres")
    password = os.getenv("DB_PASSWORD", "postgres")
    name = f"{BACKUP_PREFIX}{datetime.now().strftime('%Y%m%d_%H%M%S')}.backup"
    path = os.path.join(tempfile.gettempdir(), name)
    env = os.environ.copy()
    env["PGPASSWORD"] = password
    try:
        # -Z 6 متوافق مع PG 14-18؛ -z القديم غير صالح في PG 18
        subprocess.run(
            [exe, "-h", host, "-p", port, "-U", username, "-d", database,
             "-F", "c", "-Z", "6", "-f", path],
            check=True, capture_output=True, text=True, env=env, timeout=450,
        )
    except subprocess.CalledProcessError as e:
        raise RuntimeError(f"فشل إنشاء النسخة الاحتياطية: {e.stderr[:400] or e}")
    return path


# =============================================================================
# نماذج الطلبات
# =============================================================================

class CredentialsRequest(BaseModel):
    credentials_json: str


class ToggleRequest(BaseModel):
    enabled: bool = True


# =============================================================================
# نقاط النهاية
# =============================================================================

@router.get("/callback", include_in_schema=False)
async def oauth_callback(code: str = "", state: str = "", error: str = ""):
    """يستقبل Google redirect بعد موافقة المستخدم ويُبدّل code مقابل tokens."""
    if error:
        with _lock:
            _set("auth_status", "error")
            _set("auth_message", f"رفض المستخدم: {error}")
        return HTMLResponse("<h3>تم الرفض - يمكنك إغلاق هذه النافذة والعودة للتطبيق</h3>", status_code=400)
    if not code or not state:
        return HTMLResponse("<h3>طلب غير صالح - لا يوجد code</h3>", status_code=400)
    with _lock:
        expected_state = _get("pkce_state")
        verifier = _get("pkce_verifier")
    if not expected_state or state != expected_state:
        with _lock:
            _set("auth_status", "error")
            _set("auth_message", "state غير متطابق")
        return HTMLResponse("<h3>خطأ في التحقق (state) - حاول مرة أخرى</h3>", status_code=400)
    if not verifier:
        return HTMLResponse("<h3>انتهت الجلسة - ابدأ التفويض من جديد</h3>", status_code=400)
    all_data = _all()
    client_id = all_data.get("client_id", "")
    client_secret = all_data.get("client_secret", "")
    try:
        r = requests.post(
            TOKEN_URL,
            data={
                "grant_type": "authorization_code",
                "client_id": client_id,
                "client_secret": client_secret,
                "code": code,
                "code_verifier": verifier,
                "redirect_uri": REDIRECT_URI,
            },
            timeout=15,
        )
        if r.status_code != 200:
            with _lock:
                _set("auth_status", "error")
                _set("auth_message", f"فشل تبديل الرمز: {r.text[:200]}")
            return HTMLResponse(f"<h3>فشل التفويض: {r.text[:200]}</h3>", status_code=400)
        j = r.json()
        access = j.get("access_token", "")
        with _lock:
            _set("access_token", access)
            _set("refresh_token", j.get("refresh_token", ""))
            _set("token_expires_at", str(time.time() + int(j.get("expires_in", 3600) or 3600)))
            _set("auth_status", "ready")
            _set("auth_message", "")
            _set("pkce_verifier", "")
            _set("pkce_state", "")
            _set("drive_account_email", _fetch_account_email(access))
        return HTMLResponse(
            "<h3 style='font-family:Cairo,Arial;text-align:center;margin-top:40px'>"
            "✅ تم ربط حساب Google بنجاح<br>يمكنك إغلاق هذه النافذة والعودة للتطبيق</h3>"
        )
    except Exception as e:
        logger.error(f"callback exchange error: {e}", exc_info=True)
        with _lock:
            _set("auth_status", "error")
            _set("auth_message", str(e))
        return HTMLResponse(f"<h3>خطأ: {e}</h3>", status_code=500)


@router.get("/status", response_model=ApiResponse)
async def sync_status(current_user: dict = Depends(get_current_user)):
    try:
        _ensure_credentials_from_file()
        all_data = _all()
        status = all_data.get("auth_status", "") or "none"
        message = all_data.get("auth_message", "")
        if status == "ready" and not all_data.get("refresh_token"):
            status = "needs_auth"
        return ApiResponse(success=True, message="حالة المزامنة",
                           data={
                               "has_credentials": bool(all_data.get("client_id")),
                               "sync_enabled": _parse_bool(all_data.get("sync_enabled", False)),
                               "auth_status": status,
                               "auth_message": message,
                               "account_email": all_data.get("drive_account_email", ""),
                               "has_folder": bool(all_data.get("drive_folder_id")),
                               "last_sync_at": all_data.get("last_sync_at", ""),
                               "last_sync_result": all_data.get("last_sync_result", ""),
                               "last_sync_message": all_data.get("last_sync_message", ""),
                           })
    except Exception as e:
        logger.error(f"google-sync status error: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/credentials", response_model=ApiResponse)
async def upload_credentials(request: CredentialsRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("integrations.manage_google_sync")):
    try:
        info = _validate_credentials(request.credentials_json)
        with _lock:
            _set("credentials_json", info["raw"])
            _set("client_id", info["client_id"])
            _set("client_secret", info["client_secret"])
            # إبطال كل جلسة سابقة عند تغيير الاعتماديات
            for key in ("access_token", "refresh_token", "token_expires_at",
                        "device_code", "device_expires_at", "drive_folder_id",
                        "drive_account_email", "auth_status", "auth_message",
                        "last_sync_at", "last_sync_result", "last_sync_message"):
                _set(key, "")
        return ApiResponse(success=True, message="تم حفظ credentials.json بنجاح")
    except Exception as e:
        logger.error(f"credentials upload error: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/auth/start", response_model=ApiResponse)
async def start_auth(current_user: dict = Depends(get_current_user), _auth: object = require_permission("integrations.manage_google_sync")):
    try:
        # المسار الأساسي: PKCE (يناسب عميل installed الحالي). احتياطي Device Flow للـ TV.
        try:
            info = _pkce_start()
            return ApiResponse(success=True, message="افتح الرابط في المتصفح لإكمال التفويض",
                               data={"auth_url": info["auth_url"], "redirect_uri": info["redirect_uri"], "state": info["state"]})
        except ValueError as e:
            # محاولة أخيرة عبر Device Flow إن كان العميل يدعمه
            if "401" in str(e) or "Device Flow" in str(e):
                raise
            info = _device_flow_start()
            return ApiResponse(success=True, message="بدأت عملية التفويض",
                               data={"verification_url": info["verification_url"], "user_code": info["user_code"]})
    except Exception as e:
        # إن فشل PKCE لسبب redirect غير مسجل، وضّح للمشتري
        msg = str(e)
        if "redirect_uri_mismatch" in msg or "400" in msg:
            msg += " - تأكد من إضافة http://localhost:8000/api/google-sync/callback إلى عناوين الاسترجاع في Google Cloud Console"
        logger.error(f"auth start error: {e}", exc_info=True)
        return ApiResponse(success=False, message=msg, errors=[msg])


@router.post("/auth/reset", response_model=ApiResponse)
async def reset_auth(current_user: dict = Depends(get_current_user), _auth: object = require_permission("integrations.manage_google_sync")):
    try:
        with _lock:
            for key in ("access_token", "refresh_token", "token_expires_at",
                        "device_code", "device_expires_at", "drive_folder_id",
                        "drive_account_email", "auth_status", "auth_message",
                        "last_sync_at", "last_sync_result", "last_sync_message"):
                _set(key, "")
            _set("sync_enabled", "false")
        return ApiResponse(success=True, message="تم إلغاء التفويض")
    except Exception as e:
        logger.error(f"auth reset error: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/toggle", response_model=ApiResponse)
async def toggle_sync(request: ToggleRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("integrations.manage_google_sync")):
    try:
        _set("sync_enabled", "true" if request.enabled else "false")
        return ApiResponse(success=True, message="تم تحديث حالة المزامنة",
                           data={"enabled": request.enabled})
    except Exception as e:
        logger.error(f"toggle error: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/sync-now", response_model=ApiResponse)
async def sync_now(current_user: dict = Depends(get_current_user), _auth: object = require_permission("integrations.manage_google_sync")):
    started = time.time()
    try:
        token = _get_access_token()
        folder_id = _ensure_folder(token)
        dump_path = _create_dump()
        try:
            file_name = os.path.basename(dump_path)
            uploaded = _upload_file(token, folder_id, dump_path, file_name)
            try:
                retention = int(_get_repo().get_all(category="system").get("backup_retention_days", "30") or 30)
            except Exception:
                retention = 30
            deleted = _cleanup_old(token, folder_id, retention)
        finally:
            try:
                if os.path.exists(dump_path):
                    os.remove(dump_path)
            except Exception:
                pass
        duration = round(time.time() - started, 1)
        with _lock:
            _set("last_sync_at", datetime.now().strftime("%Y-%m-%d %H:%M:%S"))
            _set("last_sync_result", "success")
            _set("last_sync_message", f"تم رفع {uploaded['name']} بنجاح")
        return ApiResponse(
            success=True,
            message="تمت المزامنة بنجاح",
            data={
                "file_name": uploaded["name"],
                "file_id": uploaded["id"],
                "folder_id": folder_id,
                "deleted_old": deleted,
                "duration_seconds": duration,
                "size_kb": round(int(uploaded.get("size") or 0) / 1024, 1),
            },
        )
    except Exception as e:
        with _lock:
            _set("last_sync_at", datetime.now().strftime("%Y-%m-%d %H:%M:%S"))
            _set("last_sync_result", "error")
            _set("last_sync_message", str(e))
        logger.error(f"sync now error: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])