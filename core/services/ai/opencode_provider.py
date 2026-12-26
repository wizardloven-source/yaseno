"""
YAseen ERP — مزوّد OpenCode
============================

OpenCode أداة وكيل برمجي مثبّتة محلياً. تتاح بواجهتين، ونتعامل معهما بترتيب
تفضيلي يتوازن بين السرعة والاستقلال:

1. **خدمة HTTP محلية** (``opencode serve`` على المنفذ 4096):
   الأسرع لأن النموذج محمّل في الخدمة، ويستخدمها النظام تلقائياً إن وجدها.
2. **الملف التنفيذي** (``opencode run``): أبطأ (≈8 ثوانٍ، لأن كل استدعاء
   يقلع العملية) لكنه يعمل **بلا أي إعداد مسبق** لمستخدم نزّل الأداة للتوّ.

الاكتشاف
--------
يبحث بالترتيب المطلوب: الإعدادات المحفوظة ← ``PATH`` ← المسارات الشائعة ←
الخدمة المحلية. هذا يضمن «الاتصال بنقرة واحدة» في معظم الحالات.

الأمان
------
نستدعي الملف التنفيذي بلا صدفة (``shell=False``) وبقائمة معاملات، مع
تعطيل الألوان وسؤال الأذونات (``--auto`` غير مستخدم إطلاقاً)، والحد الأقصى
للزمن صريح. لا يُنفَّذ أي أمر من نص المستخدم — النص يمرّ كوسيط بيانات فقط.
"""

from __future__ import annotations

import json
import logging
import os
import re
import shutil
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional

from core.services.ai.base import (
    AIConnectionError,
    AIModelError,
    AIProvider,
    AIProviderError,
    CompletionResult,
    ModelInfo,
    PromptRequest,
    ProviderInfo,
    ProviderKind,
    preset_models,
)

#: منفذ الخدمة المحلية الافتراضي لـ OpenCode.
DEFAULT_SERVER_PORT = 4096
DEFAULT_SERVER_URL = f"http://127.0.0.1:{DEFAULT_SERVER_PORT}"

logger = logging.getLogger(__name__)

#: سقف زمن استدعاء الـ CLI (ثانية). النموذج المجاني يستغرق 5–15 ثانية عادةً.
CLI_TIMEOUT_SECONDS = 180
#: سقف زمن طلبات HTTP إلى الخدمة المحلية.
HTTP_TIMEOUT_SECONDS = 180
#: سقف زمن فحص الجاهزية — قصير كي لا تتجمد الواجهة.
HEALTH_TIMEOUT_SECONDS = 5


def _no_color_env() -> Dict[str, str]:
    """بيئة نظيفة: بلا ألوان ANSI وبلا تفاعل، كي تُقرأ المخرجات كنص خالص."""

    env = dict(os.environ)
    env["NO_COLOR"] = "1"
    env["TERM"] = "dumb"
    env["CI"] = "1"
    return env


def _strip_ansi(text: str) -> str:
    """يحذف رموز التحكم في الألوان التي قد تتسرّب رغم ``NO_COLOR``."""

    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", text)


# =============================================================================
# تطبيع المسار التنفيذي على Windows
# =============================================================================
#
# مشكلة حقيقية يقع فيها الجميع مع npm: التثبيت العالمي ينشئ **ثلاثة** ملفات
# متجاورة في ``%APPDATA%\npm``:
#
#     opencode        ← سكربت ``sh`` بلا لاحقة (لأنظمة Unix)
#     opencode.cmd    ← سكربت دفعي لـ cmd.exe
#     opencode.ps1    ← سكربت PowerShell
#
# محاولة تنفيذ ``opencode`` (بلا لاحقة) على Windows تُنتج:
#
#     OSError: [WinError 193] %1 is not a valid Win32 application
#
# لأن Windows يحاول تحميله كملف PE. الحل: نطبّع المسار إلى ``.cmd`` أو ``.exe``
# قبل أي تشغيل، ثم نمرّ عبر ``cmd.exe /c`` لأن ``.cmd`` ليس ملفاً تنفيذياً
# حقيقياً بل يُفسَّر بواسطة الصدفة.

#: هل نعمل على Windows؟ يُحسب مرة واحدة.
IS_WINDOWS = os.name == "nt"

#: لاحقات تُشغَّل عبر ``cmd.exe /c`` (سكربتات دفعية لا ملفات PE).
_BATCH_EXTENSIONS = frozenset({".cmd", ".bat"})

#: لاحقات سكربتات لا تُشغَّل مباشرة على Windows إطلاقاً.
_SCRIPT_ONLY_EXTENSIONS = frozenset({"", ".cmd", ".bat", ".ps1", ".sh"})

#: علم إخفاء النافذة السوداء عند تشغيل عمليات فرعية (قيمة Win32 ثابتة).
CREATE_NO_WINDOW = 0x08000000

#: كم ننتظر بعد إنهاء العملية قبل سحب الأنابيب قسراً (ثانية).
POST_KILL_GRACE_SECONDS = 5.0

#: مجموعة عمليات مستقلة — تسمح بإنهاء شجرة ``serve`` كاملة لاحقاً.
CREATE_NEW_PROCESS_GROUP = 0x00000200


def _pe_header_ok(path: str) -> bool:
    """هل الملف تنفيذي Windows حقيقي (PE كامل، لا مجرّد ``MZ``)؟

    ضرورية قبل أي تشغيل: ملف نصّي بامتداد ``.exe`` يجعل Windows يرفع نافذة
    خطأ توافق رسومية. وفي سياق بلا سطح مكتب (خدمة/نافذة مخفية) تعلق تلك
    النافذة إلى الأبد، فيتجمّد الطلب بدل أن يفشل. الفحص هنا يمنع التشغيل
    أصلاً فيفشل المسار بسرعة وبرسالة عربية.

    لا يكفي فحص أول حرفين: ملف مبتور أو نصّي يبدأ بـ``MZ`` (كحالة اختبار
    أو تنزيل ناقص) يمرّ من فحص ``MZ`` ثم يُشغَّل فيتجمّد الطلب دقائق. لذلك
    نتحقّق من الترويسة كاملة: ``e_lfanew`` في 0x3C يجب أن يشير إلى توقيع
    ``PE\\0\\0`` داخل حدود الملف.

    الأخطاء المتوقّعة من قراءة الملف تُعيد ``False`` بلا استثناء، أمّا أخطاء
    البرمجة فلا تُكتَم عمداً.
    """

    try:
        size = os.path.getsize(path)
        # أصغر ملف PE معقول: ترويسة DOS (64 بايت) + توقيع PE (4 بايتات).
        if size < 68:
            return False
        with open(path, "rb") as handle:
            if handle.read(2) != b"MZ":
                return False
            handle.seek(0x3C)
            raw_offset = handle.read(4)
            if len(raw_offset) != 4:
                return False
            pe_offset = int.from_bytes(raw_offset, "little")
            # التوقيع يجب أن يقع داخل الملف فعلاً — يحمي من offset مشوّه.
            if pe_offset < 0x40 or pe_offset + 4 > size:
                return False
            handle.seek(pe_offset)
            return handle.read(4) == b"PE\x00\x00"
    except (OSError, ValueError):
        return False


