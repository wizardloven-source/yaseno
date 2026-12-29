# YASeen ERP — ERP Gap Matrix

**Baseline:** audit at `c34bf93`. Every cell is justified by code evidence recorded in the companion audits; see each file for `file:line`.

Legend: **YES** = proven implemented and correct · **PARTIAL** = real code exists but is incomplete, bypassable, or unreachable · **NO** = not implemented or structurally broken · **UNKNOWN** = could not be proven from the code.

## 1. Module Matrix

| Module | Implemented | Correct | Tested | Production Ready | Blocking issues |
|---|---|---|---|---|---|
| Accounting | YES | PARTIAL | PARTIAL | **NO** | Balance check conditional (orchestrator.py:445); no DB constraint; statements stubbed (financial_statements/services.py:400-415); TB unfiltered (ledger_repository.py:321-324) |
| Sales | YES | PARTIAL | NO | **NO** | Returns never restock (return_invoice_handler.py:164-176); allocation bypassed (payments.py:287-324); COGS faked (post_invoice_handler.py:609) |
| Purchases | PARTIAL | NO | NO | **NO** | No PI/GR document; stock double-counted (post_purchase_order_handler.py:275 + receive_purchase_order_handler.py:145) |
| Inventory | PARTIAL | NO | NO | **NO** | `stock_layers` dead (inventory_models.py:236); 30% fallback live; client supplies unit_cost (inventory.py:60); no warehouses/batches |
| Customers | PARTIAL | PARTIAL | NO | **NO** | Aging real (get_aging_report_handler.py:28-86); balances not GL-integrated; no reconciliation |
| Suppliers | PARTIAL | PARTIAL | NO | **NO** | Same as customers; no supplier-invoice source document |
| Treasury | PARTIAL | PARTIAL | NO | **NO** | Transfer correct (transfer_funds_handler.py:597-604); deposit/withdraw post nothing (deposit_fund_handler.py:38-84); no bank reconciliation |
| Multi-Currency | PARTIAL | NO | NO | **NO** | No stored rate; converter unused (currency_converter.py:18); cross-currency rate hard-coded to 1 (funds/services.py:234) |
| Tax | PARTIAL | NO | PARTIAL | **NO** | `tax_context` never set (orchestrator.py:81,196,445) → engine unreachable; tax report is a STUB |
| Fixed Assets | PARTIAL | PARTIAL | NO | **NO** | Schedule real; no automated run; journal creation commented as external (entities.py:502) |
| Reports | PARTIAL | NO | NO | **NO** | BS/IS/CF = zeros; TB/GL/statement read raw docs or unfiltered ledger |
| Audit | NO | NO | NO | **NO** | No `INSERT INTO audit_logs` anywhere; no WHY field (account_model.py:314-345); two schemas; deletable |
| Security | PARTIAL | NO | NO | **NO** | `.jwt_secret` committed; ~257 routes authorized only by authentication (funds.py:93,121); SQLi surface (pos_service.py:1016-1265); IDOR (inventory.py:361) |

## 2. Critical Invariants — Where Each Is Actually Enforced

