# Accounting Core, Sales & Payments — Verified Findings

Scope: `core/domain/accounting`, `core/application/accounting`, `core/application/handlers/invoicing`, `core/application/handlers/payments`, `core/application/payments`, `api_routers/{accounting,payments,settings,reports}.py`, invoice/payment repositories.

## P0 — Blocking defects

| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| P0-1 | Returns | core/application/handlers/invoicing/return_invoice_handler.py | `ReturnInvoiceHandler.handle` | 110-121 | Reverse entry debits Revenue by `line.total` per line, credits AR by `sum(l.total)`; when `invoice.tax_amount > 0` a tax line is added (123-128) with no offset, so debits > credits. `PostingResult` from `engine.post` (161) is never checked. | Return writes nothing or an unbalanced entry yet reports success; tax reversal wrong by the full tax amount. | Mirror the original entry's lines exactly; assert `engine.post(...).success` and raise on failure. |
| P0-2 | Returns | core/application/handlers/invoicing/return_invoice_handler.py | `ReturnInvoiceHandler.handle` | 92-96 | `add_line(line)` reuses the *same* `InvoiceLine` object as the original invoice, then mutates `quantity = -line.quantity` (94) and `tax_amount` (96) — mutating the original posted invoice in the same session. | Original posted invoice corrupted in-session; restock uses full quantities, not the returned subset. | Deep-copy each line, negate the copy, validate quantity against the original. |
| P0-3 | Returns | core/application/handlers/invoicing/return_invoice_handler.py | `ReturnInvoiceHandler.handle` | 146-161 | Bypasses `AccountingOrchestrator` and mutates shared `PostingEngine` internals (`_journal_repo`, `_ledger_repo`, `_period_repo`, `_account_repo`, `_uow`). | Concurrent requests race on the same engine; ledger rows can be written against another request's session. | Inject a per-request engine or route via the orchestrator (cf. post_invoice_handler.py:935-945). |
| P0-4 | Returns | core/application/handlers/invoicing/return_invoice_handler.py | `ReturnInvoiceHandler.handle` | 164-176 | Restock uses `StockMovementType.PURCHASE_RETURN` for a *sales* return, and calls `self._stock_service`, never assigned in `__init__` (32-40) — always `None`. | Sales returns never restore stock; inventory and COGS stay overstated permanently. | Use `StockMovementType.SALES_RETURN`; resolve the service from `self._uow.stock_movements`. |
| P0-5 | Payments | api_routers/payments.py | `allocate_payment` | 287-324 | Raw-SQL allocation bypasses the domain service: no completed-payment check, no aggregate check vs already-allocated, no invoice-remaining check, no currency match, no update of `invoices.paid_amount`/`payment_status`/`payments.allocated_amount`. | Payments over-allocatable to an invoice indefinitely while aging and invoice status read unpaid — GL and subledger diverge permanently. | Delete the raw path; delegate to `PaymentService.allocate_payment` (core/application/payments/services.py:302) in the same transaction. |
| P0-6 | Payments | core/application/payments/services.py | `allocate_payment` | 354-358 | Currency mismatch is only logged; amounts are compared and added across currencies (`remaining` 362, `paid_amount` 377). | FX invoices settled with a same-number different-currency amount; AR balances numerically wrong. | Hard-fail on mismatch, or convert at a stored rate and post the FX difference. |
| P0-7 | Payments | core/application/payments/services.py | `allocate_payment` | 370-374 | Guard compares `amount > payment.amount` (full payment), not the unallocated remainder; no row lock on payment or invoice (`select` 325-338, no `with_for_update`). | Concurrent allocations each pass the check and push `payment.allocated_amount` above the payment amount. | Lock rows; check `payment.amount - payment.allocated_amount`. |
| P0-8 | Payments | core/application/payments/services.py | `complete_payment` | 174-209 | Only flips `status`/`completed_at` — no journal entry, no fund movement, no allocation effects. The routed endpoint (api_routers/payments.py:220) dispatches `CompletePaymentCommand`, so any other caller completes payments with zero GL impact. | Cash receipts with no Dr Cash / Cr AR entry; fund ledger and GL diverge. | Delegate to `CompletePaymentHandler` or remove in favour of the single command path. |