def _non_pe_reason(path: str) -> str:
    """يعيد رسالة عربية إن كان ``path`` ملف ``.exe`` **موجوداً** وغير صالح.

    الملف الغائب ليس من شأن هذا الحارس: سببه ``not_found`` ويتكفّل به
    المستدعي. لو أجبنا هنا لاختلط «ملف تالف» بـ«ملف مفقود» في الرسالة.
    """

    if not path or not IS_WINDOWS:
        return ""
    if os.path.splitext(path)[1].lower() != ".exe":
        return ""
    # الغياب يُصنَّف ``not_found`` لا ``binary_failed``.
    if not os.path.isfile(path):
        return ""
    if _pe_header_ok(path):
        return ""
    return (
        "الملف المختار ليس ملفاً تنفيذياً صالحاً على Windows. "
        "اختر ملف opencode.cmd أو opencode.exe الأصلي الوارد مع OpenCode."
    )


def _looks_like_script(path: str) -> bool:
    """هل يحتاج الملف إلى مُفسِّر بدل تحميله كملف PE؟

    الملف بلا لاحقة يُعدّ سكربتاً، إلّا إذا ثبت أنه PE حقيقي (يبدأ بـ ``MZ``).
    """

    suffix = os.path.splitext(path)[1].lower()
    if suffix in _BATCH_EXTENSIONS or suffix == ".ps1" or suffix == ".sh":
        return True
    if suffix:
        return False
    # بلا لاحقة: نفحص الترويسة. على غير Windows لا معنى للفحص.
    if not IS_WINDOWS:
        return True
    try:
        with open(path, "rb") as handle:
            return handle.read(2) != b"MZ"
    except OSError:
        return True


def _resolve_executable_path(raw_path: Optional[str]) -> str:
    """يطبّع مسار OpenCode إلى ملف قابل للتشغيل فعلاً على هذه المنصة.

    القواعد بالترتيب:

    1. مسار فارغ ⇒ ``""``.
    2. ``.exe`` موجود ⇒ يُعاد كما هو (الأفضل: بلا صدفة).
    3. مسار بلا لاحقة وله شقيق ``.cmd``/``.exe``/``.bat`` ⇒ يُستبدل بالشقيق.
    4. مسار ``.ps1`` أو ``.sh`` ولديه شقيق ``.cmd``/``.exe`` ⇒ يُستبدل به.
    5. مجلد بدل ملف ⇒ نبحث داخله عن ``opencode.cmd``/``opencode.exe``.
    6. غير ذلك ⇒ يُعاد المسار كما هو (وندع الفشل يظهر برسالة عربية واضحة).
    """

    if not raw_path:
        return ""
    candidate = os.path.expandvars(os.path.expanduser(str(raw_path).strip().strip('"')))
    if not candidate:
        return ""
    # مسار نسبي من مستخدم: نحوّله لمطلق كي يعمل من أي مجلد عمل.
    if not os.path.isabs(candidate):
        candidate = os.path.abspath(candidate)

    # (5) مجلد: نبحث عن التنفيذي الشائع داخله.
    if os.path.isdir(candidate):
        for name in ("opencode.exe", "opencode.cmd", "opencode.bat", "opencode"):
            inner = os.path.join(candidate, name)
            if os.path.isfile(inner):
                return _resolve_executable_path(inner)
        return candidate

    if not os.path.isfile(candidate):
        return candidate

    suffix = os.path.splitext(candidate)[1].lower()
    directory, filename = os.path.split(candidate)
    stem = os.path.splitext(filename)[0] or filename

    # (2) ملف PE حقيقي — لا حاجة لأي تعديل.
    if suffix == ".exe" and not _looks_like_script(candidate):
        return candidate

    # (3)+(4) نبحث عن شقيق قابل للتشغيل، بترتيب الأفضلية.
    if suffix != ".exe" or _looks_like_script(candidate):
        for ext in (".exe", ".cmd", ".bat"):
            sibling = os.path.join(directory, stem + ext)
            if os.path.isfile(sibling):
                # لا نختار السكربت الشقيق إن كان الملف نفسه PE حقيقياً.
                if ext == ".exe":
                    return sibling
                if suffix in _SCRIPT_ONLY_EXTENSIONS:
                    return sibling

    return candidate


def _needs_shell_launch(path: str) -> bool:
    """هل يجب تشغيل الملف عبر ``cmd.exe /c`` على Windows؟"""

    if not IS_WINDOWS or not path:
        return False
    suffix = os.path.splitext(path)[1].lower()
    return suffix in _BATCH_EXTENSIONS


def _build_argv(resolved_path: str, args: Optional[List[str]] = None) -> List[str]:
    """يبني قائمة المعاملات المناسبة لتشغيل OpenCode على هذه المنصة.

    على Windows: ``.cmd``/``.bat`` تُشغَّل عبر ``["cmd.exe", "/c", path, ...]``
    لأنها ليست ملفات تنفيذية حقيقية (وإلّا ظهر ``WinError 193``).
    """

    argv: List[str] = [resolved_path, *(args or [])]
    if _needs_shell_launch(resolved_path):
        comspec = os.environ.get("ComSpec") or os.path.join(
            os.environ.get("SystemRoot", r"C:\Windows"), "System32", "cmd.exe"
        )
        return [comspec, "/c", *argv]
    return argv


def _hidden_process_kwargs(*, new_group: bool = False) -> Dict[str, Any]:
    """معاملات تُخفي نافذة العملية الفرعية على Windows بلا أي وميض."""

    if not IS_WINDOWS:
        return {}

    flags = CREATE_NO_WINDOW | (CREATE_NEW_PROCESS_GROUP if new_group else 0)
    kwargs: Dict[str, Any] = {"creationflags": flags}
    # ``startupinfo`` احتياط إضافي لبعض إصدارات Windows الأقدم.
    try:
        startupinfo = subprocess.STARTUPINFO()
        startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        startupinfo.wShowWindow = 0  # SW_HIDE
        kwargs["startupinfo"] = startupinfo
    except Exception:  # noqa: BLE001 — غير متاح على غير Windows
        pass
    return kwargs


def _run_cli(
    resolved_path: str,
    args: Optional[List[str]] = None,
    *,
    timeout: float = 60,
) -> subprocess.CompletedProcess:
    """يشغّل OpenCode بلا صدفة ظاهرة وبلا نافذة، على أي منصة.

    نستخدم ``Popen`` + ``communicate(timeout=...)`` بدل ``subprocess.run``:
    عند انتهاء المهلة يقتل ``run`` الطفل ثم ينادي ``communicate()`` **بلا
    مهلة**، فإن كان حفيد (``cmd.exe`` → ``node``) يرث الأنبوب ويبقى حياً
    تجمّد الاستدعاء للأبد. هنا نقتل **شجرة** العملية كاملة ونضع سقفاً
    لسحب الأنابيب، ثم نرفع ``subprocess.TimeoutExpired`` كما يتوقّع المستدعي.

    يرفع ``OSError``/``ValueError`` كما هي — المستدعي يترجمها لرسالة عربية.
    """

    proc = subprocess.Popen(
        _build_argv(resolved_path, args),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        stdin=subprocess.DEVNULL,
        text=True,
        env=_no_color_env(),
        shell=False,
        **_hidden_process_kwargs(),
    )

    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        _terminate_process_tree(proc)
        try:
            # سقف صارم لسحب ما تبقّى: لا نسمح لأنبوب معلّق أن يجمّد الخيط.
            out, err = proc.communicate(timeout=POST_KILL_GRACE_SECONDS)
        except subprocess.TimeoutExpired:
            out, err = "", ""
        raise subprocess.TimeoutExpired(
            _build_argv(resolved_path, args), timeout, output=out, stderr=err
        )

    return subprocess.CompletedProcess(
        _build_argv(resolved_path, args), proc.returncode or 0, out, err
    )


