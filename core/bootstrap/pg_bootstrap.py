"""
تجهيز قاعدة البيانات تلقائياً قبل إنشاء الجداول
================================================

المسؤولية الوحيدة لهذه الوحدة: التأكّد من وجود قاعدة البيانات المذكورة في
``DATABASE_URL``، وإنشاؤها إن غابت، **قبل** أن يُنشئ SQLAlchemy محرّكه وقبل
أن تُنشأ أي جداول.

لماذا هنا وليس في المشغّل؟
    ``launcher.py`` يُجمَّع بـ PyInstaller بلا أي حزم خارجية (stdlib فقط)،
    فلا يستطيع الاتصال بـ PostgreSQL. الخادم — على العكس — يملك ``psycopg``
    دائماً لأنه ضمن ``requirements.txt``. لذلك يتولّى المشغّل **الخدمة**
    (تشغيلها/تثبيتها) ويتولّى الخادم **قاعدة البيانات**.

ضمانات السلامة:
    * ``CREATE DATABASE`` فقط — لا ``DROP`` ولا ``ALTER`` ولا ترحيل تلقائي.
    * إن كانت القاعدة موجودة لا يحدث أي تغيير إطلاقاً.
    * أي فشل هنا لا يُسقط الإقلاع بصمت: يُسجَّل، ثم يرفع SQLAlchemy خطأه
      الأصلي الواضح («connection refused») كما كان قبل هذه الوحدة.
    * لا يُكتب أي ملف داخل ``data\\`` من هذه الوحدة.
"""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass
from typing import Any, Dict, Optional, Tuple
from urllib.parse import unquote, urlsplit

logger = logging.getLogger(__name__)

#: القاعدة الإدارية الافتراضية التي تُنشأ مع أي تثبيت PostgreSQL.
ADMIN_DATABASE = "postgres"

#: حالات تُعيدها :func:`ensure_database`.
STATUS_EXISTS = "exists"
STATUS_CREATED = "created"
STATUS_SKIPPED = "skipped"
STATUS_UNREACHABLE = "unreachable"

#: مهلة الاتصال بالخادم (ثانية) — لا نُعلّق الإقلاع طويلاً.
CONNECT_TIMEOUT_SECONDS = 10

#: أسماء قاعدة بيانات آمنة للاقتباس المباشر.
_SAFE_IDENTIFIER = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_$-]{0,62}$")


@dataclass(frozen=True)
class Dsn:
    """تفكيك ``DATABASE_URL`` إلى أجزاء قابلة للاستخدام مباشرة."""

    scheme: str
    user: str
    password: str
    host: str
    port: int
    dbname: str

    @property
    def is_postgres(self) -> bool:
        return self.scheme.split("+", 1)[0].lower() in {"postgresql", "postgres"}


def parse_dsn(url: str) -> Optional[Dsn]:
    """يُفكّك رابط اتصال SQLAlchemy إلى مكوّناته. ``None`` عند رابط غير صالح."""
    if not url or not url.strip():
        return None
    try:
        parts = urlsplit(url.strip())
    except (ValueError, AttributeError):
        return None
    if not parts.scheme:
        return None
    try:
        port = int(parts.port or 5432)
    except (TypeError, ValueError):
        port = 5432
    return Dsn(
        scheme=parts.scheme,
        user=unquote(parts.username or "postgres"),
        password=unquote(parts.password or ""),
        host=parts.hostname or "localhost",
        port=port,
        dbname=(parts.path or "").lstrip("/") or "",
    )


def _quote_identifier(name: str) -> str:
    """اقتباس اسم قاعدة البيانات؛ يرفض ما لا يصلح كاسم."""
    if not _SAFE_IDENTIFIER.match(name or ""):
        raise ValueError(
            "اسم قاعدة البيانات %r يحتوي محارف غير مدعومة. "
            "استخدم حروفاً لاتينية وأرقاماً و_ و- فقط." % (name,)
        )
    return '"%s"' % name.replace('"', '""')


def _connect(
    dsn: Dsn, dbname: str, autocommit: bool = True
) -> Tuple[Any, str]:
    """اتصال بـ PostgreSQL عبر psycopg v3 ثم psycopg2 كبديل.

    يعيد ``(connection, driver_name)``. يرفع الاستثناء الأصلي إن فشل الاثنان
    (SDL: ``psycopg`` مثبّت في ``requirements.txt`` فلا يفترض أن يحدث).
    """
    kwargs: Dict[str, Any] = {
        "host": dsn.host,
        "port": dsn.port,
        "user": dsn.user,
        "dbname": dbname,
        "connect_timeout": CONNECT_TIMEOUT_SECONDS,
    }
    if dsn.password:
        kwargs["password"] = dsn.password

    try:
        import psycopg  # type: ignore

        conn = psycopg.connect(**kwargs)
        conn.autocommit = autocommit
        return conn, "psycopg3"
    except ImportError:
        pass

    import psycopg2  # type: ignore

    conn = psycopg2.connect(**kwargs)
    conn.autocommit = autocommit
    return conn, "psycopg2"


