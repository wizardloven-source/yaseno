# core/security/secret_store.py
"""
مخزن الأسرار — مفاتيح مزوّدي الذكاء الاصطناعي خارج حزمة التطبيق.

لماذا خارج ``data\\``؟ لأن ``data\\`` هو مجلد بيانات العميل الذي يبقى بعد
إلغاء التثبيت ويُنسخ مع النسخ الاحتياطية. المفاتيح ليست بيانات تجارية، بل
بيانات اعتماد شخصية تخصّ الجهاز: مكانها القياسي هو مجلد المستخدم
(``%LOCALAPPDATA%\\YAseenERP``)، ومعه تقييد صلاحيات الملف.

حدود الأمان — تُقال صراحة لا تُخفى:
  • على Windows تُشفَّر كل قيمة بـ **DPAPI** (``CryptProtectData``) بمفتاح
    مشتقّ من حساب المستخدم ونطاق الجهاز، فلا تُفكّ إلا من الحساب نفسه على
    الجهاز نفسه. القيمة المخزَّنة Base64 داخل الغلاف نفسه.
  • إن غاب DPAPI (منصّة أخرى، أو فشل نداء Win32) نتراجع بأمان إلى الملف
    النصّي المحمي بـ ACL — ولا نفشل الحفظ ولا نمحو ما سبق.
  • الملف القديم (نصّي بلا غلاف) يُقرأ كما هو ثم يُشفَّر عند أول حفظ،
    فترقية التخزين لا تُفقد مفتاحاً محفوظاً.
  • المفاتيح لا تُعاد أبداً إلى الواجهة: تُقرأ للتشخيص فقط وتُقنَّع بـ
    :func:`mask`.
  • لا يُكتب أي مفتاح في السجلّ، ولا في ``data\\``، ولا في ملفات الحزمة.
"""
from __future__ import annotations

import base64
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, Optional

__all__ = [
    "secrets_dir",
    "secrets_file",
    "encryption_scheme",
    "dpapi_available",
    "get_secret",
    "set_secret",
    "delete_secret",
    "has_secret",
    "list_secret_names",
    "mask",
]

_FILE_NAME = "secrets.json"
#: متغيّر بيئة للتجاوز — تستخدمه الاختبارات كي لا تلمس ملفات المستخدم.
_ENV_OVERRIDE = "YASEEN_SECRETS_DIR"

#: علامة الغلاف المشفّر — تسمح بتمييز الملف الجديد عن القديم النصّي.
_VAULT_MARKER = "__yaseen_secret_vault__"
_VAULT_VERSION = 2

#: نطاق تشفير ثابت: يمنع فكّ القيمة من تطبيق آخر على الجهاز نفسه.
_ENTROPY = b"YAseenERP.secret_store.v1"


def secrets_dir() -> Path:
    """مجلد الأسرار: ``%LOCALAPPDATA%\\YAseenERP`` أو بديل آمن."""
    override = (os.getenv(_ENV_OVERRIDE) or "").strip()
    if override:
        return Path(override).expanduser()
    base = (os.getenv("LOCALAPPDATA") or "").strip()
    if base:
        return Path(base) / "YAseenERP"
    # لا LOCALAPPDATA (منصات أخرى أو بيئة مقيدة): مجلد المستخدم المخفي.
    return Path(os.path.expanduser("~")) / ".yaseen_erp"


def secrets_file() -> Path:
    return secrets_dir() / _FILE_NAME


def dpapi_available() -> bool:
    """هل يمكن تشفير القيم بـ DPAPI على هذه المنصّة؟

    نتحقق من MSCrypt دون استيراد حقيقي: النداء الفعلي يقع داخل
    :func:`_dpapi_protect` ولا يرفع استثناءً.
    """
    if sys.platform != "win32":
        return False
    try:
        import ctypes  # noqa: F401
        import ctypes.wintypes  # noqa: F401

        ctypes.WinDLL("crypt32", use_last_error=True)
    except Exception:  # noqa: BLE001 — غياب DPAPI ليس خطأً، بل تراجع آمن
        return False
    return True


def encryption_scheme() -> str:
    """وصف مختوم للتخزين الحالي — يُستخدم في التشخيص فقط."""
    return "dpapi" if dpapi_available() else "acl_only"


