# core/infrastructure/db/migrations
"""Idempotent DDL migrations for M3.x modules.

These migrations add tables that were missing from the live schema
(`grn_items`, `supplier_invoices`, `boms`, `work_orders`, ...). They are
written as ``CREATE TABLE IF NOT EXISTS`` so they are safe to re-run on every
boot / test execution (rule: no force:true, idempotent, re-runnable).
"""
