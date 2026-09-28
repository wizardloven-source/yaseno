# Multi-Currency, Tax, Treasury, Subledger, Fixed Assets, Reports

Audit date: read-only pass over `C:\Users\MTC\Desktop\yaseeno`. All evidence is real `file:line`.

## Headline findings

1. **`FinancialStatementGenerator` balance helpers are hard-coded stubs.** `core/domain/financial_statements/services.py:400-415` — `_get_period_balances` returns `{}` (line 403), `_get_balances_as_of` returns `{}` (line 407), `_get_net_income` returns `Decimal('0')` (line 411), `_get_cash_balance` returns `Decimal('0')` (line 415). Every caller therefore emits zeros: income statement line 142, balance sheet line 239, cash flow lines 322-326 and 390-391.
2. **The zeros are NOT persisted to the ledger.** The handlers only serialize the in-memory statement to a dict; nothing writes them back. `core/application/handlers/reports/get_balance_sheet_report_handler.py:40-76` returns `float(statement.*)` with `"success": True`. Same shape in `generate_balance_sheet_handler.py:56`, `generate_income_statement_handler.py:62`, `generate_cash_flow_handler.py:65`, `get_income_statement_report_handler.py:52`, `get_cash_flow_report_handler.py:51`. Only `core/application/handlers/reports/generate_report_handler.py:50` (`if command.save_report`) and `core/application/reports/services.py:69` (`save_report`) persist anything, and that is the generic report-blob path, not the financial statements. **Reports are wrong but not yet contaminating stored books — corruption becomes permanent once `save_report` is enabled for these report types.**
3. **`tax_context` is never set by any caller.** Declared `core/application/accounting/orchestrator.py:81`, only read/derived inside that same file (lines 131, 196, 219, 221, 224, 445). A repo-wide grep finds no other file referencing it, so `_tax_engine.calculate_tax` (line 224) and `_tax_enricher` (line 445) are unreachable from real transactions.
4. **`CurrencyConverter` has no call site in any business flow.** Defined at `core/application/currency/services/currency_converter.py:18`; injected only into `core/application/handlers/currency/convert_currency_query_handler.py:20` and registered in DI at `core/bootstrap/modules/currency.py:59`. `core/application/funds/services.py:234` and `:243` hard-code `exchange_rate = Decimal('1')` even for cross-currency transfers.
5. **Trial Balance has NO `is_posted` filter, in both implementations.** `core/infrastructure/db/postgres/ledger_repository.py:289-337` filters only `entry_date <= as_of` and `currency`; `core/infrastructure/db/postgres/repositories.py:476-505` likewise. Correctly filtered siblings exist in the same file at `repositories.py:260`, `:270`, `:318`, `:328`, `:353`, `:375`. Draft/unposted entries are silently included.

## P0

| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| P0-01 | Financial Statements | `core/domain/financial_statements/services.py` | `_get_period_balances` | 400-403 | Returns `{}` (stub) | Income Statement all lines = 0 | Inject a GL repository port; sum debit-credit by account_type over the period, posted-only |
| P0-02 | Financial Statements | `core/domain/financial_statements/services.py` | `_get_balances_as_of` | 405-407 | Returns `{}` (stub) | Balance Sheet assets/liabilities/equity = 0; `is_balanced` trivially true | Same, cumulative to `as_of_date`, posted-only |
| P0-03 | Financial Statements | `core/domain/financial_statements/services.py` | `_get_net_income` | 409-411 | Returns `Decimal('0')` | Cash Flow operating section = 0; retained earnings never rolls | Derive from revenue minus expense accounts for the period, posted-only |
| P0-04 | Financial Statements | `core/domain/financial_statements/services.py` | `_get_cash_balance` | 413-415 | Returns `Decimal('0')` | Cash Flow beginning/ending cash = 0; cash reconciliation impossible | Sum cash/bank account balances as-of date |
| P0-05 | Financial Statements | `core/application/handlers/reports/get_balance_sheet_report_handler.py` | `handle` | 40-76 | Serializes stub output with `success: True`, no empty/zero guard | Silent wrong financials shown and exportable | Fail closed on empty balance map; surface `data_completeness: unavailable` |
| P0-06 | Tax | `core/application/accounting/orchestrator.py` | tax block | 81, 131, 196, 219-224, 445 | `tax_context` never populated by any caller | Tax engine + enricher are dead code; postings are VAT-blind | Require `tax_context` on posting commands or derive from line tax codes before `calculate_tax` |
| P0-07 | Currency | `core/application/currency/services/currency_converter.py` | `CurrencyConverter.convert` | 18-61 | No call site in any business flow | No FX revaluation, no multi-currency consolidation, no converted reports | Call `convert` at posting time and in report aggregators; persist rate on the entry |
| P0-08 | Funds/Treasury | `core/application/funds/services.py` | fund transfer | 234, 243 | `exchange_rate = Decimal('1')` for cross-currency transfers | Cross-currency transfers book 1:1 and misstate both funds | Resolve via `ExchangeRateService.get_rate`; persist on transfer (`funds/commands.py:83,95`) |
| P0-09 | Subledger / Ledger | `core/infrastructure/db/postgres/ledger_repository.py` | `get_trial_balance` | 289-337 | No `is_posted` filter (date + currency only) | Unposted entries included in trial balance | Join journal entries, add `is_posted == True` (cf. `repositories.py:260`) |
| P0-10 | Subledger / Ledger | `core/infrastructure/db/postgres/repositories.py` | `get_trial_balance` | 476-505 | Duplicate implementation, same missing filter | Two divergent trial-balance paths, both wrong | Delete one or share a single posted-only query builder |