| P0-9 | Accounting | core/application/handlers/payments/complete_payment_handler.py | `_build_journal_entry_request` | 86-88 | Account codes `1010`/`1020`/`2010` hardcoded; `accounting_settings` ignored, unlike the invoice path (post_invoice_handler.py:828-834). | Payments post to accounts outside the configured chart; trial balance splits cash/AR across two codes. | Read codes from `self._uow.settings.get_accounting_settings()`. |
| P0-10 | Fiscal period | core/domain/accounting/posting_engine.py | `_post_internal` | 432, 442-443 | `force` skips all period validation (`check_period = not force`) with only a log line, and `force` is reachable from non-admin paths: api_routers/settings.py:1819-1823 posts the year-end closing entry with `force=True`; api_routers/settings.py:1673 calls `closing_service.close_period(..., force=True)` from an endpoint with no permission check (1656-1658). | Any authenticated user can close periods with the period check disabled; entries land in closed periods. | Restrict `force` to super-admin and audit it; never pass `force=True` from the close endpoint. |
| P0-11 | Numbering | core/infrastructure/db/postgres/repositories_invoice.py | `get_next_number` | 703-719 | `MAX(CAST(SUBSTRING(number FROM '\d+$') AS INTEGER)) + 1`, no `FOR UPDATE`, no sequence, no uniqueness retry. `reserve_number` (721-728) is a read-only existence check; `release_number` (730-737) returns `existing is not None` — inverted. | Concurrent invoice creation yields duplicate numbers; `release_number` reports the opposite of reality. | Use a sequence row locked `FOR UPDATE`; make `release_number` return `not existing`. |
| P0-12 | Numbering | core/application/payments/services.py | `generate_payment_number` | 39-59 | `int(last_payment.number.replace("PAY-", "")) + 1` with `except Exception: next_number = 1` (54-55). No locking; any non-numeric suffix resets the counter to 1. | Duplicate `PAY-` numbers; one bad row restarts the series, causing mass collisions. | Sequence/table approach; never reset on parse failure. |

## P1 — Significant defects


| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| P1-1 | Sales/GL | core/application/handlers/invoicing/post_invoice_handler.py | `_build_journal_entry_request` | 838, 859-864 | Debit line uses `invoice.currency`; revenue credit lines use each `line.currency`. No FX conversion or FX-difference line. | Multi-currency entries fail per-currency balance in posting_engine.py:217-224, or land in the wrong bucket. | Convert revenue to invoice currency or add an explicit FX line. |
| P1-2 | Sales/GL | core/application/handlers/invoicing/post_invoice_handler.py | `_build_journal_entry_request` | 848-850 | Cheque/transfer hardcode bank account `"1040"` instead of a configured account. | 1040 is auto-created by `ensure_system_accounts` (posting_engine.py:424-431); bank activity invisible to the configured chart. | Use a configured bank/clearing account. |
| P1-3 | Sales | core/application/handlers/invoicing/post_invoice_handler.py | `_update_inventory_with_movements` | 1057-1061 | `skip_unavailable` is driven by `self._force_post`, a mutable flag set by `set_force_post` (806) on a container-resolved handler. | Force-post state leaks between requests. | Pass the flag through the command. |
| P1-4 | Accounting | core/domain/accounting/entities.py | `validate_for_posting` | 234-241 | Currency check compares all lines to `lines[0].currency`; `add_line` (266-272) explicitly permits mismatch. | Legitimate multi-currency entries are permanently unpostable. | Replace with per-currency balance validation only. |
| P1-5 | Accounting | core/domain/accounting/entities.py | `add_line` | 263-264 | Zero-value lines rejected, but `TaxEnricher` (orchestrator.py:226-237) can append zero tax lines. | Invoice posting fails with `InvalidLineError` on zero-rated lines. | Allow zero tax lines or filter them in the enricher. |
| P1-6 | Accounting | core/domain/accounting/posting_engine.py | `_post_internal` | 472-498, 520-526 | Ledger rows are written (482-490) *before* the journal is saved (501-512); on save failure it returns `success=False` with no rollback, and `_post_without_uow` (381-393) never rolls back. | Orphan `ledger_entries` rows for an unposted entry; the trial balance (reports.py:53-68) shows amounts with no journal support. | Post in one UoW with rollback on any failure; write the journal header first. |
| P1-7 | Accounting | core/domain/accounting/posting_engine.py | `validate` | 172, 206-215 | `_account_cache` is never invalidated; `ensure_system_accounts` (424-431) runs after a negative may already be cached. | Newly created system accounts fail validation until restart. | Invalidate cache on account creation. |
| P1-8 | Accounting | core/application/accounting/orchestrator.py | `create_journal_entry` | 500-509 | On failure it calls `self._uow.rollback()` (504) on the caller's UoW; `PostInvoiceHandler.handle` turns that into a raised `ValueError` (post_invoice_handler.py:1083-1086) inside `with self._uow:` (934), rolling back twice. | Inventory movements already flushed are rolled back; the raised error masks the real cause. | Do not roll back a UoW the orchestrator does not own when `commit=False`. |
| P1-11 | Sales | core/application/handlers/invoicing/cancel_invoice_handler.py | `handle` | 27-28, 41-47 | Cancellation blocked for posted invoices (41-42); the injected `posting_engine` is never used, so a posted invoice cannot be cancelled or reversed. | No correction path for posted invoices except the broken return flow. | Cancel posted invoices via a reversing entry through the orchestrator. |
| P1-12 | Sales | core/infrastructure/db/postgres/repositories_invoice.py | `delete_draft` | 751-758 | Draft delete allowed on status `draft` only, with no check that a journal entry already references it (`reference_number` = invoice number, post_invoice_handler.py:922). | Draft with a linked entry can be deleted, orphaning the entry. | Refuse deletion when a journal entry references the invoice. |
| P1-13 | Reports | api_routers/reports.py | `account_statement` | 277-299 | Reads `journal_lines`; `opening` is filtered in Python (295-296) after the SQL already restricts `entry_date <= to_date`, and the opening row is emitted only `if opening != 0` (299). | Statements read a different table than the trial balance (`ledger_entries`, 53-68); sub-cent opening balances vanish. | Query both ranges in SQL; source statements from `ledger_entries`. |
| P1-14 | Reports | api_routers/reports.py | `budget_vs_actual_report` | 521-528 | Actuals summed from `journal_lines` (not `ledger_entries`), one query per budget line. | Budget vs actual can disagree with the trial balance for the same period. | Single grouped query over `ledger_entries`. |
| P1-15 | Fiscal period | api_routers/settings.py | `close_fiscal_period` / `close_year` | 1656-1678, 1795-1844 | Neither endpoint has a permission/role check; `close-year` performs entry create, posting, and the period/year close in three separate transactions. | Failure after posting but before the flag update leaves posted closing entries with open periods; any user can trigger it. | Single transaction plus `require_permission`. |


## Double-entry enforcement points

- Line-level: `core/domain/accounting/entities.py:58-77` — rejects a line with both debit and credit, rejects negatives, requires a currency.
- Entry-level: `core/domain/accounting/entities.py:208-243` (`validate_for_posting`) — description required, ≥2 lines, not already posted, `_is_balanced()`, currency match.
- Engine-level: `core/domain/accounting/posting_engine.py:188-242` (`validate`) — account existence/active (206-215), per-currency debit == credit, exact (217-224), fiscal period (227-240).
- State transition: `core/domain/accounting/entities.py:281` (`post`) raises `UnbalancedEntryError` / `AlreadyPostedError`; invoked at `posting_engine.py:447`.
- Orchestrator-level: `core/application/accounting/orchestrator.py:606-632` (`_check_balance`) — per-currency sum, 0.01 tolerance, **only invoked when tax enrichment ran** (445-455).
- Not enforced: `api_routers/accounting.py:119-151` creates entries via `CreateJournalEntryCommand` with no balance check; the entry is validated only at posting time. No DB-level constraint.

