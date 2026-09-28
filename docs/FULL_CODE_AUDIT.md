# YASeen ERP — Full Code Audit

**Commit audited:** `c34bf93` (branch `main`) · **Method:** read-only static analysis of 784 Python files, 41 API router modules, 246 Dart files. No code was modified, no migration run, no database touched.

**Method correction:** three sub-audits were run in parallel; every P0 below was re-verified directly against the source before inclusion. One sub-auditor finding was found to be **false and has been retracted in place** (see `SECURITY_AUDIT.md` P0-13).

## Companion documents
- `docs/ACCOUNTING_INTEGRITY_AUDIT.md` — accounting core, sales, payments (P0/P1 registers + flow tables)
- `docs/_audit_inventory.md` — inventory & purchasing
- `docs/_audit_financial.md` — multi-currency, tax, treasury, subledger, reports
- `docs/SECURITY_AUDIT.md` — security, auth, concurrency, audit trail, test map
- `docs/ERP_GAP_MATRIX.md`, `docs/TEST_COVERAGE_GAPS.md`

---

## Executive Summary

**YASeen ERP is a well-architected shell around an accounting engine that is not finished.** The domain modelling, Unit of Work, handler/DTO/command layering, and repository interfaces are genuinely professional. But when I traced the actual money paths, the same pattern appeared everywhere:

> **A capability is fully written, registered in the DI container, exposed in the UI — and never invoked by any business transaction.**

This is not "missing features". It is **inert features**, which is worse commercially, because the interface implies the feature works.

| Capability | State | Evidence |
|---|---|---|
| **Tax engine** | Written, registered, **unreachable** | `tax_context` is declared at `core/application/accounting/orchestrator.py:81` and referenced in **10 places, all inside that same file** (lines 131, 196, 219, 221, 224, 445). No caller anywhere sets it, so `_tax_engine.calculate_tax` (line 224) never fires. Every tax line in the journal is hand-added from a client-supplied `line.tax_rate`. |
| **Currency converter** | Written, registered, **no call site in any business flow** | `CurrencyConverter.convert` (`core/application/currency/services/currency_converter.py:18`) has exactly one consumer: `convert_currency_query_handler.py:20` — a read-only "what is 100 EUR in USD" endpoint. Meanwhile `core/application/funds/services.py:234,243` hard-codes `exchange_rate = Decimal('1')` for cross-currency transfers. |
| **Financial statements** | Written, registered, **returns zeros** | `FinancialStatementGenerator`'s four balance helpers are stubs: `_get_period_balances` → `return {}` (services.py:403), `_get_balances_as_of` → `return {}` (407), `_get_net_income` → `return Decimal('0')` (411), `_get_cash_balance` → `return Decimal('0')` (415). Balance Sheet, Income Statement and Cash Flow emit all-zero figures with `success: True`. |

And one that decides whether this can ever be sold:

> **The Trial Balance has no `is_posted` filter.** `get_trial_balance` filters only on date and currency — `core/infrastructure/db/postgres/ledger_repository.py:321-324` and the duplicate at `core/infrastructure/db/postgres/repositories.py:486-490`. Draft entries are included. Correctly-filtered sibling queries exist a few lines away in the same file (`repositories.py:260, 270, 318, 328`). **The one report an accountant opens first counts unposted drafts as real money.**

Two structural facts shape everything else:

1. **There are no migrations.** `git ls-files | Select-String 'migrat|alembic|\.sql$|trigger'` returns **empty**. The schema is created from ORM metadata. Consequence: no DB-level CHECK, no trigger, no FK for any accounting invariant, and **the live database schema cannot be inferred from the repository at all**.
2. **There are two accounting sources of truth** — `ledger_entries` and `journal_lines` — and different reports read different ones. The trial balance and reconciliation read `ledger_entries`; account statements and budget reports read `journal_lines`. They can and do disagree for the same period.

**Verdict: not production-ready, and not yet a commercial accounting engine.** The bones are good; the wiring that makes money trustworthy is missing. The single highest-value fact for the business: several of these defects produce *silently wrong numbers* rather than errors, so a demo will look perfect and a real customer's books will not balance.