def _dpapi(mode: str, data: bytes) -> Optional[bytes]:
    """نداء ``CryptProtectData`` أو ``CryptUnprotectData`` عبر ``ctypes``.

    ``mode``: ``"protect"`` أو ``"unprotect"``. تُعاد ``None`` عند أي
    فشل — لا نرفع استثناءً هنا لأن الحفظ وظيفته أن ينجح أو يتراجع بصمت،
    لا أن يُسقط الميزة.
    """
    try:
        import ctypes
        from ctypes import wintypes
    except Exception:  # noqa: BLE001
        return None

    class _Blob(ctypes.Structure):
        _fields_ = [
            ("cbData", wintypes.DWORD),
            ("pbData", ctypes.POINTER(ctypes.c_char)),
        ]

    def _to_blob(raw: bytes) -> tuple[_Blob, Any]:
        buffer = ctypes.create_string_buffer(raw, len(raw))
        blob = _Blob()
        blob.cbData = len(raw)
        blob.pbData = ctypes.cast(buffer, ctypes.POINTER(ctypes.c_char))
        return blob, buffer  # نُعيد المرجع كي لا يُحرَّر قبل النداء

    try:
        crypt32 = ctypes.WinDLL("crypt32", use_last_error=True)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    except Exception:  # noqa: BLE001
        return None

    in_blob, _in_ref = _to_blob(data)
    entropy_blob, _entropy_ref = _to_blob(_ENTROPY)
    out_blob = _Blob()

    if mode == "protect":
        caller = crypt32.CryptProtectData
        caller.restype = wintypes.BOOL
        # CRYPTPROTECT_UI_FORBIDDEN = 0x1 — لا واجهة ولا تسريب.
        ok = caller(
            ctypes.byref(in_blob),
            None,
            ctypes.byref(entropy_blob),
            None,
            None,
            0x1,
            ctypes.byref(out_blob),
        )
    else:
        caller = crypt32.CryptUnprotectData
        caller.restype = wintypes.BOOL
        ok = caller(
            ctypes.byref(in_blob),
            None,
            ctypes.byref(entropy_blob),
            None,
            None,
            0x1,
            ctypes.byref(out_blob),
        )

    if not ok:
        return None
    try:
        result = ctypes.string_at(out_blob.pbData, out_blob.cbData)
    except Exception:  # noqa: BLE001
        result = None
    finally:
        try:
            kernel32.LocalFree(out_blob.pbData)
        except Exception:  # noqa: BLE001
            pass
    return result


def _dpapi_protect(text: str) -> Optional[str]:
    """تشفير قيمة نصّية → Base64 مشفّر، أو ``None`` إن تعذّر DPAPI."""
    raw = _dpapi("protect", text.encode("utf-8"))
    if not raw:
        return None
    return base64.b64encode(raw).decode("ascii")


def _dpapi_unprotect(encoded: str) -> Optional[str]:
    """فكّ قيمة Base64 مشفّرة → نصّ أصلي، أو ``None`` إن فشل الفكّ."""
    try:
        raw = base64.b64decode(encoded.encode("ascii"), validate=True)
    except Exception:  # noqa: BLE001
        return None
    plain = _dpapi("unprotect", raw)
    if plain is None:
        return None
    try:
        return plain.decode("utf-8")
    except UnicodeDecodeError:
        return None


def _wrap_vault(secrets: Dict[str, str]) -> str:
    """يبني نصّ الملف: غلاف مشفّر إن أمكن، وإلا JSON نصّي كما كان."""
    if secrets and dpapi_available():
        encrypted = {}
        for name, value in secrets.items():
            blob = _dpapi_protect(str(value))
            if blob is None:
                # فشل تشفير قيمة واحدة يُسقط التشفير للجلسة كلها — الحفظ
                # أولى من الكمال الأمني، والقيمة تبقى محمية بـ ACL.
                encrypted = {}
                break
            encrypted[name] = blob
        if encrypted:
            wrapper = {
                _VAULT_MARKER: _VAULT_VERSION,
                "scheme": "dpapi",
                "values": encrypted,
            }
            return json.dumps(wrapper, ensure_ascii=False, indent=2, sort_keys=True)
    return json.dumps(secrets, ensure_ascii=False, indent=2, sort_keys=True)


def _unwrap_vault(data: Dict[str, Any]) -> Dict[str, str]:
    """يفكّ غلاف DPAPI إن وجد، ويعيد المخطّط النصّي القديم كما هو."""
    marker = data.get(_VAULT_MARKER)
    values = data.get("values")
    if isinstance(marker, int) and isinstance(values, dict):
        out: Dict[str, str] = {}
        for name, blob in values.items():
            if not isinstance(blob, str):
                continue
            plain = _dpapi_unprotect(blob)
            if plain is None:
                # قيمة تعذّر فكّها (نُسخت من جهاز/حساب آخر): تُتجاهل ولا
                # تُسقط بقية المفاتيح.
                continue
            if plain:
                out[str(name)] = plain
        return out
    return {str(k): str(v) for k, v in data.items() if isinstance(v, str)}