def _terminate_process_tree(proc: "subprocess.Popen[str]") -> None:
    """ينهي العملية وكل أبنائها — على Windows عبر ``taskkill /T``."""

    if proc.poll() is not None:
        return

    if IS_WINDOWS:
        try:
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                capture_output=True,
                timeout=POST_KILL_GRACE_SECONDS,
                **_hidden_process_kwargs(),
            )
            if proc.poll() is not None:
                return
        except Exception:  # noqa: BLE001 — نكمل إلى الإنهاء المباشر
            logger.debug("opencode.kill.taskkill_failed", exc_info=True)

    try:
        proc.kill()
    except Exception:  # noqa: BLE001 — قد يكون مات للتوّ
        logger.debug("opencode.kill.kill_failed", exc_info=True)


class OpenCodeProvider(AIProvider):
    """تنفيذ :class:`AIProvider` فوق OpenCode المحلي."""

    provider_id = "opencode"
    info = ProviderInfo(
        provider_id="opencode",
        display_name="OpenCode",
        kind=ProviderKind.LOCAL_BINARY,
        supports_model_switch=True,
        supports_vision=False,
        description_ar="أداة وكيل ذكاء اصطناعي محلية — تعمل دون إنترنت عند توفر النماذج.",
    )

    # ------------------------------------------------------------------ تهيئة
    def __init__(self) -> None:
        self._binary_path: Optional[str] = None
        self._server_url: Optional[str] = None
        self._version: Optional[str] = None
        #: تخزين مؤقت للنماذج — يُبطَّل عند تغيير المسار أو قطع الاتصال.
        self._models_cache: Optional[List[ModelInfo]] = None
        #: عملية ``opencode serve`` التي أطلقناها نحن (لإنهائها عند الحاجة).
        self._server_process: Optional[subprocess.Popen] = None
        #: آخر سبب فشل عربي من :meth:`discover` — كي يعرضه زرّ «اتصال» كما هو.
        self._last_error_reason: str = ""
        self._last_error_message_ar: str = ""

    # ------------------------------------------------------------- الاكتشاف
    @staticmethod
    def _candidate_paths() -> List[str]:
        """كل المسارات المحتملة على Windows — مرتّبة من الأرجح إلى الأقل."""

        home = Path(os.path.expanduser("~"))
        local = os.environ.get("LOCALAPPDATA", "")
        roaming = os.environ.get("APPDATA", "")
        program_files = os.environ.get("ProgramFiles", r"C:\Program Files")
        program_files_x86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")

        raw: List[Optional[str]] = [
            # ★ المسار الفعلي لتثبيت npm العالمي على Windows — يتقدّم على
            # كل شيء لأن ``%APPDATA%\npm\opencode.cmd`` هو ما ينشئه npm فعلاً.
            os.path.expandvars(r"%APPDATA%\npm\opencode.cmd"),
            os.path.expandvars(r"%APPDATA%\npm\opencode.exe"),
            os.path.expandvars(r"%APPDATA%\npm\opencode.bat"),
            # مدير حزم npm (الشائع لـ OpenCode على Windows)
            str(home / "AppData" / "Roaming" / "npm" / "opencode.cmd"),
            str(home / "AppData" / "Roaming" / "npm" / "node_modules" / "opencode-ai"
                / "bin" / "opencode.exe"),
            (roaming + r"\npm\opencode.cmd") if roaming else None,
            (roaming + r"\npm\node_modules\opencode-ai\bin\opencode.exe") if roaming else None,
            # تثبيت محلي للمستخدم
            str(home / ".opencode" / "bin" / "opencode.exe"),
            str(home / ".opencode" / "bin" / "opencode.cmd"),
            (local + r"\opencode\bin\opencode.exe") if local else None,
            (local + r"\Programs\opencode\opencode.exe") if local else None,
            (local + r"\Programs\OpenCode\opencode.exe") if local else None,
            # bun / pnpm / yarn
            str(home / ".bun" / "bin" / "opencode.exe"),
            str(home / "AppData" / "Local" / "pnpm" / "opencode.exe"),
            (roaming + r"\pnpm\opencode.cmd") if roaming else None,
            # تثبيت على مستوى النظام
            program_files + r"\opencode\opencode.exe",
            program_files + r"\OpenCode\opencode.exe",
            program_files_x86 + r"\opencode\opencode.exe",
            # مبنى من المصدر
            str(home / "opencode" / "packages" / "opencode" / "bin" / "opencode.exe"),
        ]
        return [p for p in raw if p]

    @staticmethod
    def _saved_binary_path() -> Optional[str]:
        """المسار المحفوظ في ``data/local_settings.json`` — إن وُجد وصالح.

        هذا ما يجعل الإصلاح يصمد بعد إعادة التشغيل: نقرأ الملف المحلي قبل أي
        بحث في ``PATH`` أو المسارات الشائعة.
        """

        try:
            from core import paths as core_paths

            local_file = getattr(core_paths, "LOCAL_SETTINGS_FILE", None)
            if not local_file:
                return None
            data = core_paths.read_json(local_file, default={}) or {}
            if not isinstance(data, dict):
                return None
            raw = str(data.get("ai_binary_path") or "").strip()
            if not raw:
                return None
            resolved = _resolve_executable_path(raw)
            if resolved and Path(resolved).is_file():
                return resolved
        except Exception:  # noqa: BLE001 — القراءة المحلية إثراء لا شرط
            logger.debug("opencode.saved_path.read_failed", exc_info=True)
        return None

    def discover(self, *, manual_path: Optional[str] = None) -> Optional[str]:
        """يبحث عن OpenCode ويعيد المسار المُطبَّع، أو ``None`` إن لم يوجد.

        الترتيب: يدوي ← محفوظ محلياً ← PATH ← مسارات شائعة ← خدمة محلية.
        كل مسار يُطبَّع عبر :func:`_resolve_executable_path` قبل استخدامه، فلا
        نُسلّم ``subprocess`` ملفاً بلا لاحقة يفشل بـ ``WinError 193``.
        """

        # 1) مسار يدوي من المستخدم (زر «اختيار ملف opencode» يدوياً)
        if manual_path:
            resolved = _resolve_executable_path(manual_path)
            if resolved and Path(resolved).is_file() and self._accept_binary(resolved):
                return self._binary_path
            # المسار اليدوي غير صالح. المستخدم اختاره صراحةً، فلا نخادعه
            # بالنجاح عبر الاكتشاف التلقائي: نسجّل سبباً عربياً ونفشل.
            # (الاكتشاف التلقائي يبقى متاحاً عند عدم تمرير مسار يدوي.)
            self._binary_path = None
            self._models_cache = None
            # سبب الفشل يُحسم هنا دائماً، لا يُترك لحالة سابقة عالقة:
            # ملف موجود لكنه ليس PE صالحاً ← ``binary_failed``، وغير ذلك ← ``not_found``.
            invalid = _non_pe_reason(resolved) if resolved else ""
            if invalid:
                self._last_error_reason = "binary_failed"
                self._last_error_message_ar = invalid
            else:
                self._last_error_reason = "not_found"
                self._last_error_message_ar = (
                    f"الملف غير موجود: {resolved or manual_path}. "
                    "تأكّد من المسار أو اترك الحقل فارغاً للاكتشاف التلقائي."
                )
            return None

        # 2) المسار المحفوظ محلياً — الأسرع والأدق بعد التثبيت الأول.
        if self._binary_path and Path(self._binary_path).is_file():
            accepted = self._accept_binary(self._binary_path)
            if accepted:
                return accepted
        saved = self._saved_binary_path()
        if saved:
            accepted = self._accept_binary(saved)
            if accepted:
                return accepted

        # 3) PATH — يغطي ``opencode`` و``opencode.cmd`` و``opencode.exe``
        for name in ("opencode.cmd", "opencode.exe", "opencode.bat", "opencode"):
            found = shutil.which(name)
            if found:
                resolved = _resolve_executable_path(found)
                if resolved and Path(resolved).is_file():
                    accepted = self._accept_binary(resolved)
                    if accepted:
                        return accepted

        # 4) المسارات المحلية الشائعة
        for candidate in self._candidate_paths():
            resolved = _resolve_executable_path(candidate)
            if resolved and Path(resolved).is_file():
                accepted = self._accept_binary(resolved)
                if accepted:
                    return accepted

        # 5) الخدمة المحلية — لا نحتاج ملفاً تنفيذياً إن كانت تعمل
        if self._server_alive(DEFAULT_SERVER_URL):
            self._server_url = DEFAULT_SERVER_URL
            self._clear_error()
            return DEFAULT_SERVER_URL

        self._binary_path = None
        return None

    def _accept_binary(self, resolved: str) -> Optional[str]:
        """يثبّت مساراً صالحاً ويمسح أي سبب فشل سابق عالق.

        الحارس يقع هنا كي تغطّي **كل** مراحل الاكتشاف (المحفوظ، PATH،
        المسارات الشائعة) لا مرحلة واحدة فقط. ملف ``.exe`` غير صالح يعيد
        ``None`` بعد تسجيل سبب عربي، فلا يُحفظ ولا يُنفَّذ.
        """

        invalid = _non_pe_reason(resolved)
        if invalid:
            self._binary_path = None
            self._models_cache = None
            self._last_error_reason = "binary_failed"
            self._last_error_message_ar = invalid
            return None

        self._binary_path = resolved
        self._models_cache = None
        self._clear_error()
        return resolved

    def _clear_error(self) -> None:
        """يمسح آخر سبب فشل — بعد نجاح الاكتشاف أو التحقّق."""

        self._last_error_reason = ""
        self._last_error_message_ar = ""

    # ------------------------------------------------------- التحقق والتشخيص
    def probe_binary(self, path: Optional[str] = None) -> Dict[str, Any]:
        """يتحقّق من صلاحية الملف بتنفيذ ``--version`` ويعيد تقريراً عربياً.

        لا يرفع استثناءً أبداً — يعيد دائماً قاموساً فيه ``ok`` و``message_ar``،
        كي تعرضه الواجهة كما هو عند الضغط على «اتصال».
        """

        target = path or self._binary_path or ""
        resolved = _resolve_executable_path(target)
        report: Dict[str, Any] = {
            "ok": False,
            "requested_path": target or "",
            "resolved_path": resolved or "",
            "normalized": bool(target) and resolved != target,
            "version": "",
            "message_ar": "",
            "error_reason": "",
            "launcher": "",
        }

        if not resolved:
            report["error_reason"] = "not_found"
            report["message_ar"] = "لم يُحدَّد ملف OpenCode. اضغط «اتصال» أو اختر الملف يدوياً."
            return report

        if not Path(resolved).is_file():
            report["error_reason"] = "not_found"
            report["message_ar"] = f"الملف غير موجود: {resolved}"
            return report

        # ملف ``.exe`` ليس PE حقيقياً (نصّي/تالف): نرفض قبل التشغيل كي لا
        # تعلق نافذة خطأ توافق Windows في سياق بلا سطح مكتب.
        invalid = _non_pe_reason(resolved)
        if invalid:
            report["error_reason"] = "binary_failed"
            report["message_ar"] = invalid
            return report

        report["launcher"] = (
            "cmd.exe" if _needs_shell_launch(resolved) else "direct"
        )
        try:
            proc = _run_cli(resolved, ["--version"], timeout=25)
        except subprocess.TimeoutExpired:
            report["error_reason"] = "binary_timeout"
            report["message_ar"] = "لم يستجب OpenCode خلال 25 ثانية. أغلق أي نسخة معلّقة وأعد المحاولة."
            return report
        except OSError as exc:
            report["error_reason"] = "binary_failed"
            winerror = getattr(exc, "winerror", None)
            if winerror == 193:
                report["message_ar"] = (
                    "الملف المختار ليس ملفاً تنفيذياً صالحاً على Windows. "
                    "اختر ملف opencode.cmd أو opencode.exe الأصلي الوارد مع OpenCode."
                )
            else:
                report["message_ar"] = f"تعذّر تشغيل الملف: {exc.strerror or exc}"
            return report
        except ValueError as exc:
            report["error_reason"] = "binary_failed"
            report["message_ar"] = f"مسار غير صالح: {exc}"
            return report

        raw = _strip_ansi((proc.stdout or "") + (proc.stderr or "")).strip()
        version = raw.splitlines()[0].strip() if raw else ""
        if proc.returncode == 0:
            report.update(
                ok=True,
                version=version,
                message_ar=(
                    f"تم التحقّق من OpenCode {version}."
                    if version
                    else "تم التحقّق من ملف OpenCode بنجاح."
                ),
            )
            self._binary_path = resolved
            self._version = version or self._version
            self._models_cache = None
            self._clear_error()
            return report

        report["error_reason"] = "binary_failed"
        detail = raw[:300]
        report["message_ar"] = (
            f"أعاد OpenCode رمز خطأ {proc.returncode}."
            + (f" التفاصيل: {detail}" if detail else "")
        )
        return report

    # ----------------------------------------------------------------- الخدمة
    @staticmethod
    def _http_json(
        url: str, *, method: str = "GET", payload: Any = None, timeout: float
    ) -> Optional[Any]:
        """طلب JSON بسيط يعيد ``None`` عند أي فشل (بلا استثناء)."""

        body = json.dumps(payload).encode("utf-8") if payload is not None else None
        req = urllib.request.Request(url, data=body, method=method)
        req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8", errors="replace")
            return json.loads(raw)
        except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError):
            return None

    def _server_alive(self, url: str) -> bool:
        """فحص جاهزية الخدمة — ``/global/health`` أرخص نقطة متاحة."""

        health = self._http_json(
            url.rstrip("/") + "/global/health", timeout=HEALTH_TIMEOUT_SECONDS
        )
        return bool(isinstance(health, dict) and health.get("healthy"))

    def _server_url_or_detect(self) -> Optional[str]:
        if self._server_url and self._server_alive(self._server_url):
            return self._server_url
        if self._server_alive(DEFAULT_SERVER_URL):
            self._server_url = DEFAULT_SERVER_URL
            return self._server_url
        return None

    # --------------------------------------------------- تشغيل الخدمة المحلية
    def _serve_log_path(self) -> Path:
        """مكان سجل ``opencode serve`` — داخل ``data/logs`` المحمي."""

        try:
            from core import paths

            return Path(paths.LOGS_DIR) / "opencode_serve.log"
        except Exception:  # noqa: BLE001 — لا نُسقط الميزة بسبب السجل
            return Path(os.path.expanduser("~")) / "opencode_serve.log"

    def start_server(
        self,
        *,
        wait_seconds: float = 20.0,
        port: int = DEFAULT_SERVER_PORT,
    ) -> Dict[str, Any]:
        """يبدأ ``opencode serve`` في الخلفية وينتظر جاهزيته.

        لا يرفع استثناءً أبداً. إن كانت الخدمة تعمل مسبقاً يعيد نجاحاً فورياً.
        """

        target_url = f"http://127.0.0.1:{port}"
        report: Dict[str, Any] = {
            "started": False,
            "already_running": False,
            "endpoint": "",
            "pid": 0,
            "message_ar": "",
            "error_reason": "",
            "log_path": str(self._serve_log_path()),
        }

        # 1) خدمة تعمل مسبقاً — لا نُشغّل نسخة ثانية على المنفذ نفسه.
        if self._server_alive(target_url):
            self._server_url = target_url
            report.update(
                already_running=True,
                endpoint=target_url,
                message_ar="خدمة OpenCode المحلية تعمل مسبقاً.",
            )
            return report

        # 2) خدمة على منفذ آخر مكتشفة — نستخدمها بدل التشغيل.
        detected = self._server_url_or_detect()
        if detected:
            report.update(
                already_running=True,
                endpoint=detected,
                message_ar="خدمة OpenCode المحلية تعمل مسبقاً.",
            )
            return report

        # 3) لا ملف تنفيذي — لا يمكن التشغيل.
        binary = _resolve_executable_path(self._binary_path)
        if not binary or not Path(binary).is_file():
            report["error_reason"] = "not_found"
            report["message_ar"] = (
                "لم يُعثر على ملف OpenCode لتشغيل الخدمة المحلية. "
                "اختر ملف opencode.cmd يدوياً ثم أعد المحاولة."
            )
            logger.warning(
                "opencode.serve.binary_missing | configured=%r | resolved=%r | "
                "port=%s | reason=%s",
                self._binary_path,
                binary,
                port,
                "not_found",
            )
            return report

        # 4) التشغيل — السجل ملف لا أنبوب، كي لا يتعلّق العمل الفرعي عند
        #    امتلاء المخزن المؤقت ولا تظهر أي نافذة سوداء.
        log_path = self._serve_log_path()
        try:
            log_path.parent.mkdir(parents=True, exist_ok=True)
            log_handle = open(log_path, "ab", buffering=0)
        except OSError:
            log_handle = None

        argv = _build_argv(
            binary, ["serve", "--print-logs", "--port", str(port)]
        )
        try:
            proc = subprocess.Popen(  # noqa: S603 — معاملات ثابتة، بلا صدفة
                argv,
                stdin=subprocess.DEVNULL,
                stdout=log_handle if log_handle else subprocess.DEVNULL,
                stderr=subprocess.STDOUT if log_handle else subprocess.DEVNULL,
                env=_no_color_env(),
                shell=False,
                close_fds=True,
                **_hidden_process_kwargs(new_group=True),
            )
        except (OSError, ValueError) as exc:
            if log_handle is not None:
                try:
                    log_handle.close()
                except OSError:
                    pass
            report["error_reason"] = "binary_failed"
            winerror = getattr(exc, "winerror", None)
            if winerror == 193:
                report["message_ar"] = (
                    "تعذّر تشغيل الخدمة: الملف ليس تنفيذياً صالحاً على Windows. "
                    "استخدم opencode.cmd بدل الملف بلا لاحقة."
                )
            else:
                report["message_ar"] = f"تعذّر تشغيل خدمة OpenCode: {exc}"
            logger.error(
                "opencode.serve.spawn_failed | argv=%r | winerror=%s | "
                "error=%s: %s | log=%s",
                argv,
                winerror,
                type(exc).__name__,
                exc,
                str(log_path),
                exc_info=True,
            )
            return report
        finally:
            if log_handle is not None:
                try:
                    log_handle.close()
                except OSError:
                    pass

        self._server_process = proc

        # 5) ننتظر الجاهزية — استقصاء متزايد بلا إرباك للخدمة.
        deadline = time.time() + max(1.0, wait_seconds)
        while time.time() < deadline:
            if self._server_alive(target_url):
                self._server_url = target_url
                report.update(
                    started=True,
                    endpoint=target_url,
                    pid=int(proc.pid or 0),
                    message_ar="تم تشغيل خدمة OpenCode المحلية بنجاح.",
                )
                return report
            if proc.poll() is not None:
                # العملية ماتت — نقرأ آخر ما كتبته في السجل للنصيحة.
                tail = ""
                try:
                    tail = log_path.read_text(encoding="utf-8", errors="replace")[-300:]
                except OSError:
                    pass
                report["error_reason"] = "server_failed"
                report["message_ar"] = (
                    "توقّفت خدمة OpenCode أثناء الإقلاع."
                    + (f" التفاصيل: {tail.strip()}" if tail.strip() else "")
                )
                logger.error(
                    "opencode.serve.exited | argv=%r | exit_code=%s | port=%s | "
                    "log=%s | tail=%r",
                    argv,
                    proc.poll(),
                    port,
                    str(log_path),
                    tail.strip(),
                )
                return report
            time.sleep(0.4)

        report["error_reason"] = "server_timeout"
        report["pid"] = int(proc.pid or 0)
        report["message_ar"] = (
            "لم تجهز خدمة OpenCode خلال الوقت المتوقع. "
            "الاتصال المباشر عبر الملف التنفيذي ما زال متاحاً."
        )
        logger.error(
            "opencode.serve.timeout | argv=%r | pid=%s | port=%s | waited=%.1fs | "
            "probe=%s | log=%s",
            argv,
            int(proc.pid or 0),
            port,
            max(1.0, wait_seconds),
            target_url,
            str(log_path),
        )
        return report

    def ensure_connected(
        self,
        *,
        manual_path: Optional[str] = None,
        start_server: bool = True,
        wait_seconds: float = 20.0,
    ) -> Dict[str, Any]:
        """الاتصال الكامل بخطوة واحدة: تطبيع ← تحقق ← خدمة ← جاهزية.

        هذا هو المسار الذي يستدعيه زرّ «اتصال». يعيد دائماً قاموساً عربياً
        مفهوماً، ولا يرفع استثناءً في أي حالة.
        """

        report: Dict[str, Any] = {
            "connected": False,
            "message_ar": "",
            "error_reason": "",
            "binary_path": "",
            "endpoint": "",
            "transport": "",
            "version": "",
            "normalized_path": "",
            "server_started": False,
            "probe": {},
        }

        # 0) مسار يدوي: نتحقّق منه **قبل** أي شيء. اختاره المستخدم صراحةً، فإن
        #    كان معطوباً نفشل فوراً بسببه العربي ولا نُخادعه بنجاح عبر خدمة عاملة.
        #    هذا الفحص لا يُشغّل أي عملية فرعية، فهو رخيص ومستقل عن الترتيب.
        if manual_path:
            resolved_manual = _resolve_executable_path(manual_path)
            if not resolved_manual or not Path(resolved_manual).is_file():
                self._binary_path = None
                self._models_cache = None
                self._last_error_reason = "not_found"
                self._last_error_message_ar = (
                    f"الملف غير موجود: {resolved_manual or manual_path}. "
                    "تأكّد من المسار أو اترك الحقل فارغاً للاكتشاف التلقائي."
                )
                report["error_reason"] = "not_found"
                report["normalized_path"] = resolved_manual or ""
                report["message_ar"] = self._last_error_message_ar
                return report
            invalid_manual = _non_pe_reason(resolved_manual)
            if invalid_manual:
                self._binary_path = None
                self._models_cache = None
                self._last_error_reason = "binary_failed"
                self._last_error_message_ar = invalid_manual
                report["error_reason"] = "binary_failed"
                report["normalized_path"] = resolved_manual
                report["message_ar"] = invalid_manual
                return report
            discovered = resolved_manual
        else:
            discovered = self.discover()

        # 1) خدمة عاملة — نسلّم النجاح فوراً بلا أي عملية فرعية.
        #
        #    تشغيل ``opencode --version`` احتياطاً ليس بلا ثمن: node يُقلع
        #    ويحاول تنزيل ``models.dev``، وقد يتعلّق عشرات الثواني (ظهر ذلك
        #    في سجل الخدمة: TimeoutError متكرّر). عندها كان «اتصال» يُعلن
        #    ``binary_timeout`` بينما الخدمة سليمة تماماً — نتيجة تعتمد على
        #    الترتيب لا على الحالة. الفحص هنا يحسمها: خدمة حيّة ← متصل.
        live = self._server_url_or_detect()
        if live:
            health = self.health_check()
            if health.get("connected"):
                resolved_saved = _resolve_executable_path(
                    self._binary_path or ""
                ) or (self._binary_path or "")
                self._binary_path = resolved_saved or None
                self._clear_error()
                report.update(
                    connected=True,
                    binary_path=resolved_saved,
                    normalized_path=resolved_saved,
                    endpoint=live,
                    transport="server",
                    version=str(health.get("version") or ""),
                    server_started=False,
                    message_ar="تم الاتصال بخدمة OpenCode العاملة مسبقاً.",
                    probe={
                        "ok": True,
                        "resolved_path": resolved_saved,
                        "skipped": "server_alive",
                    },
                )
                return report

        # 2) اكتشاف + تطبيع المسار.
        if discovered == DEFAULT_SERVER_URL:
            # خدمة تعمل بلا ملف تنفيذي — اتصال مباشر.
            health = self.health_check()
            report.update(
                connected=bool(health.get("connected")),
                endpoint=DEFAULT_SERVER_URL,
                transport="server",
                version=str(health.get("version") or ""),
                message_ar="تم الاتصال بخدمة OpenCode العاملة مسبقاً.",
                probe={"ok": True, "resolved_path": ""},
            )
            return report

        if not discovered:
            report["error_reason"] = self._last_error_reason or "not_found"
            report["normalized_path"] = _resolve_executable_path(manual_path or "") or ""
            report["message_ar"] = self._last_error_message_ar or (
                "لم يُعثر على OpenCode على هذا الجهاز. "
                "ثبّته عبر npm ثم اضغط «اتصال»، أو اختر ملف opencode.cmd يدوياً."
            )
            return report

        report["binary_path"] = discovered
        report["normalized_path"] = discovered
        # نثبّت المسار في الحالة قبل الفحص، كما كان ``_accept_binary`` يفعل
        # سابقاً: ``start_server`` يقرأ ``self._binary_path``، فلو تركناه قديماً
        # لأقلعنا من ملف غير الذي اختاره المستخدم. الفحص أدناه يمسحه عند الفشل.
        self._binary_path = discovered
        self._models_cache = None

        # 2) التحقق من صلاحية الملف بتنفيذ ``--version``.
        probe = self.probe_binary(discovered)
        report["probe"] = probe
        if not probe.get("ok"):
            # لا نُبقي مساراً فاشلاً محفوراً في الذاكرة: وإلّا صار
            # ``/api/ai/status`` يعلن الاتصال بهذا الملف التالف لاحقاً.
            self._binary_path = None
            self._models_cache = None
            self._last_error_reason = str(probe.get("error_reason") or "binary_failed")
            self._last_error_message_ar = str(probe.get("message_ar") or "")
            report["error_reason"] = self._last_error_reason
            report["normalized_path"] = str(probe.get("resolved_path") or discovered)
            report["launcher"] = str(probe.get("launcher") or "")
            report["message_ar"] = self._last_error_message_ar or (
                "تعذّر التحقّق من ملف OpenCode."
            )
            return report
        report["version"] = str(probe.get("version") or "")

        # 3) تشغيل الخدمة المحلية إن كانت غير عاملة (أسرع بكثير في الإرسال).
        if start_server:
            started = self.start_server(wait_seconds=wait_seconds)
            report["server_started"] = bool(
                started.get("started") or started.get("already_running")
            )
            if not report["server_started"]:
                # الخدمة لم تُقلع — نكمل بالـ CLI بدل إفشال الاتصال.
                report["server_error_ar"] = started.get("message_ar") or ""

        # 4) جاهزية نهائية عبر الفحص الموحّد.
        health = self.health_check()
        report["connected"] = bool(health.get("connected"))
        report["endpoint"] = str(health.get("endpoint") or "")
        report["transport"] = str(health.get("transport") or "")
        report["version"] = str(health.get("version") or report["version"])
        if report["connected"]:
            report["message_ar"] = probe.get("message_ar") or "تم الاتصال بنجاح."
            report["error_reason"] = ""
        else:
            report["error_reason"] = str(health.get("error_reason") or "binary_failed")
            report["message_ar"] = report.get("server_error_ar") or (
                "تم العثور على الملف لكن تعذّر تأكيد الاتصال."
            )
        return report

    # -------------------------------------------------------------- الجاهزية
    def health_check(self) -> Dict[str, Any]:
        """حالة الجاهزية كقاموس — لا يرفع استثناءً أبداً."""

        result: Dict[str, Any] = {
            "connected": False,
            "provider": self.provider_id,
            "binary_path": self._binary_path or "",
            "endpoint": "",
            "version": "",
            "transport": "",
            "error_reason": "",
            "message_ar": "",
        }

        # 0) لا مسار بعد (إقلاع بارد أو أُبطل بعد فشل) — نكتشف قبل الفحص،
        #    وإلّا أعلن ``/api/ai/status`` عدم الاتصال بينما OpenCode مثبّت.
        if not self._binary_path or not Path(self._binary_path).is_file():
            try:
                self.discover()
            except Exception:  # noqa: BLE001 — الاكتشاف إثراء لا شرط
                logger.debug("opencode.health.discover_failed", exc_info=True)
            result["binary_path"] = self._binary_path or ""

        server = self._server_url_or_detect()
        if server:
            health = self._http_json(
                server.rstrip("/") + "/global/health", timeout=HEALTH_TIMEOUT_SECONDS
            )
            if isinstance(health, dict) and health.get("healthy"):
                result.update(
                    connected=True,
                    endpoint=server,
                    transport="server",
                    version=str(health.get("version", "")),
                )
                self._version = result["version"]
                return result

        if self._binary_path and Path(self._binary_path).is_file():
            try:
                proc = _run_cli(self._binary_path, ["--version"], timeout=25)
                if proc.returncode == 0:
                    version = _strip_ansi(proc.stdout).strip().splitlines()
                    self._version = version[0].strip() if version else ""
                    result.update(
                        connected=True,
                        transport="cli",
                        version=self._version,
                        endpoint=self._binary_path,
                    )
                    return result
                result["error_reason"] = "binary_failed"
                result["message_ar"] = "تعذّر تشغيل ملف OpenCode. تحقّق من صلاحية الملف."
                return result
            except subprocess.TimeoutExpired:
                result["error_reason"] = "binary_timeout"
                result["message_ar"] = "لم يستجب OpenCode خلال 25 ثانية."
                return result
            except (OSError, ValueError):
                result["error_reason"] = "binary_failed"
                result["message_ar"] = "تعذّر تشغيل ملف OpenCode. تحقّق من صلاحية الملف."
                return result

        result["error_reason"] = "not_found"
        result["message_ar"] = (
            "لم يُعثر على OpenCode على هذا الجهاز. "
            "ثبّته عبر npm ثم اضغط «اتصال»، أو اختر ملف opencode.cmd يدوياً."
        )
        result["binary_path"] = ""
        return result

    # ------------------------------------------------------------------ نماذج
    def list_models(self) -> List[ModelInfo]:
        """يقرأ النماذج من الخدمة إن أمكن، وإلا من الـ CLI.

        التصنيف (مجاني/مدفوع) يُحسب من ``cost`` الحقيقي الذي يصرّح به المزوّد،
        لذا تُلتقط النماذج الجديدة تلقائياً دون أي تعديل في الكود.

        إن لم يُعلن المزوّد أي نموذج (الخدمة متوقّفة والأداة غير مثبّتة، أو
        لم يسجّل المستخدم أي مزوّد داخلها) نعرض **الكتالوج الاحتياطي**:
        نماذج مفتوحة الأوزان تعمل محلياً (Ollama/LM Studio) بكلفة صفر. هذا
        احتياطي صريح لا يجعل نموذجاً مدفوعاً مجانياً، ويتراجع تلقائياً حين
        تُعلن الخدمة قائمتها الحقيقية.
        """

        if self._models_cache is not None:
            return self._models_cache

        models = self._models_from_server()
        if models is None:
            models = self._models_from_cli()
        if not models:
            models = preset_models(self.provider_id, is_local=True)
        self._models_cache = models or []
        return self._models_cache

    def invalidate_models(self) -> None:
        """يُستدعى عند تغيير المسار أو قطع الاتصال."""

        self._models_cache = None

    def _models_from_server(self) -> Optional[List[ModelInfo]]:
        server = self._server_url_or_detect()
        if not server:
            return None
        payload = self._http_json(
            server.rstrip("/") + "/provider", timeout=30
        )
        if not isinstance(payload, dict):
            return None

        providers = payload.get("all")
        connected = payload.get("connected") or []
        entries: List[tuple[str, Dict[str, Any]]] = []
        if isinstance(providers, dict):
            for pid, pdata in providers.items():
                entries.append((str(pid), pdata if isinstance(pdata, dict) else {}))
        elif isinstance(providers, list):
            for pdata in providers:
                if isinstance(pdata, dict):
                    entries.append((str(pdata.get("id", "")), pdata))

        if not entries:
            return None

        # نفضّل المزوّدين المتصلين فعلاً (لديهم اعتماد)، ثم المجانيين.
        def rank(item: tuple[str, Dict[str, Any]]) -> tuple[int, int, str]:
            pid, pdata = item
            is_connected = 0 if pid in connected else 1
            free_count = sum(
                1
                for m in (pdata.get("models") or {}).values()
                if isinstance(m, dict) and self._model_is_free(m)
            ) if isinstance(pdata.get("models"), dict) else 0
            return (is_connected, -free_count, pid)

        out: List[ModelInfo] = []
        for pid, pdata in sorted(entries, key=rank):
            raw_models = pdata.get("models") or {}
            if isinstance(raw_models, dict):
                iterable = raw_models.values()
            elif isinstance(raw_models, list):
                iterable = raw_models
            else:
                continue
            for m in iterable:
                if not isinstance(m, dict):
                    continue
                info = self._to_model_info(m, pid)
                if info is not None:
                    out.append(info)

        return out or None

    def _models_from_cli(self) -> List[ModelInfo]:
        """احتياطي: ``opencode models --verbose`` يعطي التكلفة والقدرات.

        مخرجاته: سطر ``provider/model`` ثم كائن JSON متعدد الأسطر لكل نموذج.
        """

        if not self._binary_path or not Path(self._binary_path).is_file():
            return []
        try:
            proc = _run_cli(
                self._binary_path, ["models", "--verbose"], timeout=90
            )
        except (subprocess.TimeoutExpired, OSError, ValueError):
            return []
        if proc.returncode != 0:
            return []

        text = _strip_ansi(proc.stdout)
        out: List[ModelInfo] = []
        # نستخرج كل كائن JSON متوازن من المخرجات.
        depth = 0
        start = -1
        for idx, ch in enumerate(text):
            if ch == "{":
                if depth == 0:
                    start = idx
                depth += 1
            elif ch == "}":
                if depth > 0:
                    depth -= 1
                    if depth == 0 and start >= 0:
                        chunk = text[start : idx + 1]
                        try:
                            obj = json.loads(chunk)
                        except ValueError:
                            continue
                        if isinstance(obj, dict) and obj.get("id"):
                            info = self._to_model_info(
                                obj, str(obj.get("providerID", "opencode"))
                            )
                            if info is not None:
                                out.append(info)
                        start = -1
        return out

    @staticmethod
    def _model_is_free(model: Dict[str, Any]) -> bool:
        """مجاني = تكلفة الإدخال والإخراج صفر (تصريح المزوّد)."""

        cost = model.get("cost") or {}
        if not isinstance(cost, dict):
            return False
        try:
            return float(cost.get("input", 0) or 0) == 0.0 and float(
                cost.get("output", 0) or 0
            ) == 0.0
        except (TypeError, ValueError):
            return False

    def _to_model_info(self, m: Dict[str, Any], provider_id: str) -> Optional[ModelInfo]:
        mid = str(m.get("id") or "").strip()
        if not mid:
            return None
        cost = m.get("cost") if isinstance(m.get("cost"), dict) else {}
        caps = m.get("capabilities") if isinstance(m.get("capabilities"), dict) else {}
        limits = m.get("limit") if isinstance(m.get("limit"), dict) else {}
        inp = caps.get("input") if isinstance(caps.get("input"), dict) else {}

        def _num(value: Any) -> float:
            try:
                return float(value or 0)
            except (TypeError, ValueError):
                return 0.0

        def _int(value: Any) -> int:
            try:
                return int(value or 0)
            except (TypeError, ValueError):
                return 0

        pid = str(m.get("providerID") or provider_id)
        return ModelInfo(
            model_id=mid,
            display_name=str(m.get("name") or mid),
            provider_id=pid,
            is_free=self._model_is_free(m),
            #: النموذج يعمل على هذا الجهاز عبر الوكيل المحلي: بلا إنترنت ولا
            #: مفتاح ولا كلفة. التصنيف خاصية معلنة لا قائمة أسماء.
            is_local=True,
            cost_input=_num(cost.get("input")),
            cost_output=_num(cost.get("output")),
            context_window=_int(limits.get("context")),
            max_output=_int(limits.get("output")),
            supports_reasoning=bool(caps.get("reasoning")),
            supports_toolcall=bool(caps.get("toolcall")),
            supports_vision=bool(inp.get("image")),
            qualified_id=f"{pid}/{mid}",
            status=str(m.get("status") or "active"),
        )

    # ------------------------------------------------------------------ إكمال
    def complete(self, request: PromptRequest) -> CompletionResult:
        """ينفّذ الإكمال عبر الخدمة إن أمكن، وإلا عبر الـ CLI."""

        model = request.model_id or ""
        provider_hint, _, model_name = model.rpartition("/")
        if not provider_hint:
            provider_hint, model_name = self.provider_id, model

        server = self._server_url_or_detect()
        if server:
            try:
                return self._complete_via_server(server, request, provider_hint, model_name)
            except AIProviderError:
                raise
            except Exception:  # noqa: BLE001 — نسقط إلى الـ CLI عند أي عطل
                pass
        return self._complete_via_cli(request, model_name or model)

    def _build_prompt(self, request: PromptRequest) -> str:
        """يدمج رسائل النظام والمستخدم في نص واحد للـ CLI."""

        chunks: List[str] = []
        if request.system_prompt:
            chunks.append(request.system_prompt.strip())
        for msg in request.messages:
            label = "المستخدم" if msg.role == "user" else "المساعد"
            chunks.append(f"{label}: {msg.content.strip()}")
        if request.json_mode:
            chunks.append(
                "أخرج JSON صالحاً فقط بلا أي نص إضافي وبلا تنسيق Markdown."
            )
        return "\n\n".join(chunks)

    def _complete_via_server(
        self, server: str, request: PromptRequest, provider_hint: str, model_name: str
    ) -> CompletionResult:
        base = server.rstrip("/")
        # جلسة مؤقتة لكل طلب: تعزل السياق ولا تُسرّب سجلاً بين المستخدمين.
        session = self._http_json(
            base + "/session", method="POST", payload={"title": "YAseen ERP"}, timeout=30
        )
        if not isinstance(session, dict) or not session.get("id"):
            raise AIConnectionError("تعذّر إنشاء جلسة في خدمة OpenCode.")

        sid = str(session["id"])
        model_ref = {"providerID": provider_hint, "modelID": model_name}
        prompt = self._build_prompt(request)
        t0 = time.time()
        payload = {"model": model_ref, "parts": [{"type": "text", "text": prompt}]}
        resp = self._http_json(
            f"{base}/session/{sid}/message",
            method="POST",
            payload=payload,
            timeout=HTTP_TIMEOUT_SECONDS,
        )
        latency = int((time.time() - t0) * 1000)
        if not isinstance(resp, dict):
            raise AIConnectionError("لم تُرجع خدمة OpenCode استجابة صالحة.")

        texts: List[str] = []
        for part in resp.get("parts") or []:
            if isinstance(part, dict) and part.get("type") == "text":
                texts.append(str(part.get("text", "")))
        text = "\n".join(t for t in texts if t).strip()
        if not text:
            raise AIProviderError("أعاد النموذج استجابة فارغة.", reason="empty_response")

        info = resp.get("info") if isinstance(resp.get("info"), dict) else {}
        tokens = info.get("tokens") if isinstance(info.get("tokens"), dict) else {}
        return CompletionResult(
            text=text,
            model_id=model_name,
            provider_id=provider_hint,
            prompt_tokens=int(tokens.get("input", 0) or 0),
            completion_tokens=int(tokens.get("output", 0) or 0),
            cost=float(info.get("cost", 0) or 0),
            latency_ms=latency,
        )

    def _complete_via_cli(self, request: PromptRequest, model_name: str) -> CompletionResult:
        resolved = _resolve_executable_path(self._binary_path)
        if not resolved or not Path(resolved).is_file():
            raise AIConnectionError(
                "OpenCode غير متصل. اضغط «اتصال» أو حدّد مسار opencode.cmd يدوياً."
            )
        self._binary_path = resolved
        if not model_name:
            raise AIModelError("لم يُحدَّد نموذج للتنفيذ.")

        t0 = time.time()
        try:
            proc = _run_cli(
                resolved,
                [
                    "run",
                    "--model",
                    model_name if "/" in model_name else f"{self.provider_id}/{model_name}",
                    self._build_prompt(request),
                ],
                timeout=CLI_TIMEOUT_SECONDS,
            )
        except subprocess.TimeoutExpired as exc:
            raise AIConnectionError(
                f"انتهت مهلة النموذج بعد {CLI_TIMEOUT_SECONDS} ثانية.", reason="timeout"
            ) from exc
        except (OSError, ValueError) as exc:
            winerror = getattr(exc, "winerror", None)
            if winerror == 193:
                raise AIConnectionError(
                    "الملف المختار ليس تنفيذياً صالحاً على Windows. "
                    "اختر opencode.cmd أو opencode.exe.",
                    reason="binary_failed",
                ) from exc
            raise AIConnectionError(f"تعذّر تشغيل OpenCode: {exc}") from exc

        if proc.returncode != 0:
            detail = _strip_ansi(proc.stderr or "").strip()[:400]
            raise AIProviderError(
                f"فشل تنفيذ OpenCode: {detail or 'خطأ غير معروف'}",
                reason="cli_failed",
            )

        # مخرجات الـ CLI تبدأ بترويسة توضيحية مثل «> build · beam-free».
        lines = [
            ln
            for ln in _strip_ansi(proc.stdout or "").splitlines()
            if ln.strip() and not ln.lstrip().startswith(">")
        ]
        text = "\n".join(lines).strip()
        if not text:
            raise AIProviderError("أعاد النموذج استجابة فارغة.", reason="empty_response")
        return CompletionResult(
            text=text,
            model_id=model_name,
            provider_id=self.provider_id,
            latency_ms=int((time.time() - t0) * 1000),
        )