---


## Architecture

The layering is real and mostly respected: `api_routers/` → `core/application/{handlers,commands,dtos}` → `core/domain/{entities,services,validators}` → `core/infrastructure/db/postgres/`, with a DI container in `core/bootstrap/modules/` and a Unit of Work at `core/infrastructure/db/postgres/unit_of_work.py`.

Verified strengths: `BaseHandler` (`core/application/handlers/base_handler.py:19-55`) gives every handler `with self._uow:` plus a single `_commit()`. `UserContext`/`require_permission` exist as a real authorization abstraction.

Architectural weaknesses (P2, but they caused the P0s):
- **DI singletons mutated per request.** `orchestrator._uow = uow` (`api_routers/pos/pos_service.py:103`), `engine._journal_repo = uow.journal_entries` (104), `self._stock_service._repo = self._uow.stock_movements` (`stock_movement_handlers.py:158`). On a multi-threaded worker two requests swap each other's session mid-transaction.
- **Raw SQL in the router layer.** `api_routers/payments.py:287-324` (allocation), `api_routers/settings.py:1444,1500,1534` (roles), and the POS/sales-cycle list endpoints. This bypasses domain rules rather than merely being a layering smell.
- **Dead duplicate services.** `core/application/inventory/services.py:47,64,69,74,91` is all `pass` stubs shadowing the real domain service. `PostgresPaymentAllocationRepository` (`repositories_payment.py:1087-1111`) is all `TODO`/`return None`.

---

## Accounting Engine

**Double entry is enforced in the domain, and that part is real.** Verified enforcement chain:
- Line level — `core/domain/accounting/entities.py:58-77` rejects a line with both debit and credit, rejects negatives, requires a currency.
- Entry level — `entities.py:208-243` `validate_for_posting()`: description required, ≥2 lines, not already posted, `_is_balanced()`, currency match.
- State transition — `entities.py:317-319` inside `post()`: `if total_debit != total_credit: raise UnbalancedEntryError`.
- Engine level — `posting_engine.py:188-242`: account existence/active, per-currency exact balance (217-224), fiscal period (227-240).

**But the guarantee has a hole and no database backstop.** The application-level check `orchestrator._check_balance` (orchestrator.py:606-632) is invoked **only when tax enrichment ran** (guard at 445-455). The journal-entry API (`api_routers/accounting.py:119-151`) creates entries with no balance check, and `journal_entry_repository.save()` performs no validation. A draft can therefore be persisted unbalanced by design — and since the Trial Balance does not filter `is_posted`, **that unbalanced draft then appears in the trial balance.**

**Journal lifecycle:** `post()` raises `AlreadyPostedError`, so a posted entry cannot be re-posted through the engine (`posting_engine.py:413-419`). Reversal is a real linked reversing entry (`journal_entries.reverses_entry_id` / `reversed_entry_id`), not a delete — that is the correct design. Weaknesses: `force=True` skips fiscal-period validation entirely (`posting_engine.py:432`) and is reachable from a non-admin path (`api_routers/settings.py:1819-1823`); `journal_lines` lacks the XOR CHECK constraint that `ledger_entries` has (`account_model.py:174` vs `:121-134`).

**Floating-point contamination of money:** amounts are converted with `float()` in the orchestrator line dicts (`orchestrator.py:230`, `post_invoice_handler.py:862`) against `Numeric(18,3)` columns.

**Financial statements are stubs** — see Executive Summary. They are *not* persisted to the books today (only the generic `save_report` blob path writes, `core/application/reports/services.py:69`). Corruption becomes permanent the moment `save_report` is enabled for these report types.

---

## Sales

**The invoice→GL→inventory path is atomic.** Verified stage by stage: number generation, draft insert, stock movement, COGS, journal + ledger (`commit=False`), fund balance with `SELECT ... FOR UPDATE` (post_invoice_handler.py:1097), invoice status — all inside one UoW with a single `_commit()` at line 1129. **Scenario 5 (failure after inventory update) does not produce partial state on this path.** This is the strongest part of the system.

