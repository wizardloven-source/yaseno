# core/infrastructure/db/migrations/m502_payroll_advances.py
"""M5.02 - الرواتب وسلف الموظفين (الحزمة المتقدمة الثانية).

يُكمل هذا الترحيل بنية M3.8 الموجودة لتغطية دورة رواتب عملية كاملة:

* توسعة ``employees``        : بدلات، حساب الأجر، الموقع/الفرع.
* توسعة ``payruns``          : الصندوق الدافع، معرّف القيد، إجمالي السلف،
                               جهة الاعتماد وتاريخه.
* توسعة ``payroll_items``    : تفصيل الأجر الأساسي والبدلات والمكافآت والسلف
                               والخصومات والصافي لكل موظف.
* جدول جديد ``employee_advances`` : سلف/مكافآت/خصومات مرتبطة بشهر وتُسوَّى
                               تلقائياً عند اعتماد مسير ذلك الشهر.

ويزرع حساب السلف الافتراضي إن لم يكن موجوداً:
    1660  سلف الموظفين   (أصل، تحت 1000)

لا تُتلف أي بيانات موجودة: كل الأوامر تكراريّة (ADD COLUMN IF NOT EXISTS /
CREATE TABLE IF NOT EXISTS / WHERE NOT EXISTS).
"""

from sqlalchemy import text

_DDL = """

ALTER TABLE employees
    ADD COLUMN IF NOT EXISTS allowances_amount numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE employees
    ADD COLUMN IF NOT EXISTS gl_account_code varchar(20) NULL;

ALTER TABLE employees
    ADD COLUMN IF NOT EXISTS site_id uuid NULL;

ALTER TABLE employees
    ADD COLUMN IF NOT EXISTS payment_method varchar(20) NOT NULL DEFAULT 'cash';

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS fund_id uuid NULL;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS journal_entry_id uuid NULL;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS total_advances numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS total_allowances numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS employee_count integer NOT NULL DEFAULT 0;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS approved_at timestamptz NULL;

ALTER TABLE payruns
    ADD COLUMN IF NOT EXISTS approved_by varchar(100) NULL;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS employee_name varchar(200) NULL;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS basic_salary numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS allowances_amount numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS bonus_amount numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS advances_deducted numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS other_deductions numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS gross_pay numeric(15,2) NOT NULL DEFAULT 0;

ALTER TABLE payroll_items
    ADD COLUMN IF NOT EXISTS net_pay numeric(15,2) NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS employee_advances (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    company_id        varchar(36) NOT NULL DEFAULT 'default',
    employee_code     varchar(50) NOT NULL,
    kind              varchar(20) NOT NULL DEFAULT 'advance',
    amount            numeric(15,2) NOT NULL DEFAULT 0,
    payroll_month     varchar(7) NOT NULL,
    advance_date      date NOT NULL DEFAULT CURRENT_DATE,
    status            varchar(20) NOT NULL DEFAULT 'open',
    payrun_id         uuid NULL,
    journal_entry_id  uuid NULL,
    notes             text NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    created_by        varchar(100) NOT NULL DEFAULT 'admin',
    version           integer NOT NULL DEFAULT 1,
    CONSTRAINT ck_employee_advances_kind
        CHECK (kind IN ('advance', 'bonus', 'deduction')),
    CONSTRAINT ck_employee_advances_status
        CHECK (status IN ('open', 'settled', 'cancelled')),
    CONSTRAINT ck_employee_advances_amount_positive
        CHECK (amount > 0)
);

CREATE INDEX IF NOT EXISTS idx_employee_advances_emp
    ON employee_advances (employee_code, status);
CREATE INDEX IF NOT EXISTS idx_employee_advances_month
    ON employee_advances (payroll_month, status);
"""

_SEED_ACCOUNTS = """

INSERT INTO accounts (id, code, name, account_type, parent_code,
                      is_active, description, currency,
                      created_at, updated_at, created_by, version)
SELECT gen_random_uuid(), '1660', 'سلف الموظفين',
       'asset'::account_type_enum, '1000', true,
       'سلف ومديونيات الموظفين على الشركة', 'USD', now(), now(), 'system', 1
WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE code = '1660');
"""


def ensure_payroll_advances_schema(session) -> None:
    """توسعة جداول الرواتب وإضافة جدول السلف بشكل تكراري (لا يُتلف بيانات)."""
    session.execute(text(_DDL))
    session.execute(text(_SEED_ACCOUNTS))
