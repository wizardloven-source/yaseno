# core/infrastructure/db/migrations/m500_cheques.py
"""M5.00 - إدارة الشيكات والأوراق التجارية (الحزمة المتقدمة الثانية).

يُنشئ هذا الترحيل جدول ``cheques`` لإدارة الشيكات الواردة (من العملاء) والصادرة
(للموردين)، مع دورة حياة كاملة: حافظة الشيكات ← تحت التحصيل ← محصّل، ومسار
ارتداد يعكس القيد المحاسبي ويُعيد الرصيد إلى طرفه الأصلي.

كما يزرع الحسابات المحاسبية الافتراضية التي تعتمد عليها الوحدة إن لم تكن موجودة:
    1330  أوراق قبض - حافظة الشيكات   (أصل، تحت 1300)
    2130  أوراق دفع - برسم الدفع      (التزام، تحت 2100)

لا تُتلف أي بيانات موجودة: كل الأوامر تكراريّة (IF NOT EXISTS / WHERE NOT EXISTS).
"""

from sqlalchemy import text

_DDL = """

CREATE TABLE IF NOT EXISTS cheques (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    company_id         varchar(36) NOT NULL DEFAULT 'default',
    cheque_number      varchar(60) NOT NULL,
    cheque_type        varchar(20) NOT NULL DEFAULT 'incoming',
    bank_name          varchar(200) NOT NULL DEFAULT '',
    branch_name        varchar(200) NULL,
    drawer_name        varchar(200) NULL,
    amount             numeric(18,2) NOT NULL DEFAULT 0,
    currency_code      varchar(3) NOT NULL DEFAULT 'USD',
    issue_date         date NOT NULL,
    due_date           date NOT NULL,
    party_type         varchar(20) NOT NULL DEFAULT 'customer',
    party_id           uuid NULL,
    party_name         varchar(200) NULL,
    fund_id            uuid NULL,
    status             varchar(20) NOT NULL DEFAULT 'in_portfolio',
    journal_entry_id   uuid NULL,
    collected_entry_id uuid NULL,
    bounce_entry_id    uuid NULL,
    notes              text NULL,
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    created_by         varchar(100) NOT NULL DEFAULT 'admin',
    updated_by         varchar(100) NULL,
    version            integer NOT NULL DEFAULT 1,
    CONSTRAINT ck_cheques_type
        CHECK (cheque_type IN ('incoming', 'outgoing')),
    CONSTRAINT ck_cheques_party_type
        CHECK (party_type IN ('customer', 'supplier')),
    CONSTRAINT ck_cheques_status
        CHECK (status IN ('in_portfolio', 'under_collection',
                          'collected', 'bounced', 'cancelled')),
    CONSTRAINT ck_cheques_amount_positive
        CHECK (amount > 0),
    CONSTRAINT ck_cheques_due_after_issue
        CHECK (due_date >= issue_date)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_cheques_number
    ON cheques (company_id, cheque_number);

CREATE INDEX IF NOT EXISTS idx_cheques_status    ON cheques (status);
CREATE INDEX IF NOT EXISTS idx_cheques_due       ON cheques (due_date);
CREATE INDEX IF NOT EXISTS idx_cheques_party     ON cheques (party_type, party_id);
CREATE INDEX IF NOT EXISTS idx_cheques_type      ON cheques (cheque_type);
"""

# حسابات الأوراق التجارية الافتراضية (تُزرع مرة واحدة فقط)
_SEED_ACCOUNTS = """

INSERT INTO accounts (id, code, name, account_type, parent_code,
                      is_active, description, currency,
                      created_at, updated_at, created_by, version)
SELECT gen_random_uuid(), '1330', 'أوراق قبض - حافظة الشيكات',
       'asset'::account_type_enum, '1300', true,
       'شيكات واردة برسم التحصيل', 'USD', now(), now(), 'system', 1
WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE code = '1330');

INSERT INTO accounts (id, code, name, account_type, parent_code,
                      is_active, description, currency,
                      created_at, updated_at, created_by, version)
SELECT gen_random_uuid(), '2130', 'أوراق دفع - برسم الدفع',
       'liability'::account_type_enum, '2100', true,
       'شيكات صادرة للموردين', 'USD', now(), now(), 'system', 1
WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE code = '2130');
"""


def ensure_cheques_schema(session) -> None:
    """إنشاء جدول الشيكات وحساباته الافتراضية بشكل تكراري (لا يُتلف بيانات)."""
    session.execute(text(_DDL))
    session.execute(text(_SEED_ACCOUNTS))
