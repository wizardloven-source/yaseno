# core/infrastructure/db/migrations/m509_reconciliation_tables.py
"""M5.09 - جداول التسوية البنكية تُنشأ في الإقلاع لا في كل طلب (P4).

**المشكلة:** ``api_routers/reconciliation.py`` كان ينفّذ أربعة أوامر
``CREATE TABLE IF NOT EXISTS`` **داخل جسم كل طلب** عبر الدالة
``_ensure_reconciliation_tables``. النتيجة:

* كل نداء API يحمل معه أربعة أوامر DDL — و DDL في PostgreSQL يأخذ قفلاً
  على الكتالوج، فيتزاحم الطلبات المتزامنة على قفل واحد بلا داع.
* معاملة إنشاء التسوية تحتوي DDL وبيانات معاً؛ وإن فشل لاحقاً في الطلب
  يتدحرج إنشاء الجدول أيضاً فلا يُحفظ شيء.
* لا أثر للبنية في مكان واحد يمكن مراجعته (الهجرات).

**الحل:** الجداول تُنشأ عند الإقلاع ضمن هذه الهجرة (نمط m508 نفسه)،
و``_ensure_reconciliation_tables`` تبقى حرساً رخيصاً: علم في الذاكرة
يجعلها لا تُنفّذ شيئاً بعد أول نجاح، وتبقى شبكة أمان لقاعدة قديمة.

الجداول الأربعة وأعمدتها **كما هي حرفياً** — لم يتغير أي اسم عمود ولا نوع،
لأن مسارات ``reconciliation.py`` تقرأ وتكتب بهذه الأسماء.

**آمنة تماماً:** كل أمر ``IF NOT EXISTS``، وكل خطوة داخل ``try/except``
مع ``logger.warning`` ⇒ لا تُسقط الإقلاع ولا تُتلف بيانات.
"""

import logging

from sqlalchemy import text

logger = logging.getLogger(__name__)

# الجداول الأربعة: (الاسم, أمر الإنشاء الكامل)
_RECONCILIATION_TABLES = (
    (
        "bank_statements",
        "CREATE TABLE IF NOT EXISTS bank_statements ("
        " id UUID PRIMARY KEY, account_code VARCHAR(20) NOT NULL, bank_name VARCHAR(200) NOT NULL, "
        " account_number VARCHAR(50) NOT NULL, statement_date DATE NOT NULL, "
        " opening_balance NUMERIC(15,2) NOT NULL DEFAULT 0, closing_balance NUMERIC(15,2) NOT NULL DEFAULT 0, "
        " currency VARCHAR(3) NOT NULL DEFAULT 'USD', file_name VARCHAR(500), file_content TEXT, file_hash VARCHAR(64), "
        " uploaded_at TIMESTAMPTZ NOT NULL DEFAULT now(), uploaded_by VARCHAR(100) NOT NULL DEFAULT 'system', "
        " created_at TIMESTAMPTZ NOT NULL DEFAULT now(), statement_metadata JSONB DEFAULT '{}'::jsonb)",
    ),
    (
        "reconciliations",
        "CREATE TABLE IF NOT EXISTS reconciliations ("
        " id UUID PRIMARY KEY, bank_statement_id UUID NOT NULL UNIQUE, account_code VARCHAR(20) NOT NULL, "
        " reconciliation_date TIMESTAMPTZ NOT NULL, status VARCHAR(20) NOT NULL DEFAULT 'draft', "
        " reconciliation_type VARCHAR(20) NOT NULL DEFAULT 'bank', "
        " opening_balance NUMERIC(15,2) NOT NULL DEFAULT 0, closing_balance NUMERIC(15,2) NOT NULL DEFAULT 0, "
        " bank_opening_balance NUMERIC(15,2) NOT NULL DEFAULT 0, bank_closing_balance NUMERIC(15,2) NOT NULL DEFAULT 0, "
        " currency VARCHAR(3) NOT NULL DEFAULT 'USD', journal_entry_id UUID, notes TEXT, "
        " created_by VARCHAR(100) NOT NULL DEFAULT 'system', created_at TIMESTAMPTZ NOT NULL DEFAULT now(), "
        " updated_at TIMESTAMPTZ NOT NULL DEFAULT now(), completed_by VARCHAR(100), completed_at TIMESTAMPTZ, "
        " version INTEGER NOT NULL DEFAULT 1, reconciliation_metadata JSONB DEFAULT '{}'::jsonb)",
    ),
    (
        "reconciliation_matches",
        "CREATE TABLE IF NOT EXISTS reconciliation_matches ("
        " id UUID PRIMARY KEY, reconciliation_id UUID NOT NULL, bank_line_id VARCHAR(100) NOT NULL, "
        " ledger_entry_id VARCHAR(100) NOT NULL, amount NUMERIC(15,2) NOT NULL, currency VARCHAR(3) NOT NULL DEFAULT 'USD', "
        " status VARCHAR(20) NOT NULL DEFAULT 'matched', matched_by VARCHAR(100) NOT NULL DEFAULT 'system', "
        " matched_at TIMESTAMPTZ NOT NULL DEFAULT now(), match_score INTEGER NOT NULL DEFAULT 0, notes TEXT, "
        " match_metadata JSONB DEFAULT '{}'::jsonb)",
    ),
    (
        "reconciliation_items",
        "CREATE TABLE IF NOT EXISTS reconciliation_items ("
        " id UUID PRIMARY KEY, reconciliation_id UUID NOT NULL, payment_id VARCHAR(100) NOT NULL, "
        " matched BOOLEAN NOT NULL DEFAULT FALSE, amount NUMERIC(15,2) NOT NULL DEFAULT 0, "
        " currency VARCHAR(3) NOT NULL DEFAULT 'USD', created_by VARCHAR(100), created_at TIMESTAMPTZ NOT NULL DEFAULT now())",
    ),
)

# فهارس مساندة: التسوية تُقرأ بحسابها وتاريخها، والمطابقات بتسويتها.
_RECONCILIATION_INDEXES = (
    ("idx_reconciliations_account_date", "reconciliations", "account_code, reconciliation_date"),
    ("idx_reconciliation_matches_recon", "reconciliation_matches", "reconciliation_id"),
    ("idx_reconciliation_items_recon", "reconciliation_items", "reconciliation_id"),
)


def ensure_reconciliation_schema(session) -> int:
    """إنشاء جداول التسوية البنكية وفهارسها بشكل تكراري وآمن.

    Returns:
        عدد الخطوات التي نجحت (جداول + فهارس).
    """
    applied = 0
    for name, ddl in _RECONCILIATION_TABLES:
        try:
            session.execute(text(ddl))
            applied += 1
        except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
            logger.warning(
                "[M5.09] تعذّر إنشاء الجدول %s: %s", name, exc
            )

    for index_name, table, columns in _RECONCILIATION_INDEXES:
        try:
            session.execute(text(
                f"CREATE INDEX IF NOT EXISTS {index_name} "
                f"ON {table} ({columns})"
            ))
            applied += 1
        except Exception as exc:  # pragma: no cover - يعتمد على حالة القاعدة
            logger.warning(
                "[M5.09] تعذّر إنشاء الفهرس %s: %s", index_name, exc
            )

    if applied:
        logger.info(
            "[M5.09] جداول التسوية البنكية جاهزة (%s خطوة)", applied
        )
    return applied