**Returns are broken and are the worst defect in the audit.** `core/application/handlers/invoicing/return_invoice_handler.py`:
- Lines 92-96: `add_line(line)` reuses the **same `InvoiceLine` object** as the original posted invoice and then mutates `quantity = -line.quantity` — corrupting the original invoice in-session.
- Lines 164-176: restock calls `self._stock_service`, which is **never assigned in `__init__`** (lines 32-40), so it is always `None`. **Sales returns never restore stock.**
- It uses `StockMovementType.PURCHASE_RETURN` for a *sales* return.
- Lines 110-128: the reversal debits revenue per line and credits AR, but adds a tax line with no offset → debits ≠ credits, and `engine.post()`'s result is never checked.
- Purchase returns are **not implemented** at all.

**Payment allocation is bypassed by the API.** `api_routers/payments.py:287-324` implements allocation in raw SQL, skipping the domain service: no completed-payment check, no aggregate check, no invoice-remaining check, no currency match, and no update of `invoices.paid_amount`. Payments are over-allocatable while aging still reads them as unpaid. The domain service itself (`core/application/payments/services.py:362-374`) compares against the *full* payment amount rather than the unallocated remainder, and takes no row lock.

---

## Purchases

**There is no Purchase Invoice document.** The purchase order does all three jobs: `post_purchase_order_handler.py:275` creates the inbound `StockMovement` at *post* time — i.e. goods are stocked before any receipt — and `receive_purchase_order_handler.py:145` creates a **second** inbound movement for the same line. **Every purchase order double-counts its stock.** AP is recognized at PO-post time; there is no 3-way match, no goods-receipt document, no supplier-invoice document.

`api_routers/purchasing.py:242` (`return_purchase_order`) always creates a new draft PO with negated lines, with no link to the original order and no duplicate check — unlimited duplicate purchase returns.

---

## Inventory

**There is a real stock ledger, and there is a real, correct FIFO calculator. They are not connected.**

- **Real:** `StockMovementModel` (`core/infrastructure/db/models/inventory_models.py:25-91`) with `reference_type`/`reference_id` source references; on-hand is a derived signed SUM (`repositories_inventory.py:241-260`), not a drifting counter.
- **Real:** `FIFOCostCalculator.calculate_cogs` (`core/domain/inventory/services.py:36-91`) correctly consumes layers, splits partial layers, and raises on insufficient stock.

## Customers / Suppliers

Aging is **real and better than most**: `get_aging_report_handler.py:28-86` reads posted invoices and buckets 0-30/31-60/61-90/90+.

The subledger balances are **not GL-integrated**. Customer/supplier statements are built from raw documents, not from control-account balances, so "Customer Subledger == Customer Control Account" is not a property this system can even evaluate — there is no reconciliation check anywhere in the codebase. There are also duplicate, mutually inconsistent implementations of aging and statement-of-account, with different call sites selecting different ones.

---

## Cash & Treasury

Fund-to-fund transfer **is** correct: `transfer_funds_handler.py:597-604` creates a journal via the orchestrator and raises if it fails — so transfers do not spuriously hit revenue/expense. Good.

**Deposits and withdrawals create no journal at all.** Verified directly: `DepositFundHandler` (`deposit_fund_handler.py:26-84`) accepts a `posting_engine` in `__init__` (lines 38-40) and **never uses it**; DI registers it with `dependencies=["uow"]` only (`core/bootstrap/modules/funds.py:70-71`), so the engine is `None`. `WithdrawFundHandler` (line 42) does not even accept one. **Cash can be added to or removed from any fund with zero GL impact** — the fund subledger and the cash GL diverge silently, and cash reconciliation cannot detect it because the statements are stubs.

No bank reconciliation (statement matching, unmatched items) exists.

---

## Multi-Currency

