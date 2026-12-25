# api_routers/setup.py
"""
Setup Router - التهيئة الأولى للنظام (قبل وجود أي مستخدم).

الفكرة: تثبيت العميل الجديد يبدأ **بلا مستخدمين نشطين**. أول من يفتح
البرنامج يمرّ بمعالج إعداد أولي يُنشئ منشأته ومديره الأول. النقطتان
هنا هما الطرف الخادم لذلك المعالج:

    GET  /api/setup/status      — حالة التهيئة (بلا مصادقة، بلا تفاصيل داخلية)
    POST /api/setup/bootstrap   — إنشاء المنشأة + المدير الأول (مرة واحدة فقط)

قواعد الأمان المطبَّقة:
  • لا تُكشف أي تفاصيل داخلية (اسم جدول، رسالة سائق قاعدة بيانات، مسار).
    الرسائل عربية عامة، والتفصيل يذهب إلى السجلّ فقط.
  • /status غير مُصادَق لأنه يُستدعى قبل وجود أي حساب — ولهذا لا يُرجع
    شيئاً غير أعلام منطقية بسيطة (نمط P0-06 المتبع في /api/health).
  • /bootstrap يعمل فقط حين لا يوجد أي مستخدم نشط. الفحص يتم **داخل
    المعاملة** بـ SELECT ... FOR UPDATE على جدول المستخدمين، فلا يمكن
    لطلبين متوازيين أن ينشئا مديرين. أي محاولة ثانية تُرفض بـ 409.
  • كل الكتابات (المستخدم + الدور + إعدادات المنشأة + قفل التهيئة) تجري
    في معاملة واحدة: إما أن تكتمل التهيئة كلها أو لا شيء منها.
  • بعد النجاح يُضبط مفتاح setup_locked، فيبقى المعالج مقفلاً نهائياً
    حتى لو حُذف المستخدمون لاحقاً — منعاً لإعادة التهيئة على منشأة قائمة.
"""
from __future__ import annotations

from typing import Any, Dict, Optional

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel, Field

from api_routers.shared import (
    ApiResponse,
    bootstrap,
    get_password_hash,
    logger,
    rate_limiter,
)

router = APIRouter(prefix="/api/setup", tags=["setup"])

# فئة الإعدادات نفسها التي يكتب بها تعاقد الإعدادات ومعالج البداية، حتى
# تظهر بيانات المنشأة في شاشة الإعدادات مباشرة بعد التهيئة.
CATEGORY = "system"

# مفاتيح القفل: setup_locked نهائي، setup_completed_at للعرض فقط.
KEY_LOCKED = "setup_locked"
KEY_COMPLETED_AT = "setup_completed_at"

# الحد الأدنى لطول كلمة مرور المدير — مطابق لسياسة /api/auth/users.
MIN_PASSWORD_LENGTH = 10

# العملات المسموح بها في الخطوة الأولى (الأساسية أولاً).
ALLOWED_CURRENCIES = ("USD", "EUR", "GBP", "LBP", "SAR", "AED", "TRY", "JOD")

# رسائل عربية عامة: لا تُفصح عن الجداول أو السائق أو المسارات.
MSG_LOCKED = "تم إعداد هذا النظام مسبقاً. لا يمكن تكرار التهيئة الأولى."
MSG_ALREADY_READY = "النظام يحتوي على مستخدمين نشطين بالفعل. استخدم شاشة الدخول."
MSG_NOT_READY = "النظام غير جاهز بعد. أعد المحاولة بعد لحظات."
MSG_GENERIC = "تعذّر إكمال التهيئة. أعد المحاولة، وإن تكرّر الخطأ راجع مدير النظام."

# رموز الرفض: تُرسل في ترويسة مع 409 كي يميّز العميل الحالة بلا مطابقة
# نصّ عربي. R_* ثوابت تعاقد بين الخادم والواجهة — لا تُغيّر قيمها.
R_LOCKED = "setup_locked"        # التهيئة تمّت سابقاً: اذهب إلى الدخول
R_HAS_USERS = "has_users"        # يوجد مستخدمون نشطون: اذهب إلى الدخول
R_TAKEN = "username_taken"       # اسم محجوز: خطأ إدخال، ابقَ في المعالج
R_NOT_READY = "not_ready"        # النظام لم يجهز: أعد المحاولة
REASON_HEADER = "X-Setup-Reason"

# رسالة الاسم المحجوز — مطابقة في الخادم والعميل لتمييزها عن رفض التهيئة.
MSG_USERNAME_TAKEN = "اسم المستخدم مستخدم مسبقاً. اختر اسماً آخر."


def _reject(status_code: int, message: str, reason: str) -> HTTPException:
    """
    رفض صريح مع رمز مميّز في الترويسة.

    الفصل بين الأنواع ضروري للواجهة: «النظام معدّ سابقاً» و«يوجد مستخدمون»
    يعنيان اذهب إلى شاشة الدخول فوراً، أما «الاسم محجوز» فهو خطأ إدخال
    يجب أن يبقى معه المستخدم في المعالج ليختار اسماً آخر.
    """
    return HTTPException(
        status_code=status_code,
        detail=message,
        headers={REASON_HEADER: reason},
    )


# =============================================================================
# نماذج الطلب
# =============================================================================

class BootstrapCompany(BaseModel):
    """بيانات المنشأة كما تُدخل في الخطوة الأولى من المعالج."""

    name: str = Field(..., min_length=1, max_length=200)
    beneficiary_label: str = Field(default="", max_length=100)
    base_currency: str = Field(default="USD", max_length=3)
    address: str = Field(default="", max_length=500)
    city: str = Field(default="", max_length=100)
    country: str = Field(default="", max_length=100)
    phone: str = Field(default="", max_length=50)
    email: str = Field(default="", max_length=200)


class BootstrapAdmin(BaseModel):
    """بيانات المدير الأول."""

    username: str = Field(..., min_length=3, max_length=100)
    full_name: str = Field(..., min_length=1, max_length=200)
    email: str = Field(default="", max_length=200)
    password: str = Field(..., min_length=MIN_PASSWORD_LENGTH, max_length=200)


class BootstrapRequest(BaseModel):
    company: BootstrapCompany
    admin: BootstrapAdmin


