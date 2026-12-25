# core/infrastructure/db/migrations/m501_fixed_assets_extension.py
"""M5.01 - توسعة الأصول الثابتة للإهلاك الآلي (الحزمة المتقدمة الثانية).

يُكمل هذا الترحيل جدول ``fixed_assets`` الموجود بحقول تسمح بحساب الإهلاك
الآلي شهرياً وترحيل قيده تلقائياً:

    useful_life_months                        العمر الإنتاجي بالأشهر
    asset_account_code                        حساب الأصل الثابت
    depreciation_expense_account_code         حساب مصروف الإهلاك
    accumulated_depreciation_account_code     حساب مجمع الإهلاك
    journal_entry_id                          آخر قيد إهلاك مرحّل

ويزرع الحسابات الافتراضية المستخدمة إن لم تكن موجودة:
    5140  إهلاك الأصول الثابتة   (مصروف)
    1510  مجمع إهلاك الأصول      (أصل مقابل)

لا تُتلف أي بيانات موجودة: كل الأوامر تكراريّة (ADD COLUMN IF NOT EXISTS /
WHERE NOT EXISTS)، والقيم الافتراضية للأعمدة الجديدة لا تمسّ الصفوف القائمة
إلا بإسناد صريح لحقل العمر الإنتاجي المشتق من ``useful_life_years``.
"""

from sqlalchemy import text

_DDL = """

ALTER TABLE fixed_assets
    ADD COLUMN IF NOT EXISTS useful_life_months integer NULL;

ALTER TABLE fixed_assets
    ADD COLUMN IF NOT EXISTS asset_account_code varchar(20) NULL;

ALTER TABLE fixed_assets
    ADD COLUMN IF NOT EXISTS depreciation_expense_account_code varchar(20) NULL;

ALTER TABLE fixed_assets
    ADD COLUMN IF NOT EXISTS accumulated_depreciation_account_code varchar(20) NULL;

ALTER TABLE fixed_assets
    ADD COLUMN IF NOT EXISTS journal_entry_id uuid NULL;

CREATE INDEX IF NOT EXISTS idx_fixed_assets_status
    ON fixed_assets (status);
"""

# اشتقاق العمر الإنتاجي بالأشهر للأصول القائمة التي لم يُضبط لها بعد
_BACKFILL = """

UPDATE fixed_assets
   SET useful_life_months = GREATEST(1, COALESCE(useful_life_years, 5) * 12)
 WHERE useful_life_months IS NULL;

UPDATE fixed_assets
   SET asset_account_code = '1500'
 WHERE asset_account_code IS NULL;

UPDATE fixed_assets
   SET depreciation_expense_account_code = '5140'
 WHERE depreciation_expense_account_code IS NULL;

UPDATE fixed_assets
   SET accumulated_depreciation_account_code = '1510'
 WHERE accumulated_depreciation_account_code IS NULL;
"""

_SEED_ACCOUNTS = """

INSERT INTO accounts (id, code, name, account_type, parent_code,
                      is_active, description, currency,
                      created_at, updated_at, created_by, version)
SELECT gen_random_uuid(), '5140', 'إهلاك الأصول الثابتة',
       'expense'::account_type_enum, '5100', true,
       'مصروف إهلاك الأصول الثابتة الدوري', 'USD', now(), now(), 'system', 1
WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE code = '5140');

INSERT INTO accounts (id, code, name, account_type, parent_code,
                      is_active, description, currency,
                      created_at, updated_at, created_by, version)
SELECT gen_random_uuid(), '1510', 'مجمع إهلاك الأصول',
       'asset'::account_type_enum, '1500', true,
       'مجمع إهلاك الأصول الثابتة', 'USD', now(), now(), 'system', 1
WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE code = '1510');
"""


def ensure_fixed_assets_extension(session) -> None:
    """إضافة حقول الإهلاك الآلي بشكل تكراري (لا يُتلف بيانات)."""
    session.execute(text(_DDL))
    session.execute(text(_SEED_ACCOUNTS))
    session.execute(text(_BACKFILL))
