# YASeen ERP — Single-Tenant Design Decision

**Status:** DECIDED (Phase 1 security review)
**Date:** recorded during remediation of audit findings P0-07 (and reclassification of the related IDOR findings).

## Decision

**YASeen ERP is a SINGLE-TENANT, single-company desktop application.**

There is exactly one company per database. Every row in every table belongs to that one company. There is no company column, no company switcher, and no row-level tenant isolation.

## What this means for engineering

1. **Do NOT add `company_id` scoping, a `companies` table, or tenant middleware.** If a future requirement calls for multi-company support, that is a *design phase with a schema migration*, not an incremental fix. It must be scoped and estimated as its own project.
2. **Authorization is role-based, not tenant-based.** `UserContext.permissions` and the `module.action` permission catalogue in `core/bootstrap/seed.py` control what a user may do. That is the correct security boundary for this product.
3. **Foreign keys are validated for correctness, not for tenant isolation.** When a handler accepts an id in the path, it must confirm that id *exists* and *is the right kind of record* before acting. It does not need to confirm "the id belongs to this company," because there is only one company.
4. **A `company_id` column does NOT imply multi-tenancy.** Some tables carry a `company_id` column with `DEFAULT 'default'` (e.g. POS tables, `core/bootstrap/startup.py`). These are vestigial. Do not treat their presence as evidence that tenant support exists, and do not write new code that filters on them as though it did.

## Why the audit finding was reclassified

The original finding described cross-tenant data leakage. In a single-tenant product that framing is wrong and would misdirect remediation. The real, valid defect is narrower:

> **Unvalidated foreign-key reference.** `POST /api/inventory/batches/{batch_id}/consume` accepted any `batch_id` and passed it straight to the command bus without confirming the batch existed.

This has been fixed in `api_routers/inventory.py` (`consume_stock_batch`): the batch is now resolved, a missing batch returns "not found", and when the caller supplies `entity_type`/`entity_id` the batch is verified to belong to that entity. Because the response is the same generic "not found" in all rejection cases, the endpoint does not confirm the existence of any other resource.

The same reclassification applies to the other inventory reads (`get_stock_quantity`, `get_stock_movements`, `get_stock_valuation`): they are not cross-tenant leaks. They are unvalidated-id reads, and the correct future hardening is a permission check plus existence validation — not tenant scoping.

## What was deliberately NOT done

- No `companies` table.
- No `company_id` foreign keys added to existing tables.
- No request-scoped company resolver / scoping middleware.
- No migration. (Note: this repository currently has **no migrations directory at all**; the schema is created from SQLAlchemy ORM metadata. Any future schema work needs a migrations story first — see the main audit's "Database Integrity" section.)

## If multi-company support is ever required

Treat it as a project, not a patch. Minimum scope: a `companies` table, `company_id` FKs across all transactional tables, a resolver that binds the caller's company per request, repository-level scoping, and backfill of existing rows. Until then, do not write code that assumes a company boundary that does not exist.