def _close(conn: Any) -> None:
    try:
        conn.close()
    except Exception:  # noqa: BLE001 — الإغلاق لا يفشل التشغيل
        pass


def ensure_database(url: str, *, echo: Optional[Any] = None) -> str:
    """يتأكّد من وجود قاعدة البيانات المستهدفة وينشئها إن غابت.

    يعيد إحدى الحالات:
        ``created``     — أُنشئت الآن (استدعِ البيانات الافتراضية بعدها).
        ``exists``      — موجودة أصلاً؛ لم يتغيّر شيء.
        ``skipped``     — الرابط ليس PostgreSQL أو ناقص الأجزاء.
        ``unreachable`` — تعذّر الاتصال بالخادم؛ لم تُنشأ أي قاعدة.

    لا يرفع استثناءً أبداً: الإقلاع يجب أن يكمل حتى تظهر رسالة SQLAlchemy
    الأصلية بدل خطأ غامض من هنا.
    """
    log = echo or logger.info

    dsn = parse_dsn(url)
    if dsn is None:
        log("pg_bootstrap: DATABASE_URL غير صالح — تخطّي فحص القاعدة")
        return STATUS_SKIPPED
    if not dsn.is_postgres:
        log("pg_bootstrap: قاعدة غير PostgreSQL (%s) — تخطّي" % dsn.scheme)
        return STATUS_SKIPPED
    if not dsn.dbname:
        log("pg_bootstrap: لا اسم قاعدة في DATABASE_URL — تخطّي")
        return STATUS_SKIPPED

    # 1) هل القاعدة موجودة وقابلة للاتصال فعلاً؟
    try:
        conn, driver = _connect(dsn, dsn.dbname)
        _close(conn)
        log("pg_bootstrap: القاعدة %r موجودة بالفعل (%s)" % (dsn.dbname, driver))
        return STATUS_EXISTS
    except Exception as exc:  # noqa: BLE001 — نكمل للفحص الإداري
        first_error = exc
        logger.debug("pg_bootstrap: الاتصال بالقاعدة %r فشل: %s", dsn.dbname, exc)

    # 2) الاتصال بقاعدة postgres الإدارية لمعرفة السبب وإنشاء القاعدة.
    admin_conn = None
    try:
        admin_conn, driver = _connect(dsn, ADMIN_DATABASE)
    except Exception as exc:  # noqa: BLE001
        log(
            "pg_bootstrap: تعذّر الاتصال بخادم PostgreSQL على %s:%s — %s"
            % (dsn.host, dsn.port, str(first_error).strip().splitlines()[0][:200])
        )
        logger.debug("pg_bootstrap: فشل الاتصال الإداري أيضاً: %s", exc)
        return STATUS_UNREACHABLE

    try:
        exists = _database_exists(admin_conn, dsn.dbname)
    except Exception as exc:  # noqa: BLE001
        log("pg_bootstrap: تعذّر فحص وجود القاعدة %r: %s" % (dsn.dbname, exc))
        _close(admin_conn)
        return STATUS_UNREACHABLE

    if exists:
        # موجودة لكن الاتصال بها فشل (صلاحية/كلمة مرور/منفذ) — لا نُنشئ شيئاً.
        log(
            "pg_bootstrap: القاعدة %r موجودة لكن الاتصال بها فشل — راجع "
            "بيانات الاعتماد في DATABASE_URL" % dsn.dbname
        )
        _close(admin_conn)
        return STATUS_EXISTS

    # 3) الإنشاء — العملية الوحيدة التي تُغيّر شيئاً، وهي إضافية بحتة.
    try:
        with admin_conn.cursor() as cur:
            cur.execute("CREATE DATABASE %s" % _quote_identifier(dsn.dbname))
        log("pg_bootstrap: ✅ أُنشئت قاعدة البيانات %r" % dsn.dbname)
        created = True
    except Exception as exc:  # noqa: BLE001
        # سباق: عملية أخرى أنشأتها بين الفحص والإنشاء.
        text = str(exc).lower()
        if "already exists" in text or "duplicate" in text:
            log("pg_bootstrap: القاعدة %r أُنشئت من عملية أخرى" % dsn.dbname)
            created = False
        else:
            log(
                "pg_bootstrap: ❌ تعذّر إنشاء القاعدة %r: %s"
                % (dsn.dbname, str(exc).strip().splitlines()[0][:200])
            )
            _close(admin_conn)
            return STATUS_UNREACHABLE
    finally:
        _close(admin_conn)

    return STATUS_CREATED if created else STATUS_EXISTS


def _database_exists(conn: Any, dbname: str) -> bool:
    """هل القاعدة موجودة في ``pg_database``؟"""
    with conn.cursor() as cur:
        cur.execute("SELECT 1 FROM pg_database WHERE datname = %s", (dbname,))
        return cur.fetchone() is not None


__all__ = [
    "ADMIN_DATABASE",
    "CONNECT_TIMEOUT_SECONDS",
    "Dsn",
    "STATUS_CREATED",
    "STATUS_EXISTS",
    "STATUS_SKIPPED",
    "STATUS_UNREACHABLE",
    "ensure_database",
    "parse_dsn",
]