**Effectively cosmetic.** The currency master table, `decimal_places`, and a JSONB `exchange_rates` map exist, but:
- No `exchange_rate` column on invoice lines, journal entries, or ledger entries.
- Historical rate lookup is a stub: `get_exchange_rate_history_query_handler.py:26-27` is `# TODO` then `return []`.
- A dated `exchange_rates` table model exists (with `effective_date` and a unique index) and is never written.
- **No realized FX gain/loss, no unrealized, no period-end revaluation.**
- `core/application/funds/services.py:234,243` hard-codes rate 1 for cross-currency transfers.
- `post_invoice_handler.py:838,859-864` debits in `invoice.currency` but credits revenue per `line.currency` with no conversion and no FX-difference line.

---

## Tax

Tax rates, tax-inclusive/exclusive logic, and a `TaxEngine` exist and are unit-tested. But the engine is **unreachable from any transaction** (Executive Summary), and the tax report is a STUB for the same reason. The Tax Report handler is registered, so the UI shows a working tax configuration that produces no tax accounting.

---

## Fixed Assets

## Security

Full register in `docs/SECURITY_AUDIT.md`. The critical items:

- **The JWT signing key is committed to git.** `.jwt_secret` is tracked (`git ls-files` confirms; `.gitignore` covers only `.env*`), and `config.py:53-80` prefers the file over env vars. Anyone with repo read access can mint a `super_admin` token. **Rotate this before anything else.**
- **Authorization is largely decorative.** ~276 of 281 routes call `get_current_user` (authentication), but only ~19 use `require_permission` (authorization). `api_routers/funds.py:93,121` — **deposit/withdraw have no permission check at all**: any authenticated user can move money. Same for `projects.py:217,236,255` and `customers.py:314` (dump any customer's full statement).
- **IDOR:** `api_routers/inventory.py:232,255,287,361` — `entity_id`/`batch_id` straight from the path with no scoping; line 361 lets a caller consume another tenant's batch.
- **SQL injection surface:** string-concatenated `WHERE` fragments interpolated into `text(f"...")` at `pos_service.py:1016-1265` and `sales_cycle/*_router.py`, plus `settings.py:1984,1988` where the audit-logs query itself is built with an f-string.
- **Credentials:** `Admin@123` hardcoded in `password_hasher.py:27,30,60,238`, in `seed.py:331` as the fallback, and in 9 root test scripts.
- **Optimistic locking is decorative:** only **2 of ~30+** models declare `__mapper_args__ = {"version_id_col": version}` (`account_model.py:64,106`); the rest are last-write-win.
- **Correctly implemented (credit where due):** bcrypt hashing; refresh-token rotation with reuse detection revoking the whole family (`api_routers/auth.py:131-136`); SHA-256 at-rest refresh tokens; `get_current_user` re-reads the user per request so deactivation is immediate.

**Correction to a sub-auditor's claim:** it reported that the idempotency middleware "is never registered." **That is false** — `@app.middleware("http")` at `config.py:216` registers it, and the atomic `ON CONFLICT ... RETURNING` claim (246-255) is sound. The real, narrower gap: it only engages when the client sends an `Idempotency-Key` header (223-225), covering ~5 endpoints. The sub-audit file has been corrected in place.

---

## Database Integrity

**No migrations, no triggers, no accounting CHECK constraints.** `ledger_entries` has an XOR check (`account_model.py:174`); `journal_lines` does not. Nothing prevents an unbalanced `journal_lines` set at the database level, and there is no `FOR UPDATE` in the accounting repositories. Foreign keys are weak: `stock_movements.entity_id` is free-text `String(100)` with no FK.

---

## Transactions

The UoW pattern is correct where used, and the sales posting path is genuinely single-commit. The failures are: `orchestrator.py:501` `if commit: self._uow.commit()` — a **conditional mid-operation commit**; `return_invoice_handler.py:146-161` mutating a shared `PostingEngine`'s internals; `api_routers/settings.py:1716-1845` performing year-end close in **three separate transactions**.

---

## Concurrency

- Optimistic locking: declared in ~30 models, configured in 2.
- Invoice numbering: `MAX(CAST(SUBSTRING(number FROM '\d+$') AS INTEGER)) + 1` with no lock (`repositories_invoice.py:703-719`) → duplicate numbers under concurrency. `release_number` (730-737) is **inverted** — it returns `existing is not None`.
- Payment numbering: `int(last.replace("PAY-","")) + 1` with `except Exception: next_number = 1` (`payments/services.py:54-55`) — one bad row restarts the series and mass-collides.
- `allocate_payment` has no row lock and checks against the wrong amount → concurrent allocations exceed the payment.
- Negative stock is a non-locking read-then-write.

---

## Tests

Full map in `docs/SECURITY_AUDIT.md` §3. **19 test files. 8 are genuine assertion-based unit tests, all Mock-based. 2 verify real DB state** (`test_payments_flow.py`, `test_po_flow.py` — the latter has a broken f-string at line 122 that makes its diagnostic a no-op). **9 are print-only smoke scripts that cannot fail.** `core/tests/integration/test_sales_cycle.py` contains **no `assert` statements at all**.

**There is no inventory, purchasing, or FIFO test file.** `test_inventory.py` is a manual script (`main()` at line 22, hardcoded URL and credentials) that pytest collects nothing from.

Consequence: the double-counted purchase receipt, the 30% COGS fallback, and the never-restocking sales return **all pass a green suite today**. The tests provide false confidence precisely where confidence is most dangerous.


## Critical Bugs (P0 — consolidated)

| # | Defect | Evidence |
|---|---|---|
| 1 | JWT signing key committed to git | `.jwt_secret` (tracked), `config.py:53-80` |
| 2 | Balance Sheet / Income Statement / Cash Flow return zeros with `success:True` | `financial_statements/services.py:400-415` |
| 3 | Trial Balance has no `is_posted` filter (both copies) | `ledger_repository.py:321-324`; `repositories.py:486-490` |
| 4 | Sales returns never restore stock (`_stock_service` always `None`) and corrupt the original invoice | `return_invoice_handler.py:92-96,164-176` |
| 5 | COGS falls back to a hardcoded 30% margin | `post_invoice_handler.py:609`; `get_profitability_report_handler.py:63` |
| 6 | Every purchase order double-counts stock (post + receive both create inbound movements) | `post_purchase_order_handler.py:275`; `receive_purchase_order_handler.py:145` |
| 7 | Fund deposit/withdraw post no journal entry | `deposit_fund_handler.py:38-84`; `funds.py:70-71` |
| 8 | Payment allocation bypassed by raw SQL in the router; over-allocatable | `api_routers/payments.py:287-324` |
| 9 | `complete_payment` in the service layer posts no journal, no fund movement | `payments/services.py:174-209` |
| 10 | `force=True` disables fiscal-period checks and is reachable non-admin | `posting_engine.py:432`; `settings.py:1819-1823` |
| 11 | Tax engine unreachable — `tax_context` never set by any caller | `orchestrator.py:81,131,196,219,224,445` |
| 12 | Currency converter has no business call site; cross-currency transfer hard-codes rate 1 | `currency_converter.py:18`; `funds/services.py:234,243` |
| 13 | Deposit/withdraw have no permission check; ~257 routes authenticated but unauthorized | `api_routers/funds.py:93,121` |
| 14 | `audit_logs` has no INSERT anywhere and no "why" field | `account_model.py:314-345`; `fund_advanced_models.py:510` |
| 15 | Optimistic locking configured on 2 of ~30 models | `account_model.py:64,106` only |
| 16 | Duplicate invoice/payment numbers under concurrency; `release_number` inverted | `repositories_invoice.py:703-737`; `payments/services.py:39-59` |
| 17 | Client-supplied `unit_cost` lets any caller set COGS | `api_routers/inventory.py:60` |
| 18 | No migrations/constraints; schema not reproducible from the repo | `git ls-files` search: empty |

---

## ERP Gap Matrix

| Module | Implemented | Correct | Tested | Production Ready | Issues |

## Production Readiness

**Not ready. Do not launch to paying customers with real books.**

The honest framing: this is a **well-built, well-layered application skeleton with a partially working accounting core**. Roughly 40 P0/P1 defects sit on the money paths. Several produce *silently wrong numbers* — a demo will look correct, which makes this more dangerous than an obviously broken build, not less.

### Phase 1 — Critical (financial corruption / security / data loss)
1. Rotate and purge `.jwt_secret`; make startup fail without `JWT_SECRET_KEY` in production.
2. Add `require_permission` to every mutating funds/projects/customers route; add a route-lint test that fails when one is missing.
3. Stop emitting zero financial statements — gate or disable the three handlers until the balance helpers are implemented.
4. Add `is_posted == True` to both trial-balance queries; collapse them into one.
5. Fix sales returns: deep-copy lines, assign `_stock_service`, use `SALES_RETURN`, mirror the original entry's lines, assert the post succeeded.
6. Kill the 30% COGS fallback — fail the posting instead of inventing a cost. Delete it from the profitability report too.
7. Remove movement creation from `post_purchase_order_handler`; receive becomes the single stock-in point.
8. Make fund deposit/withdraw post journals (the handler already has the hook).
9. Delete the raw-SQL allocation path in `api_routers/payments.py`; delegate to the domain service in the same transaction.
10. Restrict `force=True` to super-admin and audit every use.
11. Parameterize the f-string SQL in `pos_service.py`, `sales_cycle/*`, and `settings.py`.
12. Configure `version_id_col` on all financial aggregates, or take explicit row locks.
13. Add idempotency keys to invoice/payment/stock-movement POSTs (the middleware is already correct).
14. Start the audit trail actually writing, with a mandatory `reason`.

### Phase 2 — Commercial accounting
Real reconciliation (subledger ↔ control account, cash ↔ cash GL, inventory ↔ inventory GL) with hard failures on difference; stored transaction FX rate plus realized/unrealized FX; period closing and year-end close in one transaction; bank reconciliation; allocation/overpayment/credit balances; aging with dunning buckets; a migrations directory so the schema is reproducible and invariants can be DB-enforced; working Balance Sheet / Income Statement / Cash Flow.

### Phase 3 — ERP features
CRM, purchasing enhancements, warehouse management, advanced pricing, promotions, budgets, cost centers, manufacturing, HR. **Do not start any of this before Phase 1.** Every Phase 3 feature inherits the current money path; building on it multiplies the blast radius of the existing P0s.

### The direct answer to your question

> **Accounting Application, or real ERP accounting engine?**

**An accounting application — and, right now, not a reliable one.** It is a well-architected application with a partially-correct, partially-inert accounting core.

> **What specifically prevents it from reaching commercial-grade?**

Not architecture, and not effort — **wiring and enforcement**:

1. **The accounting primitives exist but are not connected to transactions.** Tax (`tax_context`), currency conversion, and the financial-statement balance helpers are the three engines that would make this an ERP. All three are unreachable or stubbed. That is the single biggest gap.
2. **No invariant is enforced at the database.** No migrations, no triggers, no cross-row balance constraint. The domain guards are real but bypassable, and the report that would expose a bypass (Trial Balance) does not filter drafts.
3. **The integrity checks do not exist.** There is not one reconciliation between any subledger and its control account. A system cannot detect the corruption it is currently producing.
4. **The money-moving paths have verified defects** — sales returns, purchase double-receipt, the COGS fallback, unposted fund movements, raw-SQL allocation.
5. **The tests cannot detect any of this.** Nine print-only scripts, zero inventory tests, and a green suite that currently passes with a 30% fake margin and double-counted stock.

The encouraging part: the Unit of Work, the domain journal engine, the sales posting transaction, the stock ledger, the FIFO calculator, the aging report, and the JWT/refresh-token implementation are all genuinely good work. The path from here is **wiring and enforcement, not rewriting** — which is exactly the constraint you set for this phase.

|---|---|---|---|---|---|
| Accounting | YES | PARTIAL | PARTIAL | **NO** | Domain double-entry real; balance check conditional, no DB backstop, statements are stubs, TB counts drafts |
| Sales | YES | PARTIAL | NO | **NO** | Atomic posting path good; returns broken, allocation bypassed, COGS faked |
| Purchases | PARTIAL | NO | NO | **NO** | No PI or GR document; stock double-counted; no 3-way match; returns fake |
| Inventory | PARTIAL | NO | NO | **NO** | Ledger real; layers never persisted; 30% fallback; no warehouses/batches; client sets cost |
| Customers | PARTIAL | PARTIAL | NO | **NO** | Aging real; balances not GL-integrated; no reconciliation |
| Suppliers | PARTIAL | PARTIAL | NO | **NO** | Same as customers; no PI source document |
| Treasury | PARTIAL | PARTIAL | NO | **NO** | Transfer correct; deposit/withdraw have no GL; no bank reconciliation |
| Multi-Currency | PARTIAL | NO | NO | **NO** | Cosmetic; no rate, no FX P/L, converter unused |
| Tax | PARTIAL | NO | PARTIAL | **NO** | Engine written and unit-tested but unreachable from transactions |
| Fixed Assets | PARTIAL | PARTIAL | NO | **NO** | Schedule real; no automated run; posting is external |
| Reports | PARTIAL | NO | NO | **NO** | BS/IS/CF are stubs; TB unfiltered; most read raw documents |
| Audit | NO | NO | NO | **NO** | No INSERT, no why-field, two schemas, deletable |
| Security | PARTIAL | NO | NO | **NO** | Key committed, authz largely absent, SQLi surface, IDOR |

---

---


Domain logic is real (schedule generation, straight-line, accumulated depreciation, `is_posted` guards at `entities.py:447,501`) and `services.py:379,616` does post journal entries. But the "creates the journal" step is commented as external (`entities.py:502`). **PARTIAL**: no automated depreciation run, and the test script asserts no persisted depreciation.

---

## Financial Reports

Full status table in `docs/_audit_financial.md`. Summary: **Balance Sheet, Income Statement, Cash Flow = STUB (all zeros).** Trial Balance, GL, Customer/Supplier Statement, Inventory Valuation, Stock Ledger, Sales, Purchase, Tax, Aging = PARTIAL, all reading raw documents or unfiltered ledger entries rather than posted GL. **No report except aging and the account statement is proven to read posted data.**

---

## Audit Trail

**Effectively not implemented.** `audit_logs` is read in several places but there is **no `INSERT INTO audit_logs` anywhere in the tree** — the table stays empty. Two competing schemas exist (`audit_logs`, `fund_audit_logs` at `fund_advanced_models.py:510`). `AuditLogModel` (`account_model.py:314-345`) has `old_state`/`new_state`/`changes` but **no reason/"WHY" field and no approver** — so even if populated, "who reversed this journal and why" is unanswerable. Not tamper-evident, freely deletable.

---

- **Dead: the `stock_layers` table.** `StockLayerModel` (inventory_models.py:236) is defined and referenced by nothing. **FIFO layers are never persisted.** Costing replays the entire movement history per line.
- **The 30% margin fallback is live.** `post_invoice_handler.py:609`: `except Exception: unit_cost = unit_price * Decimal('0.7')  # افتراض هامش ربح 30%`. Any FIFO exception books COGS at 70% of sale price and the sale posts anyway, logged only as a warning. The same constant is applied unconditionally in `get_profitability_report_handler.py:63,80,91` and `pos_service.py:191`.
- `valuation_service._calculate_cogs_fifo` (line 219) returns *remaining stock value* as "COGS" — admitted in its own comment.
- **A client can set COGS.** `SaleMovementRequest.unit_cost` (`api_routers/inventory.py:60`) flows straight into the outbound movement.
- Negative stock is prevented in exactly one place — `StockMovementService.create_outbound_movement` (`services.py:269-273`) — a non-locking read-then-write, and `post_invoice_handler.py:613-666` converts a shortage into a *partial* movement instead of rejecting.
- Batches/lots/serials/expiry, warehouses, and per-location stock: **absent**.

---

