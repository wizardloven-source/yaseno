"""
YAseen ERP Launcher — مشغّل التطبيق الصامت.

المسؤوليات:
  1) تشغيل خادم FastAPI في الخلفية دون أي نافذة أوامر.
  2) انتظار جاهزية الخادم عبر /api/health (مع مهلة واضحة).
  3) فتح واجهة YAseen ERP النهائية.
  4) عند إغلاق الواجهة: إيقاف الخادم الذي أطلقه هذا المشغّل فقط.
  5) تجهيز PostgreSQL ذاتياً قبل الخادم: تثبيته إن غاب، تشغيل خدمته إن
     توقّفت، وترك قاعدة البيانات للخادم يُنشئها (المشغّل بلا سائق DB).

قاعدة عدم الإفساد: لا يُعدَّل ملف .env العامل إطلاقاً. الكتابة إليه لا
تحدث إلا بعد تثبيت PostgreSQL جديد فعلي، أو عند غيابه بالكامل.

ضمانات عدم بقاء عمليات معلّقة (No orphan processes):
  - الخادم يُسجَّل داخل Job Object بنمط KILL_ON_JOB_CLOSE، فإذا أُغلق المشغّل
    بأي طريقة (إغلاق طبيعي أو إنهاء بالقوة) يقتل نظام Windows الخادم تلقائياً.
  - بعد إغلاق الواجهة يُنفّذ إيقاف صريح لشجرة عمليات الخادم (taskkill /T).
"""

import ctypes
import hashlib
import json
import os
import queue
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import unquote, urlsplit

# منع ظهور أي نافذة أوامر للعمليات الفرعية (Windows)
NO_WINDOW = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0

HEALTH_URL = "http://127.0.0.1:8000/api/health"
# فحص الجاهزية الحقيقي: /api/health يرد 200 قبل أن تجهز قاعدة البيانات
# (لا يعتمد عليها)، فالاعتماد عليه وحده يفتح الواجهة على نظام غير جاهز
# فتظهر رسالة «تجاوز المهلة». هذا المسار يحمل علم db_ready صراحةً.
SETUP_STATUS_URL = "http://127.0.0.1:8000/api/setup/status"
HOST_PORT = 8000
# مهلة انتظار جاهزية الخادم **وقاعدة بياناته**.
#
# كانت ٩٠ ثانية بينما الواجهة تنتظر ١٢٠ ثانية، فكان المشغّل يستسلم ويقتل
# الخادم قبل أن تنتهي مهلة الواجهة أصلاً — أي أن المستخدم يرى رسالة فشل
# من الواجهة لأن المشغّل قطع التجهيز تحت قدميها. المهلة هنا يجب أن تكون
# أطول من مهلة الواجهة، مع فارق كافٍ لتنفيذ مسار الفشل والإبلاغ عنه.
TIMEOUT_SECONDS = 150
POLL_SECONDS = 0.5
APP_WAIT_TIMEOUT_SECONDS = 120
# سقف مراقبة الواجهة حين يتعذّر انتظار مقبض العملية مباشرةً (احتياط فقط).
# ١٢ ساعة: أطول من أي يوم عمل، فلا يُغلق الخادم تحت المستخدم أثناء عمله.
APP_FALLBACK_WATCH_SECONDS = 12 * 60 * 60

# اسم كائن التزامن الذي يمنع تشغيل نسختين من البرنامج.
# نسختان تعني خادمين يتنازعان المنفذ 8000، فتفشل الثانية بلا سبب مفهوم
# ويظهر للمستخدم خطأ «برنامج آخر يستخدم الاتصال الداخلي» وهو نفسه.
#
# نطاق الجلسة (Local) لا العالمي (Global): إنشاء كائن باسم "Global\" يتطلّب
# امتياز SeCreateGlobalPrivilege وهو غير متاح للمستخدم العادي، فيفشل
# الإنشاء ويصبح الحاجز بلا أثر. المطلوب هو منع تكرار النسخة داخل جلسة
# المستخدم نفسها، وهو ما يوفّره النطاق المحلّي بلا أي صلاحيات خاصة.
SINGLE_INSTANCE_MUTEX = "Local\\YAseenERP.SingleInstance.v1"

# مسار الواجهة داخل مجلد الإصدار.
RELATIVE_APP_EXE = Path(r"frontend\build\windows\x64\runner\Release\ya_seen_erp_flutter.exe")
APP_EXE_NAME = "ya_seen_erp_flutter.exe"

# --- PostgreSQL: مصدر التثبيت وثوابت التجهيز ---------------------------------
PG_WINGET_ID = "PostgreSQL.PostgreSQL.15"
PG_INSTALLER_URL = (
    "https://get.enterprisedb.com/postgresql/postgresql-15.20-4-windows-x64.exe"
)
PG_INSTALLER_SHA256 = (
    "5fd5148d68b9def4c7dbf3b26da326a20cbec3fdbd25aba7ebfe4c26ded258f4"
)
PG_INSTALL_TIMEOUT_SECONDS = 30 * 60
# أقصى مدة صمت مسموحة أثناء التنزيل: إن لم تصل أي بايتات خلالها نعتبر
# الاتصال معلّقاً ونفشل برسالة عربية واضحة بدل تعليق المستخدم أمام شريط
# لا يتحرك. القيمة نفسها تُمرَّر كمهلة للمقبس، فتُغطّي الحالتين: صمتاً
# تامّاً (يقطعه المقبس) وتسليماً متقطّعاً بطيئاً جداً (يقطعه فحص الحلقة).
PG_DOWNLOAD_STALL_SECONDS = 120
# حجم القطعة عند التنزيل. 256 ك.ب توازن جيّد: كبيرة بما يكفي لعدم إثقال
# الحلقة، وصغيرة بما يكفي ليبدو العدّاد حيّاً ويتجاوب الإلغاء سريعاً.
PG_DOWNLOAD_CHUNK_BYTES = 256 * 1024
# كل كم ثانية تُكتب «نبضة حياة» عن المثبّت. مثبّتات EDB وwinget قد تصمت
# دقائق بلا أي خرج أثناء فكّ الحزمة أو تثبيت MSI؛ بلا نبضة يبدو المشغّل
# ميتاً في السجل، ومعها يُعرف أن العملية حيّة وأن المرحلة لم تتغيّر.
PG_INSTALL_HEARTBEAT_SECONDS = 15
# مكوّن VC++ مساعد لا أساسي: مهلة 5 دقائق تكفي وزيادتها تُطيل تعليقاً لا فائدة منه.
VC_REDIST_TIMEOUT_SECONDS = 5 * 60
PG_SERVICE_WAIT_SECONDS = 40
PG_DEFAULT_PORT = 5432
PG_DEFAULT_USER = "postgres"
PG_DEFAULT_DB = "erpya"

# نتائج install_postgres: ثلاث حالات مختلفة تُعرض بثلاث رسائل مختلفة،
# لأن «ألغى المستخدم» ليس «فشل التثبيت».
PG_RESULT_OK = "ok"
PG_RESULT_CANCELLED = "cancelled"
PG_RESULT_FAILED = "failed"

# --- معرّفات المرحلة الصريحة -------------------------------------------------
# سابقاً كان التعليق يحدث بلا أي ذكر للمرحلة: المستخدم يرى عدّاداً زمنياً
# يدور إلى الأبد ولا يعرف أين توقّف التجهيز (تنزيل؟ تحقّق؟ تثبيت؟). الآن
# كل مرحلة لها معرّف ثابت يُبلَّغ عنه للواجهة ويُكتب في pg_install.log
# وlauncher.log، فتُشخَّص أي حالة تعليق بدقة من أول سطر.
PG_PHASE_DOWNLOAD = "download"
PG_PHASE_SHA256 = "sha256"
PG_PHASE_INSTALL = "install"
PG_PHASE_WINGET_DOWNLOAD = "winget_download"
PG_PHASE_WINGET_INSTALL = "winget_install"
PG_PHASE_SERVICE = "service"
PG_PHASE_CONFIG = "config"
PG_PHASE_VC_REDIST = "vc_redist"

# أسماء المراحل كما تُعرض للمستخدم (عربية) وكما تُكتب في السجل (ثابتة).
PG_PHASE_LABELS = {
    PG_PHASE_DOWNLOAD: "تنزيل مثبّت PostgreSQL من EDB",
    PG_PHASE_SHA256: "التحقّق من سلامة الملف (SHA-256)",
    PG_PHASE_INSTALL: "تثبيت PostgreSQL بصمت (مثبّت EDB)",
    PG_PHASE_WINGET_DOWNLOAD: "تنزيل الحزمة عبر winget",
    PG_PHASE_WINGET_INSTALL: "تثبيت الحزمة عبر winget",
    PG_PHASE_SERVICE: "انتظار جاهزية خدمة PostgreSQL",
    PG_PHASE_CONFIG: "توليد كلمة السر وتهيئة .env",
    PG_PHASE_VC_REDIST: "تثبيت مكوّن تشغيل Microsoft VC++",
}

# أدوات التثبيت التي يُبلَّغ عنها عند الفشل (مصدر المشكلة الحقيقي).
PG_TOOL_EDB = "EDB"
PG_TOOL_WINGET = "winget"


def pg_phase_label(phase_id: str) -> str:
    """التسمية العربية لمعرّف مرحلة (أو المعرّف نفسه إن كان مجهولاً)."""
    return PG_PHASE_LABELS.get(phase_id or "", phase_id or "غير محدَّدة")

_TRACE_FILE = None
_JOB_HANDLE = None
_RUNTIME_DIR_CACHE = None


# =============================================================================
# تسجيل التشخيص
# =============================================================================

