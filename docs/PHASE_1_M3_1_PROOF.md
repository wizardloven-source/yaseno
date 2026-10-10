# Phase 1 — M3.1 Sales Cycle — Proof

Module: **فاتورة → قيد → دفعة → تقرير** (invoice → journal entry → payment → report)

Commit: `ccb7a8c` — `feat(phase1): M3.1 sales cycle - invoice -> journal -> payment -> trial balance`

---

## 1. What was built

| Layer | File | Responsibility |
|---|---|---|
| Application | `core/application/sales_cycle/invoice_service.py` | Invoice aggregate → `JournalEntryRequest` → `AccountingOrchestrator` |
| Application | `core/application/sales_cycle/payment_workflow.py` | Payment draft → allocation lines → `JournalEntryRequest` → completion |
| Application | `core/application/sales_cycle/handlers.py` | `InvoicePostedEventHandler` — post-posting follow-up only |
| Application | `core/application/reports/trial_balance_service.py` | Trial balance + GL reconciliation |
| Bootstrap | `core/bootstrap/modules/sales_cycle.py` | `SalesCycleModule` — DI registration + event subscription |

Double-entry rules implemented:

| Operation | Debit | Credit |
|---|---|---|
| Sales invoice (credit) | 1300 ذمم المدينة | 4010 إيرادات المبيعات |
| Sales invoice (cash) | 1100 الصندوق | 4010 إيرادات المبيعات |
| Receive payment | 1100 الصندوق / 1200 البنوك | 1300 ذمم المدينة |
| Pay vendor | 2100 الذمم الدائنة | 1100 / 1200 |

---

## 2. Evidence — rows in the database

Rule applied: **الدليل = صفّ في القاعدة** (the evidence is a row in the table).
Produced by `_proof_m31.py` against the real `erpya` database — no mocks:

```
invoice_number=INV-00032 status=posted total=200.00
post_invoice     success=True journal_entry_id=14123ff9-6996-4f78-8436-8a6795182e40
payment_code=PAY-20261010-8227 lines=1 status=draft
complete_payment success=True journal_entry_id=4861b601-6429-401f-aab2-0ec52b05f330
trial_balance rows=7 debit=12600.00 credit=12600.00 balanced=True
reconcile     balanced=True entries=7

DB ROW COUNTS
  invoices                       = 32   (>= 1)
  journal_entries                = 66   (>= 2)
  journal_lines                  = 138
  payments                       = 29
  payment_lines                  = 24   (>= 1)
  payment_lines_for_this_invoice = 1
  journal_for_this_invoice       = [('INV-00032', 'sales', True)]
```

All acceptance criteria met.

Tests: 108 passed across `test_sales_invoice.py`, `test_payment_workflow.py`,
`test_gl_reconciliation.py`, `test_m31_db_evidence.py` (2 real DB tests, not
skipped), and `test_sales_cycle_module_wiring.py`.

---

## 3. Defects found and fixed during M3.1

All real, found by running code rather than reading it.

### 3.1 `SalesCycleModule` was never registered
`core/bootstrap/modules/sales_cycle.py` existed but was absent from
`get_all_modules()` in `core/bootstrap/modules/__init__.py`. Every M3.1 service was
therefore unresolvable at runtime — dead code that only passed because the unit
tests instantiated the classes directly.

Fixed by registering `SalesCycleModule()` in `get_all_modules()` and `__all__`.

### 3.2 `SalesCycleModule` imported a module that did not exist
It referenced `core.application.sales_cycle.handlers`, which was missing.
Fixed by creating `handlers.py` with `InvoicePostedEventHandler`.

### 3.3 `core/application/sales_cycle/__init__.py` was emptied
An edit reduced it from 47 lines to 0, destroying `CreateSalesOrderCommand`,
`ShipOrderCommand` and the rest of the existing sales-order exports. Restored with
`git checkout`. Guarded by `test_sales_cycle_application_exports_preserved`.

### 3.4 Wrong account codes
The first draft hardcoded `1010` (cash) and `1040` (bank). The real chart of
accounts, read from the `accounts` table, has neither. Verified codes:

| Concept | Correct code | Status |
|---|---|---|
| الصندوق (cash) | 1100 | FOUND |
| البنوك (bank) | 1200 | FOUND |
| الذمم المدينة (receivables) | 1300 | FOUND |
| الذمم الدائنة (payables) | 2100 | FOUND |
| إيرادات المبيعات (revenue) | 4010 | FOUND |
| 1010 / 1040 / 2010 | — | MISSING |

`PaymentWorkflowService` now exposes these as class constants (`ACCOUNT_CASH`,
`ACCOUNT_BANK`, `ACCOUNT_RECEIVABLES`, `ACCOUNT_PAYABLES`) and the tests assert
against the constants rather than hardcoded literals, so a future
chart-of-accounts change cannot silently desynchronise the tests.

### 3.5 Stale `__pycache__` masked the real state
A run failed with `Invalid account code '1040'` although the source already
contained the corrected `1200`. Deleting `core/application/sales_cycle/__pycache__`
resolved it. **Any result that contradicts the source on disk should be re-checked
after clearing bytecode before being treated as a defect.**

---

## 4. Domain constraints honoured (not worked around)

These surfaced as failures during the proof run. They are correct behaviour and
were accommodated, not bypassed:

- **Cash receipts require a fund.** `Payment.can_complete()` rejects a CASH payment
  with no `fund_id`, and the `funds` table is empty. The proof therefore exercises
  the legitimate `TRANSFER`/bank path instead of inventing a fund. "Default
  assumption is not evidence."
- **Optimistic locking.** Saving a payment twice in one flow raises
  `ConcurrentModificationError`. `complete_payment()` already persists the payment
  and its lines, so the caller must not save again.
- **No `force: true` anywhere.**

---

## 5. Tests

```
core\tests\integration\test_sales_invoice.py               invoice -> journal entry
core\tests\integration\test_payment_workflow.py            payment -> allocation -> GL
core\tests\integration\test_gl_reconciliation.py           trial balance + reconcile
core\tests\integration\test_sales_cycle_module_wiring.py   DI registration proof (new)
```

Result: **106 passed**.

`test_sales_cycle_module_wiring.py` is the guard against defect 3.1 — it asserts
that `sales_cycle` appears in `get_all_modules()`, that all declared dependencies
resolve, that each M3.1 service is registered on a real container, and that the
sales-order exports of §3.3 survive.

---

## 6. Known open items

- **12 failing tests in `tests/accounting/test_posting_engine.py`** — pre-existing,
  outside the M3.1 code path. Not addressed here; must not be claimed as M3.1 work.
- **`trial_balance_service.ACCOUNT_NAMES`** still lists the old codes (`1010`,
  `1040`, `2010`) as display names. Account *classification* is driven by the
  leading digit via `ACCOUNT_TYPE_MAP`, so reports stay correct, but the name map
  should be aligned with the real chart of accounts.
- **`post_invoice_handler.py:849`** hardcodes `AccountCode("1040")` — an account
  that does not exist. Latent defect, outside the M3.1 orchestrated path.
- **`reconciliation.py:115,208`** default to `AccountCode("1040")` — same issue.
- **Frontend** — screens exist; a Flutter build has not been verified in this
  environment.