# =============================================================================
# مساعدات
# =============================================================================

def _count_active_users(uow) -> int:
    """عدد المستخدمين النشطين — المصدر الوحيد لحقيقة «هل النظام مهيّأ؟»."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT COUNT(*) AS c FROM users WHERE is_active = TRUE")
    ).mappings().first()
    return int(row["c"]) if row else 0


def _is_locked(uow) -> bool:
    """هل التهيئة مقفلة؟ (يُقرأ من جدول الإعدادات داخل نفس المعاملة)."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT value FROM settings WHERE key = :k"),
        {"k": KEY_LOCKED},
    ).mappings().first()
    if not row:
        return False
    return str(row["value"]).strip().lower() in ("true", "1", "yes", "on")


def _has_base_currency(uow) -> bool:
    """هل عُيّنت عملة أساسية؟ (مرحلة «ضبط العملات» في شاشة التجهيز)."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT COUNT(*) AS c FROM currencies WHERE is_base = TRUE")
    ).mappings().first()
    return bool(row and int(row["c"]) > 0)


def _has_roles(uow) -> bool:
    """هل أُنشئت الأدوار؟ (مرحلة «تجهيز الجداول الأساسية»)."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT COUNT(*) AS c FROM roles WHERE is_active = TRUE")
    ).mappings().first()
    return bool(row and int(row["c"]) > 0)


def _count_users_total(uow) -> int:
    """
    كل المستخدمين، النشطون وغير النشطون.

    لماذا لا يكفي عدّ النشطين؟ حين يُعطَّل كل المستخدمين مؤقتاً (إجازة،
    نقل صلاحيات، استبدال موظف) يصبح عدّ النشطين صفراً، فيبدو النظام
    «غير مهيّأ» ويُفتح المعالج فوق منشأة قائمة بكل بياناتها. وجود أي صفّ
    في users دليل قاطع على أن التهيئة جرت وأن هذا نظام عامل.
    """
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT COUNT(*) AS c FROM users")
    ).mappings().first()
    return int(row["c"]) if row else 0


def _has_company_profile(uow) -> bool:
    """
    هل كُتبت بيانات المنشأة؟ (أثر تهيئة سابق حتى لو حُذف المستخدمون).

    المعالج يكتب company_name دائماً، فهو علامة أثر لا تُحذف بحذف حساب.
    """
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT 1 FROM settings WHERE key = 'company_name' LIMIT 1")
    ).first()
    return row is not None


def _probe(uow, label: str, check, errors: list) -> tuple:
    """
    تنفيذ فحص واحد بمعزل تام عن بقية الفحوص.

    العزل ضروري وليس تجميلاً: في PostgreSQL أي خطأ داخل المعاملة يُجهضها
    كلها (InFailedSqlTransaction)، فيفشل كل فحص لاحق بسبب الأول لا بسبب
    حالته. لذلك نغلّف كل فحص بنقطة حفظ (SAVEPOINT) ونتّراجع عنها وحدها،
    فتبقى بقية الفحوص صالحة للتنفيذ.

    يُرجع (نجح, القيمة) — والقيمة None عند الفشل.
    """
    try:
        with uow.session.begin_nested():
            return True, check(uow)
    except Exception as exc:  # noqa: BLE001
        errors.append(exc)
        logger.info(
            "setup status: %s probe failed (%s)", label, type(exc).__name__
        )
        return False, None


def _classify_failure(errors: list) -> str:
    """
    تصنيف سبب عدم الجاهزية في كلمة واحدة يفهمها المستخدم:

    tables   = الجداول لم تُنشأ بعد → يزول وحده مع اكتمال التهيئة
    database = تعذّر الوصول إلى القاعدة → قد يحتاج تدخّلاً
    starting = الخادم ما زال يفتح قاعدته (الحالة الافتراضية)
    """
    tokens_tables = (
        "does not exist",
        "undefinedtable",
        "undefined_table",
        "undefined column",
    )
    tokens_db = (
        "connection refused",
        "could not connect",
        "connection failed",
        "server closed the connection",
        "operationalerror",
        "timeout",
        "timed out",
    )
    haystack = " ".join(str(e).lower() for e in errors) + " " + " ".join(
        type(e).__name__.lower() for e in errors
    )
    if any(token in haystack for token in tokens_tables):
        return "tables"
    if any(token in haystack for token in tokens_db):
        return "database"
    return "starting"


def _write_setting(uow, key: str, value: Any, category: str = CATEGORY) -> None:
    """
    كتابة إعداد واحد داخل معاملة المستدعي.

    لا نستخدم SettingsRepository هنا لأنه يفتح محرّكاً مستقلاً لكل نداء
    ويكتب خارج معاملتنا — فنخسر ذرّية التهيئة. الكتابة المباشرة تضمن أن
    قفل التهيئة يُثبَّت أو يُلغى مع بقية الخطوات.
    """
    from sqlalchemy import text as sa_text

    uow.session.execute(
        sa_text(
            """
            INSERT INTO settings (key, value, category, is_json, updated_at)
            VALUES (:k, :v, :c, FALSE, NOW())
            ON CONFLICT (key) DO UPDATE SET
                value = EXCLUDED.value,
                category = EXCLUDED.category,
                updated_at = NOW()
            """
        ),
        {"k": key, "v": str(value), "c": category},
    )


def _set_base_currency(uow, code: str) -> None:
    """تعيين العملة الأساسية في جدول العملات (بلا حذف أي عملة أخرى)."""
    from sqlalchemy import text as sa_text

    exists = uow.session.execute(
        sa_text("SELECT 1 FROM currencies WHERE code = :c"),
        {"c": code},
    ).first()
    if not exists:
        return
    uow.session.execute(sa_text("UPDATE currencies SET is_base = FALSE WHERE is_base = TRUE"))
    uow.session.execute(
        sa_text("UPDATE currencies SET is_base = TRUE WHERE code = :c"),
        {"c": code},
    )


