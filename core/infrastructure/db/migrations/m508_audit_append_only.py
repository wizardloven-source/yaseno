# core/infrastructure/db/migrations/m508_audit_append_only.py
"""M5.08 - سجل تدقيق **ملحق فقط (append-only)** لا يُعدَّل ولا يُحذَف (P2).

**المشكلة:** ``audit_logs`` اليوم جدول عادي: أي مسار (أو خطأ برمجي، أو مستخدم
بصلاحية قاعدة البيانات) يستطيع ``UPDATE`` أو ``DELETE`` عليه، فيمحو أثر عملية
مالية حساسة بلا أن يترك أثراً. سجل تدقيق قابل للتلاعب لا يصلح دليلاً في
مراجعة ولا في نزاع ضريبي.

**الحل على ثلاث طبقات، لا شيء منها يُسقط الإقلاع:**

1. **أعمدة إضافية اختيارية** (لا تُحذف ولا تُعاد تسمية أي قائمة — تقارير
   ``/api/audit`` وواجهة Flutter تقرأ الأعمدة الحالية كما هي):

       actor_id     varchar(100)   من نفّذ العملية (المستخدم الفعلي)
       action       varchar(100)   الفعل الدقيق (create/update/post/…)
       before_json  jsonb          الحالة قبل
       after_json   jsonb          الحالة بعد
       request_id   varchar(64)    معرّف الطلب لتتبّع العملية الواحدة
       timestamp    timestamptz    زمن الحدث الموحّد

   الدوال القديمة (``user_id``, ``operation``, ``entity_type``,
   ``old_state``, ``new_state``, ``created_at``) تبقى **كما هي**؛ الأعمدة
   الجديدة تُملأ تدريجياً (NULL مسموح).

2. **فهارس مساندة** للاستعلامات الجديدة (فهرس ``request_id`` لتتبّع طلب واحد
   عبر عدة سجلات، وفهرس ``actor_id`` بالزمن).

3. **تريغر حارس** ``TR_PREVENT_AUDIT_MUTATION`` على ``BEFORE UPDATE OR
   DELETE`` يرفع ``audit_logs is append-only``. **يُستثنى** مسح ``DELETE``
   الذي يُنفَّذ داخل مسار الصيانة عبر ضبط
   ``SET LOCAL yaseno.audit_maintenance = 'on'`` في المعاملة نفسها (تنظيف
   بيانات اختبارية أو أرشفة محكومة)، فلا يُقصّ المستخدمون عن الصيانة المشروعة.

**آمنة تماماً:** كل أمر ``IF NOT EXISTS`` / ``CREATE OR REPLACE``، وكل خطوة
داخل ``try/except`` مع ``logger.warning`` ⇒ لا تُسقط الإقلاع ولا تُتلف بيانات؛
وإن كان الجدول غير موجود بعد (قاعدة جديدة) تُتخطّى الهجرة بهدوء.
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)

# الأعمدة الإضافية: (الاسم, التعريف)
_AUDIT_COLUMNS = (
    ("actor_id", "varchar(100) NULL"),
    ("action", "varchar(100) NULL"),
    ("before_json", "jsonb NULL"),
    ("after_json", "jsonb NULL"),
    ("request_id", "varchar(64) NULL"),
    ("timestamp", "timestamptz NULL DEFAULT now()"),
)

_AUDIT_INDEXES = (
    (
        "idx_audit_request_id",
        "request_id",
    ),
    (
        "idx_audit_actor_time",
        "actor_id, created_at",
    ),
)

# التريغر الحارس: يمنع UPDATE و DELETE على سجل التدقيق.
_GUARD_FUNCTION = """
CREATE OR REPLACE FUNCTION audit_logs_append_only_guard()
RETURNS TRIGGER AS $$
BEGIN
    IF current_setting('yaseno.audit_maintenance', true) = 'on' THEN
        RETURN OLD;
    END IF;
    RAISE EXCEPTION
        'audit_logs is append-only: % is not allowed on %',
        TG_OP, TG_TABLE_NAME
        USING ERRCODE = 'insufficient_privilege';
END;
$$ LANGUAGE plpgsql;
"""

_GUARD_TRIGGER_CREATE = """
CREATE TRIGGER trg_audit_logs_append_only
    BEFORE UPDATE OR DELETE ON audit_logs
    FOR EACH ROW
    EXECUTE FUNCTION audit_logs_append_only_guard();
"""


def ensure_audit_append_only_schema(session) -> int:
    """إضافة أعمدة التدقيق الجديدة وتريغر الحارس بشكل تكراري وآمن.

    Returns:
        عدد الخطوات التي نجحت (أعمدة + فهارس + تريغر).
    """
    # الجدول يُنشأ عبر ORM قبل هذه الهجرة؛ إن لم يوجد بعد فلا شيء لنؤمّنه.
    exists = session.execute(
        text("SELECT to_regclass('public.audit_logs') IS NOT NULL")
    ).scalar()
    if not exists:
        logger.warning(
            "[M5.08] تخطّي هجرة سجل التدقيق: الجدول audit_logs غير موجود بعد"
        )
        return 0

    applied = 0

    for name, definition in _AUDIT_COLUMNS:
        try:
            session.execute(text(
                f"ALTER TABLE audit_logs "
                f"ADD COLUMN IF NOT EXISTS {name} {definition}"
            ))
            applied += 1
        except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
            logger.warning(
                "[M5.08] تعذّر إضافة العمود %s إلى audit_logs: %s", name, exc
            )

    for name, columns in _AUDIT_INDEXES:
        try:
            session.execute(text(
                f"CREATE INDEX IF NOT EXISTS {name} "
                f"ON audit_logs ({columns})"
            ))
            applied += 1
        except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
            logger.warning(
                "[M5.08] تعذّر إنشاء الفهرس %s على audit_logs: %s", name, exc
            )

    try:
        session.execute(text(_GUARD_FUNCTION))
        # PostgreSQL لا يعرف CREATE OR REPLACE TRIGGER قبل الإصدار 14،
        # و DROP+CREATE هو النمط المتاح على كل الإصدارات.
        session.execute(text(
            "DROP TRIGGER IF EXISTS trg_audit_logs_append_only ON audit_logs"
        ))
        session.execute(text(_GUARD_TRIGGER_CREATE))
        applied += 1
    except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
        logger.warning(
            "[M5.08] تعذّر تثبيت تريغر الحارس على audit_logs: %s", exc
        )

    if applied:
        logger.info(
            "[M5.08] سجل التدقيق أصبح append-only (%s خطوة)", applied
        )
    return applied