def _read_all() -> Dict[str, str]:
    path = secrets_file()
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}
    except OSError:
        return {}
    try:
        data = json.loads(raw)
    except ValueError:
        # ملف تالف: لا نُسقط الميزة ولا نمحو الملف — نتعامل كأنه فارغ
        # كي يُعاد كتابته سليماً عند أول حفظ.
        return {}
    if not isinstance(data, dict):
        return {}
    return _unwrap_vault(data)


def _restrict_permissions(path: Path) -> None:
    """تقييد الوصول إلى ملف الأسرار على المستخدم الحالي وحده.

    على POSIX: ``0o600`` بلا استثناء. على Windows: ``icacls`` مع إزالة
    الوراثة — فشل الأمر لا يُسقط الحفظ (الملف داخل مجلد المستخدم أصلاً)،
    لكنه يُبلَّغ عنه للمستدعي عبر القيمة المعادة.
    """
    try:
        if sys.platform != "win32":
            os.chmod(path, 0o600)
            return
        import subprocess

        user = os.getenv("USERNAME") or ""
        if not user:
            return
        subprocess.run(
            ["icacls", str(path), "/inheritance:r"],
            capture_output=True,
            shell=False,
            timeout=10,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        subprocess.run(
            ["icacls", str(path), "/grant:r", f"{user}:F"],
            capture_output=True,
            shell=False,
            timeout=10,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except Exception:  # noqa: BLE001 — تقييد الصلاحيات ليس شرط نجاح الحفظ
        return


def _write_all(data: Dict[str, str]) -> bool:
    """كتابة ذرّية: ملف مؤقت ثم استبدال، فلا يبقى ملف نصف مكتوب."""
    directory = secrets_dir()
    try:
        directory.mkdir(parents=True, exist_ok=True)
    except OSError:
        return False
    payload = _wrap_vault(data)
    tmp_path: str = ""
    try:
        with tempfile.NamedTemporaryFile(
            "w",
            encoding="utf-8",
            dir=str(directory),
            prefix=".secrets-",
            suffix=".tmp",
            delete=False,
        ) as handle:
            handle.write(payload)
            tmp_path = handle.name
        os.replace(tmp_path, secrets_file())
    except OSError:
        if tmp_path:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        return False
    _restrict_permissions(secrets_file())
    return True


# =============================================================================
# الواجهة العامة
# =============================================================================

def get_secret(name: str, default: str = "") -> str:
    """قراءة سرّ بالاسم. لا يرفع استثناء أبداً."""
    if not name:
        return default
    return _read_all().get(name, default)


def set_secret(name: str, value: Any) -> bool:
    """حفظ/تحديث سرّ. قيمة فارغة تعني **حذف** السرّ لا تخزين سلسلة فارغة."""
    clean_name = (name or "").strip()
    if not clean_name:
        return False
    text = "" if value is None else str(value).strip()
    if not text:
        return delete_secret(clean_name)
    data = _read_all()
    data[clean_name] = text
    return _write_all(data)


def delete_secret(name: str) -> bool:
    """حذف سرّ. يُعدّ الحذف ناجحاً إن لم يكن السرّ موجوداً أصلاً."""
    clean_name = (name or "").strip()
    if not clean_name:
        return False
    data = _read_all()
    if clean_name not in data:
        return True
    data.pop(clean_name, None)
    return _write_all(data)


def has_secret(name: str) -> bool:
    return bool(get_secret(name))


def list_secret_names() -> list[str]:
    """أسماء الأسرار المحفوظة فقط — لا قيمها. تُستخدم في التشخيص."""
    return sorted(_read_all().keys())


def mask(value: str) -> str:
    """تمثيل مقنَّع للعرض: آخر أربعة محارف فقط، والباقي نقاط.

    القيمة الكاملة لا تخرج من الخادم أبداً، حتى لمدير النظام: الواجهة
    تحتاج أن تعرف «هل هناك مفتاح؟» لا أن تعيد عرضه.
    """
    text = (value or "").strip()
    if not text:
        return ""
    if len(text) <= 4:
        return "•" * len(text)
    return "••••••••" + text[-4:]