def _admin_role_id(uow) -> Optional[Any]:
    """معرّف دور admin النشط، أو None إن لم يكن مزروعاً بعد."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT id FROM roles WHERE name = 'admin' AND is_active = TRUE")
    ).mappings().first()
    return row["id"] if row else None


def _grant_all_permissions(uow, role_id: Any) -> int:
    """
    إسناد **كل** صلاحية مثبَّتة إلى دور admin، وإعادة الإسناد إن كان ناقصاً.

    سبب وجودها: زرع الأدوار يبني كائن الدور بصلاحياته في الذاكرة ثم يحفظه،
    لكن مستودع الأدوار لا يكتب جدول الربط `role_permissions`. النتيجة أن
    الدور يبقى بصلاحيات صفرية في قاعدة البيانات، فيُحرم أي مستخدم ليس
    «سوبر أدمن» من كل شيء. لا نُصلح المستودع هنا (خارج نطاق التهيئة وخطر
    على مسارات قائمة)، بل نضمن الإسناد ذرّياً مع إنشاء المدير الأول.

    آمنة للتكرار: `ON CONFLICT DO NOTHING` على مفتاح مركّب، فإعادتها لا
    تُنشئ تكراراً ولا تحذف إسناداً أضافه المدير لاحقاً.

    تُرجع عدد الصلاحيات المثبَّتة على الدور بعد الإسناد (0 يعني فشلاً صامتاً).
    """
    from sqlalchemy import text as sa_text

    uow.session.execute(
        sa_text(
            """
            INSERT INTO role_permissions (role_id, permission_id)
            SELECT :rid, p.id FROM permissions p WHERE p.is_active = TRUE
            ON CONFLICT DO NOTHING
            """
        ),
        {"rid": str(role_id)},
    )
    row = uow.session.execute(
        sa_text("SELECT COUNT(*) AS n FROM role_permissions WHERE role_id = :rid"),
        {"rid": str(role_id)},
    ).mappings().first()
    return int(row["n"]) if row else 0


def _ensure_auth_structure(uow) -> Optional[Any]:
    """
    ضمان وجود الصلاحيات ودور admin قبل إنشاء المدير الأول.

    التهيئة تعتمد على أن الخادم زرع الأدوار عند إقلاعه. لكن قواعد مثبَّتة
    قبل هذا الضمان قد تصل إلى هنا بجدول أدوار فارغ، فكانت التهيئة تُرفض
    برسالة «غير جاهز» بلا نهاية ولا مخرج للمستخدم. الزرع هنا آمن للتكرار،
    ويجعل التهيئة تُكمل نفسها بدل مطالبة العميل بإصلاح يدوي.

    فشل الزرع لا يُحوَّل إلى استثناء: نُعيد None ليتولّى المستدعي الردّ
    المفهوم «غير جاهز» بترويسته المعروفة.
    """
    role_id = _admin_role_id(uow)
    if role_id is not None:
        return role_id

    try:
        from core.bootstrap.seed import SeedData

        SeedData().seed_auth_structure(uow)
        uow.session.flush()
    except Exception as exc:  # noqa: BLE001
        logger.warning("setup bootstrap: auth structure seeding failed: %s", exc)
        return None
    return _admin_role_id(uow)


def _ensure_base_currency(uow) -> bool:
    """
    ضمان وجود عملة أساسية واحدة على الأقل قبل تثبيت عملة المنشأة.

    `_set_base_currency` يعدّل صفاً قائماً فقط، فإن كانت قاعدة جديدة بلا
    عملات (راية الزرع مطفأة) بقي النظام بلا عملة أساسية، وتظهر تقارير
    بصفر عملة. الزرع هنا آمن للتكرار ويكمل التهيئة بدل تركها ناقصة.
    """
    if _has_base_currency(uow):
        return True
    try:
        from core.bootstrap.seed import SeedData

        SeedData().seed_reference_currencies(uow)
        uow.session.flush()
        return True
    except Exception as exc:  # noqa: BLE001
        logger.warning("setup bootstrap: currency seeding failed: %s", exc)
        return False


# =============================================================================
# GET /api/setup/status
# =============================================================================

@router.get("/status", response_model=ApiResponse)
async def setup_status(rate_limit: None = Depends(rate_limiter(600, 60))):
    """
    حالة التهيئة — مصدر الحقيقة لشاشة البداية وشاشة التجهيز.

    SECURITY: بلا مصادقة (يُستدعى قبل وجود أي حساب)، ويُرجع أعلاماً
    منطقية فقط. لا أسماء جداول، لا إصدارات، لا رسائل خطأ من السائق.

    stage:
        0 = الجداول الأساسية لم تجهز بعد
        1 = جزء من تجهيز الجداول تمّ (أدوار أو عملات، لا الاثنان)
        2 = الأدوار والعملات جاهزة لكن بلا مستخدم بعد
        3 = يوجد مستخدم نشط — النظام جاهز للاستخدام

    users_known: هل نجح عدّ المستخدمين فعلاً؟ False تعني «تعذّر العدّ»
    لا «صفر مستخدمين»، وبها يمتنع العميل عن فتح المعالج عند الشك.

    configured: هل جرت تهيئة سابقة (أي مستخدم ولو معطَّلاً، أو بيانات
    منشأة)؟ يميّز «تثبيت جديد نظيف» من «نظام عامل عُطّلت كل حساباته».

    reason: يميّز *لماذا* لم تجهز القاعدة بعد (ready / starting / tables /
    database)، فتُظهر شاشة البداية سبباً مفهوماً بدل جملة عامة عن التأخير.

    حدّ الطلبات مرتفع (600/دقيقة) لأن شاشة البداية تستطلع هذا المسار كل
    400ms أي 150 طلباً في الدقيقة. الحدّ السابق (120) كان يرفض نحو ربع
    الاستطلاعات بـ 429، فتظهر رسالة انتهاء المهلة وإن كان النظام جاهزاً.
    """
    # كل فحص في معزل تام: فشل جدول currencies أو roles لا يجوز أن يمحو
    # حقيقة أن users قابلة للقراءة وفيها مستخدمون — وهو ما كان يحدث حين
    # كان try واحد يشمل الفحوص الأربعة، فيظهر المعالج فوق منشأة قائمة.
    errors: list = []
    try:
        with bootstrap.uow() as uow:
            locked_ok, locked = _probe(uow, "locked", _is_locked, errors)
            users_ok, active_users = _probe(uow, "users", _count_active_users, errors)
            total_ok, total_users = _probe(uow, "users_total", _count_users_total, errors)
            profile_ok, has_profile = _probe(
                uow, "company_profile", _has_company_profile, errors
            )
            roles_ok, has_roles = _probe(uow, "roles", _has_roles, errors)
            currency_ok, has_currency = _probe(
                uow, "currencies", _has_base_currency, errors
            )
    except Exception as exc:  # noqa: BLE001
        # فشل فتح الوحدة نفسها (لا الاتصال بالقاعدة): لا نعرف شيئاً بعد.
        errors.append(exc)
        locked_ok = users_ok = total_ok = profile_ok = False
        roles_ok = currency_ok = False
        locked = active_users = total_users = None
        has_profile = has_roles = has_currency = None

    # القاعدة «مفتوحة» إن نجح فحص واحد على الأقل: الوصول إلى users يجيب
    # عن السؤال الذي يهمّ المستخدم فعلاً، وهو هل النظام مهيّأ؟
    db_ready = bool(users_ok or roles_ok or currency_ok or locked_ok)

    if not db_ready:
        reason = _classify_failure(errors)
        logger.info("setup status: not ready (reason=%s)", reason)
        return ApiResponse(
            success=True,
            message="جارٍ تجهيز النظام",
            data={
                "needs_setup": False,
                "locked": None,
                "db_ready": False,
                "stage": 0,
                "active_users": None,
                "users_known": False,
                "configured": False,
                "reason": reason,
            },
        )

    # users_known يميّز «صفر مستخدمين مؤكَّد» من «تعذّر العدّ».
    # بلا هذا الحقل كان العميل يقرأ أي إخفاق كان كصفر مستخدمين فيفتح
    # المعالج على قاعدة فيها مستخدمون.
    users_known = bool(users_ok)
    users_count = int(active_users) if users_ok and active_users is not None else 0
    is_locked = bool(locked) if locked_ok and locked is not None else False
    roles_ready = bool(has_roles) if roles_ok and has_roles is not None else False
    currency_ready = (
        bool(has_currency) if currency_ok and has_currency is not None else False
    )

    if users_known and users_count > 0:
        stage = 3
    elif roles_ready and currency_ready:
        stage = 2
    elif roles_ready or currency_ready:
        stage = 1
    else:
        stage = 0

    # علامات نظام عامل: أي صفّ في users (ولو معطَّلاً) أو وجود بيانات
    # المنشأة، دليل على أن تهيئة جرت. تعطيل كل الحسابات مؤقتاً يجب ألا
    # يُعيد فتح المعالج فوق منشأة فيها بياناتها.
    configured = bool(
        (total_ok and int(total_users or 0) > 0)
        or (profile_ok and bool(has_profile))
    )

    # المعالج لا يُفتح إلا بقرار صريح وموثوق: عدّ المستخدمين نجح فعلأً
    # وأعطى صفراً، ولا أثر تهيئة سابق، وغير مقفول صراحةً. أي غموض في
    # الفحوص يعطي False، والعميل حينها يعرض شاشة تجهيز بخيار آمن بدل
    # معالج فوق منشأة قائمة.
    needs_setup = (
        users_known
        and users_count == 0
        and not configured
        and not is_locked
    )

    return ApiResponse(
        success=True,
        message="حالة التهيئة",
        data={
            "needs_setup": needs_setup,
            "locked": is_locked,
            "db_ready": True,
            "stage": stage,
            "active_users": users_count,
            "users_known": users_known,
            "configured": configured,
            "reason": "ready",
        },
    )


# =============================================================================
# POST /api/setup/bootstrap
# =============================================================================

@router.post(
    "/bootstrap",
    response_model=ApiResponse,
    status_code=status.HTTP_201_CREATED,
)
async def setup_bootstrap(
    payload: BootstrapRequest,
    rate_limit: None = Depends(rate_limiter(5, 60)),
):
    """
    التهيئة الأولى: المنشأة + العملة + المدير الأول، في معاملة واحدة.

    تُرفض بـ 409 إن كان النظام مقفلاً أو وُجد أي مستخدم نشط. الفحص داخل
    المعاملة تحت قفل على جدول المستخدمين يمنع سباق طلبين متوازيين.
    """
    company = payload.company
    admin = payload.admin

    company_name = (company.name or "").strip()
    username = (admin.username or "").strip()
    full_name = (admin.full_name or "").strip()
    password = admin.password or ""
    currency = (company.base_currency or "USD").strip().upper()

    # تحقق الشكل — رسائل عربية عامة، بلا أسماء حقول داخلية.
    if not company_name:
        raise HTTPException(status_code=400, detail="اسم المنشأة مطلوب")
    if not username:
        raise HTTPException(status_code=400, detail="اسم المستخدم مطلوب")
    if not full_name:
        raise HTTPException(status_code=400, detail="الاسم الكامل مطلوب")
    if len(password) < MIN_PASSWORD_LENGTH:
        raise HTTPException(
            status_code=400,
            detail="كلمة المرور يجب أن تكون %d أحرف على الأقل" % MIN_PASSWORD_LENGTH,
        )
    if currency not in ALLOWED_CURRENCIES:
        currency = "USD"

    email = (admin.email or "").strip() or "%s@yaseen.local" % username.lower()
    beneficiary_label = (company.beneficiary_label or "").strip()

    try:
        from sqlalchemy import text as sa_text
        from core.domain.auth.entities import User
        from core.domain.auth.value_objects import UserId

        with bootstrap.uow() as uow:
            # قفل جدول المستخدمين: يمنع تهيئتين متوازيتين من النجاح معاً.
            uow.session.execute(sa_text("LOCK TABLE users IN EXCLUSIVE MODE"))

            if _is_locked(uow):
                raise _reject(409, MSG_LOCKED, R_LOCKED)
            if _count_active_users(uow) > 0:
                raise _reject(409, MSG_ALREADY_READY, R_HAS_USERS)
            # تعطيل كل الحسابات لا يجعل النظام «غير مهيّأ»: وجود أي مستخدم
            # أو بيانات منشأة يعني أن تهيئة جرت، فلا نسمح بمعالج ثانٍ
            # يكتب فوقها ويقفل النظام بمفتاح مدير جديد.
            if _count_users_total(uow) > 0 or _has_company_profile(uow):
                raise _reject(409, MSG_ALREADY_READY, R_HAS_USERS)

            # الأدوار بنية لازمة لا بيانات تجارية: نضمن وجودها الآن بدل رفض
            # تهيئة المستخدم بسبب غيابها (كان يُنتج «غير جاهز» بلا مخرج).
            role_id = _ensure_auth_structure(uow)
            if role_id is None:
                # فشل الزرع فعلاً (جدول مفقود مثلاً): الردّ المفهوم يبقى
                # «غير جاهز» برمزه المعروف، لا خطأ داخلي غامض.
                logger.warning("setup bootstrap: admin role missing")
                raise _reject(409, MSG_NOT_READY, R_NOT_READY)

            user_repo = uow.users
            if user_repo.get_by_username(username):
                # ليس رفض تهيئة: المستخدم يبقى في المعالج ويغيّر الاسم.
                raise _reject(409, MSG_USERNAME_TAKEN, R_TAKEN)

            new_user = User(
                id=UserId.generate(),
                username=username,
                email=email,
                full_name=full_name,
                password_hash=get_password_hash(password),
                is_active=True,
                # المدير الأول هو سوبر أدمن: لا يوجد من يمنحه الصلاحيات.
                is_super_admin=True,
                created_by="setup",
                updated_by="setup",
            )
            user_repo.save(new_user)

            uow.session.execute(
                sa_text(
                    "INSERT INTO user_roles (user_id, role_id) "
                    "VALUES (:uid, :rid) ON CONFLICT DO NOTHING"
                ),
                {"uid": str(new_user.id.value), "rid": str(role_id)},
            )

            # المدير الأول يملك **كل** صلاحية مثبَّتة لا مجرد إسناد الدور:
            # مستودع الأدوار لا يكتب جدول الربط، فبدون هذا السطر يخرج
            # الدور بلا صلاحيات في `role_permissions` ويُحرم كل من ليس
            # سوبر أدمن من النظام. الوعد المعلن في المعالج («مدير كامل
            # الصلاحيات») يُنفَّذ هنا لا في واجهة العميل.
            granted = _grant_all_permissions(uow, role_id)
            if granted == 0:
                # لا صلاحيات مزروعة: الدور موجود لكن بلا كتالوج. المدير
                # يبقى سوبر أدمن فيصل إلى كل شيء، لكن الدور نفسه معطوب.
                logger.warning(
                    "setup bootstrap: admin role %s has no permissions seeded", role_id
                )

            # بيانات المنشأة — نفس مفاتيح معالج البداية وشاشة الإعدادات.
            _write_setting(uow, "company_name", company_name)
            for key, value in (
                ("company_address", company.address),
                ("company_city", company.city),
                ("company_country", company.country),
                ("company_phone", company.phone),
                ("company_email", company.email),
            ):
                cleaned = (value or "").strip()
                if cleaned:
                    _write_setting(uow, key, cleaned)

            # تسمية المستفيد: عملاء يطلقون «عميل / مستفيد / مشترك» على
            # الطرف الآخر، والتسمية تُستخدم في كل الشاشات والتقارير.
            if beneficiary_label:
                _write_setting(uow, "beneficiary_label", beneficiary_label)

            # العملة الافتراضية — USD أولاً (نفس مفتاح شاشة الإعدادات).
            _write_setting(uow, "accounting_base_currency", currency)
            # ضمان وجود العملات المرجعية قبل تثبيت العملة الأساسية: قاعدة
            # جديدة بلا زرع كانت تبقى بلا عملة أساسية فيصفر كل تقرير.
            _ensure_base_currency(uow)
            _set_base_currency(uow, currency)

            # ترقيم الفواتير الافتراضي حتى تعمل أول فاتورة بلا إعداد إضافي.
            _write_setting(uow, "inv_prefix", "INV-")
            _write_setting(uow, "inv_start_number", "1")

            # القفل يُكتب داخل المعاملة نفسها: معاملة ناجحة = قفل مثبَّت.
            from datetime import datetime, timezone as _tz

            _write_setting(uow, KEY_LOCKED, "true")
            _write_setting(uow, KEY_COMPLETED_AT, datetime.now(_tz.utc).isoformat())

            uow.commit()

            logger.info("setup bootstrap completed (user=%s)", username)
            return ApiResponse(
                success=True,
                message="تم إعداد النظام بنجاح",
                data={
                    "user_id": str(new_user.id.value),
                    "username": username,
                    "company_name": company_name,
                    "base_currency": currency,
                    # عدد الصلاحيات الممنوحة فعلياً لهذا الدور — يُستخدم في
                    # الاختبارات، ويُثبت للعميل أن الأدمن كامل الصلاحيات.
                    "permissions_granted": granted,
                },
            )

    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001
        # التفصيل في السجلّ فقط — لا يُعاد للعميل أي نص من السائق.
        logger.error("setup bootstrap failed: %s", exc, exc_info=True)
        raise HTTPException(status_code=500, detail=MSG_GENERIC) from exc


# =============================================================================
# معالج التهيئة المتدرّج — المراحل 2-4 بعد إنشاء المدير
# =============================================================================
#
# لماذا هذا القسم منفصل عن /bootstrap؟ لأن الأولى تُنشئ الحساب وتقفل النظام
# نهائياً، أما هذه فمراحل **اختيارية** يمكن إتمامها الآن أو لاحقاً من
# الإعدادات. الخلط بينهما كان سيُقحم خطوات إعداد اختيارية في معاملة حرجة.
#
# علامة الإكمال `setup_wizard_completed` مستقلة عن `setup_locked` تماماً:
# المستخدم قد يُغلق البرنامج في منتصف المعالج ويعود فيجده من حيث تركه، بينما
# `setup_locked` يمنع إعادة التهيئة الأولى وحدها.

KEY_WIZARD_COMPLETED = "setup_wizard_completed"
KEY_WIZARD_STEP = "setup_wizard_step"
KEY_VISIBILITY_POLICY = "user_visibility_policy"
KEY_AI_PROVIDER_CONFIG = "ai_provider_config"
KEY_INVOICE_LAYOUT = "invoice_layout_id"
KEY_REPORT_LAYOUT = "report_layout_id"

#: مفاتيح سياسة الرؤية الخمسة — تعاقد ثابت مع الواجهة.
VISIBILITY_KEYS = (
    "visibility_costs_margins",
    "visibility_financial_reports",
    "visibility_warehouses_projects",
    "visibility_system_settings",
    "visibility_ai_tools",
)

#: الافتراضي الآمن: كل شيء مخفي عن غير المدير. المستخدم يوسّع لا يضيّق.
#: هذا هو الخيار الصحيح كبداية: الضرر من إظهار التكاليف لمن لا يجب أن
#: يراها أكبر بكثير من ضرر إخفائها حتى يُفعّلها المدير.
DEFAULT_VISIBILITY_POLICY: Dict[str, bool] = {key: False for key in VISIBILITY_KEYS}

#: قيم تخطيطات PDF المقبولة — مطابقة حرفياً لما يفهمه PdfTemplateKit.
ALLOWED_LAYOUTS = ("A4", "80mm")

#: مفتاح الرؤية الذي يحكم الوصول إلى أدوات الذكاء الاصطناعي.
VISIBILITY_AI_KEY = "visibility_ai_tools"

MSG_WIZARD_DONE = "تم إتمام معالج التهيئة."


def _read_setting(uow, key: str) -> Optional[str]:
    """قراءة إعداد نصّي داخل معاملة المستدعي."""
    from sqlalchemy import text as sa_text

    row = uow.session.execute(
        sa_text("SELECT value FROM settings WHERE key = :k"), {"k": key}
    ).mappings().first()
    if not row:
        return None
    value = row["value"]
    return None if value is None else str(value)


def _read_json_setting(uow, key: str, default: Any = None) -> Any:
    """قراءة إعداد JSON مع تراجع آمن عند تلف المحتوى."""
    import json as _json

    raw = _read_setting(uow, key)
    if not raw:
        return default
    try:
        return _json.loads(raw)
    except (ValueError, TypeError):
        logger.warning("setup wizard: setting %s is not valid JSON", key)
        return default


def _write_json_setting(uow, key: str, value: Any) -> None:
    """كتابة إعداد JSON — بنفس ذرّية المعاملة التي يكتب بها `_write_setting`."""
    import json as _json

    from sqlalchemy import text as sa_text

    uow.session.execute(
        sa_text(
            """
            INSERT INTO settings (key, value, category, is_json, updated_at)
            VALUES (:k, :v, :c, TRUE, NOW())
            ON CONFLICT (key) DO UPDATE SET
                value = EXCLUDED.value,
                category = EXCLUDED.category,
                is_json = TRUE,
                updated_at = NOW()
            """
        ),
        {"k": key, "v": _json.dumps(value, ensure_ascii=False), "c": CATEGORY},
    )


def _normalize_visibility(payload: Dict[str, Any]) -> Dict[str, bool]:
    """تطبيع سياسة الرؤية: خمسة مفاتيح منطقية فقط، بلا مفاتيح دخيلة.

    القيم غير المنطقية تُقرأ بـ`bool()` بعد تقبل النصوص `true/false`، لأن
    الواجهة قد تُرسل نصوصاً من حقول قديمة. أي مفتاح غير معروف **يُهمَل**
    بدل حفظه: سياسة الرؤية عقد مغلق، وتخزين مفاتيح عشوائية يفتح باب
    تجاوز لاحق إن قرأها كود لا يتوقعها.
    """
    out: Dict[str, bool] = {}
    for key in VISIBILITY_KEYS:
        if key not in payload:
            out[key] = DEFAULT_VISIBILITY_POLICY[key]
            continue
        value = payload.get(key)
        if isinstance(value, str):
            out[key] = value.strip().lower() in ("1", "true", "yes", "on")
        else:
            out[key] = bool(value)
    return out


def _normalize_layout(value: Any, default: str = "A4") -> str:
    """تخطيط PDF مقبول فقط (`A4` أو `80mm`)؛ أي شيء آخر يعود للافتراضي."""
    text = str(value or "").strip()
    return text if text in ALLOWED_LAYOUTS else default


def _require_wizard_admin():
    """تبعية: توكن صالح **و** صلاحية إدارة النظام.

    المعالج يعمل بعد إنشاء المدير الأول، فالتوكن موجود. لكن مسارات المعالج
    تُغيّر سياسة رؤية كل المستخدمين ومزوّد الذكاء الاصطناعي — فلا يجوز أن
    يصلها موظّف عادي بمجرد كونه مسجّلاً. الشرط: سوبر أدمن، أو دور admin، أو
    صلاحية `system_config`/`settings.manage_users` صراحةً.
    """
    from api_routers.shared import get_current_user

    async def _dependency(user: Dict[str, Any] = Depends(get_current_user)):
        permissions = {str(p) for p in (user.get("permissions") or [])}
        roles = {str(r) for r in (user.get("roles") or [])}
        allowed = (
            bool(user.get("is_super_admin"))
            or "admin" in roles
            or "system_config" in permissions
            or "settings.manage_users" in permissions
            or "manage_users" in permissions
        )
        if not allowed:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="إعداد النظام متاح لمدير النظام فقط.",
            )
        return user

    return _dependency


# =============================================================================
# نماذج طلب المعالج
# =============================================================================

class VisibilityPolicyRequest(BaseModel):
    """سياسة رؤية المستخدمين — خمسة أعلام منطقية."""

    visibility_costs_margins: Optional[bool] = None
    visibility_financial_reports: Optional[bool] = None
    visibility_warehouses_projects: Optional[bool] = None
    visibility_system_settings: Optional[bool] = None
    visibility_ai_tools: Optional[bool] = None


class AIProviderRequest(BaseModel):
    """ربط مزوّد ذكاء اصطناعي — عقد موحّد لكل المزوّدين.

    الحقول الستة ثابتة عبر المزوّدين (`provider_id` + `base_url` + `model` +
    `timeout` + `enabled` + `fallback_provider_id`)، والمفتاح منفصل لأنه
    **لا** يُخزَّن في قاعدة البيانات ولا يُعاد للعميل أبداً.
    """

    provider_id: str = Field(default="opencode", max_length=80)
    base_url: str = Field(default="", max_length=500)
    model: str = Field(default="", max_length=200)
    timeout: float = Field(default=60.0, ge=5.0, le=600.0)
    enabled: bool = False
    fallback_provider_id: str = Field(default="", max_length=80)
    #: مفتاح الوصول: يُمرَّر مرة واحدة ويُحفظ مشفّراً بصلاحيات مقيدة.
    #: القيمة الفارغة تعني «لا تغيير»، و`clear_key=true` يعني «احذف المفتاح».
    api_key: str = Field(default="", max_length=500)
    clear_key: bool = False


class WizardCompleteRequest(BaseModel):
    """إتمام المعالج — مع تخطيطات المخرجات المختارة إن وُجدت."""

    invoice_layout_id: str = Field(default="A4", max_length=10)
    report_layout_id: str = Field(default="A4", max_length=10)
    skipped_steps: list[str] = Field(default_factory=list)


# =============================================================================
# GET /api/setup/wizard
# =============================================================================

@router.get("/wizard", response_model=ApiResponse)
async def setup_wizard_state(
    _user: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """حالة المعالج كاملة في طلب واحد — يفتحه العميل مرة عند الدخول."""
    try:
        from core.services.ai.remote_provider import PROVIDER_CATALOGUE

        with bootstrap.uow() as uow:
            completed = (_read_setting(uow, KEY_WIZARD_COMPLETED) or "").lower() == "true"
            step = _read_setting(uow, KEY_WIZARD_STEP) or "visibility"
            policy = _read_json_setting(uow, KEY_VISIBILITY_POLICY, None)
            ai_config = _read_json_setting(uow, KEY_AI_PROVIDER_CONFIG, None)
            invoice_layout = _read_setting(uow, KEY_INVOICE_LAYOUT) or "A4"
            report_layout = _read_setting(uow, KEY_REPORT_LAYOUT) or "A4"

        if not isinstance(policy, dict):
            policy = dict(DEFAULT_VISIBILITY_POLICY)
        else:
            policy = _normalize_visibility(policy)

        provider_list = [dict(item) for item in PROVIDER_CATALOGUE]
        # لا يُعاد المفتاح أبداً — فقط «هل يوجد مفتاح» وقيمته المقنَّعة.
        try:
            from core.security import secret_store
            from core.services.ai.remote_provider import secret_name_for

            for item in provider_list:
                stored = secret_store.get_secret(secret_name_for(item["provider_id"]))
                item["has_key"] = bool(stored)
                item["key_masked"] = secret_store.mask(stored)
        except Exception as exc:  # noqa: BLE001 — الأسرار ليست شرط عرض الحالة
            logger.warning("setup wizard: secret store unavailable: %s", exc)
            for item in provider_list:
                item["has_key"] = False
                item["key_masked"] = ""

        return ApiResponse(
            success=True,
            message="حالة معالج التهيئة",
            data={
                "wizard_completed": completed,
                "current_step": step,
                "visibility_policy": policy,
                "ai_provider_config": ai_config if isinstance(ai_config, dict) else {},
                "providers": provider_list,
                "layouts": {
                    "invoice_layout_id": _normalize_layout(invoice_layout),
                    "report_layout_id": _normalize_layout(report_layout),
                    "allowed": list(ALLOWED_LAYOUTS),
                },
                "steps": {
                    "visibility": True,
                    "templates": True,
                    "ai": True,
                },
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.error("setup wizard state failed: %s", exc, exc_info=True)
        raise HTTPException(status_code=500, detail=MSG_GENERIC) from exc


# =============================================================================
# POST /api/setup/wizard/visibility
# =============================================================================

@router.post("/wizard/visibility", response_model=ApiResponse)
async def setup_wizard_visibility(
    payload: VisibilityPolicyRequest,
    _user: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """حفظ سياسة رؤية المستخدمين كسياسة افتراضية للنظام."""
    try:
        policy = _normalize_visibility(payload.model_dump(exclude_none=False))
        with bootstrap.uow() as uow:
            _write_json_setting(uow, KEY_VISIBILITY_POLICY, policy)
            _write_setting(uow, KEY_WIZARD_STEP, "templates")
            uow.commit()
        return ApiResponse(
            success=True,
            message="تم حفظ سياسة رؤية المستخدمين.",
            data={"visibility_policy": policy},
        )
    except Exception as exc:  # noqa: BLE001
        logger.error("setup wizard visibility failed: %s", exc, exc_info=True)
        raise HTTPException(status_code=500, detail=MSG_GENERIC) from exc


# =============================================================================
# POST /api/setup/wizard/ai
# =============================================================================

@router.post("/wizard/ai", response_model=ApiResponse)
async def setup_wizard_ai(
    payload: AIProviderRequest,
    _user: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """حفظ ربط المزوّد. المفتاح يذهب لمخزن الأسرار وحده، لا لقاعدة البيانات.

    الربط **اختياري كلياً**: حفظ مزوّد معطّلاً (`enabled=false`) حالة صحيحة
    ومقصودة، تُمثّل «تخطّي الآن» مع الاحتفاظ بما أدخله المستخدم.
    """
    provider_id = (payload.provider_id or "").strip()
    if not provider_id:
        raise HTTPException(status_code=400, detail="مزوّد الذكاء الاصطناعي مطلوب")

    config = {
        "provider_id": provider_id,
        "base_url": (payload.base_url or "").strip(),
        "model": (payload.model or "").strip(),
        "timeout": float(payload.timeout),
        "enabled": bool(payload.enabled),
        "fallback_provider_id": (payload.fallback_provider_id or "").strip(),
    }

    key_saved = False
    try:
        from core.security import secret_store
        from core.services.ai.remote_provider import secret_name_for

        secret_name = secret_name_for(provider_id)
        if payload.clear_key:
            secret_store.delete_secret(secret_name)
        elif (payload.api_key or "").strip():
            key_saved = secret_store.set_secret(secret_name, payload.api_key.strip())
    except Exception as exc:  # noqa: BLE001
        logger.error("setup wizard ai: secret store write failed: %s", exc)
        raise HTTPException(
            status_code=500,
            detail="تعذّر حفظ مفتاح الوصول بشكل آمن. لم يُغيَّر أي إعداد.",
        ) from exc

    try:
        with bootstrap.uow() as uow:
            _write_json_setting(uow, KEY_AI_PROVIDER_CONFIG, config)
            _write_setting(uow, KEY_WIZARD_STEP, "ai")
            uow.commit()
    except Exception as exc:  # noqa: BLE001
        logger.error("setup wizard ai failed: %s", exc, exc_info=True)
        raise HTTPException(status_code=500, detail=MSG_GENERIC) from exc

    return ApiResponse(
        success=True,
        message="تم حفظ إعداد مزوّد الذكاء الاصطناعي."
        if config["enabled"]
        else "تم حفظ الإعداد دون تفعيل المزوّد.",
        data={"ai_provider_config": config, "key_saved": key_saved},
    )


# =============================================================================
# POST /api/setup/wizard/ai/test
# =============================================================================

@router.post("/wizard/ai/test", response_model=ApiResponse)
async def setup_wizard_ai_test(
    payload: AIProviderRequest,
    _user: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """«اختبار الاتصال» — يستخدم عقد `AIProvider.health_check` القائم.

    لا نحفظ شيئاً هنا: الاختبار يجب أن يكون بلا أثر جانبي، وإلا صار اختبار
    مزوّد خاطئ يُفسد الإعداد الصحيح الذي كان محفوظاً.
    """
    provider_id = (payload.provider_id or "").strip() or "opencode"
    # الاستيراد خارج try: `except` يحتاج الاسم معرَّفاً حتى لو فشل استيراد
    # السجل نفسه، وإلا تحوّل خطأ الاستيراد إلى NameError يخفي السبب.
    from core.services.ai.base import AIProviderError

    try:
        from core.services.ai.registry import build_default_registry

        configs = {
            provider_id: {
                "base_url": (payload.base_url or "").strip(),
                "model": (payload.model or "").strip(),
                "timeout": float(payload.timeout),
                "enabled": True,
                "fallback_provider_id": (payload.fallback_provider_id or "").strip(),
            }
        }
        registry = build_default_registry(configs)
        provider = registry.get(provider_id)
        if provider is None:
            return ApiResponse(
                success=False,
                message="مزوّد غير معروف.",
                data={"connected": False, "error_reason": "unknown_provider", "provider_id": provider_id},
            )
        report = provider.health_check() or {}
        connected = bool(report.get("connected"))
        return ApiResponse(
            success=True,
            message=str(report.get("message_ar") or ("الاتصال ناجح." if connected else "تعذّر الاتصال.")),
            data={
                "provider_id": provider_id,
                "connected": connected,
                "endpoint": str(report.get("endpoint") or ""),
                "version": str(report.get("version") or ""),
                "error_reason": str(report.get("error_reason") or ""),
            },
        )
    except AIProviderError as exc:  # type: ignore[name-defined]
        return ApiResponse(
            success=True,
            message=str(exc),
            data={
                "provider_id": provider_id,
                "connected": False,
                "error_reason": str(getattr(exc, "reason", "") or "error"),
            },
        )
    except Exception as exc:  # noqa: BLE001 — الاختبار لا يُسقط الشاشة أبداً
        logger.warning("setup wizard ai test failed: %s", exc)
        return ApiResponse(
            success=True,
            message="تعذّر تنفيذ الاختبار. راجع العنوان والمفتاح ثم أعد المحاولة.",
            data={
                "provider_id": provider_id,
                "connected": False,
                "error_reason": "test_failed",
            },
        )


# =============================================================================
# POST /api/setup/wizard/complete
# =============================================================================

@router.post("/wizard/complete", response_model=ApiResponse)
async def setup_wizard_complete(
    payload: WizardCompleteRequest,
    _user: Dict[str, Any] = Depends(_require_wizard_admin()),
):
    """علامة إتمام المعالج على الخادم — فلا يُعاد فتحه بعد الخروج والدخول.

    التخطيطات تُحفظ هنا لأن المستخدم يختارها في خطوة القوالب، ولأنها
    الحقلان اللذان يقرأهما مولّد الـPDF فعلاً (`A4` أو `80mm`).
    """
    invoice_layout = _normalize_layout(payload.invoice_layout_id, "A4")
    report_layout = _normalize_layout(payload.report_layout_id, "A4")
    try:
        with bootstrap.uow() as uow:
            # التخطيطان يُكتبان في فئة ``advanced`` لأنها الفئة التي يقرأها
            # ``GET /api/settings`` ويعيدها للواجهة؛ وكتابتهما في فئة أخرى
            # كانت ستجعلهما غير مرئيّين لأي شاشة إعدادات.
            _write_setting(uow, KEY_INVOICE_LAYOUT, invoice_layout, "advanced")
            _write_setting(uow, KEY_REPORT_LAYOUT, report_layout, "advanced")
            # 🔑 الرافعة الفعلية للطباعة: ``print_paper_size`` هي التي يقرأها
            # ``PdfKitOptions.fromSettings`` و``InvoicePrintOptions`` معاً.
            # بلا هذه المرآة يبقى اختيار المستخدم في المعالج حبراً على ورق:
            # يُحفظ ولا يظهر في أي ورقة تُطبع.
            _write_setting(uow, "print_paper_size", invoice_layout, "advanced")
            _write_setting(uow, KEY_WIZARD_COMPLETED, "true")
            _write_setting(uow, KEY_WIZARD_STEP, "done")
            # في حال تخطّي المستخدم لخطوة الرؤية: نثبّت الافتراضي الآمن
            # بدل ترك المفتاح غائباً فيقرأه كود آخر كـ«لا سياسة».
            if _read_json_setting(uow, KEY_VISIBILITY_POLICY, None) is None:
                _write_json_setting(uow, KEY_VISIBILITY_POLICY, dict(DEFAULT_VISIBILITY_POLICY))
            uow.commit()
        return ApiResponse(
            success=True,
            message=MSG_WIZARD_DONE,
            data={
                "wizard_completed": True,
                "invoice_layout_id": invoice_layout,
                "report_layout_id": report_layout,
                "skipped_steps": list(payload.skipped_steps or []),
            },
        )
    except Exception as exc:  # noqa: BLE001
        logger.error("setup wizard complete failed: %s", exc, exc_info=True)
        raise HTTPException(status_code=500, detail=MSG_GENERIC) from exc