def trace(msg: str) -> None:
    """كتابة سطر تشخيصي في launcher.log بجوار المشغّل (لا يعطّل التشغيل أبداً)."""
    global _TRACE_FILE
    try:
        if _TRACE_FILE is None:
            _TRACE_FILE = runtime_dir() / "launcher.log"
        with _TRACE_FILE.open("a", encoding="utf-8") as f:
            f.write("[%s] %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg))
    except Exception:
        pass


# =============================================================================
# تتبّع مرحلة تجهيز PostgreSQL (للتشخيص الدقيق عند التعليق)
# =============================================================================

# الحالة الحيّة للمرحلة الجارية. تُحدَّث عند كل انتقال مرحلة، فتُتيح لرسالة
# الفشل أن تقول بالضبط *أين* توقّف التجهيز و*أي أداة* كانت تعمل، بدل
# الرسالة العامة القديمة «فشل تنزيل أو تثبيت PostgreSQL» التي لا تُشخّص شيئاً.
_PG_STATE = {"phase": "", "tool": "", "started": 0.0, "rc": None, "timed_out": False}


def pg_set_phase(phase_id: str, tool: str = "", channel=None) -> None:
    """
    الانتقال إلى مرحلة جديدة: تُحفظ في الحالة الحيّة، وتُكتب في launcher.log،
    وتُبلَّغ للواجهة بصيغة «[المرحلة] التسمية».

    البادئة `[phase:<id>]` مقصودة: واجهة التقدّم تستخرجها لتُظهر للمستخدم
    المرحلة الدقيقة، والسجل يحتفظ بالمعرّف الثابت للبحث الآلي لاحقاً.
    """
    _PG_STATE["phase"] = phase_id or ""
    _PG_STATE["tool"] = tool or ""
    _PG_STATE["started"] = time.time()
    # رمز الخروج يخصّ الأداة السابقة، فلا يجوز أن يُنسَب للمرحلة الجديدة.
    _PG_STATE["rc"] = None
    _PG_STATE["timed_out"] = False
    label = pg_phase_label(phase_id)
    trace("PG phase -> %s (%s)%s" % (phase_id, label, " via " + tool if tool else ""))
    _pg_log_line("PHASE %s | %s%s" % (phase_id, label, " | via " + tool if tool else ""))
    if channel is not None:
        channel.stage("[%s] %s" % (phase_id, label))


def pg_note_result(rc, timed_out: bool = False) -> None:
    """تسجيل نتيجة الأداة الأخيرة (رمز الخروج/المهلة) لتُذكر في رسالة الفشل."""
    _PG_STATE["rc"] = rc
    _PG_STATE["timed_out"] = bool(timed_out)


def pg_phase() -> dict:
    """نسخة من الحالة الحيّة للمرحلة (بلا تسريب المرجع الداخلي)."""
    return dict(_PG_STATE)


def pg_elapsed() -> float:
    """كم مضى على بدء المرحلة الجارية بالثواني."""
    started = _PG_STATE.get("started") or 0.0
    return max(0.0, time.time() - started) if started else 0.0


def pg_failure_message(tool: str, phase_id: str, rc=None, timed_out=False,
                       note: str = "") -> str:
    """
    رسالة فشل عربية دقيقة: المرحلة + الأداة + رمز الخروج أو المهلة + مسار السجل.

    هذه هي الرسالة التي تُعرض في نافذة التقدّم وفي سبب خروج المشغّل. تذكر
    المرحلة والتسمية معاً، لأن المستخدم لا يعرف «winget_download» وحدها.
    """
    label = pg_phase_label(phase_id)
    lines = ["تعذّر تجهيز PostgreSQL.", ""]
    lines.append("المرحلة: %s" % label)
    if phase_id:
        lines.append("المعرّف: %s" % phase_id)
    if tool:
        lines.append("الأداة: %s" % tool)
    if timed_out:
        lines.append(
            "النتيجة: انتهت المهلة (%d دقيقة) دون إتمام المرحلة."
            % max(1, PG_INSTALL_TIMEOUT_SECONDS // 60)
        )
    elif rc is not None:
        lines.append("النتيجة: فشلت الأداة برمز الخروج %s." % rc)
    if note:
        lines.append("")
        lines.append(note)
    lines.append("")
    lines.append("السجل التفصيلي: %s" % pg_install_log_path())
    lines.append("سجل المشغّل:  %s" % _launcher_log_path())
    return "\n".join(lines)


def pg_install_log_path() -> Path:
    """مسار pg_install.log (بجوار المشغّل)."""
    try:
        return base_dir() / "pg_install.log"
    except Exception:
        return Path("pg_install.log")


def _launcher_log_path() -> Path:
    """مسار launcher.log (داخل مجلد وقت التشغيل)."""
    try:
        return runtime_dir() / "launcher.log"
    except Exception:
        return Path("launcher.log")


def _pg_log_line(text: str) -> None:
    """
    كتابة سطر مرحلة في pg_install.log فوراً (بلا انتظار نهاية العملية).

    الأصل: كان pg_install.log يُكتب مرة واحدة بعد خروج المثبّت فقط. عند
    التعليق لا يخرج المثبّت أبداً، فيبقى السجل فارغاً ولا يوجد أي أثر
    للمرحلة التي عُلِق عندها. الكتابة الفورية تحلّ ذلك: آخر سطر في السجل
    هو المرحلة التي توقّف عندها التجهيز.
    """
    try:
        path = pg_install_log_path()
        with path.open("a", encoding="utf-8", errors="replace") as fh:
            fh.write(
                "[%s] %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), text)
            )
    except Exception:
        pass


def base_dir() -> Path:
    """مجلد المشغّل (عند التجميد) أو مجلد المشروع (عند التطوير)."""
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent


def _dir_writable(path: Path) -> bool:
    """
    هل يمكن إنشاء ملفات في هذا المجلد فعلاً؟

    الاختبار الحقيقي الوحيد هو الكتابة: فحوص os.access على ويندوز لا ترى
    ACLs بشكل موثوق، وتُعطي True في Program Files فيُفشل التطبيق لاحقاً
    عند أول كتابة .env — وهو أسوأ من الفحص الآن.
    """
    probe = None
    try:
        path.mkdir(parents=True, exist_ok=True)
        probe = path / (".yaseen_probe_%d" % os.getpid())
        probe.write_bytes(b"x")
        return True
    except Exception:
        return False
    finally:
        if probe is not None:
            try:
                probe.unlink()
            except Exception:
                pass


def runtime_dir() -> Path:
    """
    مجلد قابل للكتابة لملفات التشغيل (.env، السجلات، وبيانات العميل).

    لماذا هذا موجود: مثبّت النسخة الكاملة يثبّت في Program Files، وهو
    للقراءة فقط للمستخدم العادي. كتابة .env أو data\\ هناك تفشل بـ
    PermissionError فيظهر فشل إقلاع غامض. الحل المعياري على ويندوز هو
    توجيه الحالة القابلة للتغيير إلى ProgramData.

      • تثبيت محمول / تطوير / تثبيت لكل مستخدم → مجلد البرنامج نفسه
        (سلوك سابق، لا تغيير لمن لديه بيئة تعمل).
      • تثبيت في Program Files → %ProgramData%\\YAseenERP

    يمكن فرض المسار بـ YASEEN_RUNTIME_DIR (يفيد الاختبار والدعم).
    """
    global _RUNTIME_DIR_CACHE
    if _RUNTIME_DIR_CACHE is not None:
        return _RUNTIME_DIR_CACHE

    override = (os.getenv("YASEEN_RUNTIME_DIR") or "").strip()
    if override:
        p = Path(override).expanduser()
        if _dir_writable(p):
            _RUNTIME_DIR_CACHE = p
            return p

    base = base_dir()
    if _dir_writable(base):
        _RUNTIME_DIR_CACHE = base
        return base

    program_data = (os.getenv("PROGRAMDATA") or r"C:\ProgramData").strip()
    shared = Path(program_data) / "YAseenERP"
    if _dir_writable(shared):
        _RUNTIME_DIR_CACHE = shared
        return shared

    # الملاذ الأخير: مجلد المستخدم — يعمل دائماً دون صلاحيات.
    local = (os.getenv("LOCALAPPDATA") or os.path.expanduser("~")).strip()
    fallback = Path(local) / "YAseenERP"
    try:
        fallback.mkdir(parents=True, exist_ok=True)
    except Exception:
        pass
    _RUNTIME_DIR_CACHE = fallback
    return fallback


def _data_dir_override(base: Path) -> str:
    """
    قيمة YASEEN_DATA_DIR التي نمرّرها للخادم.

    إن كان مجلد البرنامج قابلاً للكتابة (تثبيت محمول) نُرجع "" فيبقى
    السلوك الافتراضي root\\data بلا تغيير. وإلا نوجّه البيانات إلى
    ProgramData كي لا تختلط بملفات البرنامج المحمية.
    """
    if _dir_writable(base):
        return ""
    return str(runtime_dir() / "data")


def show_error(message: str) -> None:
    """عرض رسالة خطأ عربية في صندوق رسائل Windows (بلا نافذة أوامر)."""
    try:
        ctypes.windll.user32.MessageBoxW(None, message, "YAseen ERP", 0x10)
    except Exception:
        try:
            print(message)
        except Exception:
            pass


# =============================================================================
# Job Object — يمنع بقاء الخادم بعد إغلاق المشغّل
# =============================================================================

def _create_kill_on_close_job():
    """ينشئ Job Object يقتل كل أعضائه عند إغلاق مقبضه."""
    if os.name != "nt":
        return None

    class JOBOBJECT_BASIC_LIMIT_INFORMATION(ctypes.Structure):
        _fields_ = [
            ("PerProcessUserTimeLimit", ctypes.c_int64),
            ("PerJobUserTimeLimit", ctypes.c_int64),
            ("LimitFlags", ctypes.c_uint32),
            ("MinimumWorkingSetSize", ctypes.c_size_t),
            ("MaximumWorkingSetSize", ctypes.c_size_t),
            ("ActiveProcessLimit", ctypes.c_uint32),
            ("Affinity", ctypes.POINTER(ctypes.c_ulong)),
            ("PriorityClass", ctypes.c_uint32),
            ("SchedulingClass", ctypes.c_uint32),
        ]

    class IO_COUNTERS(ctypes.Structure):
        _fields_ = [
            ("ReadOperationCount", ctypes.c_uint64),
            ("WriteOperationCount", ctypes.c_uint64),
            ("OtherOperationCount", ctypes.c_uint64),
            ("ReadTransferCount", ctypes.c_uint64),
            ("WriteTransferCount", ctypes.c_uint64),
            ("OtherTransferCount", ctypes.c_uint64),
        ]

    class JOBOBJECT_EXTENDED_LIMIT_INFORMATION(ctypes.Structure):
        _fields_ = [
            ("BasicLimitInformation", JOBOBJECT_BASIC_LIMIT_INFORMATION),
            ("IoInfo", IO_COUNTERS),
            ("ProcessMemoryLimit", ctypes.c_size_t),
            ("JobMemoryLimit", ctypes.c_size_t),
            ("PeakProcessMemoryUsed", ctypes.c_size_t),
            ("PeakJobMemoryUsed", ctypes.c_size_t),
        ]

    try:
        kernel32 = ctypes.windll.kernel32
        job = kernel32.CreateJobObjectW(None, None)
        if not job:
            trace("CreateJobObject failed")
            return None
        info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        info.BasicLimitInformation.LimitFlags = 0x2000  # KILL_ON_JOB_CLOSE
        ok = kernel32.SetInformationJobObject(
            job, 9, ctypes.byref(info), ctypes.sizeof(info)
        )
        if not ok:
            trace("SetInformationJobObject failed")
            return None
        return job
    except Exception as e:
        trace("job object error: %s" % e)
        return None


def _assign_to_job(job, pid: int) -> None:
    """يضمّ العملية إلى الـ Job Object (أفضل جهد، لا يفشل التشغيل)."""
    if not job or not pid:
        return
    try:
        kernel32 = ctypes.windll.kernel32
        PROCESS_SET_QUOTA = 0x0100
        PROCESS_TERMINATE = 0x0001
        handle = kernel32.OpenProcess(
            PROCESS_SET_QUOTA | PROCESS_TERMINATE, False, pid
        )
        if not handle:
            trace("OpenProcess for job failed pid=%s" % pid)
            return
        try:
            if kernel32.AssignProcessToJobObject(job, handle):
                trace("server assigned to job object pid=%s" % pid)
            else:
                trace("AssignProcessToJobObject failed pid=%s" % pid)
        finally:
            kernel32.CloseHandle(handle)
    except Exception as e:
        trace("assign job error: %s" % e)


# =============================================================================
# فحوص الخادم
# =============================================================================

def is_healthy(timeout: float = 2.0) -> bool:
    """هل خادم YAseen ERP يستجيب؟"""
    try:
        with urllib.request.urlopen(HEALTH_URL, timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


def port_in_use(port: int = HOST_PORT) -> bool:
    """هل المنفذ محجوز أصلاً (حتى لو لم يكن خادمنا)؟"""
    import socket

    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.4)
        return s.connect_ex(("127.0.0.1", port)) == 0


def setup_state(timeout: float = 2.0) -> dict:
    """
    يقرأ حالة التهيئة الحقيقية من الخادم.

    يُرجع dict فيه:
        reachable: هل أجاب المسار أصلاً؟
        db_ready:  هل قاعدة البيانات جاهزة؟ (علم صريح من الخادم)
        status:    رمز HTTP (للتفريق بين 429 وغيره)
        error:     وصف قصير عند الفشل

    الفرق عن is_healthy جوهري: الخادم يرد 200 على /api/health بينما
    تهيئة قاعدة البيانات ما زالت جارية، فيظنّ المشغّل أن كل شيء جاهز.
    """
    import json

    out = {"reachable": False, "db_ready": False, "status": 0, "error": ""}
    try:
        req = urllib.request.Request(
            SETUP_STATUS_URL,
            headers={"Accept": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            out["status"] = resp.status
            raw = resp.read()
        out["reachable"] = True
        try:
            payload = json.loads(raw.decode("utf-8", "replace"))
        except Exception as e:
            out["error"] = "bad json: %s" % e
            return out
        data = payload.get("data")
        if isinstance(data, dict):
            out["db_ready"] = bool(data.get("db_ready"))
            out["reason"] = str(data.get("reason") or "")
        return out
    except urllib.error.HTTPError as e:
        out["status"] = getattr(e, "code", 0)
        out["error"] = "http %s" % out["status"]
        return out
    except Exception as e:
        out["error"] = "%s: %s" % (type(e).__name__, e)
        return out


def acquire_single_instance():
    """
    يمنع تشغيل نسختين متزامنتين. يُرجع مقبض الـ mutex (يجب إبقاؤه حياً)،
    أو None إن كانت نسخة أخرى تعمل.

    لماذا: نسختان = خادمان يتنازعان المنفذ 8000 وواجهتان تتصلان بخادم
    واحد، إضافة إلى مستخدم يرى رسائل خطأ متضاربة. الـ mutex العالمي يجعل
    التشغيل الثاني ينسحب بهدوء ويُعلم المستخدم.
    """
    if os.name != "nt":
        return True
    try:
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateMutexW.restype = wintypes.HANDLE
        kernel32.CreateMutexW.argtypes = [wintypes.LPVOID, wintypes.BOOL, wintypes.LPCWSTR]

        ERROR_ALREADY_EXISTS = 183
        handle = kernel32.CreateMutexW(None, True, SINGLE_INSTANCE_MUTEX)
        err = ctypes.get_last_error()
        if not handle:
            trace("single-instance mutex failed err=%s" % err)
            return True  # لا نمنع الإقلاع بسبب عجز في الحماية
        if err == ERROR_ALREADY_EXISTS:
            trace("single instance already running; exiting quietly")
            kernel32.CloseHandle(handle)
            return None
        return handle
    except Exception as e:
        trace("single-instance guard error: %s" % e)
        return True


# =============================================================================
# اختيار مفسّر بايثون
# =============================================================================

def _py_launcher_interpreters() -> list[Path]:
    """
    يسأل مشغّل بايثون الرسمي (py.exe) عن كل المفسّرات المسجّلة لديه.

    `py -0p` يطبع سطراً لكل نسخة، مثال:
         -V:3.13 *        E:\\Python\\Python313\\python.exe
    هذا يكتشف مفسّرات مثبّتة خارج PATH وفي مجلدات المستخدم، وهي الحالة
    الشائعة على أجهزة العملاء. نفشل بهدوء إن لم يوجد py.exe.
    """
    import shutil

    launcher = shutil.which("py")
    if not launcher:
        # مسار احتياطي لمشغّل مثبّت بلا PATH
        local = Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Python" / "Launcher" / "py.exe"
        if not local.exists():
            return []
        launcher = str(local)

    found: list[Path] = []
    try:
        r = subprocess.run(
            [launcher, "-0p"],
            capture_output=True,
            timeout=15,
            creationflags=NO_WINDOW,
        )
        if r.returncode != 0:
            return []
        text = r.stdout.decode("utf-8", "replace")
        for line in text.splitlines():
            # نأخذ آخر ما يشبه مساراً منتهياً بـ python.exe على السطر
            m = re.search(r"([A-Za-z]:\\.*?python(?:w)?\.exe)", line)
            if m:
                q = Path(m.group(1).strip())
                if q.exists():
                    found.append(q)
    except Exception as e:  # noqa: BLE001
        trace("py -0p failed: %s" % e)
    return found


def _common_install_globs() -> list[Path]:
    """
    مسارات تثبيت شائعة تُبنى من متغيرات البيئة الحالية بدل مستخدم ثابت.

    النسخة القديمة كانت تحوي مسارات مبرمَجة لاسم مستخدم بعينه
    (C:\\Users\\MTC\\...)، فتفشل على أي جهاز آخر بلا سبب ظاهر.
    """
    pats: list[str] = []
    local = os.environ.get("LOCALAPPDATA")
    if local:
        pats += [
            str(Path(local) / "Programs" / "Python" / "Python3*" / "python.exe"),
            str(Path(local) / "Programs" / "Python" / "Python31*" / "python.exe"),
            str(Path(local) / "Microsoft" / "WindowsApps" / "python.exe"),
        ]
    for base in (os.environ.get("ProgramFiles"), os.environ.get("ProgramFiles(x86)")):
        if base:
            pats += [
                str(Path(base) / "Python3*" / "python.exe"),
                str(Path(base) / "Python31*" / "python.exe"),
            ]
    pats += [
        r"C:\Python3*\python.exe",
        r"C:\Python31*\python.exe",
        r"E:\Python\Python3*\python.exe",
    ]

    found: list[Path] = []
    from glob import glob

    for pat in pats:
        try:
            for hit in glob(pat):
                q = Path(hit)
                if q.exists():
                    found.append(q)
        except Exception:
            continue
    return found


def find_python(root: Path) -> Path | None:
    """
    ترتيب البحث عن مفسّر بايثون يحتوي uvicorn:
      1) runtime مرفق داخل مجلد الإصدار (حل الإصدار المستقل)
      2) بيئة افتراضية داخل المجلد (.venv / venv)
      3) مسار صريح من متغيّر البيئة YASEEN_PYTHON
      4) ما يسجّله مشغّل py الرسمي (py -0p)
      5) مسارات تثبيت شائعة مبنية من متغيّرات البيئة
      6) ما يوجد في PATH

    ملاحظة: كل مرشّح يُفحص فعلياً بـ `-m uvicorn --version`، فالمفسّر
    الموجود بلا uvicorn لا يُختار. عند الفشل تُسجَّل نتيجة كل مرشّح
    وسبب رفضه في launcher.log لتشخيص سريع.
    """
    import shutil

    candidates: list[Path] = []
    seen: set[Path] = set()

    def add(q: Path) -> None:
        try:
            q = q.resolve()
        except Exception:
            return
        if q.exists() and q not in seen:
            seen.add(q)
            candidates.append(q)

    # 1) مفسّر مرفق بالحزمة — الأفضل لأنه لا يعتمد على الجهاز
    add(root / "runtime" / "python.exe")
    add(root / "runtime" / "Scripts" / "python.exe")
    # 2) بيئة افتراضية داخل مجلد الإصدار ثم بجواره
    for rel in (".venv", "venv", "env"):
        add(root / rel / "Scripts" / "python.exe")
        add(root.parent / rel / "Scripts" / "python.exe")

    # 3) تجاوز صريح عبر متغيّر بيئة (مفيد للدعم الفني)
    forced = os.environ.get("YASEEN_PYTHON")
    if forced:
        trace("YASEEN_PYTHON override: %s" % forced)
        add(Path(forced))

    # 4) ما يعرفه مشغّل py الرسمي
    for q in _py_launcher_interpreters():
        add(q)
    # 5) مسارات شائعة مبنية على متغيّرات البيئة
    for q in _common_install_globs():
        add(q)
    # 6) PATH
    for name in ("python", "python3", "py"):
        which = shutil.which(name)
        if which:
            add(Path(which))

    trace("python candidates (%d): %s" % (len(candidates), [str(c) for c in candidates]))
    for py in candidates:
        try:
            r = subprocess.run(
                [str(py), "-m", "uvicorn", "--version"],
                capture_output=True,
                timeout=25,
                creationflags=NO_WINDOW,
            )
            if r.returncode == 0:
                ver = (r.stdout or b"").decode("utf-8", "replace").strip()
                trace("selected python: %s (%s)" % (py, ver))
                return py
            err = (r.stderr or b"").decode("utf-8", "replace").strip().replace("\n", " ")
            trace("rejected %s: rc=%s %s" % (py, r.returncode, err[:200]))
        except Exception as e:  # noqa: BLE001
            trace("python check failed for %s: %s" % (py, e))
            continue
    trace("no usable python found (%d candidates rejected)" % len(candidates))
    return None


# =============================================================================
# الخادم
# =============================================================================

def _server_log_path() -> Path:
    """ملف مخرجات الخادم (يُقرأ تلقائياً عند فشل الإقلاع)."""
    return runtime_dir() / "server_error.log"


def _read_server_log(max_chars: int = 1200) -> str:
    """آخر مقاطع سجلّ الخادم لتضمينها في رسالة الخطأ."""
    p = _server_log_path()
    try:
        if not p.exists():
            return ""
        text = p.read_text(encoding="utf-8", errors="replace").strip()
        if not text:
            return ""
        return text[-max_chars:]
    except Exception:
        return ""


def start_server(python: Path, root: Path, run_py: Path) -> subprocess.Popen | None:
    """
    تشغيل الخادم صامتاً (ENV=production لإيقاف reload حتى يُقتل مباشرة).

    تُوجَّه مخرجات الخادم إلى server_error.log بدل إهمالها: بدونها
    يظهر فشل الإقلاع كـ «rc=1» فقط دون أي سبب قابل للتشخيص.
    """
    env = dict(os.environ)
    env["ENV"] = "production"
    env["PORT"] = str(HOST_PORT)
    env.setdefault("PYTHONUTF8", "1")
    env.setdefault("PYTHONIOENCODING", "utf-8")

    # .env قد يقيم خارج مجلد العمل (تثبيت Program Files): load_dotenv() في
    # run.py يبحث في cwd فقط، فيفشل بإيجاد المفاتيح ويُسقط الخادم. لذلك
    # نقرأ الملف هنا ونحقن قيمه في بيئة العملية الابنة مباشرة — يبقى
    # .env مصدر الحقيقة الوحيد، بلا نسخ ولا تكرار.
    injected = 0
    for key, value in read_env_file().items():
        if key and value != "":
            env[key] = value
            injected += 1
    trace("env vars injected from %s: %d" % (_env_path(), injected))

    # عزل بيانات العميل: إن كان مجلد البرنامج محمياً (Program Files)
    # نوجّه data\ إلى ProgramData حتى تعمل الكتابة.
    data_override = _data_dir_override(root)
    if data_override:
        env["YASEEN_DATA_DIR"] = data_override
        trace("YASEEN_DATA_DIR=%s" % data_override)
        try:
            Path(data_override).mkdir(parents=True, exist_ok=True)
        except Exception as e:
            trace("could not create data dir: %s" % e)

    log_file = None
    try:
        log_path = _server_log_path()
        # الوضع "a" لا "w": نمط "w" كان يمحو سجل التشغيل السابق في كل مرة،
        # فتضيع آثار أي فشل سابق عند إعادة المحاولة — وهي بالضبط اللحظة
        # التي يحتاج فيها الدعم السجل. نفتح بالإضافة ونضع فاصلاً زمنياً.
        try:
            fresh = not log_path.exists() or log_path.stat().st_size == 0
        except Exception:
            fresh = True
        log_file = open(log_path, "a", encoding="utf-8", errors="replace")
        if not fresh:
            try:
                log_file.write(
                    "\n===== تشغيل جديد %s =====\n"
                    % time.strftime("%Y-%m-%d %H:%M:%S")
                )
                log_file.flush()
            except Exception:
                pass
        proc = subprocess.Popen(
            [str(python), "-X", "utf8", str(run_py)],
            cwd=str(root),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            creationflags=NO_WINDOW,
        )
        trace("server started pid=%s (log: %s)" % (proc.pid, log_path))
        return proc
    except Exception as e:
        trace("start_server failed: %s" % e)
        show_error("تعذّر تشغيل خادم YAseen ERP:\n%s" % e)
        return None
    finally:
        # الإغلاق هنا آمن: العملية الابنة ورثت المقبض (handle) بنفسها.
        if log_file is not None:
            try:
                log_file.close()
            except Exception:
                pass


def wait_healthy(server, already_up: bool) -> tuple[bool, str]:
    """
    انتظار جاهزية الخادم **وقاعدة بياناته** معاً، مع كشف التوقف المبكر.

    يعيد (نجاح، سبب الفشل). السبب يُضمَّن في رسالة الخطأ حتى يعرف
    المستخدم إن كان العطل في قاعدة البيانات أو في اعتماد ناقص أو غيره.

    لماذا لا يكفي /api/health: ذلك المسار لا يلمس قاعدة البيانات، فيرد
    200 بينما التهيئة ما زالت تُنشئ الجداول. المشغّل كان يعتبر ذلك
    جاهزية فيفتح الواجهة، فتستطلع هي `db_ready` حتى تنتهي مهلتها وتعرض
    «يستغرق التجهيز وقتاً أطول من المعتاد». الشرط الصحيح هو db_ready.
    """
    deadline = time.time() + TIMEOUT_SECONDS
    # نسجّل آخر سبب رأيناه لنشرح التأخير بدقّة عند الفشل.
    last_reason = ""
    last_status = 0
    health_seen_at = 0.0

    while time.time() < deadline:
        if server is not None and server.poll() is not None:
            rc = server.returncode
            trace("server exited early rc=%s" % rc)
            out = _read_server_log()
            if out:
                trace("server log tail:\n%s" % out)
            return (False, "توقّف الخادم أثناء الإقلاع (rc=%s).%s" % (
                rc, ("\n\n" + out) if out else ""))

        state = setup_state(timeout=2.0)
        if state["db_ready"]:
            if already_up:
                trace("server already running and database ready")
            else:
                trace("server ready: db_ready=true after %.1fs" % (
                    TIMEOUT_SECONDS - max(0.0, deadline - time.time())))
            return (True, "")

        if state["status"]:
            last_status = state["status"]
        if state.get("reason"):
            last_reason = state["reason"]
        elif state.get("error"):
            last_reason = state["error"]

        # الخادم لم يستجب للمسار بعد؛ نسجّل أول مرة يستجيب فيها /api/health
        # لنعرف أن العملية حيّة وإن كانت التهيئة مستمرة.
        if not state["reachable"] and not health_seen_at and is_healthy(timeout=0.6):
            health_seen_at = time.time()
            trace("server process responds (health ok) but database not ready yet")

        time.sleep(POLL_SECONDS)

    out = _read_server_log()
    trace(
        "readiness timeout after %ss (last_status=%s last_reason=%s); log tail:\n%s"
        % (TIMEOUT_SECONDS, last_status, last_reason or "<none>", out or "<empty>")
    )
    # نُرفق آخر سبب تقني بالسجل، والرسالة للمستخدم تبقى بلا مصطلحات.
    detail = last_reason or ("http %s" % last_status if last_status else "")
    return (False, detail)


def stop_server(pid: int) -> None:
    """إيقاف شجرة عمليات الخادم بالكامل (بلا بقايا)."""
    if not pid:
        return
    trace("stopping server pid=%s" % pid)
    if os.name == "nt":
        try:
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(pid)],
                capture_output=True,
                timeout=15,
                creationflags=NO_WINDOW,
            )
        except Exception as e:
            trace("taskkill failed: %s" % e)
    else:
        try:
            os.kill(pid, 9)
        except Exception:
            pass


# =============================================================================
# الواجهة
# =============================================================================

def resolve_app_exe(root: Path) -> Path:
    """إيجاد ملف الواجهة النهائي (نتحمّل موقعين محتملين داخل الإصدار)."""
    primary = root / RELATIVE_APP_EXE
    if primary.exists():
        return primary
    alt = root / APP_EXE_NAME
    if alt.exists():
        return alt
    nested = root / "app" / APP_EXE_NAME
    if nested.exists():
        return nested
    return primary


def launch_app(app_exe: Path):
    """فتح الواجهة وإرجاع كائن العملية لمراقبتها."""
    # نمرّر مجلد السجلات صراحةً: زرّ «فتح مجلد السجلات» في الواجهة يبحث عن
    # السجلّات في أماكن تخمينية، وهذا المتغيّر يجعلها تفتح المجلد نفسه الذي
    # يكتب فيه المشغّل بلا أي تخمين.
    child_env = os.environ.copy()
    try:
        child_env["YASEEN_RUNTIME_DIR"] = str(runtime_dir())
    except Exception as e:
        trace("could not pass YASEEN_RUNTIME_DIR to app: %s" % e)
    try:
        if os.name == "nt":
            flags = subprocess.CREATE_NO_WINDOW | subprocess.DETACHED_PROCESS
            return subprocess.Popen(
                [str(app_exe)],
                cwd=str(app_exe.parent),
                env=child_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=flags,
                close_fds=True,
            )
        return subprocess.Popen(
            [str(app_exe)],
            cwd=str(app_exe.parent),
            env=child_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
    except Exception as e:
        trace("launch_app failed: %s" % e)
        show_error("تعذّر فتح واجهة YAseen ERP:\n%s" % e)
        return None


def app_process_alive(image: str) -> bool:
    """فحص احتياطي عبر tasklist (يُستخدم إذا فُقد مقبض العملية)."""
    try:
        out = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq %s" % image, "/NH"],
            capture_output=True,
            text=True,
            errors="ignore",
            timeout=10,
            creationflags=NO_WINDOW,
        ).stdout
        low = (out or "").lower()
        if "no tasks" in low or "لا توجد" in low:
            return False
        return image.lower() in low
    except Exception:
        return False


def wait_app_closed(proc, image: str) -> None:
    """الانتظار حتى يُغلق المستخدم نافذة الواجهة."""
    if proc is not None:
        try:
            proc.wait()
            trace("app process exited rc=%s" % proc.returncode)
            return
        except Exception as e:
            trace("proc.wait failed: %s" % e)

    # احتياط: مراقبة بالاسم. لا نصل إلى هنا إلا إن فشل proc.wait().
    #
    # كان السطر `APP_WAIT_TIMEOUT_SECONDS * 60`، أي 120*60 = ساعتين، بلا
    # سبب مفهوم — لو تجاوزت الجلسة ساعتين لأُغلق الخادم تحت المستخدم وهو
    # يعمل. السقف هنا يجب أن يكون أطول من أي جلسة عمل معقولة، ووحداته
    # صريحة في اسم الثابت لا مضروبة في 60 ضمنياً.
    deadline = time.time() + APP_FALLBACK_WATCH_SECONDS
    while time.time() < deadline:
        time.sleep(2)
        if not app_process_alive(image):
            trace("app image no longer present")
            return
    trace("fallback app watch expired after %ss; stopping" % APP_FALLBACK_WATCH_SECONDS)


# =============================================================================
# PostgreSQL — الخدمة والتهيئة الذاتية
# =============================================================================
#
# ثلاث حالات يعالجها هذا القسم قبل إقلاع الخادم:
#   1) PostgreSQL غير مثبّت        → نافذة عربية للسؤال ثم تنزيل وتثبيت صامت.
#   2) مثبّت لكن الخدمة متوقفة     → تشغيل الخدمة وانتظار جاهزيتها.
#   3) مثبّت ويعمل لكن القاعدة غائبة → تُنشأ من داخل الخادم (pg_bootstrap)
#      بعد أن يبدأ، لأن المشغّل لا يحمل سائق PostgreSQL.
#
# قاعدة ذهبية: لا يُلمس ملف .env العامل. الكتابة إليه تحدث فقط بعد تثبيت
# جديد فعلي، أو عند غيابه بالكامل.

def _env_path() -> Path:
    """
    مسار .env في مجلد التشغيل القابل للكتابة.

    في تثبيت محمول يساوي مجلد المشغّل (سلوك سابق). في تثبيت Program Files
    ينتقل إلى ProgramData، لأن الكتابة هناك مستحيلة للمستخدم العادي.
    """
    return runtime_dir() / ".env"


def read_env_file(path: Path | None = None) -> dict:
    """قراءة .env إلى قاموس (المفاتيح بأحرف كبيرة). يتجاهل التعليقات."""
    target = path or _env_path()
    data = {}
    try:
        if not target.exists():
            return data
        for raw in target.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            key = key.strip()
            if key.startswith("export "):
                key = key[7:].strip()
            value = value.strip()
            # إزالة علامات الاقتباس المحيطة إن وُجدت
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            data[key.upper()] = value
    except Exception as e:
        trace("read_env_file failed: %s" % e)
    return data


def write_env_values(values: dict, path: Path | None = None) -> bool:
    """تحديث/إضافة مفاتيح في .env مع الحفاظ على بقية الأسطر وتعليقاتها."""
    target = path or _env_path()
    try:
        lines = []
        if target.exists():
            lines = target.read_text(encoding="utf-8", errors="replace").splitlines()

        pending = {k.upper(): str(v) for k, v in values.items()}
        out = []
        for raw in lines:
            stripped = raw.strip()
            if stripped and not stripped.startswith("#") and "=" in stripped:
                key = stripped.split("=", 1)[0].strip().upper()
                if key in pending:
                    out.append("%s=%s" % (key, pending.pop(key)))
                    continue
            out.append(raw)

        if pending:
            if out and out[-1].strip():
                out.append("")
            for key, value in pending.items():
                out.append("%s=%s" % (key, value))

        target.write_text("\n".join(out) + "\n", encoding="utf-8")
        trace("env updated: %s" % ", ".join(values.keys()))
        return True
    except Exception as e:
        trace("write_env_values failed: %s" % e)
        return False


def bootstrap_env_from_template(
    db_password: str = "",
    host: str = "localhost",
    port: int = PG_DEFAULT_PORT,
    dbname: str = PG_DEFAULT_DB,
    user: str = PG_DEFAULT_USER,
) -> bool:
    """
    إنشاء .env أول مرة من القالب installer\\env.client.example.

    **لا يُستدعى إن كان .env موجوداً** — تثبيت فوق عميل قائم يفقد بياناته
    وإعداداته. الفحص هنا دفاع أخير في حال أخطأ المستدعي.

    القيم النائبة (__GENERATED_SECRET__ وغيرها) تُستبدل بقيم فعلية:
      • السرّان: secrets.token_urlsafe(48) — فريدان لهذا الجهاز.
      • كلمة سر المسؤول: عشوائية، ويجب على العميل تغييرها بعد أول دخول.

    يعيد True عند إنشاء الملف أو وجوده مسبقاً (كلاهما «نجاح» للمستدعي).
    """
    target = _env_path()
    if target.exists():
        trace("bootstrap_env: .env already exists; refusing to overwrite")
        return True

    template = base_dir() / "installer" / "env.client.example"
    try:
        if template.exists():
            text = template.read_text(encoding="utf-8")
        else:
            # القالب غائب (حزمة ناقصة): نصّ أدنى صالح بدل الفشل الكامل.
            trace("bootstrap_env: template missing; using minimal fallback")
            text = (
                "DATABASE_URL=__DATABASE_URL__\n"
                "ENABLE_AUTH=true\n"
                "SECRET_KEY=__GENERATED_SECRET__\n"
                "JWT_SECRET_KEY=__GENERATED_SECRET__\n"
                "ENV=production\n"
                "DEBUG=false\n"
                "SEED_DATA=false\n"
            )

        import secrets as _secrets  # noqa: PLC0415

        from urllib.parse import quote as _quote  # noqa: PLC0415

        pw = db_password or os.environ.get("YASEEN_PG_PASSWORD") or ""
        if pw:
            url = "postgresql://%s:%s@%s:%d/%s" % (
                _quote(user, safe=""),
                _quote(pw, safe=""),
                host,
                int(port),
                dbname,
            )
        else:
            # نائب صريح لا قيمة صالحة: يجب ألا يبدو للنظام إعداداً مكتملاً.
            url = "__DATABASE_URL__"

        text = text.replace("__DATABASE_URL__", url)
        text = text.replace("__GENERATED_SECRET__", _secrets.token_urlsafe(48))
        text = text.replace("__ADMIN_PASSWORD__", _secrets.token_urlsafe(12))

        target.parent.mkdir(parents=True, exist_ok=True)
        tmp = target.with_suffix(".env.tmp")
        tmp.write_text(text, encoding="utf-8")
        os.replace(tmp, target)
        _harden_env_permissions(target)
        trace("bootstrap_env: created .env (url_set=%s)" % ("__DATABASE_URL__" not in url))
        return True
    except Exception as e:  # noqa: BLE001
        trace("bootstrap_env failed: %s" % e)
        return False


def ensure_app_secrets() -> bool:
    """
    ضمان وجود مفاتيح توقيع فريدة على جهاز العميل (لا تُشحن أبداً في الحزمة).

    المشكلة التي يحلّها:
      الحزمة كانت تُنسخ معها .env فيه SECRET_KEY و JWT_SECRET_KEY **ثابتان
      من جهاز المطوّر**. شحن مفتاح واحد لكل العملاء يعني أن أي عميل يستطيع
      تزوير رمز دخول لعميل آخر (نفس مفتاح HS256)، وهو خلل أمني حقيقي لا
      مجرد ممارسة سيئة. وكذلك .jwt_secret كان ملفاً ثابتاً.

    السلوك:
      • إن كان المفتاح موجوداً وغير فارغ ← لا يُلمس إطلاقاً (عميل قائم
        لا يجوز إبطال جلساته فجأة).
      • إن كان مفقوداً أو فارغاً أو لا يزال القيمة الافتراضية المعروفة من
        الكود ← يُولَّد مفتاح عشوائي جديد قوي (48 بايت urlsafe).
      • يُكتب في .env فقط (ملف يُنشأ عند التثبيت الأول، وليس ملفاً موزَّعاً)،
        ويُضبط له إذن قراءة للمالك فقط.

    ملاحظة: كلا المفتاحين يُعطى نفس القيمة لأن config.py يستخدمهما كبديلين
    لبعضهما؛ توليد قيمتين مختلفتين يُبقي السلوك متّسقاً وأقل عرضة للخطأ.
    """
    try:
        import secrets as _secrets  # noqa: PLC0415

        existing = read_env_file()
        stale_values = {
            "",
            "secret",
            "change-me",
            "changeme",
            "your-secret-key",
            # القيمة الافتراضية التاريخية المكتوبة في الكود
            "dev-secret-key-change-in-production",
        }
        current_jwt = (existing.get("JWT_SECRET_KEY") or "").strip()
        current_sec = (existing.get("SECRET_KEY") or "").strip()

        def is_stale(value: str) -> bool:
            return value.lower() in stale_values or len(value) < 32

        updates = {}
        if is_stale(current_jwt) or is_stale(current_sec):
            fresh = _secrets.token_urlsafe(48)
            if is_stale(current_jwt):
                updates["JWT_SECRET_KEY"] = fresh
            if is_stale(current_sec):
                updates["SECRET_KEY"] = fresh
            trace("generated fresh app secrets (jwt=%s sec=%s)"
                  % ("JWT_SECRET_KEY" in updates, "SECRET_KEY" in updates))

        if not updates:
            trace("app secrets already present; untouched")
            return True

        ok = write_env_values(updates)
        if ok:
            _harden_env_permissions(_env_path())
        return ok
    except Exception as e:  # noqa: BLE001
        trace("ensure_app_secrets failed: %s" % e)
        return False


def _harden_env_permissions(path: Path) -> None:
    """
    تقييد .env على حساب المستخدم الحالي فقط.

    .env يحمل كلمة سر قاعدة البيانات ومفتاح توقيع الجلسات. على Windows
    يرث الملف أذونات المجلد، فقد يقرأه أي حساب آخر على الجهاز المشترك.
    """
    if os.name != "nt":
        return
    try:
        user = os.environ.get("USERNAME")
        if not user:
            return
        subprocess.run(
            ["icacls", str(path), "/inheritance:r", "/grant:r", "%s:F" % user],
            capture_output=True,
            timeout=20,
            creationflags=NO_WINDOW,
        )
    except Exception as e:  # noqa: BLE001
        trace("harden env permissions failed: %s" % e)


def parse_database_url(url: str) -> dict | None:
    """
    تفكيك DATABASE_URL إلى مكوّناته.

    لماذا لا نستخدم المنفذ الافتراضي 5432 مباشرة؟ لأن المستخدم قد يثبّت
    PostgreSQL على منفذ آخر، وفحص منفذ خاطئ يعني رسالة «الخدمة لا تعمل» كاذبة.
    """
    if not url or not url.strip():
        return None
    try:
        parts = urlsplit(url.strip())
    except (ValueError, AttributeError):
        return None
    if not parts.scheme:
        return None
    try:
        port = int(parts.port or PG_DEFAULT_PORT)
    except (TypeError, ValueError):
        port = PG_DEFAULT_PORT
    return {
        "scheme": parts.scheme,
        "user": unquote(parts.username or PG_DEFAULT_USER),
        "password": unquote(parts.password or ""),
        "host": parts.hostname or "localhost",
        "port": port,
        "dbname": (parts.path or "").lstrip("/") or PG_DEFAULT_DB,
        "is_postgres": parts.scheme.split("+", 1)[0].lower()
        in ("postgresql", "postgres"),
    }


def database_settings() -> dict:
    """إعدادات الاتصال الفعّالة: من متغيّر البيئة ثم .env ثم القيم الافتراضية."""
    raw = os.environ.get("DATABASE_URL") or ""
    if not raw.strip():
        raw = read_env_file().get("DATABASE_URL", "")
    parsed = parse_database_url(raw)
    if parsed is None:
        trace(
            "no usable DATABASE_URL (raw=%r); falling back to defaults"
            % _mask_url(raw)
        )
        parsed = {
            "scheme": "postgresql",
            "user": PG_DEFAULT_USER,
            "password": "postgres",
            "host": "localhost",
            "port": PG_DEFAULT_PORT,
            "dbname": PG_DEFAULT_DB,
            "is_postgres": True,
        }
    return parsed


#: قيم نائبة يكتبها المثبّت حين لا تتوفّر كلمة مرور — ليست روابط صالحة.
PG_URL_PLACEHOLDERS = frozenset({
    "__DATABASE_URL__",
    "__database_url__",
    "changeme",
    "change-me",
    "your-database-url",
    "<database_url>",
    "database_url",
})


def _mask_url(url: str) -> str:
    """إخفاء كلمة مرور الرابط قبل تسجيله (لا يُطبع السرّ أبداً)."""
    text = (url or "").strip()
    if not text:
        return "(فارغ)"
    try:
        parts = urlsplit(text)
    except Exception:  # noqa: BLE001 — التسجيل لا يفشل أبداً
        return "***"
    if not parts.scheme or not parts.hostname:
        return "***"
    userinfo = ""
    if parts.username is not None:
        userinfo = parts.username + (":***" if parts.password is not None else "") + "@"
    port = ""
    try:
        if parts.port:
            port = ":%d" % parts.port
    except (TypeError, ValueError):
        port = ""
    return "%s://%s%s%s%s" % (
        parts.scheme,
        userinfo,
        parts.hostname,
        port,
        parts.path or "",
    )


def database_url_usable(url: str) -> bool:
    """
    هل DATABASE_URL رابط حقيقي (لا فارغ ولا نائب ولا غير قابل للتفكيك)؟

    كان المشغّل يكتفي بفحص «غير فارغ» فيمرّر النائب ``__DATABASE_URL__``
    إلى الخادم، فينفجر SQLAlchemy بـ ``ArgumentError`` خام. الفحص هنا
    يمنع ذلك قبل تشغيل الخادم أصلاً.
    """
    text = (url or "").strip()
    if not text or text in PG_URL_PLACEHOLDERS:
        return False
    parsed = parse_database_url(text)
    if parsed is None:
        return False
    return bool(parsed.get("scheme")) and bool(parsed.get("dbname"))


def _psql_password_works(password: str, host: str, port: int, user: str) -> bool:
    """
    هل كلمة المرور هذه تقبلها PostgreSQL فعلاً؟ (عبر psql، بلا سائق DB).

    المشغّل لا يملك psycopg (يُجمَّع بلا حزم خارجية)، لذا نتأكّد عبر أداة
    psql المثبّتة مع الخادم. لا نطبع كلمة المرور في أي سجل.
    """
    bin_dir = _find_pg_bin()
    if bin_dir is None:
        return False
    psql = bin_dir / "psql.exe"
    if not psql.exists():
        return False
    env = dict(os.environ)
    env["PGPASSWORD"] = password
    env["PGCLIENTENCODING"] = "UTF8"
    try:
        proc = subprocess.run(
            [
                str(psql),
                "-h", host,
                "-p", str(port),
                "-U", user,
                "-d", "postgres",
                "-tAc", "SELECT 1",
            ],
            capture_output=True,
            text=True,
            timeout=15,
            env=env,
            creationflags=NO_WINDOW,
        )
    except Exception as e:  # noqa: BLE001 — الفحص لا يُسقط الإقلاع
        trace("psql password probe failed: %s" % e)
        return False
    return proc.returncode == 0 and proc.stdout.strip() == "1"


def repair_database_url() -> bool:
    """
    إصلاح DATABASE_URL في .env إن كان فارغاً أو نائباً أو غير قابل للتفكيك.

    سبب الوجود (عطل إقلاع حقيقي): المثبّت يكتب النائب ``__DATABASE_URL__``
    حين لا تتوفّر كلمة مرور وقت التثبيت. وعلى جهاز كان فيه PostgreSQL
    مثبَّتاً سابقاً لا يُعاد التجهيز إطلاقاً، فيبقى النائب في .env إلى
    الأبد ويُسقط الخادم عند كل تشغيل.

    لا يُلمس رابط عامل صالح إطلاقاً. ولا تُكتب كلمة المرور في أي سجل.
    """
    existing = read_env_file()
    current_url = (existing.get("DATABASE_URL") or "").strip()
    if database_url_usable(current_url):
        return True

    trace("DATABASE_URL unusable (%s); attempting repair" % _mask_url(current_url))
    settings = database_settings()
    host = settings.get("host", "localhost")
    port = int(settings.get("port", PG_DEFAULT_PORT))
    user = settings.get("user") or PG_DEFAULT_USER
    dbname = settings.get("dbname") or PG_DEFAULT_DB

    if not tcp_port_open(host, port):
        trace("postgres not listening on %s:%s; cannot repair DATABASE_URL" % (host, port))
        return False

    # مرشّحو كلمة المرور: متغيّر بيئة صريح، ثم كلمة المرور الافتراضية
    # لتثبيت PostgreSQL النموذجي، ثم الكلمة الموجودة في الرابط الحالي.
    candidates = []
    for value in (
        os.environ.get("YASEEN_PG_PASSWORD") or "",
        "postgres",
        (parse_database_url(current_url) or {}).get("password", ""),
    ):
        if value and value not in candidates:
            candidates.append(value)

    from urllib.parse import quote as _quote  # noqa: PLC0415

    for password in candidates:
        if not _psql_password_works(password, host, port, user):
            continue
        new_url = "postgresql://%s:%s@%s:%d/%s" % (
            _quote(user, safe=""),
            _quote(password, safe=""),
            host,
            port,
            dbname,
        )
        if write_env_values({"DATABASE_URL": new_url}):
            trace("DATABASE_URL repaired in %s -> %s" % (_env_path(), _mask_url(new_url)))
            return True
        trace("repair computed a URL but writing .env failed")
        return False

    trace("no PostgreSQL password candidate accepted; DATABASE_URL left as-is")
    return False


def tcp_port_open(host: str, port: int, timeout: float = 1.5) -> bool:
    """هل يوجد مستمع على (host, port)؟ أسرع وأصدق من أي فحص نصّي."""
    try:
        with socket.create_connection((host, int(port)), timeout=timeout):
            return True
    except Exception:
        return False


def _find_pg_bin() -> Path | None:
    """
    البحث عن مجلد bin لتثبيت PostgreSQL **مثبَّت كخدمة/برنامج**.

    ⚠️ عمداً لا نستخدم shutil.which("psql"): وجود psql على PATH لا يعني وجود
    خادم قاعدة بيانات (قد يكون عميلاً من حزمة أدوات أخرى). لذلك نفحص مجلدات
    التثبيت المعروفة أولاً، ثم نسأل الخدمة عن مسارها.
    """
    candidates = []
    for env_name in ("PG_BIN", "PGBIN", "YASEEN_PG_BIN"):
        value = os.environ.get(env_name)
        if value and (Path(value) / "psql.exe").exists():
            candidates.append(Path(value))

    # 1) مجلدات التثبيت القياسية لكل إصدار
    for root in (
        r"C:\Program Files\PostgreSQL",
        r"C:\Program Files (x86)\PostgreSQL",
        r"E:\PostgreSQL",
        r"D:\PostgreSQL",
    ):
        base = Path(root)
        if not base.exists():
            continue
        try:
            for child in sorted(base.iterdir(), reverse=True):
                if child.is_dir() and (child / "bin" / "psql.exe").exists():
                    candidates.append(child / "bin")
        except Exception:
            continue

    # 2) مسار الخدمة نفسها (imagePath في السجل) — أدقّ دليل على تثبيت حقيقي
    for svc in pg_service_names():
        image = _service_image_path(svc)
        if not image:
            continue
        parent = Path(image).resolve().parent
        if (parent / "psql.exe").exists():
            candidates.append(parent)

    return candidates[0] if candidates else None


PG_TOOL_NAMES = ("psql", "pg_dump", "pg_restore", "pg_isready")


def pg_tools_status(bin_dir: Path | None = None) -> dict:
    """
    فحص أدوات PostgreSQL سطر الأوامر التي تحتاجها النسخ الاحتياطي والاستعادة.

    لماذا هذا مهم لنسخة البيع:
      النسخ الاحتياطي في التطبيق يعتمد على pg_dump/pg_restore. مثبّت
      PostgreSQL الرسمي يشملها دائماً، لكن التثبيتات المصغّرة أو النسخ
      المحمولة قد تفتقدها. اكتشاف الغياب **مبكراً** برسالة دقيقة أفضل بكثير
      من فشل عملية نسخ احتياطي بعد شهور أمام العميل.

    يعيد: {"ok": bool, "bin": str, "found": [...], "missing": [...], "version": str}
    """
    d = bin_dir or _find_pg_bin()
    if d is None:
        return {
            "ok": False,
            "bin": "",
            "found": [],
            "missing": list(PG_TOOL_NAMES),
            "version": "",
        }
    found, missing = [], []
    for name in PG_TOOL_NAMES:
        if (Path(d) / ("%s.exe" % name)).exists():
            found.append(name)
        else:
            missing.append(name)
    version = ""
    try:
        r = subprocess.run(
            [str(Path(d) / "psql.exe"), "--version"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=15,
            creationflags=NO_WINDOW,
        )
        if r.returncode == 0 and r.stdout:
            version = r.stdout.strip()
    except Exception:
        pass
    return {
        "ok": not missing,
        "bin": str(d),
        "found": found,
        "missing": missing,
        "version": version,
    }


def log_pg_tools() -> None:
    """تسجيل نتيجة فحص أدوات PostgreSQL في launcher.log (تشخيص لا يُعطّل)."""
    st = pg_tools_status()
    trace("pg tools: bin=%s version=%s missing=%s"
          % (st["bin"] or "-", st["version"] or "-", ",".join(st["missing"]) or "none"))
    if st["missing"] and st["bin"]:
        # تحذير لا خطأ: الخادم يعمل والتطبيق يقلع، لكن النسخ الاحتياطي سيفشل.
        trace("WARNING: pg tools missing (%s) — backup/restore will fail"
              % ",".join(st["missing"]))


def _service_image_path(service_name: str) -> str | None:
    """قراءة مسار الملف التنفيذي لخدمة من السجل (بلا واجهات خارجية)."""
    try:
        import winreg  # noqa: PLC0415 — Windows فقط

        key_path = r"SYSTEM\CurrentControlSet\Services\%s" % service_name
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, key_path) as key:
            value, _ = winreg.QueryValueEx(key, "ImagePath")
            text = str(value).strip().strip('"')
            # الصيغة قد تكون: "C:\...\pg_ctl.exe" runservice -N ... -D ...
            m = re.match(r'^"?([A-Za-z]:\\[^"]+?\.exe)"?', text)
            return m.group(1) if m else None
    except Exception:
        return None


def pg_service_names() -> list:
    """أسماء خدمات PostgreSQL المثبّتة على الجهاز (فارغة إن لم توجد)."""
    if os.name != "nt":
        return []
    names = []
    try:
        out = subprocess.run(
            ["sc.exe", "query", "type=", "service", "state=", "all"],
            capture_output=True,
            text=True,
            errors="ignore",
            timeout=25,
            creationflags=NO_WINDOW,
        ).stdout or ""
        for line in out.splitlines():
            line = line.strip()
            if not line.upper().startswith("SERVICE_NAME:"):
                continue
            name = line.split(":", 1)[1].strip()
            if name.lower().startswith("postgresql"):
                names.append(name)
    except Exception as e:
        trace("sc query failed: %s" % e)
    return names


def pg_service_state(service_name: str) -> str:
    """حالة الخدمة: running / stopped / unknown."""
    try:
        out = subprocess.run(
            ["sc.exe", "query", service_name],
            capture_output=True,
            text=True,
            errors="ignore",
            timeout=20,
            creationflags=NO_WINDOW,
        ).stdout or ""
        if re.search(r"RUNNING", out):
            return "running"
        if re.search(r"STOPPED|STOP_PENDING", out):
            return "stopped"
    except Exception as e:
        trace("sc query %s failed: %s" % (service_name, e))
    return "unknown"


def wait_pg_ready(host: str, port: int, seconds: int = PG_SERVICE_WAIT_SECONDS) -> bool:
    """انتظار فتح منفذ PostgreSQL حتى المهلة المحددة."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        if tcp_port_open(host, port):
            return True
        time.sleep(1.0)
    return False


def start_pg_service(service_name: str, host: str, port: int) -> bool:
    """تشغيل خدمة PostgreSQL والانتظار حتى تصبح جاهزة فعلياً."""
    trace("starting service %s" % service_name)
    try:
        subprocess.run(
            ["sc.exe", "start", service_name],
            capture_output=True,
            text=True,
            errors="ignore",
            timeout=60,
            creationflags=NO_WINDOW,
        )
    except Exception as e:
        trace("sc start failed: %s" % e)

    if wait_pg_ready(host, port):
        trace("service %s ready on port %s" % (service_name, port))
        return True

    # احتياط: بعض التثبيتات لا تضبط الخدمة على البدء التلقائي، فيفشل sc start
    # بصلاحيات عادية. نُبلّغ فقط، ولا نحاول تجاوز الأمان.
    trace("service %s did not open port %s in time" % (service_name, port))
    return False


def _tk_available() -> bool:
    """هل tkinter متاح فعلاً في هذا المفسّر؟ (خادم بلا واجهة لا يملكه)."""
    try:
        import tkinter  # noqa: PLC0415

        return True
    except Exception:
        return False


def ask_yes_no(title: str, message: str, yes_text: str, no_text: str) -> bool:
    """
    سؤال المستخدم بنافذة عربية واضحة (RTL) مع زرّين مسمّيين.

    tkinter غير متاح في نسخ بايثون المدمجة أحياناً، و MessageBoxW الافتراضي
    يعرض أزراراً إنجليزية. لذا: tkinter أولاً، ثم MessageBoxW بنعم/لا.
    """
    if _tk_available():
        try:
            return _ask_with_tk(title, message, yes_text, no_text)
        except Exception as e:
            trace("tk dialog failed: %s" % e)

    try:
        # MB_YESNO | MB_ICONQUESTION | MB_RTLREADING
        result = ctypes.windll.user32.MessageBoxW(
            None,
            "%s\n\n[%s] = نعم    [%s] = لا" % (message, yes_text, no_text),
            title,
            0x04 | 0x20 | 0x00100000,
        )
        return result == 6  # IDYES
    except Exception:
        return False


def _ask_with_tk(title: str, message: str, yes_text: str, no_text: str) -> bool:
    """نافذة سؤال عربية RTL بأزرار مسمّاة. تُعيد إجابة المستخدم."""
    import tkinter as tk  # noqa: PLC0415

    result = {"ok": False}
    root = tk.Tk()
    root.title(title)
    root.resizable(False, False)
    root.attributes("-topmost", True)
    try:
        root.iconify()
        root.deiconify()
    except Exception:
        pass

    frame = tk.Frame(root, padx=22, pady=18)
    frame.pack(fill="both", expand=True)

    label = tk.Label(
        frame,
        text=message,
        justify="right",
        anchor="e",
        wraplength=520,
        font=("Segoe UI", 10),
    )
    label.pack(fill="x")

    buttons = tk.Frame(frame, pady=14)
    buttons.pack(fill="x")

    def _choose(value: bool) -> None:
        result["ok"] = value
        try:
            root.destroy()
        except Exception:
            pass

    tk.Button(
        buttons,
        text=yes_text,
        width=26,
        font=("Segoe UI", 10, "bold"),
        command=lambda: _choose(True),
    ).pack(side="right", padx=6)
    tk.Button(
        buttons,
        text=no_text,
        width=14,
        font=("Segoe UI", 10),
        command=lambda: _choose(False),
    ).pack(side="right", padx=6)

    root.protocol("WM_DELETE_WINDOW", lambda: _choose(False))
    root.update_idletasks()
    try:
        x = (root.winfo_screenwidth() - root.winfo_width()) // 2
        y = (root.winfo_screenheight() - root.winfo_height()) // 3
        root.geometry("+%d+%d" % (max(x, 0), max(y, 0)))
    except Exception:
        pass
    root.mainloop()
    return bool(result["ok"])


def show_info(message: str) -> None:
    """رسالة معلومات عربية (MB_ICONINFORMATION)."""
    try:
        ctypes.windll.user32.MessageBoxW(
            None, message, "YAseen ERP", 0x40 | 0x00100000
        )
    except Exception:
        trace("show_info failed: %s" % message)


def open_runtime_dir() -> bool:
    """فتح مجلد السجلات في مستكشف الملفات. يُعيد نجاح الفتح."""
    for folder in (runtime_dir(), base_dir()):
        try:
            if folder and Path(folder).exists():
                os.startfile(str(folder))
                trace("opened logs folder: %s" % folder)
                return True
        except Exception as e:
            trace("open logs folder failed (%s): %s" % (folder, e))
    return False


def show_error_with_logs(message: str) -> None:
    """
    خطأ حرج مع زرّ «فتح مجلد السجلات».

    صندوق MessageBoxW لا يقبل أزراراً مخصّصة (كانت الرسالة السابقة تحيل
    إلى «الزر أدناه» وهو غير موجود). هنا نافذة tkinter عربية RTL بثلاثة
    أزرار، وإن لم يتوفّر tkinter نرجع إلى MessageBox مع المسار نصاً.
    """
    if not _tk_available():
        try:
            ctypes.windll.user32.MessageBoxW(
                None,
                "%s\n\nمجلد السجلات:\n%s" % (message, runtime_dir()),
                "YAseen ERP",
                0x10 | 0x00100000,
            )
        except Exception:
            trace("show_error_with_logs fallback failed")
        return

    try:
        import tkinter as tk  # noqa: PLC0415
    except Exception:
        trace("show_error_with_logs: tkinter unavailable")
        return

    root = tk.Tk()
    root.title("YAseen ERP")
    root.resizable(False, False)
    root.attributes("-topmost", True)
    frame = tk.Frame(root, padx=22, pady=18)
    frame.pack(fill="both", expand=True)

    tk.Label(
        frame,
        text=message,
        justify="right",
        anchor="e",
        wraplength=560,
        font=("Segoe UI", 10),
    ).pack(fill="x")

    hint = tk.Label(
        frame,
        text="مجلد السجلات:\n%s" % runtime_dir(),
        justify="right",
        anchor="e",
        wraplength=560,
        font=("Segoe UI", 9),
        fg="#555555",
    )
    hint.pack(fill="x", pady=(10, 0))

    buttons = tk.Frame(frame, pady=14)
    buttons.pack(fill="x")

    def _open() -> None:
        if not open_runtime_dir():
            hint.configure(
                text="تعذّر فتح المجلد تلقائياً. انسخ هذا المسار:\n%s"
                % runtime_dir(),
                fg="#A00000",
            )

    tk.Button(
        buttons,
        text="فتح مجلد السجلات",
        width=20,
        font=("Segoe UI", 10),
        command=_open,
    ).pack(side="right", padx=6)
    tk.Button(
        buttons,
        text="إغلاق",
        width=12,
        font=("Segoe UI", 10, "bold"),
        command=root.destroy,
    ).pack(side="right", padx=6)

    root.protocol("WM_DELETE_WINDOW", root.destroy)
    root.update_idletasks()
    try:
        x = (root.winfo_screenwidth() - root.winfo_width()) // 2
        y = (root.winfo_screenheight() - root.winfo_height()) // 3
        root.geometry("+%d+%d" % (max(x, 0), max(y, 0)))
    except Exception:
        pass
    root.mainloop()


# =============================================================================
# نافذة تقدّم تجهيز PostgreSQL
# =============================================================================

class _PgCancelled(Exception):
    """ألغى المستخدم العملية (تنزيل) قبل اكتمالها."""


def _fmt_mb(num_bytes: float) -> str:
    """حجم مقروء بالميغابايت لعدّاد التقدّم."""
    return "%.1f م.ب" % (max(0.0, float(num_bytes)) / (1024.0 * 1024.0))


def _fmt_clock(seconds: float) -> str:
    """الوقت المنقضي بصيغة دقائق:ثوانٍ."""
    total = max(0, int(seconds))
    return "%02d:%02d" % (total // 60, total % 60)


def _fmt_speed(bytes_per_second: float) -> str:
    """
    سرعة التنزيل بوحدة عربية مقروءة.

    الميغابايت أوضح شيء للمستخدم عند 400 ميجابايت، والكيلوبايت أدقّ عند
    اتصال بطيء. لا نُظهر «0.0 م.ب/ث» لأنها تبدو كتوقّف تام.
    """
    bps = max(0.0, float(bytes_per_second))
    if bps >= 1024.0 * 1024.0:
        return "%.1f م.ب/ث" % (bps / (1024.0 * 1024.0))
    if bps >= 1024.0:
        return "%.0f ك.ب/ث" % (bps / 1024.0)
    return "%.0f بايت/ث" % bps


# =============================================================================
# استئناف التنزيل: ملفّ حالة خارج data\ تماماً
# =============================================================================
#
# سبب وجود هذا الملف: مثبّت PostgreSQL نحو 390 م.ب. على اتصال متقطّع،
# إعادة البدء من الصفر في كل مرة تجعل التثبيت شبه مستحيل عملياً. نخزّن
# ما وصلنا إليه ونكمل من هناك عبر ترويسة Range.
#
# موضعه: %LOCALAPPDATA%\YAseenERP\pg_download.json — أي خارج مجلد
# البرنامج وخارج data\ نهائياً، فلا يمسّ عزل قاعدة البيانات بأي شكل.

def _resume_dir() -> Path:
    """مجلّد ملفّات التنزيل المؤقّتة (خارج مجلّد البرنامج و data\\)."""
    base = os.environ.get("LOCALAPPDATA") or tempfile.gettempdir()
    return Path(base) / "YAseenERP"


def _resume_paths() -> tuple:
    """(ملف الحالة، ملف الجزء المنزَّل) — نقطة واحدة للحقيقة."""
    d = _resume_dir()
    return d / "pg_download.json", d / "postgresql-15-windows-x64.exe.part"


def _load_resume_state() -> dict:
    """
    قراءة حالة الاستئناف السابقة، أو قاموس فارغ.

    أي خلل في الملف (تالف، نصف مكتوب، صيغة قديمة) يعني تجاهله والبدء
    من الصفر — لا نُفشل التثبيت أبداً بسبب ملف مؤقّت.
    """
    state_file, _ = _resume_paths()
    try:
        with open(state_file, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        if not isinstance(data, dict):
            return {}
        # البصمة المتوقّعة قد تتغيّر مع ترقية الإصدار؛ الحالة القديمة
        # إذن لا تصلح لأن البايتات تخصّ ملفاً آخر.
        if str(data.get("sha256", "")).lower() != PG_INSTALLER_SHA256.lower():
            return {}
        if str(data.get("url", "")) != PG_INSTALLER_URL:
            return {}
        return data
    except Exception:
        return {}


def _save_resume_state(got: int, total: int) -> None:
    """حفظ التقدّم ذرّياً (ملف مؤقّت ثم استبدال) لتفادي ملف نصف مكتوب."""
    state_file, part_file = _resume_paths()
    try:
        state_file.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "url": PG_INSTALLER_URL,
            "sha256": PG_INSTALLER_SHA256,
            "got": int(got),
            "total": int(total),
            "part": part_file.name,
        }
        tmp = state_file.with_suffix(".json.tmp")
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(payload, fh)
        os.replace(tmp, state_file)
    except Exception:
        pass


def _clear_resume_state() -> None:
    """حذف ملفّي الاستئناف بعد نجاح التنزيل أو عند بدء تنظيف."""
    state_file, part_file = _resume_paths()
    for path in (state_file, part_file):
        try:
            if path.exists():
                path.unlink()
        except Exception:
            pass


# =============================================================================
# VC++ Redistributable x64 — شرط تشغيل psycopg/cryptography على جهاز العميل
# =============================================================================

def sha256_file(path: Path, block: int = 1024 * 1024) -> str:
    """
    بصمة SHA-256 لملف على القرص، أو "" عند تعذّر القراءة.

    تُقرأ بقطع 1 م.ب حتى لا يُحمَّل مثبّت 390 م.ب كاملاً في الذاكرة.
    """
    try:
        digest = hashlib.sha256()
        with open(path, "rb") as fh:
            while True:
                chunk = fh.read(block)
                if not chunk:
                    break
                digest.update(chunk)
        return digest.hexdigest()
    except Exception as e:  # noqa: BLE001
        trace("sha256_file failed for %s: %s" % (path, e))
        return ""

#
# لماذا هذا القسم موجود:
#   حزم psycopg و cryptography تحمل ملفات .pyd مرتبطة بـ vcruntime140.dll
#   و msvcp140.dll. التوزيعة المدمجة في runtime\ تحمل vcruntime140.dll
#   و vcruntime140_1.dll فقط، وليس msvcp140.dll ولا vcruntime140_1d.
#   على جهاز بلا VC++ Redistributable يفشل `import psycopg` بخطأ DLL
#   غامض («The specified module could not be found») ويتوقّف الإقلاع
#   برسالة لا علاقة لها بالسبب الحقيقي.
#
# آليتان بالترتيب:
#   1) ملف مثبّت مرفق بالحزمة (VC_redist.x64.exe بجوار المشغّل) — لا
#      يحتاج إنترنت إطلاقاً. نتحقّق من بصمته قبل التشغيل.
#   2) تنزيل رسمي من aka.ms مع تقدّم واستئناف عند غيابه.
#
# التثبيت صامت تماماً: /install /quiet /norestart، ولا نُعيد التشغيل
# تلقائياً — نُعلم المستخدم فقط، لأن إعادة التشغيل القسرية تُفقد عمله.

VC_REDIST_URL = "https://aka.ms/vs/17/release/vc_redist.x64.exe"
VC_REDIST_SHA256 = (
    "cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b"
)
VC_REDIST_FILE_NAME = "VC_redist.x64.exe"
# رمز 3010 يعني «نجح لكن يلزم إعادة تشغيل». ليس فشلاً.
VC_REDIST_OK_CODES = (0, 3010, 1638)
VC_RUNTIME_REG_KEYS = (
    r"SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64",
    r"SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x64",
)


def vc_redist_installed() -> tuple:
    """
    هل VC++ Redistributable x64 مثبّت؟ → (bool، وصف الإصدار)

    نقرأ مفتاح التسجيل الرسمي (HKLM\\SOFTWARE\\...\\VC\\Runtimes\\x64).
    نتحقّق من القيمتين 64-بت و32-بت لأن برنامج التثبيت يسجّل في الاثنين
    على بعض الإصدارات؛ يكفي أحدهما.
    """
    if os.name != "nt":
        return (True, "غير Windows")
    try:
        import winreg  # noqa: PLC0415
    except Exception:
        return (False, "")

    for sub in VC_RUNTIME_REG_KEYS:
        for hive in (winreg.HKEY_LOCAL_MACHINE, winreg.HKEY_CURRENT_USER):
            try:
                with winreg.OpenKey(hive, sub) as key:
                    installed, _ = winreg.QueryValueEx(key, "Installed")
                    if int(installed) == 1:
                        try:
                            ver, _ = winreg.QueryValueEx(key, "Version")
                        except Exception:
                            ver = ""
                        return (True, str(ver))
            except Exception:
                continue
    return (False, "")


def _runtime_lacks_msvcp() -> bool:
    """
    هل البيئة المدمجة ناقصة مكتبة C++؟ (دليل قاطع بدل التخمين)

    إن كان vcruntime140.dll موجوداً في runtime\\ لكن msvcp140.dll غائب،
    فالجزء الأكثر شيوعاً في فشل الاستيراد هو Redistributable لا المفسّر.
    """
    rt = base_dir() / "runtime"
    if not rt.exists():
        return False
    have_vc = (rt / "vcruntime140.dll").exists()
    have_stl = (rt / "msvcp140.dll").exists()
    return have_vc and not have_stl


def vc_redist_needed() -> bool:
    """
    هل يجب تجهيز VC++ Redistributable قبل تشغيل الخادم؟

    لا نُثبّت شيئاً على جهاز سليم: إن كان المفتاح موجوداً انتهينا. وإن غاب،
    نفحص هل الملفات فعلاً مطلوبة (runtime بلا msvcp140) — فالتوزيعة التي
    تحمل كل مكتباتها لا تحتاج Redistributable أصلاً.
    """
    ok, ver = vc_redist_installed()
    if ok:
        trace("VC++ redistributable present (%s)" % (ver or "unknown"))
        return False
    if not _runtime_lacks_msvcp():
        trace("VC++ redistributable absent but runtime self-contained; skipping")
        return False
    trace("VC++ redistributable missing and runtime lacks msvcp140.dll")
    return True


def _bundled_vc_redist() -> Path | None:
    """ملف مثبّت VC++ المرفق بالحزمة، إن وُجد وبصمته سليمة."""
    for name in (VC_REDIST_FILE_NAME, "vc_redist.x64.exe"):
        p = base_dir() / name
        if not p.exists():
            continue
        actual = sha256_file(p)
        if actual and actual.lower() == VC_REDIST_SHA256:
            return p
        trace("bundled %s rejected: sha256=%s" % (name, actual))
    return None


def _download_vc_redist(dest: Path, channel=None) -> bool:
    """
    تنزيل مثبّت VC++ الرسمي (25 م.ب) مع تقدّم، ثم التحقّق من البصمة.

    لا استئناف هنا عن قصد: الملف صغير، وتعقيد حالة استئناف ثانية لا يستحق
    الخطر. التنزيل من aka.ms يعيد توجيهاً لخدمة مايكروسوفت مباشرة.
    """
    pg_set_phase(PG_PHASE_VC_REDIST, "vc_redist", channel)
    if channel is not None:
        channel.stage("[vc_redist] تنزيل مكوّن تشغيل Microsoft VC++...")
        channel.mode(False)
    try:
        import urllib.request  # noqa: PLC0415

        req = urllib.request.Request(
            VC_REDIST_URL,
            headers={"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"},
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            total = int(resp.headers.get("Content-Length") or 0)
            got = 0
            last_pct = -10
            dest.parent.mkdir(parents=True, exist_ok=True)
            with open(dest, "wb") as fh:
                while True:
                    if channel is not None and channel.cancelled():
                        raise _PgCancelled()
                    chunk = resp.read(PG_DOWNLOAD_CHUNK_BYTES)
                    if not chunk:
                        break
                    fh.write(chunk)
                    got += len(chunk)
                    if channel is not None and total:
                        pct = got * 100 // total
                        if pct - last_pct >= 1:
                            last_pct = pct
                            channel.progress(got, total)
        actual = sha256_file(dest)
        if actual and actual.lower() == VC_REDIST_SHA256:
            trace("vc_redist downloaded and verified (%d bytes)" % got)
            return True
        trace("vc_redist sha mismatch: got=%s want=%s" % (actual, VC_REDIST_SHA256))
        return False
    except _PgCancelled:
        raise
    except Exception as e:  # noqa: BLE001
        trace("vc_redist download failed: %s" % e)
        return False


def ensure_vc_redist(channel=None) -> bool:
    """
    ضمان وجود VC++ Redistributable x64 قبل تشغيل الخادم.

    يعيد True إن كان موجوداً أو ثُبِّت الآن، وFalse عند تعذّره — والمستدعي
    يقرّر: نتجاهل الفشل ونحاول الإقلاع، لأن بعض الأنظمة تعمل بمكتباتها
    الخاصة، ولأن حجب التشغيل كلياً على مكوّن مساعد خطأ أسوأ من خطأ الاستيراد.
    """
    if not vc_redist_needed():
        return True

    installer = _bundled_vc_redist()
    if installer is None:
        if channel is not None:
            channel.log("مكوّن VC++ غير مثبّت — يُنزَّل من مايكروسوفت.")
        target = _resume_dir() / VC_REDIST_FILE_NAME
        if not _download_vc_redist(target, channel):
            trace("vc_redist unavailable; continuing without it")
            return False
        installer = target
    elif channel is not None:
        channel.log("مكوّن VC++ غير مثبّت — يُثبَّت من الملف المرفق بالحزمة.")

    if channel is not None:
        channel.stage("[vc_redist] تثبيت مكوّن تشغيل Microsoft VC++...")
        channel.mode(False)
        channel.set_cancelable(False)
    rc = _run_installer(
        installer,
        ["/install", "/quiet", "/norestart"],
        channel,
        tool="vc_redist",
        phase=PG_PHASE_VC_REDIST,
        # مكوّن مساعد: مهلة أقصر بكثير من PostgreSQL، فإن تعلّق لا يُعطّل
        # التشغيل كله 30 دقيقة (يُتجاهل فشله أصلاً ويكمل الإقلاع).
        timeout=VC_REDIST_TIMEOUT_SECONDS,
    )
    trace("vc_redist installer rc=%s" % rc)
    if rc in VC_REDIST_OK_CODES:
        ok, ver = vc_redist_installed()
        if channel is not None:
            channel.log("تم تجهيز مكوّن VC++ (%s)." % (ver or "ok"))
            channel.set_cancelable(True)
        return True
    if channel is not None:
        channel.log("تحذير: تعذّر تثبيت مكوّن VC++ (رمز %s)." % rc)
        channel.set_cancelable(True)
    return False


def _launcher_dark() -> bool:
    """
    هل نظام Windows في الوضع الداكن؟ (لتوافق لون نافذة التقدّم)

    القراءة من سجل المستخدم؛ أي فشل يعني الوضع الفاتح الافتراضي.
    """
    try:
        import winreg  # noqa: PLC0415

        path = r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path) as key:
            value, _ = winreg.QueryValueEx(key, "AppsUseLightTheme")
            return int(value) == 0
    except Exception:
        return False


def _palette(dark: bool) -> dict:
    """ألوان نافذة التقدّم: نسختان متطابقتان في التباين للوضعين."""
    if dark:
        return {
            "bg": "#1b1f24", "panel": "#232930", "fg": "#e6ecf3",
            "sub": "#93a1b1", "border": "#39424e", "accent": "#2aa97d",
            "warn": "#ff8f7f", "log_bg": "#15181d", "log_fg": "#9fb0c0",
            "btn": "#2f3742",
        }
    return {
        "bg": "#f6f8fa", "panel": "#ffffff", "fg": "#161b22",
        "sub": "#5c6979", "border": "#d5dbe3", "accent": "#0e7a5b",
        "warn": "#b3261e", "log_bg": "#f1f4f8", "log_fg": "#4a5666",
        "btn": "#e8ecf1",
    }


class _ProgressChannel:
    """
    جسر آمن بين خيط العمل ونافذة التقدّم.

    tkinter ليس آمناً للاستدعاء من أكثر من خيط، لذا خيط العمل لا يلمس أي
    عنصر واجهة إطلاقاً: يضع رسائل في طابور، والنافذة تستهلكها من الخيط
    الرئيسي عبر after(). هذا ما يمنع تجمّد النافذة ورسالة «لا يستجيب».
    """

    def __init__(self) -> None:
        self._queue = queue.Queue()
        self._cancel = threading.Event()
        self._cancelable = True

    # --- يُستدعى من الخيط الرئيسي فقط ---
    def request_cancel(self) -> None:
        if self._cancelable:
            self._cancel.set()

    def drain(self) -> list:
        """كل الرسائل المتراكمة منذ آخر نبضة (بلا انتظار)."""
        items = []
        while True:
            try:
                items.append(self._queue.get_nowait())
            except queue.Empty:
                return items

    # --- يُستدعى من خيط العمل فقط ---
    def _put(self, kind: str, *payload) -> None:
        self._queue.put((kind,) + payload)

    def stage(self, text: str) -> None:
        self._put("stage", text)

    def mode(self, determinate: bool) -> None:
        self._put("mode", determinate)

    def progress(self, got: int, total: int, speed: float = 0.0) -> None:
        """تقدّم التنزيل: الحجم المنزَّل، الكلّي (0 = غير معروف)، السرعة."""
        self._put("progress", got, total, speed)

    def log(self, text: str) -> None:
        self._put("log", text)

    def set_cancelable(self, allowed: bool) -> None:
        """التثبيت الصامت لا يُلغى بأمان — فتُعطَّل زرّ الإلغاء مع توضيح."""
        self._cancelable = allowed
        self._put("cancelable", allowed)

    def finish(self, status: str, message: str) -> None:
        self._put("finished", status, message)

    def cancelled(self) -> bool:
        return self._cancel.is_set()


class _PgProgressDialog:
    """
    نافذة تقدّم عربية RTL لتجهيز PostgreSQL (تنزيل / تحقق / تثبيت).

    كل العمل الشبكي والتثبيت يجري في خيط خلفي؛ الخيط الرئيسي يدير الواجهة
    فقط عبر after() كل 120 مللي ثانية، فلا تتجمّد النافذة أبداً.
    """

    def __init__(self, heading: str, subheading: str) -> None:
        import tkinter as tk  # noqa: PLC0415
        from tkinter import ttk  # noqa: PLC0415

        self._tk = tk
        self._colors = _palette(_launcher_dark())
        self._result = (PG_RESULT_CANCELLED, "")
        self._worker = None
        self._channel = None
        self._finished = False
        self._cancelable = True
        self._poll_id = None
        self._close_id = None
        self._determinate = False
        self._got = 0
        self._total = 0
        self._speed = 0.0
        self._t0 = time.time()
        self._log_lines = []
        self._log_open = False
        self._phase_id = ""

        c = self._colors
        root = tk.Tk()
        self.root = root
        root.title(heading)
        root.configure(bg=c["bg"])
        root.resizable(False, False)
        try:
            root.attributes("-topmost", True)
            root.iconify()
            root.deiconify()
        except Exception:
            pass

        style = ttk.Style(root)
        try:
            style.theme_use("clam")  # يسمح بتلوين شريط التقدّم في الوضعين
        except Exception:
            pass
        style.configure(
            "YAseen.Horizontal.TProgressbar",
            troughcolor=c["panel"],
            background=c["accent"],
            bordercolor=c["border"],
            lightcolor=c["accent"],
            darkcolor=c["accent"],
            thickness=16,
        )

        main = tk.Frame(root, bg=c["bg"], padx=24, pady=20)
        main.pack(fill="both", expand=True)

        tk.Label(
            main, text=heading, bg=c["bg"], fg=c["fg"],
            font=("Segoe UI", 13, "bold"), anchor="e", justify="right",
        ).pack(fill="x")

        tk.Label(
            main, text=subheading, bg=c["bg"], fg=c["sub"],
            font=("Segoe UI", 9), anchor="e", justify="right", wraplength=540,
        ).pack(fill="x", pady=(4, 14))

        self._status = tk.Label(
            main, text="جارٍ التحضير...", bg=c["bg"], fg=c["accent"],
            font=("Segoe UI", 10, "bold"), anchor="e", justify="right",
            wraplength=540,
        )
        self._status.pack(fill="x", pady=(0, 8))

        # سطر المرحلة: يعرض معرّف المرحلة الصريح (download/sha256/install/...)
        # بجانب اسمها العربي. عند التعليق يعرف المستخدم فوراً أين توقّف
        # التجهيز بدل عدّاد زمني يدور بلا معنى.
        self._phase_line = tk.Label(
            main, text="المرحلة: —", bg=c["bg"], fg=c["sub"],
            font=("Consolas", 9), anchor="e", justify="right",
        )
        self._phase_line.pack(fill="x", pady=(0, 8))

        self._bar = ttk.Progressbar(
            main, style="YAseen.Horizontal.TProgressbar",
            mode="indeterminate", length=540,
        )
        self._bar.pack(fill="x")
        self._bar.start(14)

        self._counter = tk.Label(
            main, text="", bg=c["bg"], fg=c["sub"],
            font=("Segoe UI", 9), anchor="e", justify="right",
        )
        self._counter.pack(fill="x", pady=(6, 8))

        # حاوية السجل: سطر أخير عند الطيّ، وصندوق قراءة عند الفتح
        self._log_slot = tk.Frame(main, bg=c["bg"])
        self._log_slot.pack(fill="x")

        self._last_line = tk.Label(
            self._log_slot, text="", bg=c["bg"], fg=c["log_fg"],
            font=("Segoe UI", 8), anchor="e", justify="right", wraplength=540,
        )
        self._last_line.pack(fill="x")

        self._log_frame = tk.Frame(
            self._log_slot, bg=c["panel"],
            highlightthickness=1, highlightbackground=c["border"],
        )
        text = tk.Text(
            self._log_frame, height=7, bg=c["log_bg"], fg=c["log_fg"],
            font=("Consolas", 8), relief="flat", wrap="word", bd=0,
            padx=8, pady=6, state="disabled",
        )
        scroll = tk.Scrollbar(self._log_frame, command=text.yview)
        text.configure(yscrollcommand=scroll.set)
        scroll.pack(side="left", fill="y")
        text.pack(side="right", fill="both", expand=True)
        self._log_text = text

        self._toggle_btn = tk.Button(
            main, text="عرض السجل ▾", command=self._toggle_log,
            bg=c["bg"], fg=c["sub"], activebackground=c["bg"],
            activeforeground=c["fg"], relief="flat", bd=0,
            highlightthickness=0, font=("Segoe UI", 8, "underline"),
            cursor="hand2",
        )
        self._toggle_btn.pack(anchor="e", pady=(6, 0))

        # منطقة الخطأ — تظهر عند الفشل فقط
        self._error = tk.Label(
            main, text="", bg=c["bg"], fg=c["warn"],
            font=("Segoe UI", 9), anchor="e", justify="right", wraplength=540,
        )

        buttons = tk.Frame(main, bg=c["bg"])
        buttons.pack(fill="x", pady=(16, 0))

        self._cancel_btn = tk.Button(
            buttons, text="إلغاء", command=self._on_cancel, width=12,
            bg=c["btn"], fg=c["fg"], activebackground=c["border"],
            activeforeground=c["fg"], relief="flat", bd=0,
            highlightthickness=0, font=("Segoe UI", 9),
            cursor="hand2", disabledforeground=c["sub"],
        )
        self._cancel_btn.pack(side="right", padx=(0, 8))

        self._retry_btn = tk.Button(
            buttons, text="إعادة المحاولة", command=self._on_retry, width=16,
            bg=c["accent"], fg="#ffffff", activebackground=c["accent"],
            activeforeground="#ffffff", relief="flat", bd=0,
            highlightthickness=0, font=("Segoe UI", 9, "bold"),
            cursor="hand2",
        )

        self._logs_btn = tk.Button(
            buttons, text="فتح مجلد السجلات", command=self._open_logs,
            width=18, bg=c["btn"], fg=c["fg"], activebackground=c["border"],
            activeforeground=c["fg"], relief="flat", bd=0,
            highlightthickness=0, font=("Segoe UI", 9),
            cursor="hand2",
        )

        root.protocol("WM_DELETE_WINDOW", self._on_cancel)
        root.update_idletasks()
        self._fit_window(anchor_center=True)

    def _fit_window(self, anchor_center: bool = False) -> None:
        """
        ضبط ارتفاع النافذة على ما يتطلّبه محتواها فعلاً.

        الخلل السابق: كانت النافذة تُقاس مرة واحدة عند الإنشاء وتُثبَّت
        geometry نهائياً، ثم تُمنع من التكبير (resizable(0, 0)). وعند فتح
        السجل يزيد المحتوى ~105 بكسل، فلا يجد pack مساحة، فيقتطع آخر عنصر
        في main — وهو زر «إخفاء السجل» — فيصير غير مرئي وغير قابل للضغط.
        النتيجة: السجل يُفتح ولا يُطوى أبداً.

        الحل: بعد كل تغيير في التخطيط نعيد حساب المطلوب ونُطبّقه، مع سقف
        لارتفاع الشاشة (خصم شريط المهام) حتى لا تخرج النافذة عن الشاشة
        على دقّات العرض الصغيرة.
        """
        try:
            self.root.update_idletasks()
            width = max(self.root.winfo_reqwidth(), 600)
            height = self.root.winfo_reqheight()

            screen_h = self.root.winfo_screenheight()
            # اترك هامشاً لشريط المهام؛ لا نريد نافذة تتجاوز الشاشة.
            max_h = max(screen_h - 120, 320)
            height = min(height, max_h)

            if anchor_center:
                x = (self.root.winfo_screenwidth() - width) // 2
                y = (screen_h - height) // 3
            else:
                # حافظ على الموضع الحالي عند إعادة الضبط.
                x = self.root.winfo_x()
                y = self.root.winfo_y()
                # لا تدع النافذة تخرج من أسفل الشاشة بعد التمدّد.
                if y + height > screen_h - 40:
                    y = max(screen_h - height - 60, 0)
            self.root.geometry("%dx%d+%d+%d" % (width, height, max(x, 0), max(y, 0)))
        except Exception:
            pass

    # ------------------------------------------------------------------ سجل
    def _toggle_log(self) -> None:
        """
        طيّ/فتح منطقة السجل.

        الأهم هنا استدعاء _fit_window بعد تغيير التخطيط: بدونه يبقى الزر
        مقصوصاً خارج النافذة بعد الفتح فلا يمكن طيّ السجل — وهو الخلل
        المُبلَّغ عنه. نُعيد الضبط في الحالتين (فتح وطيّ) لأن الارتفاع
        يتغيّر في الاتجاهين.
        """
        self._log_open = not self._log_open
        if self._log_open:
            self._last_line.pack_forget()
            self._log_frame.pack(fill="both", expand=True, pady=(4, 0))
            self._toggle_btn.configure(text="إخفاء السجل ▴")
            self._fill_log_text()
        else:
            self._log_frame.pack_forget()
            self._last_line.pack(fill="x")
            self._toggle_btn.configure(text="عرض السجل ▾")
        self._fit_window()

    def _fill_log_text(self) -> None:
        """
        يملأ منطقة السجل بكل ما ورد حتى الآن.

        السطور كانت تُضاف إلى self._log_lines فقط أثناء إغلاق السجل (لأن
        _append_log يتوقّف عند not _log_open). فإذا فُتح السجل متأخراً ظهر
        فارغاً وضاعت رسائل التنزيل السابقة — وهي بالضبط ما يريده المستخدم
        عند الضغط على «عرض السجل». نُعيد بناء المحتوى عند كل فتح.
        """
        try:
            widget = self._log_text
            widget.configure(state="normal")
            widget.delete("1.0", "end")
            for line in self._log_lines[-400:]:
                widget.insert("end", line + "\n")
            widget.see("end")
            widget.configure(state="disabled")
        except Exception:
            pass

    def _append_log(self, text: str) -> None:
        line = (text or "").strip()
        if not line:
            return
        self._log_lines.append(line)
        if len(self._log_lines) > 400:
            self._log_lines = self._log_lines[-400:]
        self._last_line.configure(text=line[:160])
        if not self._log_open:
            return
        widget = self._log_text
        try:
            widget.configure(state="normal")
            widget.insert("end", line + "\n")
            if int(widget.index("end-1c").split(".")[0]) > 400:
                widget.delete("1.0", "2.0")
            widget.see("end")
            widget.configure(state="disabled")
        except Exception:
            pass

    # --------------------------------------------------------------- الواجهة
    def _set_mode(self, determinate: bool) -> None:
        if determinate == self._determinate:
            return
        self._determinate = determinate
        if determinate:
            self._bar.stop()
            self._bar.configure(mode="determinate", maximum=100, value=0)
        else:
            self._bar.configure(mode="indeterminate")
            self._bar.start(14)

    def _refresh_counter(self) -> None:
        """
        تحديث سطر العدّاد: النسبة والحجم والسرعة والوقت (كل نبضة).

        ثلاث حالات مختلفة عمداً:
        - حجم كلّي معروف  → «45%  ·  180.2 م.ب من 396.5 م.ب  ·  12.4 م.ب/ث  ·  مضى 01:12»
        - حجم كلّي مجهول  → «180.2 م.ب  ·  12.4 م.ب/ث  ·  مضى 01:12» بلا نسبة كاذبة
        - قبل وصول بيانات → «مضى 00:03»
        السرعة تُخفى إن كانت صفراً كي لا يظهر «0.0 م.ب/ث» الذي يوهم بالتوقّف.
        """
        elapsed = _fmt_clock(time.time() - self._t0)
        speed_txt = ""
        if self._speed >= 1024.0:
            speed_txt = "   ·   %s" % _fmt_speed(self._speed)

        if self._determinate and self._total > 0:
            frac = min(max(self._got / float(self._total), 0.0), 1.0)
            self._bar.configure(value=frac * 100.0)
            self._counter.configure(
                text="%d%%   ·   %s من %s%s   ·   مضى %s"
                % (
                    int(frac * 100),
                    _fmt_mb(self._got),
                    _fmt_mb(self._total),
                    speed_txt,
                    elapsed,
                )
            )
        elif self._got:
            # لا نسبة ممكنة بلا حجم كلّي — نعرض الحجم والسرعة والوقت بصدق.
            self._counter.configure(
                text="%s%s   ·   مضى %s"
                % (_fmt_mb(self._got), speed_txt, elapsed)
            )
        else:
            self._counter.configure(text="مضى %s" % elapsed)

    def _apply(self, item) -> None:
        """تنفيذ رسالة واحدة من خيط العمل (في الخيط الرئيسي)."""
        kind = item[0]
        if kind == "stage":
            text = str(item[1] or "")
            # بادئة [phase_id] تحمل معرّف المرحلة؛ نعرضها في سطر المرحلة
            # منفصلاً ونترك نص الحالة نظيفاً بلا الأقواس.
            if text.startswith("[") and "]" in text:
                pid, _, rest = text[1:].partition("]")
                self._phase_id = pid.strip()
                self._phase_line.configure(
                    text="المرحلة: %s   ·   %s" % (pid.strip(), rest.strip())
                )
                self._status.configure(text=rest.strip() or text)
            else:
                self._status.configure(text=text)
        elif kind == "mode":
            self._set_mode(bool(item[1]))
        elif kind == "progress":
            self._got, self._total = int(item[1]), int(item[2])
            if len(item) > 3:
                try:
                    self._speed = float(item[3])
                except Exception:
                    self._speed = 0.0
            # الشريط المحدَّد يلزمه حجم كلّي؛ إن وُصل الحجم متأخّراً
            # (استئناف أو Content-Range) نُصحّح الوضع تلقائياً.
            if self._total > 0 and not self._determinate:
                self._set_mode(True)
            elif self._total <= 0 and self._determinate:
                self._set_mode(False)
        elif kind == "log":
            self._append_log(item[1])
        elif kind == "cancelable":
            self._apply_cancelable(bool(item[1]))
        elif kind == "finished":
            self._on_finished(item[1], item[2])

    def _apply_cancelable(self, allowed: bool) -> None:
        self._cancelable = allowed
        if self._finished:
            return
        self._cancel_btn.configure(state="normal" if allowed else "disabled")

    def _poll(self) -> None:
        """نبضة الواجهة: تفرّغ الطابور ثم تُعيد جدولة نفسها."""
        self._poll_id = None
        try:
            for item in self._channel.drain():
                self._apply(item)
        except Exception:
            pass
        if self._finished:
            return
        try:
            self._refresh_counter()
        except Exception:
            pass
        try:
            self._poll_id = self.root.after(120, self._poll)
        except Exception:
            pass

    # ----------------------------------------------------------------- أحداث
    def _on_cancel(self) -> None:
        if self._finished:
            self._destroy()
            return
        if not self._cancelable:
            self._error.configure(
                text=(
                    "لا يمكن الإلغاء الآمن أثناء التثبيت الصامت — إيقافه في\n"
                    "منتصفه قد يترك PostgreSQL مثبَّتاً جزئياً. يُرجى الانتظار."
                )
            )
            self._error.pack(fill="x", pady=(12, 0))
            return
        self._cancelable = False
        self._channel.request_cancel()
        self._status.configure(text="جارٍ الإلغاء...")
        self._cancel_btn.configure(state="disabled")

    def _on_retry(self) -> None:
        self._retry_btn.pack_forget()
        self._logs_btn.pack_forget()
        self._error.pack_forget()
        self._start()

    def _on_finished(self, status: str, message: str) -> None:
        self._finished = True
        self._result = (status, message)
        try:
            self._bar.stop()
        except Exception:
            pass

        if status == PG_RESULT_OK:
            self._status.configure(
                text="تم تثبيت PostgreSQL بنجاح ✅", fg=self._colors["accent"]
            )
            # نُثبّت الشريط على الاكتمال بدل تركه على آخر قيمة رُسمت.
            # نبضة _poll تتوقّف عند _finished، فآخر رسالة progress قد
            # تصل مع رسالة النهاية ولا يُعاد رسم الشريط بعدها.
            elapsed = _fmt_clock(time.time() - self._t0)
            if self._determinate and self._total > 0:
                try:
                    self._bar.configure(value=100)
                except Exception:
                    pass
                self._counter.configure(
                    text="100%%   ·   %s من %s   ·   مضى %s"
                    % (_fmt_mb(self._total), _fmt_mb(self._total), elapsed)
                )
            else:
                self._counter.configure(text="مضى %s" % elapsed)
            self._cancel_btn.configure(text="إغلاق", command=self._destroy)
            self._close_id = self.root.after(1200, self._destroy)
            return

        if status == PG_RESULT_CANCELLED:
            self._destroy()
            return

        # ------------------------------------------------------------------
        # فشل: هنا كان الخلل الذي رآه المستخدم — عدّاد زمني يواصل العدّ
        # فوق رسالة الخطأ. نبضة _poll تتوقّف عند _finished=True، فلا
        # يُعاد رسم العدّاد بعد الآن، لكن آخر قيمة مرسومة تبقى ظاهرة
        # («مضى 12:04» مثلاً) فتوهم بأن شيئاً ما زال يعمل ويعمل. نمسحه
        # صراحةً ونُفرغ الشريط، ثم نعرض المرحلة والأداة ورمز الخروج.
        # ------------------------------------------------------------------
        self._status.configure(
            text="تعذّر إكمال تثبيت PostgreSQL", fg=self._colors["warn"]
        )
        # العدّاد المضلّل يُمسح كلياً؛ لم يبقَ ما يُقاس.
        try:
            self._counter.configure(text="")
        except Exception:
            pass
        try:
            self._bar.configure(mode="determinate", value=0)
        except Exception:
            pass
        try:
            self._bar.stop()
        except Exception:
            pass
        self._error.configure(
            text=message or "حدث خطأ غير متوقّع. راجع السجل للتفاصيل."
        )
        self._error.pack(fill="x", pady=(12, 0))
        self._cancel_btn.configure(text="إغلاق", command=self._destroy)
        self._retry_btn.pack(side="right", padx=(0, 8))
        # زر فتح السجلات ضروري هنا تحديداً: المستخدم لا يعرف أن السجلات
        # في مجلدين مختلفين (pg_install.log بجوار المشغّل، launcher.log في
        # %PROGRAMDATA%\YAseenERP)، فيفتح الزر المجلد الصحيح مباشرة.
        self._logs_btn.pack(side="right", padx=(0, 8))
        try:
            self._fit_window(anchor_center=False)
        except Exception:
            pass

    def _open_logs(self) -> None:
        """فتح مجلد السجلات في مستكشف الملفات (مع ذكر المسار في السجل)."""
        opened = []
        for folder in (runtime_dir(), base_dir()):
            try:
                if folder and Path(folder).exists():
                    os.startfile(str(folder))
                    opened.append(str(folder))
            except Exception as e:
                trace("open logs folder failed (%s): %s" % (folder, e))
        if not opened:
            # لا مجلد قابل للفتح: نُظهر المسارات نصاً بدل فشل صامت.
            self._error.configure(
                text="تعذّر فتح مجلد السجلات.\n"
                     "pg_install.log: %s\nlauncher.log: %s"
                     % (pg_install_log_path(), _launcher_log_path())
            )
            self._error.pack(fill="x", pady=(12, 0))

    # ------------------------------------------------------------- التشغيل
    def _thread_main(self, channel: _ProgressChannel) -> None:
        """خيط العمل: يشغّل المهمة ويُبلّغ النتيجة (بلا لمس tkinter)."""
        try:
            status, message = self._worker(channel)
        except _PgCancelled:
            status, message = PG_RESULT_CANCELLED, ""
        except Exception as exc:  # noqa: BLE001
            trace("pg provisioning worker crashed: %r" % (exc,))
            status, message = PG_RESULT_FAILED, str(exc)
        channel.finish(status, message)

    def _start(self) -> None:
        self._finished = False
        self._cancelable = True
        self._determinate = False
        self._got = 0
        self._total = 0
        self._speed = 0.0
        self._t0 = time.time()
        self._log_lines = []
        try:
            self._log_text.configure(state="normal")
            self._log_text.delete("1.0", "end")
            self._log_text.configure(state="disabled")
        except Exception:
            pass
        self._last_line.configure(text="")
        self._status.configure(text="جارٍ التحضير...", fg=self._colors["accent"])
        self._phase_id = ""
        self._phase_line.configure(text="المرحلة: —")
        self._counter.configure(text="")
        self._bar.configure(mode="indeterminate")
        self._bar.start(14)
        self._cancel_btn.configure(
            text="إلغاء", state="normal", command=self._on_cancel
        )
        self._channel = _ProgressChannel()
        threading.Thread(
            target=self._thread_main, args=(self._channel,), daemon=True
        ).start()
        self._poll_id = self.root.after(120, self._poll)

    def _destroy(self) -> None:
        # إلغاء النبضة المجدولة أولاً: بدونها يطلق Tk نداءً على نافذة
        # مُدمَّرة فيرتفع TclError ("invalid command name ..._poll").
        if self._close_id is not None:
            try:
                self.root.after_cancel(self._close_id)
            except Exception:
                pass
            self._close_id = None
        if self._poll_id is not None:
            try:
                self.root.after_cancel(self._poll_id)
            except Exception:
                pass
            self._poll_id = None
        try:
            self._bar.stop()
        except Exception:
            pass
        try:
            self.root.destroy()
        except Exception:
            pass

    def run(self, worker) -> tuple:
        """يفتح النافذة ويشغّل worker في خيط خلفي. يعيد (الحالة، الرسالة)."""
        self._worker = worker
        self._start()
        self.root.mainloop()
        return self._result


def _provision_with_dialog(password: str, port: int, settings: dict) -> tuple:
    """
    تجهيز PostgreSQL كاملاً داخل نافذة تقدّم حيّة.

    المراحل المُبلَّغ عنها بالترتيب:
      1) جاري التنزيل...                (شريط محدَّد إن توفّر Content-Length)
      2) التحقق من سلامة الملف (SHA-256)...   (شريط غير محدَّد)
      3) جاري تثبيت PostgreSQL بصمت...       (غير محدَّد، الإلغاء معطَّل)
      4) انتظار جاهزية الخدمة → توليد كلمة السر وتهيئة .env...

    عند غياب tkinter نُكمل بلا نافذة بدل إفشال التثبيت.
    """
    host = settings["host"]

    def worker(channel) -> tuple:
        status = install_postgres(password, port, channel)
        if status == PG_RESULT_CANCELLED:
            return PG_RESULT_CANCELLED, ""
        if status != PG_RESULT_OK:
            # الرسالة العامة القديمة («فشل تنزيل أو تثبيت») لا تُشخّص شيئاً.
            # نعرض المرحلة الفعلية والأداة التالفة من الحالة الحيّة، فيعرف
            # المستخدم بالضبط أين تعطّل التجهيز وأي أداة فشلت.
            st = pg_phase()
            return PG_RESULT_FAILED, pg_failure_message(
                st.get("tool") or "",
                st.get("phase") or "",
                rc=st.get("rc"),
                timed_out=bool(st.get("timed_out")),
                note=(
                    "تحقّق من اتصال الإنترنت، أو ثبّت PostgreSQL 15 يدوياً من:\n"
                    "%s" % PG_INSTALLER_URL
                ),
            )

        channel.set_cancelable(False)
        channel.mode(False)
        pg_set_phase(PG_PHASE_SERVICE, PG_TOOL_EDB, channel)
        if not wait_pg_ready(host, port, seconds=60):
            channel.log("تحذير: الخدمة لم تفتح المنفذ %s بعد." % port)

        pg_set_phase(PG_PHASE_CONFIG, PG_TOOL_EDB, channel)
        _persist_fresh_credentials(settings, password)
        channel.log("حُفظت بيانات الاتصال في .env")
        return PG_RESULT_OK, ""

    if not _tk_available():
        trace("tkinter unavailable; provisioning without progress window")
        return worker(_ProgressChannel())

    try:
        dialog = _PgProgressDialog(
            "YAseen ERP — تجهيز قاعدة البيانات",
            "يُنزّل PostgreSQL 15 ويُثبّته تلقائياً على هذا الجهاز.\n"
            "لا تُغلق هذه النافذة حتى ينتهي التثبيت.",
        )
    except Exception as e:  # noqa: BLE001
        trace("progress dialog failed to open: %s" % e)
        return worker(_ProgressChannel())

    return dialog.run(worker)


def _winget_available() -> str | None:
    """مسار winget إن توفّر (يبحث في PATH وفي مجلد WindowsApps)."""
    found = shutil.which("winget")
    if found:
        return found
    local = os.environ.get("LOCALAPPDATA")
    if local:
        candidate = (
            Path(local)
            / "Microsoft"
            / "WindowsApps"
            / "winget.exe"
        )
        if candidate.exists():
            return str(candidate)
    return None


def _kill_tree(pid: int) -> None:
    """
    إنهاء شجرة عمليات كاملة (taskkill /T) — لا العملية الجذرية وحدها.

    winget يُشغّل مثبّت MSI/MSIX كعملية فرعية. قتل winget وحده يترك
    المثبّت الفرعي حيّاً يحتفظ بمقبض أنبوب الخرج، فيبقى خيط القراءة
    معلّقاً إلى الأبد — وهو بالضبط سبب التعليق الذي نُصلحه هنا.
    """
    if not pid:
        return
    try:
        if os.name == "nt":
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(pid)],
                capture_output=True,
                timeout=15,
                creationflags=NO_WINDOW,
            )
        else:
            os.kill(pid, 9)
    except Exception as e:
        trace("kill tree failed for pid=%s: %s" % (pid, e))


def _run_installer(
    exe: Path,
    args: list,
    channel=None,
    timeout=None,
    tool: str = "",
    phase: str = "",
    cancelable: bool = False,
) -> int:
    """
    تشغيل مثبّت (EDB أو winget) في وضع صامت وإرجاع رمز الخروج.

    أسباب التعليق الثلاثة التي عولجت هنا — كلها كانت موجودة في النسخة
    السابقة، ومجموعها هو ما جعل winget يتوقّف 1800 ثانية بلا أي تقدّم:

    1) **stdin لم يُحوَّل** (السبب الجذري): كان Popen بلا stdin، فيرث
       المثبّت مقبض إدخال غير صالح أو معلّق. winget عندها ينتظر موافقة
       ترخيص/مصدر تفاعلية لا تأتي أبداً، و`--silent` لا تُغني عنها لأن
       بعض إصدارات winget تسأل عن قبول المصدر قبل الصمت. الحل:
       stdin=DEVNULL صراحةً، مع مفاتيح القبول الصامت في الوسائط.

    2) **دمج stderr في stdout** بأمر `STDOUT`: يخلط تشخيص winget برسائل
       المثبّت فيضيع السبب. الحل: أنبوبان منفصلان وخيط قراءة لكل منهما،
       ووسم كل سطر بمصدره في السجل.

    3) **الانتظار على مقبض أنبوب ترثه العمليات الفرعية**: كان
       reader.join(3.0) ثم مقبض يبقى مفتوحاً. هنا عند المهلة أو الإلغاء
       نُنهي الشجرة كاملةً بـ taskkill /T ثم نُغلق الأنابيب، فلا يبقى
       خيط قراءة معلّقاً ولا مقبض مفتوحاً.

    المهلة والإلغاء:
      • `timeout` بالثواني (افتراضياً PG_INSTALL_TIMEOUT_SECONDS).
      • `cancelable=True` يجعل الحلقة تستجيب لطلب الإلغاء من الواجهة.
      • عند تجاوز المهلة أو الإلغاء تُنهى الشجرة ويُعاد -1، مع
        تسجيل TIMEOUT/CANCELLED صراحةً في pg_install.log.

    نبضة حياة: كل PG_INSTALL_HEARTBEAT_SECONDS تُكتب نبضة في السجل
    وتُبلَّغ للواجهة، فيظهر أن العملية حيّة والمرحلة معروفة حتى لو لم
    يُخرج المثبّت أي سطر لعشر دقائق.
    """
    cmd = [str(exe)] + args
    limit = timeout if timeout is not None else PG_INSTALL_TIMEOUT_SECONDS
    tool = tool or (exe.name or "installer")
    phase = phase or PG_PHASE_INSTALL

    trace(
        "installer start: tool=%s phase=%s timeout=%ss cmd=%s ..."
        % (tool, phase, limit, " ".join(cmd[:3]))
    )
    _pg_log_line(
        "RUN %s | phase=%s | timeout=%ss | %s"
        % (tool, phase, limit, " ".join(cmd))
    )
    if channel is not None:
        channel.log("تشغيل %s (المرحلة: %s، المهلة: %d دقيقة)"
                    % (tool, pg_phase_label(phase), max(1, limit // 60)))

    out_lines: list = []
    err_lines: list = []

    def _reader(stream, sink: list, tag: str) -> None:
        """
        قراءة أنبوب واحد سطراً بسطر (خيط مستقل، لا يعطّل المهلة).

        winget يكتب تقدّمه بـ \\r على نفس السطر، لذا نقسم على \\r و\\n معاً
        وإلا ظهر السطر كاملاً مرة واحدة في النهاية بدل تقدّم حيّ.
        """
        try:
            for raw in stream:
                for piece in (raw or "").replace("\r", "\n").split("\n"):
                    line = piece.strip()
                    if not line:
                        continue
                    sink.append(line)
                    if len(sink) > 400:
                        del sink[:-400]
                    if channel is not None:
                        prefix = "" if tag == "out" else "[stderr] "
                        channel.log(prefix + line)
        except Exception:
            pass

    try:
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,   # السبب الجذري للتعليق — انظر أعلاه
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,     # الأنبوبان منفصلان عمداً
            text=True,
            errors="ignore",
            bufsize=1,
            creationflags=NO_WINDOW,
        )
    except Exception as e:
        trace("installer failed to start: %s" % e)
        _write_install_log(exe, args, -1, "EXCEPTION: %r" % (e,))
        return -1

    readers = []
    if proc.stdout is not None:
        readers.append(
            threading.Thread(
                target=_reader, args=(proc.stdout, out_lines, "out"), daemon=True
            )
        )
    if proc.stderr is not None:
        readers.append(
            threading.Thread(
                target=_reader, args=(proc.stderr, err_lines, "err"), daemon=True
            )
        )
    for r in readers:
        r.start()

    rc = -1
    timed_out = False
    cancelled = False
    try:
        deadline = time.time() + limit
        next_beat = time.time() + PG_INSTALL_HEARTBEAT_SECONDS
        while True:
            rc = proc.poll()
            if rc is not None:
                break
            if time.time() >= deadline:
                timed_out = True
                break
            if cancelable and channel is not None and channel.cancelled():
                cancelled = True
                break
            now = time.time()
            if now >= next_beat:
                next_beat = now + PG_INSTALL_HEARTBEAT_SECONDS
                beat = (
                    "ما زال %s يعمل في مرحلة «%s» — مضى %s (بلا خرج جديد)."
                    % (tool, pg_phase_label(phase), _fmt_clock(time.time() - (deadline - limit)))
                )
                trace("installer heartbeat: %s" % beat)
                _pg_log_line("BEAT %s | phase=%s | %s" % (tool, phase, beat))
                if channel is not None:
                    channel.log(beat)
            time.sleep(0.25)
    except Exception as e:
        trace("installer wait failed: %s" % e)

    if timed_out or cancelled:
        why = "TIMEOUT" if timed_out else "CANCELLED"
        trace("installer %s after %ss (pid=%s)" % (why, limit, proc.pid))
        _pg_log_line(
            "%s %s | phase=%s | after %ss" % (why, tool, phase, limit)
        )
        _kill_tree(proc.pid)   # الشجرة كاملة — وإلا بقي مقبض الأنبوب مفتوحاً
        rc = -1

    for r in readers:
        # لا ننتظر أكثر من 3 ثوانٍ: مقبضاً ترثه عمليات فرعية لا يجوز أن
        # يُجمّد المشغّل مطلقاً بعد أن أنهينا الشجرة أعلاه.
        r.join(timeout=3.0)
    for stream in (proc.stdout, proc.stderr):
        try:
            if stream is not None:
                stream.close()
        except Exception:
            pass
    try:
        proc.wait(timeout=5)
    except Exception:
        pass

    output = "\n".join(out_lines)
    err_output = "\n".join(err_lines)
    body = ""
    if timed_out:
        body += "TIMEOUT after %ss (phase=%s, tool=%s)\n" % (limit, phase, tool)
    if cancelled:
        body += "CANCELLED by user (phase=%s, tool=%s)\n" % (phase, tool)
    body += output
    if err_output:
        body += "\n--- stderr ---\n" + err_output
    _write_install_log(exe, args, rc, body)

    tail = (output + "\n" + err_output).strip()[-1500:]
    if tail:
        trace("installer output tail (%s/%s):\n%s" % (tool, phase, tail))
    pg_note_result(rc, timed_out=timed_out)
    return rc


def _write_install_log(exe: Path, args: list, rc: int, output: str) -> None:
    """كتابة سجل تثبيت PostgreSQL (pg_install.log) — لا يُعطّل التشغيل أبداً."""
    try:
        path = base_dir() / "pg_install.log"
        with path.open("a", encoding="utf-8", errors="replace") as fh:
            fh.write("\n" + "=" * 70 + "\n")
            fh.write("[%s] %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), exe))
            fh.write("args: %s\n" % " ".join(args))
            fh.write("rc=%s\n" % rc)
            fh.write((output or "<no output>").strip() + "\n")
    except Exception:
        pass


def _postgres_install_args(password: str, port: int) -> list:
    """وسائط المثبّت الصامت الرسمي (EDB) — كلمة المرور والمنفذ بلا تفاعل."""
    return [
        "--mode", "unattended",
        "--unattendedmodeui", "none",
        "--superpassword", password,
        "--serverport", str(port),
        "--enable-components", "server,commandlinetools",
        "--disable-components", "pgadmin,stackbuilder",
    ]


def _download_installer(dest: Path, channel=None) -> bool:
    """
    تنزيل مثبّت PostgreSQL الرسمي مع التحقّق من بصمة SHA-256.

    ثلاث ميزات جوهرية هنا:

    1) تقدّم رقمي حقيقي: تُقرأ البيانات بقطع 256 ك.ب، ويُعرض الحجم
       المنزَّل من الكلّي والنسبة المئوية والسرعة الفعلية. يُقرأ الحجم
       الكلّي من Content-Length، فإن غاب يُستخرج من Content-Range،
       فإن غاب الاثنان صار الشريط غير محدَّد ويُعرض الحجم والوقت.

    2) استئناف التنزيل: الملف 390 م.ب، وإعادة البدء من الصفر عند كل
       انقطاع تجعل التثبيت شبه مستحيل على اتصال متقطّع. نحفظ ما وصلنا
       إليه في ملف جزء خارج data\، ونُكمل عبر ترويسة Range. إن تجاهل
       الخادم Range (أعاد 200) نبدأ من الصفر بصدق بدل لصق بايتات خاطئة.

    3) إلغاء آمن: يُفحص علم الإلغاء بين كل قطعة، ويُحذف الجزء عند
       الإلغاء الصريح فقط — لا عند انقطاع الشبكة، لأن الانقطاع يجب أن
       يترك الجزء قابلاً للاستئناف.
    """
    total = 0
    got = 0
    start_at = 0
    state_file, part_file = _resume_paths()

    try:
        trace("downloading %s" % PG_INSTALLER_URL)
        if channel is not None:
            channel.mode(False)
            channel.log("المصدر: %s" % PG_INSTALLER_URL)
        pg_set_phase(PG_PHASE_DOWNLOAD, PG_TOOL_EDB, channel)

        # --- هل لدينا جزء سابق صالح للاستئناف؟ ---
        prev = _load_resume_state()
        if prev:
            try:
                prev_got = int(prev.get("got") or 0)
            except Exception:
                prev_got = 0
            prev_total = int(prev.get("total") or 0)
            if prev_got > 0 and part_file.exists():
                on_disk = part_file.stat().st_size
                # نثق بالحجم الفعلي على القرص لا بالرقم المحفوظ: قد يكون
                # التطبيق أُغلق بقوة بين الكتابة والحفظ.
                if on_disk == prev_got and (not prev_total or prev_got < prev_total):
                    start_at = on_disk
                    total = prev_total
                    if channel is not None:
                        channel.log(
                            "استئناف التنزيل من %s بعد انقطاع سابق."
                            % _fmt_mb(start_at)
                        )
                else:
                    try:
                        part_file.unlink()
                    except Exception:
                        pass

        headers = {"User-Agent": "YAseenERP-Launcher"}
        if start_at > 0:
            headers["Range"] = "bytes=%d-" % start_at

        req = urllib.request.Request(PG_INSTALLER_URL, headers=headers)
        # المهلة هنا هي مهلة الصمت على المقبس، وهي نفس حدّ التوقّف الذي
        # نفحصه في الحلقة. توقّف تام أثناء read() يقطعه المقبس، والتسليم
        # المتقطّع جداً (بايتات قليلة كل دقيقة) يقطعه فحص الحلقة.
        with urllib.request.urlopen(req, timeout=PG_DOWNLOAD_STALL_SECONDS) as resp:
            resumed = False
            if start_at > 0 and getattr(resp, "status", 200) == 206:
                # الخادم احترم Range: نُلحق بالجزء الموجود.
                resumed = True
                content_range = resp.headers.get("Content-Range") or ""
                # مثال: bytes 1048576-406924591/406924592
                m = re.search(r"/(\d+)\s*$", content_range)
                if m:
                    total = int(m.group(1))
            else:
                # إما بداية جديدة، أو خادم تجاهل Range وأعاد الملف كاملاً.
                if start_at > 0:
                    trace("server ignored Range; restarting from zero")
                    if channel is not None:
                        channel.log(
                            "الخادم لا يدعم استئناف التنزيل؛ يُعاد من البداية."
                        )
                start_at = 0
                got = 0
                try:
                    total = int(resp.headers.get("Content-Length") or 0)
                except Exception:
                    total = 0

            if not total:
                # رابط احتياطي: بعض الخوادم تُرسل Content-Range فقط.
                try:
                    m = re.search(
                        r"/(\d+)\s*$", resp.headers.get("Content-Range") or ""
                    )
                    if m:
                        total = int(m.group(1))
                except Exception:
                    pass

            got = start_at
            if channel is not None:
                channel.mode(total > 0)
                if total:
                    channel.log(
                        "الحجم الكلّي: %s%s"
                        % (_fmt_mb(total), " (استئناف)" if resumed else "")
                    )
                else:
                    channel.log(
                        "الخادم لم يرسل حجم الملف؛ يُعرض التقدّم بالحجم "
                        "والوقت والسرعة."
                    )

            # --- تحضير خيط SHA-256: البصمة تُحسب على الجزء السابق أولاً ---
            digest = hashlib.sha256()
            if resumed and start_at > 0:
                try:
                    with open(part_file, "rb") as prev_fh:
                        while True:
                            block = prev_fh.read(1024 * 1024)
                            if not block:
                                break
                            digest.update(block)
                except Exception:
                    # تعذّرت قراءة الجزء السابق: نبدأ من الصفر بدل بصمة خاطئة.
                    trace("resume partial unreadable; restarting")
                    resumed = False
                    start_at = 0
                    got = 0
                    digest = hashlib.sha256()
                    if channel is not None:
                        channel.log("تعذّرت قراءة الجزء السابق؛ يُعاد من البداية.")

            mode = "ab" if resumed and start_at > 0 else "wb"
            if mode == "wb":
                got = 0
            # مجلّد الاستئناف قد لا يكون موجوداً في أول تنزيل على الجهاز.
            try:
                part_file.parent.mkdir(parents=True, exist_ok=True)
            except Exception:
                pass

            last_beat = time.time()
            last_save = time.time()
            # نافذة قياس السرعة: آخر لحظة وكمية؛ معدّل متحرّك بسيط يمنع
            # اهتزاز الرقم بين نبضتين.
            win_t0 = time.time()
            win_bytes = got
            speed = 0.0
            last_report = 0.0
            last_frac_step = -1

            with open(part_file, mode) as fh:
                while True:
                    if channel is not None and channel.cancelled():
                        raise _PgCancelled()
                    now = time.time()
                    if now - last_beat > PG_DOWNLOAD_STALL_SECONDS:
                        raise TimeoutError(
                            "توقّف التنزيل: لم تصل بيانات جديدة خلال %d ثانية "
                            "بعد %s. سيُستأنف من حيث توقّف."
                            % (PG_DOWNLOAD_STALL_SECONDS, _fmt_mb(got))
                        )
                    chunk = resp.read(PG_DOWNLOAD_CHUNK_BYTES)
                    if not chunk:
                        break
                    digest.update(chunk)
                    fh.write(chunk)
                    got += len(chunk)
                    last_beat = time.time()

                    # --- معدّل السرعة كل نصف ثانية على الأكثر ---
                    dt = time.time() - win_t0
                    if dt >= 0.5:
                        speed = (got - win_bytes) / dt if dt > 0 else 0.0
                        win_t0 = time.time()
                        win_bytes = got

                    # --- تجزئة التحديث: كل 1% أو كل 150 مللي ثانية ---
                    # بدون هذا يصير الطابور آلاف الرسائل فيُثقل الواجهة
                    # بدل أن تظهر سلسة.
                    if total > 0:
                        frac_step = int((got * 100) / total)
                    else:
                        frac_step = -1
                    now2 = time.time()
                    if (
                        frac_step != last_frac_step
                        or now2 - last_report >= 0.15
                    ):
                        last_report = now2
                        last_frac_step = frac_step
                        if channel is not None:
                            channel.progress(got, total, speed)

                    # --- حفظ حالة الاستئناف كل ثانية (لا مع كل قطعة) ---
                    if now2 - last_save >= 1.0:
                        last_save = now2
                        _save_resume_state(got, total)

            # ضمان ظهور آخر قيمة (قد تكون القطعة الأخيرة أقل من عتبة التحديث)
            if channel is not None:
                channel.progress(got, total, speed)
            _save_resume_state(got, total)

        # الملف اكتمل: نجلبه إلى مكانه النهائي ليُتحقّق منه كملف كامل.
        try:
            if part_file != dest:
                shutil.copyfile(part_file, dest)
        except Exception as e:
            trace("copy from part failed: %s" % e)
            if channel is not None:
                channel.log("تعذّر تجهيز الملف النهائي: %s" % e)
            return False

        actual = digest.hexdigest()
        trace("download sha256=%s (%s bytes)" % (actual, got))

        if channel is not None:
            channel.mode(False)
            channel.log("البصمة المحسوبة: %s" % actual)
        pg_set_phase(PG_PHASE_SHA256, PG_TOOL_EDB, channel)
        if actual.lower() != PG_INSTALLER_SHA256.lower():
            trace("SHA-256 mismatch: expected %s" % PG_INSTALLER_SHA256)
            if channel is not None:
                channel.log("بصمة غير مطابقة — المتوقّع: %s" % PG_INSTALLER_SHA256)
                channel.log("يُحذف الملف التالف ويُعاد التنزيل من البداية.")
            # بصمة خاطئة تعني أن الجزء غير صالح للاستئناف أيضاً.
            _clear_resume_state()
            for path in (dest,):
                try:
                    if path.exists():
                        path.unlink()
                except Exception:
                    pass
            return False
        if channel is not None:
            channel.log("تم التحقق من البصمة بنجاح.")
        _clear_resume_state()
        return True
    except _PgCancelled:
        trace("download cancelled by user")
        # الإلغاء الصريح يمسح كل شيء: المستخدم طلب التوقّف فعلاً.
        _clear_resume_state()
        try:
            if dest.exists():
                dest.unlink()
        except Exception:
            pass
        raise
    except (TimeoutError, socket.timeout):
        # انقطاع: نُبقي الجزء ليُستأنف لاحقاً، ونمسح الملف الهدف الناقص.
        trace("download timed out (no data for %ss)" % PG_DOWNLOAD_STALL_SECONDS)
        msg = (
            "توقّف التنزيل: لم تصل بيانات جديدة خلال %d ثانية.\n"
            "تم حفظ ما وصل إليه التنزيل، وستُكمل من حيث توقّف عند "
            "إعادة المحاولة." % PG_DOWNLOAD_STALL_SECONDS
        )
        if channel is not None:
            channel.log(msg.replace("\n", " "))
        try:
            if dest.exists():
                dest.unlink()
        except Exception:
            pass
        return False
    except Exception as e:
        trace("download failed: %s" % e)
        reason = str(e) or e.__class__.__name__
        if "timed out" in reason.lower():
            reason = "انقطع الاتصال أثناء التنزيل (مهلة)."
        if channel is not None:
            channel.log("فشل التنزيل: %s" % reason)
            try:
                _sf, pf = _resume_paths()
                if pf.exists() and pf.stat().st_size > 0:
                    channel.log(
                        "حُفظ %s — ستُستأنف من هنا عند إعادة المحاولة."
                        % _fmt_mb(pf.stat().st_size)
                    )
            except Exception:
                pass
        try:
            if dest.exists():
                dest.unlink()
        except Exception:
            pass
        return False


def install_postgres(password: str, port: int, channel=None) -> str:
    """
    تثبيت PostgreSQL 15 ذاتياً: التنزيل المباشر أولاً ثم winget بديلاً.

    ترتيب المسارات مقصود. winget لا يُبلّغ عن حجم ولا نسبة عند التقاط
    خرجه (بل إنه قد يتعلّق إن كان الخرج أنبوباً)، فالمستخدم لا يرى أي رقم
    أثناء انتظار 390 م.ب. التنزيل المباشر من EDB يعطي Content-Length
    مؤكَّداً (406,924,592 بايت)، فيتيح نسبة مئوية وسرعة وحجماً حقيقياً
    واستئنافاً بعد الانقطاع. لذلك صار هو المسار الأساسي، وwinget صار
    بديلاً عند تعذّر التنزيل المباشر (حجب شبكة، فشل التحقّق، ...).

    يعيد PG_RESULT_OK فقط إذا ظهرت خدمة PostgreSQL فعلية بعد التثبيت — لا
    نثق برمز خروج المثبّت وحده، فقد ينجح جزئياً (بلا خدمة) في وضع صامت.
    ويعيد PG_RESULT_CANCELLED إذا ألغى المستخدم أثناء التنزيل، و
    PG_RESULT_FAILED لأي فشل آخر — لأن «ألغى» ليس «فشل».

    التثبيت الصامت لا يُلغى: زرّ الإلغاء يُعطَّل لأن إيقاف مثبّت في منتصفه
    قد يترك تثبيتاً جزئياً تالفاً. الإلغاء متاح في مرحلة التنزيل فقط.
    """
    # المسار الأساسي: تنزيل المثبّت الرسمي من EDB والتحقّق من بصمته.
    # هذا هو المسار الذي يُظهر النسبة والحجم والسرعة للمستخدم.
    tmp_dir = Path(tempfile.mkdtemp(prefix="yaseen_pg_"))
    exe = tmp_dir / "postgresql-15-windows-x64.exe"
    try:
        try:
            pg_set_phase(PG_PHASE_DOWNLOAD, PG_TOOL_EDB, channel)
            if _download_installer(exe, channel):
                if channel is not None:
                    channel.set_cancelable(False)
                    channel.mode(False)
                    channel.log(
                        "التثبيت الصامت جارٍ. لا يمكن الإلغاء الآن بأمان — "
                        "إيقافه في منتصفه قد يترك تثبيتاً جزئياً."
                    )
                pg_set_phase(PG_PHASE_INSTALL, PG_TOOL_EDB, channel)
                rc = _run_installer(
                    exe,
                    _postgres_install_args(password, port),
                    channel,
                    tool=PG_TOOL_EDB,
                    phase=PG_PHASE_INSTALL,
                )
                trace("official installer rc=%s" % rc)
                if pg_service_names() or _find_pg_bin():
                    return PG_RESULT_OK
                if channel is not None:
                    channel.log(
                        "النتيجة: مثبّت EDB أعاد %s في مرحلة «%s» بلا خدمة مسجّلة."
                        % (rc, pg_phase_label(PG_PHASE_INSTALL))
                    )
                    channel.log("انتهى المثبّت لكن لا خدمة PostgreSQL مسجّلة.")
                    channel.log("ستُجرَّب طريقة winget كبديل.")
            else:
                trace("direct download failed; trying winget")
                if channel is not None:
                    channel.log(
                        "تعذّر التنزيل المباشر. ستُجرَّب طريقة winget كبديل."
                    )
        except _PgCancelled:
            trace("install cancelled during download")
            return PG_RESULT_CANCELLED

        # البديل: winget. لا يُظهر حجماً ولا نسبة — winget لا يوفّرهما،
        # لذا نُظهر شريطاً غير محدَّد مع عدّاد وقت منقضٍ بصدق.
        winget = _winget_available()
        if not winget:
            trace("winget not available either")
            if channel is not None:
                channel.log("winget غير متوفّر أيضاً — تعذّر التثبيت التلقائي.")
            return PG_RESULT_FAILED

        trace("installing via winget fallback (%s)" % PG_WINGET_ID)
        if channel is not None:
            channel.set_cancelable(False)
            channel.mode(False)
            channel.log(
                "winget لا يُبلّغ عن حجم التنزيل ولا نسبته، لذا يُعرض "
                "الوقت المنقضي بدل نسبة غير حقيقية."
            )
        # winget ينزّل ثم يثبّت في نفس الاستدعاء، فلا يمكن الفصل بينهما
        # زمنياً. نُسمّي المرحلة مرحلةَ تنزيل+تثبيت واحدة صراحةً (`winget_install`)
        # ونذكر ذلك في التسمية، بدل إيهام المستخدم بأنها تثبيت فقط.
        pg_set_phase(PG_PHASE_WINGET_INSTALL, PG_TOOL_WINGET, channel)
        rc = _run_installer(
            Path(winget),
            [
                "install",
                "--id", PG_WINGET_ID,
                "--exact",
                "--silent",
                "--accept-package-agreements",
                "--accept-source-agreements",
                "--disable-interactivity",
                "--no-upgrade",
                # مفتاح صريح لمنع أي مطالبة تفاعلية إضافية؛ بعض إصدارات
                # winget تسأل عن المصدر رغم --accept-source-agreements.
                "--source", "winget",
            ],
            channel,
            tool=PG_TOOL_WINGET,
            phase=PG_PHASE_WINGET_INSTALL,
            cancelable=False,
        )
        trace("winget rc=%s" % rc)
        if pg_service_names() or _find_pg_bin():
            return PG_RESULT_OK
        if channel is not None:
            channel.log(
                "النتيجة: winget أعاد %s في مرحلة «%s» بلا خدمة PostgreSQL."
                % (rc, pg_phase_label(PG_PHASE_WINGET_INSTALL))
            )
            channel.log("راجع التفاصيل في %s" % pg_install_log_path())
        return PG_RESULT_FAILED
    finally:
        # ينظّف في كل المسارات: نجاح، فشل، إلغاء، استثناء غير متوقّع.
        try:
            shutil.rmtree(tmp_dir, ignore_errors=True)
        except Exception:
            pass


def ensure_postgres() -> dict:
    """
    تجهيز PostgreSQL قبل إقلاع الخادم.

    يعيد قاموساً: {"ok": bool, "reason": str, "fresh_install": bool}
    الحالات الثلاث:
      • غير مثبّت      → سؤال المستخدم ثم تثبيت (أو خروج بلطف عند الرفض).
      • مثبّت ومتوقف   → تشغيل الخدمة وانتظار الجاهزية.
      • مثبّت ويعمل    → لا شيء (تُنشأ القاعدة لاحقاً في الخادم).
    """
    settings = database_settings()
    host = settings["host"]
    port = settings["port"]

    if not settings.get("is_postgres"):
        trace("non-postgres backend (%s); provisioning skipped" % settings["scheme"])
        return {"ok": True, "reason": "", "fresh_install": False}

    trace(
        "postgres target: host=%s port=%s db=%s user=%s"
        % (host, port, settings["dbname"], settings["user"])
    )

    # الحالة 3: يعمل بالفعل — أسرع مسار، بلا أي تدخّل.
    # لا نُثبّت التثبيت من الصفر، لكن نتأكد فقط من أن العلم SEED_DATA مفعّل
    # حتى لا يبقى معالج الإعداد الأولي عالقاً على 409/not_ready.
    if tcp_port_open(host, port):
        trace("postgres accepting connections on %s:%s" % (host, port))
        _ensure_seed_flag(read_env_file())
        return {"ok": True, "reason": "", "fresh_install": False}

    # الحالة 2: مثبّت لكن الخدمة متوقفة.
    services = pg_service_names()
    if services:
        trace("found services: %s" % ", ".join(services))
        for svc in services:
            if start_pg_service(svc, host, port):
                _ensure_seed_flag(read_env_file())
                return {"ok": True, "reason": "", "fresh_install": False}
        return {
            "ok": False,
            "reason": (
                "خدمة PostgreSQL مثبّتة على هذا الجهاز لكنها لم تبدأ.\n"
                "الخدمة: %s\n\n"
                "الحل: افتح «الخدمات» (services.msc) وشغّل الخدمة يدوياً،\n"
                "أو شغّل موجّه الأوامر كمسؤول ونفّذ:\n"
                "   sc start %s\n\n"
                "ثم أعد تشغيل YAseen ERP."
                % (", ".join(services), services[0])
            ),
            "fresh_install": False,
        }

    # الحالة 1: غير مثبّت إطلاقاً.
    bin_dir = _find_pg_bin()
    if bin_dir is not None:
        # مجلد تثبيت موجود بلا خدمة: تثبيت تالف أو يدوي بلا service.
        trace("pg bin found at %s but no service registered" % bin_dir)
        return {
            "ok": False,
            "reason": (
                "وُجد تثبيت PostgreSQL في:\n%s\n"
                "لكن دون خدمة Windows مسجّلة، لذا لا يمكن تشغيله تلقائياً.\n\n"
                "الحل: أعد تثبيت PostgreSQL 15 واختر تسجيله كخدمة،\n"
                "ثم أعد تشغيل YAseen ERP." % bin_dir.parent
            ),
            "fresh_install": False,
        }

    trace("postgres not installed; asking user")
    agreed = ask_yes_no(
        "YAseen ERP — تجهيز قاعدة البيانات",
        "يحتاج YAseen ERP إلى PostgreSQL 15 لتشغيل قاعدة البيانات،\n"
        "وهو غير مثبّت على هذا الجهاز.\n\n"
        "سيتم تنزيله وتثبيته تلقائياً (حجم التنزيل نحو 350 ميجابايت،\n"
        "وقد يستغرق التثبيت عدة دقائق).\n\n"
        "هل تريد المتابعة الآن؟",
        "تنزيل وتثبيت PostgreSQL",
        "إلغاء",
    )
    if not agreed:
        trace("user declined postgres installation")
        return {
            "ok": False,
            "reason": (
                "لم يتم تثبيت PostgreSQL.\n\n"
                "لا يستطيع YAseen ERP العمل بدون قاعدة بيانات.\n"
                "يمكنك تثبيت PostgreSQL 15 يدوياً ثم إعادة تشغيل البرنامج،\n"
                "أو إعادة تشغيل YAseen ERP والموافقة على التثبيت التلقائي."
            ),
            "fresh_install": False,
        }

    password = secrets.token_urlsafe(18)
    trace("installing postgres with progress window")

    status, detail = _provision_with_dialog(password, port, settings)

    if status == PG_RESULT_CANCELLED:
        trace("user cancelled postgres provisioning")
        return {
            "ok": False,
            "reason": (
                "أُلغي تجهيز PostgreSQL.\n\n"
                "لم يُغيَّر أي شيء على هذا الجهاز: حُذف الملف المنزَّل جزئياً\n"
                "وأُعيدت الأمور إلى ما كانت عليه.\n\n"
                "لا يستطيع YAseen ERP العمل بدون قاعدة بيانات. أعد تشغيل\n"
                "YAseen ERP والموافقة على التثبيت التلقائي، أو ثبّت\n"
                "PostgreSQL 15 يدوياً ثم أعد التشغيل."
            ),
            "fresh_install": False,
        }

    if status != PG_RESULT_OK:
        return {
            "ok": False,
            "reason": detail
            or (
                "فشل تثبيت PostgreSQL تلقائياً.\n\n"
                "تحقّق من اتصال الإنترنت، ثم ثبّت PostgreSQL 15 يدوياً من:\n"
                "%s\n\n"
                "التفاصيل في الملف pg_install.log بجوار المشغّل." % PG_INSTALLER_URL
            ),
            "fresh_install": False,
        }

    # خدمة PostgreSQL تحتاج لحظات لتفتح منفذها بعد انتهاء المثبّت.
    if not wait_pg_ready(host, port, seconds=60):
        trace("service registered but port %s never opened" % port)

    trace("postgres provisioned successfully")
    return {"ok": True, "reason": "", "fresh_install": True}


def _ensure_seed_flag(existing: dict) -> None:
    """
    يُثبت ``SEED_DATA=true`` عند إقلاع خادم PostgreSQL قائم مسبقاً.

    سبب الوجود: قاعدة بيانات PostgreSQL المثبّتة سابقاً على الجهاز لم تمرّ
    عبر مسار التثبيت من الصفر، فكانت ``SEED_DATA`` تبقى ``false`` ولا تُزرع
    الأدوار ولا الصلاحيات ولا العملات الأساسية. النتيجة: معالج الإعداد الأولي
    يردّ دائماً 409 / ``not_ready`` وتبقى الواجهة على «جارٍ تجهيز نظامك».

    هذه دالة **تحصين** لا شرط نجاح: الخادم يزرع بنية المصادقة بذاته عند
    الإقلاع وعند معالج الإعداد. لكن ضمان العلم هنا يجعل مسار التثبيت
    المتعارف عليه متسقاً، ويعيد زرع البيانات المرجعية (العملات) على
    الأجهزة التي فُتحت فيها القاعدة سابقاً بلا زرع.

    لا يمسّ ``DATABASE_URL`` إطلاقاً، ويهجر ``SEED_ADMIN_USER=false`` كما هو
    حتى لا يُنشأ حساب افتراضي بكلمة مرور منشورة.
    """
    if existing.get("SEED_DATA", "").strip().lower() == "true":
        return
    try:
        write_env_values({"SEED_DATA": "true"})
        trace("SEED_DATA enabled for pre-existing postgres instance")
    except Exception as exc:  # pragma: no cover - دفاعي
        trace("could not enable SEED_DATA: %s" % exc)


def _persist_fresh_credentials(settings: dict, password: str) -> None:
    """
    كتابة بيانات الاتصال في .env بعد تثبيت جديد فقط.

    لا نكتب إلا إذا كان .env مفقوداً أو لا يحتوي DATABASE_URL، أو كان
    الرابط يشير إلى كلمة المرور الافتراضية 'postgres' (أي تثبيت سابق لم
    يُضبط). بهذا لا نُفسد إعداداً عاملاً أبداً.
    """
    existing = read_env_file()
    current_url = existing.get("DATABASE_URL", "")
    current = parse_database_url(current_url)

    safe_to_write = (
        not current_url.strip()
        or current is None
        or current.get("password", "") in ("", "postgres")
    )

    if not safe_to_write:
        trace("existing DATABASE_URL kept untouched after install")
        return

    port = settings["port"]
    user = settings["user"] or PG_DEFAULT_USER
    dbname = settings["dbname"] or PG_DEFAULT_DB
    # ترقيم إلزامي: كلمة مرور فيها @ أو : أو / أو # أو ? أو % تُفسد بنية
    # الرابط إن كُتبت خاماً (urlsplit تقرأ @ الأولى فينقلب المضيف).
    from urllib.parse import quote as _quote  # noqa: PLC0415

    new_url = "postgresql://%s:%s@localhost:%s/%s" % (
        _quote(user, safe=""),
        _quote(password, safe=""),
        port,
        dbname,
    )
    values = {"DATABASE_URL": new_url}
    # التثبيت الجديد يعني قاعدة فارغة: البيانات الافتراضية مطلوبة لإنشاء
    # الحسابات والعملات (USD أولاً) حتى تعمل الواجهة من أول تشغيل.
    if existing.get("SEED_DATA", "").strip().lower() != "true":
        values["SEED_DATA"] = "true"
    # لكن **بلا حساب admin افتراضي**: أول من يفتح البرنامج يمرّ بمعالج
    # الإعداد الأولي ليُنشئ مديره بكلمة مرور يختارها هو. كلمة سر منشورة
    # في الكود (Admin@123!) لحساب سوبر أدمن على جهاز عميل غير مقبولة.
    if existing.get("SEED_ADMIN_USER", "").strip().lower() != "false":
        values["SEED_ADMIN_USER"] = "false"
    write_env_values(values)


# =============================================================================
# نقطة الدخول
# =============================================================================

def main() -> int:
    global _JOB_HANDLE

    # تجاهل أي استدعاء داخلي للمفسّر (-m / -c ...)
    if len(sys.argv) > 1 and sys.argv[1].startswith("-"):
        return 0

    root = base_dir()
    app_exe = resolve_app_exe(root)
    trace("root=%s" % root)
    trace("app_exe=%s exists=%s" % (app_exe, app_exe.exists()))
    trace("runtime_dir=%s writable_base=%s" % (runtime_dir(), _dir_writable(root)))

    # نسخة واحدة فقط: نسختان تعني خادمين يتنازعان المنفذ 8000، فتظهر
    # رسالة «برنامج آخر يستخدم الاتصال الداخلي» وهي في الحقيقة نسختنا.
    mutex = acquire_single_instance()
    if mutex is None:
        trace("another instance is running; bringing the existing window forward")
        show_error(
            "YAseen ERP مفتوح بالفعل.\n\n"
            "انتقل إلى نافذته المفتوحة، وإن لم تجدها فابحث عنه في شريط المهام."
        )
        return 0

    already_up = is_healthy(timeout=1.5)
    trace("server already running: %s" % already_up)

    server = None
    started_by_us = False

    if not already_up:
        if port_in_use():
            show_error(
                "هناك برنامج آخر يستخدم الاتصال الداخلي الذي يحتاجه YAseen ERP.\n\n"
                "الحل: أغلق برامج الخوادم الأخرى المفتوحة، ثم أعد تشغيل YAseen ERP.\n"
                "وإن تكرّر الأمر فأعد تشغيل الجهاز."
            )
            return 1

        # .env غائب تماماً = تثبيت أول على جهاز جديد: يُنشأ من القالب
        # بقيم فريدة. موجود = عميل قائم: لا يُلمس إطلاقاً.
        bootstrap_env_from_template()

        # ✅ تجهيز PostgreSQL قبل الخادم: يعالج ثلاث حالات (غير مثبّت /
        # متوقف / يعمل). فشله يعني استحالة الإقلاع، فنُبلّغ بسبب عربي دقيق
        # بدل انتظار 90 ثانية ثم رسالة عامة عن «انتهاء المهلة».
        pg = ensure_postgres()
        if not pg["ok"]:
            show_error(
                "تعذّر تجهيز مكان حفظ بيانات النظام.\n\n"
                "الحل: تأكّد من وجود مساحة كافية على القرص، ثم أعد المحاولة.\n"
                "وإن تكرّر الأمر افتح مجلد السجلات من الرسالة التالية."
            )
            return 1

        # مكوّن تشغيل C++ قبل تشغيل الخادم: بدونه يفشل استيراد psycopg
        # برسالة DLL غامضة لا تُشير إلى السبب الحقيقي. الفشل هنا لا يمنع
        # المحاولة — بعض الأنظمة تعمل بمكتباتها المدمجة.
        if not ensure_vc_redist():
            trace("VC++ redistributable not provisioned; attempting anyway")

        # إصلاح DATABASE_URL النائب/الفارغ في .env **قبل** تشغيل الخادم:
        # النائب __DATABASE_URL__ كان يُمرَّر إلى SQLAlchemy فيسقط الخادم
        # بخطأ خام. الرابط العامل الصالح لا يُلمس إطلاقاً.
        repair_database_url()

        # مفاتيح التوقيع فريدة لهذا الجهاز (لا تُشحن في الحزمة).
        ensure_app_secrets()

        # فحص أدوات النسخ الاحتياطي — تسجيل فقط، لا يمنع الإقلاع.
        log_pg_tools()

        python = find_python(root)
        if python is None:
            show_error(
                "ملفات النظام الأساسية مفقودة أو غير مكتملة.\n\n"
                "الحل: أعد تثبيت YAseen ERP بالمثبّت الرسمي، ثم شغّل البرنامج من جديد.\n"
                "نزّل المثبّت مرة أخرى إن كان الملف الذي بحوزتك تالفاً."
            )
            return 1

        run_py = root / "run.py"
        if not run_py.exists():
            run_py = root.parent / "run.py"
        if not run_py.exists():
            show_error(
                "ملفات النظام الأساسية مفقودة أو غير مكتملة.\n\n"
                "الحل: أعد تثبيت YAseen ERP بالمثبّت الرسمي، ثم شغّل البرنامج من جديد."
            )
            return 1

        _JOB_HANDLE = _create_kill_on_close_job()

        server = start_server(python, root, run_py)
        if server is None:
            return 1
        started_by_us = True
        _assign_to_job(_JOB_HANDLE, server.pid)

    ok, reason = wait_healthy(server, already_up)
    if not ok:
        if started_by_us:
            stop_server(server.pid if server else 0)
        show_error_with_logs(
            "تعذّر إكمال تجهيز النظام، فتوقّف التشغيل.\n\n"
            "الحل:\n"
            "1) أغلق البرنامج بالكامل ثم شغّله من جديد.\n"
            "2) تأكّد من وجود مساحة كافية على القرص.\n"
            "3) إن كان الجهاز بطيئاً فانتظر قليلاً قبل إعادة التشغيل.\n\n"
            "إن تكرّر الأمر فأرسل محتوى مجلد السجلات إلى الدعم."
        )
        return 1
    trace("server ready (database ready)")

    if not app_exe.exists():
        show_error(
            "ملفات واجهة البرنامج مفقودة أو غير مكتملة.\n\n"
            "الحل: أعد تثبيت YAseen ERP بالمثبّت الرسمي، ثم شغّل البرنامج من جديد."
        )
        if started_by_us:
            stop_server(server.pid if server else 0)
        return 1

    trace("launching app: %s" % app_exe)
    app_proc = launch_app(app_exe)
    if app_proc is None:
        if started_by_us:
            stop_server(server.pid if server else 0)
        return 1

    wait_app_closed(app_proc, app_exe.name)

    if started_by_us:
        trace("app closed; stopping server")
        stop_server(server.pid if server else 0)
        # إنهاء أي بقايا لعملية الخادم على المنفذ.
        try:
            if is_healthy(timeout=0.5):
                trace("server still responding after stop")
        except Exception:
            pass
    else:
        trace("app closed; server was pre-existing and is left running")

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        trace("fatal: %r" % exc)
        show_error("حدث خطأ غير متوقع في المشغّل:\n%s" % exc)
        sys.exit(1)
