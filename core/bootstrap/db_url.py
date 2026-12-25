# core/bootstrap/db_url.py
"""
التحقق من صلاحية ``DATABASE_URL`` وبناء الرابط بأمان
====================================================

لماذا هذه الوحدة؟
-----------------
عطل إقلاع حقيقي: المثبّت كتب في ``.env`` النائب الحرفي
``DATABASE_URL=__DATABASE_URL__`` (لأنه لم تكن لديه كلمة مرور بعد)، ثم لم
يُستبدل أبداً. المشغّل رأى «قيمة غير فارغة» فاعتبرها إعداداً مكتملاً، والخادم
مرّر النائب إلى SQLAlchemy فانفجر بـ ``ArgumentError`` خام لا يقول للمستخدم
شيئاً عن ``.env`` ولا عن الحقل التالف.

الوحدة تجعل هذا الفشل **مستحيلاً على الصمت**: كل رابط يمرّ من هنا قبل أن
يصل إلى ``create_engine``، وأي قيمة فارغة أو نائبة أو غير قابلة للتفكيك تُرفض
برسالة عربية تسمّي الملف والسبب والحل.

قاعدة التصميم: لا نطبع كلمة المرور أبداً؛ :func:`mask_url` هي الوحيدة التي
تنتج نصاً قابلاً للتسجيل.
"""

from __future__ import annotations

import os
from urllib.parse import quote, urlsplit, urlunsplit

__all__ = [
    "DatabaseUrlError",
    "PLACEHOLDER_VALUES",
    "PLACEHOLDER",
    "build_database_url",
    "describe_env_sources",
    "mask_url",
    "validate_database_url",
]

#: القيمة النائبة التي يكتبها المثبّت حين لا تتوفّر كلمة مرور.
PLACEHOLDER = "__DATABASE_URL__"

#: كل ما لا يُعدّ رابطاً حقيقياً وإن بدا غير فارغ.
PLACEHOLDER_VALUES = frozenset({
    PLACEHOLDER,
    "__database_url__",
    "changeme",
    "change-me",
    "your-database-url",
    "<database_url>",
    "database_url",
    "todo",
})

#: المخطّطات المقبولة لرابط قاعدة بيانات.
_ACCEPTED_SCHEMES = frozenset({"postgresql", "postgres", "postgresql+psycopg"})


class DatabaseUrlError(RuntimeError):
    """رابط ``DATABASE_URL`` غير صالح — الرسالة موجّهة للمستخدم النهائي.

    ترث من ``RuntimeError`` لأن المستدعين القدامى كانوا يرفعون
    ``RuntimeError`` عند غياب الرابط، فلا ينكسر أي ``except`` قائم.
    """


def mask_url(url: str) -> str:
    """إخفاء كلمة المرور من رابط قاعدة البيانات قبل تسجيله أو عرضه.

    ``postgresql://postgres:s3cret@localhost:5432/erpya``
    ← ``postgresql://postgres:***@localhost:5432/erpya``

    آمنة على أي نصّ (لا ترفع استثناءً): النصّ الذي لا يُفكَّك يُعاد مقنّعاً
    جزئياً بدل أن يسقط التسجيل.
    """
    text = (url or "").strip()
    if not text:
        return "(فارغ)"
    try:
        parts = urlsplit(text)
    except (ValueError, AttributeError):
        return "***"
    if not parts.scheme or not parts.netloc:
        # ليس رابطاً — نُخفي كل ما قد يكون سرّاً فيه.
        return "***"
    host = parts.hostname or ""
    port = ""
    try:
        if parts.port:
            port = ":%d" % parts.port
    except (TypeError, ValueError):
        port = ""
    userinfo = ""
    if parts.username is not None:
        userinfo = parts.username
        if parts.password is not None:
            userinfo += ":***"
        userinfo += "@"
    netloc = "%s%s%s" % (userinfo, host, port)
    return urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))


def build_database_url(
    user: str,
    password: str,
    host: str = "localhost",
    port: int = 5432,
    dbname: str = "erpya",
) -> str:
    """يبني رابط PostgreSQL مع ترميز المستخدم وكلمة المرور ترميزاً صحيحاً.

    بلا هذا الترميز تُفسد كلمة مرور فيها ``@`` أو ``:`` أو ``/`` أو ``#``
    أو ``?`` أو ``%`` بنية الرابط: ``urlsplit`` تقرأ ``@`` الأولى فتنقلب
    الأجزاء ويصبح الخادم المضيف خاطئاً. سلوك ``quote(..., safe="")`` هنا
    مطابق لما يفعله ``SQLAlchemy`` في ``URL.create``.
    """
    return "postgresql://%s:%s@%s:%d/%s" % (
        quote(user or "", safe=""),
        quote(password or "", safe=""),
        host or "localhost",
        int(port or 5432),
        quote((dbname or "").lstrip("/"), safe=""),
    )