## P1

| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| P1-01 | Reports | `core/application/handlers/reports/get_balance_sheet_report_handler.py` | `handle` | 45-76 | Hand-rolled response dict instead of the shared report pipeline | Inconsistent report contract across the report suite | Route through `core/application/reports/services.py:24` and serialize via the shared DTO |
| P1-02 | Reports | `core/application/handlers/reports/get_trial_balance_report_handler.py` | `handle` | 27-67 | Reads the same unfiltered trial balance as P0-09 | Trial balance not tied to the posted ledger | Route through the filtered repository |
| P1-03 | Reports | `core/application/handlers/reports/get_general_ledger_report_handler.py` | `handle` | 26-70 | Direct GL read; posted-only guarantee not asserted | Draft entries may leak depending on bound repo | Add an explicit `posted_only=True` parameter to the GL query used |
| P1-04 | Currency | `core/infrastructure/db/postgres/ledger_repository.py` | `get_trial_balance` | 293, 323 | Single `currency` filter, no presentation-currency aggregation | No consolidated multi-currency trial balance | Add a conversion pass emitting both functional and presentation columns |
| P1-05 | Tax | `core/application/accounting/orchestrator.py` | tax enrichment | 445 | `_tax_enricher` gated on an always-None `request.tax_context` | Dead branch; no tax breakdown on postings | Same root cause as P0-06; fix together |
| P1-06 | Treasury | `core/application/funds/services.py` | transfer execution | 234-243 | 1:1 fallback rate instead of raising | Corruption hidden behind a plausible value | Raise `ValueError` when no rate is found |

## Report Status

| Report | REAL/PARTIAL/STUB | Reads posted GL or raw docs | File:Line |
|---|---|---|---|
| Trial Balance | PARTIAL — aggregates the GL but includes unposted entries; duplicated | Raw ledger entries, no `is_posted` filter | `core/infrastructure/db/postgres/ledger_repository.py:289-337`; `core/infrastructure/db/postgres/repositories.py:476-505` |
| General Ledger | PARTIAL — entry level, posted-only not asserted at handler | Raw ledger entries | `core/application/handlers/reports/get_general_ledger_report_handler.py:26-70` |
| Balance Sheet | STUB — all figures zero | Neither (stub helpers) | `core/application/handlers/reports/get_balance_sheet_report_handler.py:40-76`; helper `core/domain/financial_statements/services.py:405-407` |
| Income Statement | STUB — all figures zero | Neither (stub helpers) | `core/application/handlers/reports/get_income_statement_report_handler.py:52`; helper `core/domain/financial_statements/services.py:400-403` |
| Cash Flow | STUB — cash and net income zero | Neither (stub helpers) | `core/application/handlers/reports/get_cash_flow_report_handler.py:51`; helpers `core/domain/financial_statements/services.py:409-415` |
| Customer Statement | PARTIAL — subledger documents, not GL-integrated | Raw documents | `core/application/handlers/reports/get_customer_statement_report_handler.py` |
| Supplier Statement | PARTIAL — subledger documents, not GL-integrated | Raw documents | `core/application/handlers/reports/get_supplier_statement_report_handler.py` |
| Inventory Valuation | PARTIAL — product/quantity based | Raw documents | `core/application/handlers/reports/get_inventory_valuation_report_handler.py:27-65` |
| Stock Ledger | PARTIAL — movement documents, valuation approximated | Raw documents | `core/application/handlers/reports/get_inventory_report_handler.py` |
| Sales | PARTIAL — invoice documents | Raw documents | `core/application/handlers/reports/get_sales_report_handler.py` |
| Purchase | PARTIAL — PO/invoice documents | Raw documents | `core/application/handlers/reports/get_purchases_report_handler.py` |
| Tax | STUB — depends on the unreachable tax engine (P0-06) | Neither | `core/application/handlers/reports/get_tax_report_handler.py:29-71`; engine entry `core/application/accounting/orchestrator.py:224` |
| Aging | PARTIAL — document dates, no FX, no dunning buckets | Raw documents | `core/application/handlers/reports/get_aging_report_handler.py:28-86` |

## Actual currency-conversion call sites

There is effectively **one** conversion call site, and it is a demo endpoint:

- `core/application/handlers/currency/convert_currency_query_handler.py:20` — injects `CurrencyConverter`; its handler is the only business-shaped caller of `convert`.
- `core/application/currency/services/currency_converter.py:61` — internal self-call from `convert_currency` back into `convert` (same class).
- `core/application/currency/services/currency_converter.py:42` and `:74` — `ExchangeRateService.get_rate` lookups: rate retrieval only, not a conversion.
- `core/application/handlers/currency/fetch_exchange_rates_handler.py:37` and `core/application/handlers/currency/update_exchange_rates_handler.py:31` — rate fetch/update plumbing, no amount conversion.
- `core/application/handlers/currency/get_exchange_rate_query_handler.py:38` and `set_exchange_rate_handler.py:44` — CRUD on the rate itself.
- Rate *reads* outside the converter: `api_routers/reconciliation.py:399` and `:408` (raw SQL on `exchange_rates` / `currencies`), `api_routers/settings.py:394` and `:489` (rate get/set endpoints).
- `core/application/funds/converters.py:193` and `:333` — serialize `exchange_rate_used` / `exchange_rate` on transfers, but the value written is the hard-coded `1` from `core/application/funds/services.py:234,243`.

**No accounting, inventory, subledger, or report code path performs an FX conversion.**