## Journal lifecycle guarantees

| Stage | Guarantee | Evidence |
|---|---|---|
| Create (API) | none — draft may be unbalanced | api_routers/accounting.py:119-151 |
| Create (domain) | line rules + DTO validation | core/application/accounting/handlers.py:126-163; dtos.py:261 |
| Persist draft | `is_posted=False` | core/infrastructure/db/postgres/journal_entry_repository.py:654-669 |
| Post | already-posted rejected; validation run; `force` skips period only | posting_engine.py:413-419, 432-443 |

## Sales invoice → GL → inventory flow

| Stage | File | Function | DB op | Transaction |
|---|---|---|---|---|
| Number | core/application/handlers/invoicing/create_invoice_handler.py:78 | `handle` | `SELECT MAX(...)` (repositories_invoice.py:703) | in UoW, committed at :85 |
| Create draft | create_invoice_handler.py:82 | `handle` | INSERT invoices / lines | same UoW |
| Validations | post_invoice_handler.py:934-1030 | `handle` | reads customers, sites, funds, currencies, stock | inside `with self._uow` |
| Stock issue | post_invoice_handler.py:1058 | `_update_inventory_with_movements` (:543) | stock movement insert + `product.stock_quantity` update (:618-671) | same UoW |
| COGS | post_invoice_handler.py:876-892 | `_build_journal_entry_request` | derived from movement cost | in-memory |
| Journal + ledger | orchestrator.py:484; posting_engine.py:482 | `create_journal_entry` | INSERT journal_entries, journal_lines, ledger_entries | `commit=False`; outer UoW |
| Fund | post_invoice_handler.py:1097 | `_update_fund_balance_with_lock` (:683) | `SELECT ... FOR UPDATE` + UPDATE funds + INSERT fund_movements | same UoW |
| Invoice post | post_invoice_handler.py:1109-1110 | `invoice.post` + save | UPDATE invoices | same UoW |
| Commit | post_invoice_handler.py:1129 | `self._commit()` | COMMIT | single commit — atomicity holds here |

Atomicity is correct on this path only. It is undermined by P1-8 (orchestrator rollback inside a caller-owned UoW) and P1-9 (no balance check before stock is decremented).

## Payments & allocation

- Numbering: `core/application/payments/services.py:39-59` (P0-12).
- Completion: `api_routers/payments.py:220-241` → `CompletePaymentCommand` → `core/application/handlers/payments/complete_payment_handler.py:270-360`: journal via orchestrator (:316), fund movement with optimistic locking (:167+), single `_commit()` at :354. Hardcoded accounts (P0-9).
- A second completion path exists — `core/application/payments/services.py:174-209` — with no GL at all (P0-8). `payment_completed_event_handler.py:29` is a third, event-driven path that also builds entries directly.
- Allocation has two divergent implementations: the domain service (`services.py:302-426`, correct domain rules but unlocked and currency-permissive) and the raw-SQL router path (`api_routers/payments.py:287-324`, no validation). The router path is the one reachable from the API today.
- GL vs subledger: cash is recognised at *payment completion* (Dr Cash / Cr AR) while `invoices.paid_amount` moves at *allocation*. With P0-5 the two never reconcile.
- Reversal: `services.py:428-537` decrements `paid_amount` and flips statuses but posts no reversing journal entry and writes no fund movement.

## Returns

Single implementation: `core/application/handlers/invoicing/return_invoice_handler.py`. Full return only (no partial quantities), no validation against returnable quantity, no persisted link back to the original invoice (81-90 — free-text notes only), unbalanced reversal (P0-1), shared line objects (P0-2), shared engine mutation (P0-3), restock never executes (P0-4). `ReturnInvoiceCommand` carries only `reason` (88). The return invoice is saved as a new draft (178) and is not itself posted, so the reversal entry has no document counterpart in the subledger.

## Fiscal period

