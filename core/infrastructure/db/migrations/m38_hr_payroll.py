# core/infrastructure/db/migrations/m38_hr_payroll.py
"""M3.8 - HR / Payroll schema (employees, payroll, attendance, leave).

Proof rule: "الدليل = صفّ في القاعدة". Raw DDL tables not declared in ORM
Base.metadata (same pattern as M3.5/M3.7) - created idempotently here and
applied at startup.

Tables (blueprint M3.8, adapted to this single-tenant codebase - no cost_centers
table, no hard FK to users so tests can seed without a live user row):
  departments, employees, attendance_records, leave_types, leave_balances,
  leave_requests, payruns, payroll_items.

Accounts referenced (read from accounts before writing): 5110 salary,
5120 allowances, 5130 employer social, 2100 salary-payable, 1200 bank.
"""

from sqlalchemy import text

_DDL = """

CREATE TABLE IF NOT EXISTS departments (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code               varchar(50) NOT NULL,
    name               varchar(200) NOT NULL,
    cost_center_code   varchar(50) NULL,
    head_employee_code varchar(50) NULL,
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_departments_code UNIQUE (code)
);

CREATE TABLE IF NOT EXISTS employees (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_code   varchar(50) NOT NULL,
    name            varchar(200) NOT NULL,
    department_code varchar(50) NULL,
    job_title       varchar(100) NULL,
    hire_date       date NULL,
    status          varchar(20) NOT NULL DEFAULT 'active',
    salary_amount   numeric(15,2) NOT NULL DEFAULT 0,
    salary_currency varchar(3) NOT NULL DEFAULT 'USD',
    manager_code    varchar(50) NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    version         integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_employees_code UNIQUE (employee_code)
);

CREATE TABLE IF NOT EXISTS attendance_records (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_code varchar(50) NOT NULL,
    work_date     date NOT NULL,
    status        varchar(20) NOT NULL DEFAULT 'present',
    source        varchar(20) NOT NULL DEFAULT 'manual',
    clock_in      timestamptz NULL,
    clock_out     timestamptz NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_attendance UNIQUE (employee_code, work_date, source)
);

CREATE TABLE IF NOT EXISTS leave_types (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code          varchar(20) NOT NULL,
    name          varchar(100) NOT NULL,
    days_per_year integer NOT NULL DEFAULT 21,
    encashable    boolean NOT NULL DEFAULT false,
    CONSTRAINT uq_leave_types_code UNIQUE (code)
);

CREATE TABLE IF NOT EXISTS leave_balances (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_code varchar(50) NOT NULL,
    leave_code    varchar(20) NOT NULL,
    year          integer NOT NULL,
    entitled      integer NOT NULL DEFAULT 0,
    used          integer NOT NULL DEFAULT 0,
    pending       integer NOT NULL DEFAULT 0,
    remaining     integer NOT NULL DEFAULT 0,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_leave_balance UNIQUE (employee_code, leave_code, year)
);

CREATE TABLE IF NOT EXISTS leave_requests (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    employee_code varchar(50) NOT NULL,
    leave_code    varchar(20) NOT NULL,
    from_date     date NOT NULL,
    to_date       date NOT NULL,
    days          integer NOT NULL,
    status        varchar(20) NOT NULL DEFAULT 'pending',
    approved_by   varchar(100) NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    version       integer NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS payruns (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    payrun_number     varchar(50) NOT NULL,
    period            varchar(20) NOT NULL,
    status            varchar(20) NOT NULL DEFAULT 'prepared',
    total_gross       numeric(15,2) NOT NULL DEFAULT 0,
    total_net         numeric(15,2) NOT NULL DEFAULT 0,
    total_debit       numeric(15,2) NOT NULL DEFAULT 0,
    total_credit      numeric(15,2) NOT NULL DEFAULT 0,
    journal_entry_ids jsonb NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    created_by        varchar(100) NOT NULL DEFAULT 'admin',
    version           integer NOT NULL DEFAULT 1,
    CONSTRAINT uq_payruns_number UNIQUE (payrun_number)
);

CREATE TABLE IF NOT EXISTS payroll_items (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    payrun_id      uuid NOT NULL REFERENCES payruns(id) ON DELETE CASCADE,
    employee_code  varchar(50) NOT NULL,
    component_code varchar(20) NOT NULL,
    amount         numeric(15,2) NOT NULL,
    payable        varchar(20) NOT NULL,
    created_at     timestamptz NOT NULL DEFAULT now(),
    version        integer NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_employees_dept ON employees(department_code);
CREATE INDEX IF NOT EXISTS idx_attendance_emp  ON attendance_records(employee_code);
CREATE INDEX IF NOT EXISTS idx_leave_bal_emp  ON leave_balances(employee_code);
CREATE INDEX IF NOT EXISTS idx_leave_req_emp  ON leave_requests(employee_code);
CREATE INDEX IF NOT EXISTS idx_payroll_items  ON payroll_items(payrun_id);
"""


def ensure_hr_schema(session) -> None:
    """Idempotent DDL for the M3.8 HR/payroll tables."""
    session.execute(text(_DDL))