def describe_env_sources(root=None) -> str:
    """نصّ تشخيصي: أين يُقرأ ``DATABASE_URL`` فعلاً على هذا الجهاز."""
    lines = []
    env_value = os.environ.get("DATABASE_URL")
    if env_value is not None:
        lines.append("متغيّر البيئة DATABASE_URL = %s" % mask_url(env_value))
    else:
        lines.append("متغيّر البيئة DATABASE_URL= (غير مضبوط)")

    candidates = []
    if root is not None:
        candidates.append(os.path.join(str(root), ".env"))
    candidates.append(
        os.path.join(
            os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
            ".env",
        )
    )
    seen = set()
    for path in candidates:
        if path in seen:
            continue
        seen.add(path)
        if os.path.exists(path):
            lines.append("ملف الإعدادات: %s (موجود)" % path)
        else:
            lines.append("ملف الإعدادات: %s (غير موجود)" % path)
    return "\n".join(lines)


def _reject(reason: str) -> "DatabaseUrlError":
    return DatabaseUrlError(
        "إعداد قاعدة البيانات غير صالح — تعذّر تشغيل النظام.\n"
        "\n"
        "السبب: %s\n"
        "\n"
        "المطلوب: القيمة DATABASE_URL في ملف .env يجب أن تكون رابط اتصال "
        "PostgreSQL حقيقياً مثل:\n"
        "    DATABASE_URL=postgresql://postgres:<كلمة المرور>@localhost:5432/erpya\n"
        "\n"
        "الحل:\n"
        "1) افتح ملف .env في مجلد تثبيت البرنامج.\n"
        "2) استبدل قيمة DATABASE_URL بالرابط الصحيح (مع كلمة مرور PostgreSQL "
        "المثبّتة على هذا الجهاز).\n"
        "3) احفظ الملف وأعد تشغيل البرنامج." % reason
    )


def validate_database_url(url: str, *, source: str = "DATABASE_URL") -> str:
    """يتحقّق أن ``url`` رابط قاعدة بيانات حقيقي ويعيده منظّفاً.

    يرفع :class:`DatabaseUrlError` برسالة عربية واضحة عند:
      * الفراغ أو المسافات فقط،
      * القيمة النائبة ``__DATABASE_URL__``،
      * غياب المخطّط (``urlsplit`` يعيد ``scheme=""``)،
      * مخطّط غير مدعوم،
      * غياب اسم المضيف،
      * اسم قاعدة بيانات فارغ.

    ما لا يفحصه: صحّة كلمة المرور ولا توفّر الخادم — ذلك عمل ``ensure_database``
    و``create_engine``، وخطؤهما هنا لا يُقنَّع.
    """
    text = (url or "").strip()
    if not text:
        raise _reject(
            "%s فارغ تماماً. النظام يحتاج رابط اتصال قاعدة البيانات ليبدأ." % source
        )
    if text in PLACEHOLDER_VALUES or text.strip("\"'") in PLACEHOLDER_VALUES:
        raise _reject(
            "%s لا يزال القيمة النائبة غير المُستبدلة %s. "
            "هذه علامة على أن التثبيت لم يستطع توليد بيانات الاتصال "
            "(كلمة مرور PostgreSQL لم تكن متاحة وقت التثبيت)."
            % (source, text)
        )
    try:
        parts = urlsplit(text)
    except (ValueError, AttributeError) as exc:
        raise _reject("%s ليس رابطاً قابلاً للقراءة (%s)." % (source, exc)) from exc

    scheme = (parts.scheme or "").lower()
    if not scheme:
        raise _reject(
            "%s بلا مخطّط (scheme). القيمة الحالية تبدو كنصّ عادي لا كرابط: %s"
            % (source, mask_url(text))
        )
    if scheme not in _ACCEPTED_SCHEMES:
        raise _reject(
            "%s يستخدم مخطّطاً غير مدعوم (%s). المدعوم: postgresql." % (source, scheme)
        )
    if parts.scheme and not parts.hostname:
        raise _reject("%s لا يحتوي اسم مضيف صالحاً." % source)
    if not (parts.path or "").lstrip("/"):
        raise _reject("%s لا يحتوي اسم قاعدة بيانات." % source)

    try:
        int(parts.port or 5432)
    except (TypeError, ValueError) as exc:
        raise _reject("%s يحتوي رقم منفذ غير صالح." % source) from exc
    return text