| Invariant | Enforcement point | Verdict |
|---|---|---|
| Debit == Credit | Domain: entities.py:317-319; engine: posting_engine.py:217-224. Application check conditional (orchestrator.py:445). | **PARTIAL** — no DB backstop; conditional at app layer |
| Posted entry cannot be modified | `post()` raises `AlreadyPostedError`; repository update filters `is_posted == False` (journal_entry_repository.py:559) | **YES** in code, no DB enforcement |
| Posted entry cannot be deleted | No verified guard | **UNKNOWN** |
| Closed period cannot receive posting | posting_engine.py:227-240, **skipped when `force=True`** (432), reachable non-admin (settings.py:1819-1823) | **NO** — bypassable |
| Stock cannot go negative | `StockMovementService.create_outbound_movement` (services.py:269-273), non-locking | **PARTIAL** — single point, racy, bypassed by partial-issue path |
| Customer balance == subledger | No control account, no reconciliation code | **NO** |
| Supplier balance == subledger | No control account, no reconciliation code | **NO** |
| Inventory valuation == inventory GL | Two independent sources; `valuation_service._calculate_cogs_fifo` returns remaining value | **NO** |
| Cash ledger == cash GL | Deposit/withdraw post no journal | **NO** |
| Every posted invoice has a journal | Atomic single-commit path holds (post_invoice_handler.py:1129) | **YES** on the main path |
| Every posted return reverses accounting | return_invoice_handler posts an unbalanced entry; `engine.post` result unchecked | **NO** |
| Every payment has valid financial effect | `complete_payment` in the service layer posts nothing (payments/services.py:174-209) | **PARTIAL** — works only via the routed handler |
| Every stock movement has a source reference | `reference_type`/`reference_id` columns exist; no FK | **PARTIAL** |
| Reports read posted data only | Trial balance and reconciliation do not | **NO** |

## 3. Feature Gaps vs. a Commercial Accounting Package

| Capability | Status | Note |
|---|---|---|
| Bank reconciliation | NO | No statement matching, no unmatched items |
| Subledger ↔ GL reconciliation | NO | Not attempted anywhere |
| Realized / unrealized FX | NO | No stored transaction rate to compute from |
| Period close / year-end close in one transaction | NO | settings.py:1716-1845 uses three |
| 3-way match (PO/GR/PI) | NO | PO is doing all three jobs |
| Goods receipt document | NO | — |
| Supplier invoice document | NO | — |
| Batches / lots / serials / expiry | NO | Columns exist unused |
| Multi-warehouse / transfers | NO | `location` ignored by quantity queries |
| Landed cost / costing methods | PARTIAL | LIFO/WA calculable but `method` param ignored (services.py:339-381) |
| Dunning / collection workflow | NO | Aging buckets exist, no workflow |
| Budgets vs actual | PARTIAL | Reads journal_lines (reports.py:521-528) |
| Approval workflow | PARTIAL | `core/domain/workflow/` exists; integration to financial docs unproven |
| Audit trail | NO | Effectively unwritten |
| Background jobs / scheduling | PARTIAL | `core/application/jobs/manager.py` runs maintenance at boot only (`core/bootstrap/startup.py`) — no persistent scheduler, no job table |

## 4. Phase Delta — what P1–P5 closed or moved

The baseline above is the audit at `c34bf93`. Five hardening commits landed
afterwards; each is reviewable on its own. See `docs/CHANGELOG.md` for the full
Arabic record.

| Phase | Commit | Closed in this phase | Still open |
|---|---|---|---|
| P1 | `dcedd60` | Stock race (FOR UPDATE + lock scope); over-issue guard moved into the service; SQL pagination; composite indexes | Negative-stock guard still has a bypass via the partial-issue path |
| P2 | `f0bb81a` | Audit trail is now written from the integration path; table is append-only via a DB guard; `FOR UPDATE` on the documents being posted | Legacy audit shape vs. the two historical schemas; no WHY field |
| P3 | `9547e3d` | Real tax report (was a stub); FX revaluation in one transaction; stored fund rate | Cross-currency rate still defaults to `1` when no rate is stored |
| P4 | `5ba1f8a` | Bank-reconciliation tables (`m509`); atomic schema bootstrap; period close in one transaction (API path); background job manager at boot | `ClosePeriodHandler` (command bus, `core/application/accounting/handlers.py`) does **not** call `bind_transaction`; jobs have no persistent scheduler |
| P5 | this commit | Root `Directionality` + locale from settings; directional alignment; single print gateway (`PrintDispatch`); one version line (`3.0.0`) | English UI still disabled — no `l10n` string files, so the `en` segment stays `enabled: false` by design |

Nothing in P1–P5 claims the **NO** cells of §1–§3 are resolved: financial
statements, subledger↔GL reconciliation, 3-way match, and goods-receipt
documents remain unimplemented.