- Table/CRUD: `api_routers/settings.py:1595-1709` (list, create, close, reopen). Create guards duplicate year+period (:1639-1643).
- Engine enforcement: `posting_engine.py:227-240` — `fiscal_year_service.validate_date_for_posting` and `period_repo.get_period_by_date`, both skipped when `force=True` (:432).
- Router enforcement: `api_routers/accounting.py:172-183` — outside the posting transaction (P1-10).
- Close: `api_routers/settings.py:1656-1678` → `closing_service.close_period(..., force=True)`; year-end close at :1716-1845 is three separate transactions (P1-15).
- Domain model `core/domain/accounting/services.py:274-287` (`FiscalPeriod.close` raises if already closed) is not the path used by these endpoints.

## Numbering

| Document | Implementation | Concurrency safe |
|---|---|---|
| Invoice | repositories_invoice.py:689-719 (`MAX` + 1) | no |
| Payment | core/application/payments/services.py:39-59 (last + 1) | no |
| Purchase order | core/infrastructure/db/postgres/repositories_purchase_order.py:489 | not verified (same pattern family) |
| Sales documents | core/application/sales/handlers.py:43 `get_next_sequence()` | not verified |

`reserve_number` / `release_number` (repositories_invoice.py:721-737) provide no reservation at all: `release_number` returns `True` when the number *exists* (P0-11).

## Report data sources

| Report | Source | File:line |
|---|---|---|
| Trial balance | `ledger_entries` JOIN `accounts` | api_routers/reports.py:53-68 |
| Account statement | `journal_lines` JOIN `journal_entries` (is_posted filter) | api_routers/reports.py:277-285 |
| Budget vs actual | `journal_lines` JOIN `journal_entries` (is_posted filter) | api_routers/reports.py:521-528 |
| Revenue/expense aging | `ledger_entries` JOIN `accounts` JOIN `journal_entries` | api_routers/settings.py:1752-1760 |
| Reconciliation trial balance | `accounts` LEFT JOIN `ledger_entries`, no is_posted filter on the journal | api_routers/reconciliation.py:457-462 |
| Inventory valuation | stock movements | core/domain/inventory/valuation_service.py |

Two accounting sources of truth coexist: `ledger_entries` and `journal_lines`. The trial balance and reconciliation read `ledger_entries`, which is written before the journal entry is persisted and is not rolled back on failure (P1-6) — the trial balance can therefore show amounts that no journal entry supports. Statements and budget reports read `journal_lines`, so they can disagree with the trial balance for the same period.

| Ledger write | per line, before journal save | posting_engine.py:472-490 |
| Journal save | version compare only when `get_by_id` exists | posting_engine.py:501-512 |
| Commit | only if `commit=True` and a UoW exists | posting_engine.py:529-538 |
| Reverse | reversal path present | posting_engine.py:585-682 |
| Immutability after post | `add_line` raises `PostedEntryModificationError` | entities.py:259-260 |

Not guaranteed: rollback of ledger rows on failure (P1-6); posted entries unprotected by a DB constraint; the router's period check sits outside the posting transaction (P1-10); `journal_entry_repository.delete_draft` filters on `is_posted == False` (:559) but nothing stops a posted entry's lines from being orphaned elsewhere.


| P1-9 | Accounting | core/application/accounting/orchestrator.py | `_check_balance` | 445-455, 606-632 | Balance checked only when tax enrichment ran; tolerance 0.01 (629) while posting_engine.py:220 demands exact equality. | Unbalanced non-tax entries reach the engine only after stock was decremented (post_invoice_handler.py:1058). | Always run `_check_balance` with zero tolerance. |
| P1-10 | Accounting | api_routers/accounting.py | `post_journal_entry` | 162-183 | Closed-period check is a `fiscal_periods` lookup in the router, on `entry_date` falling back to `date.today()` when NULL (167-171), in a UoW that is never committed. | TOCTOU: two concurrent posts both pass. NULL-date drafts checked against today. | Enforce inside `PostingEngine.validate` (already 227-240), within the posting transaction. |
