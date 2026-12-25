# core/infrastructure/db/migrations/m503_settings_table.py
"""M5.03 - ضمان وجود جدول الإعدادات ``settings`` عند الإقلاع.

**المشكلة التي يحلّها هذا الترحيل:**

جدول ``settings`` غير معرَّف في ORM (لا صنف SQLAlchemy له ``__tablename__ =
"settings"``)، لذلك لا يُنشَأ في ``Base.metadata.create_all()`` ولا في
``create_tables_safe()``. كان إنشاؤه يعتمد على ``SettingsRepository._ensure_table()``
الذي يُنادى **كسولاً** فقط عند أول ``set()/get()``.

النتيجة: على تثبيت جديد — قبل أن يكتب أي شيء إعداداً واحداً — لا وجود للجدول.
و``GET /api/setup/status`` يقرأه بـ SQL خام عبر ``_is_locked()``، فيرمي
``psycopg.errors.UndefinedTable: relation "settings" does not exist``.

وبما أن ``_is_locked`` هو **أول** استعلام في المعاملة، فإن الاستثناء يُجهض
``uow()`` بكامله، فتفشل الاستعلامات الثلاثة السليمة بعده (users/roles/currencies)
رغم أنها كانت ستنجح. فيبقى ``db_ready = false`` مع ``reason = "tables"`` إلى
الأبد: شاشة البداية تنتظر حتى مهلة الـ 120 ثانية ثم تعرض «يستغرق التجهيز وقتاً
أطول من المعتاد» — وهي العلّة الثالثة المُبلَّغ عنها. النظام نفسه سليم تماماً
(``Bootstrap initialized successfully``) لكن الفحص لا يستطيع أن يرى ذلك.

**الحل:** إنشاء الجدول تكراريّاً في نفق الإقلاع، تماماً كبقية ترحيلات M3.5/M3.7/M5.00.
بهذا يوجد الجدول قبل أول طلب، ويستطيع ``/api/setup/status`` أن يقرأ حالة القفل.

الأعمدة مطابقة حرفياً لما يتوقعه ``SettingsRepository`` وما تكتبه
``api_routers/setup.py`` (key/value/category/is_json/created_at/updated_at)،
فلا تتعارض النسختان.

لا تُتلف أي بيانات موجودة: كل الأوامر تكراريّة (IF NOT EXISTS).
"""

from sqlalchemy import text

# نفس تعريف SettingsRepository._ensure_table حرفياً — مصدر واحد للحقيقة شكلاً.
_DDL = """

CREATE TABLE IF NOT EXISTS settings (
    key        VARCHAR(255) PRIMARY KEY,
    value      TEXT,
    category   VARCHAR(100) DEFAULT 'general',
    is_json    BOOLEAN DEFAULT FALSE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- قواعد قديمة قد تكون سبقت هذه الأعمدة: تُضاف تكراريّاً.
ALTER TABLE settings ADD COLUMN IF NOT EXISTS category   VARCHAR(100) DEFAULT 'general';
ALTER TABLE settings ADD COLUMN IF NOT EXISTS is_json    BOOLEAN DEFAULT FALSE;
ALTER TABLE settings ADD COLUMN IF NOT EXISTS created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE settings ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();

-- استعلامات شاشة الإعدادات تُرشِّح بالفئة، وهذا الفهرس يجعلها رخيصة.
CREATE INDEX IF NOT EXISTS idx_settings_category ON settings (category);
"""


def ensure_settings_schema(session) -> None:
    """إنشاء جدول الإعدادات بشكل تكراري (لا يُتلف بيانات موجودة)."""
    session.execute(text(_DDL))
