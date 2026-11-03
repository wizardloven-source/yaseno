# AGENTS.md — YAseen ERP (ياسين ERP)

Bilingual (Arabic/English) ERP. Backend: FastAPI + SQLAlchemy + PostgreSQL (`core/`, `api_routers/`).
Frontend: Flutter + Dio + go_router + provider (`frontend/lib/`, 107 Dart files, 55 screens).

## Run / verify

```bash
# DB
docker start yaseen_pg   # postgres:15-alpine, db=erpya, user=postgres
export DATABASE_URL="postgresql://postgres:postgres@localhost:5432/erpya"

# Backend (bootstrap must run first; it creates ~76 tables)
python run.py            # uvicorn on :8000
curl localhost:8000/api/health

# Auth for smoke tests
curl -X POST localhost:8000/api/auth/login \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"Admin@123!"}'
```

Admin credentials come from `ADMIN_PASSWORD` env (default `Admin@123!`).
LoginRequest enforces `password` min_length=10 — the literal `Admin@123` (9 chars) fails with 422.

## Known-broken state (do not assume these work)

1. **`core.domain.accounting.journal_entry` module does not exist.**
   `core/application/handlers/invoicing/return_invoice_handler.py:15` imports
   `JournalEntry, JournalLine` from it. `core/application/handlers/__init__.py` imports
   invoicing first, so the ImportError cascades and breaks **all 282 handler class paths**
   registered in `core/bootstrap/modules/*.py`. Every command/query routed through
   `bootstrap.container.resolve(...)` returns
   `{"success": false, "message": "Could not import class ..."}` with HTTP 200.
   Correct import: `from core.domain.accounting.entities import JournalEntry, JournalLine`.

2. **`JournalEntryRequest` does not exist** in `core.domain.accounting.value_objects`
   (it lives in `core/application/accounting/orchestrator.py:52`). `AccountCode` lives in
   `core.domain.shared.value_objects`. Both are imported from the wrong module by many handlers.

3. **PostgreSQL enum name collision.** Two models declare the same enum name with different
   values, so whichever `create_all` ran first wins and the other breaks:
   - `payment_type_enum`: `core/infrastructure/db/models/payment_model.py:41` declares
     `('receive','pay','transfer')` but `core/infrastructure/db/models/invoice_model.py:57`
     declares `('cash','credit','check','transfer')`. The DB got the invoice version, so
     `PaymentType.RECEIVE/PAY` (`core/domain/payments/value_objects.py:16-17`) fail with
     `'cash' is not a valid PaymentType` on `POST /api/payments`, and the raw SQL in
     `api_routers/customers.py:121,278` (`= 'receive'`) / `api_routers/suppliers.py:127,258`
     (`= 'pay'`) raises `invalid input value for enum payment_type_enum`. This breaks
     customer/supplier aging and statements.
   - `period_type_enum`: `core/infrastructure/db/models/account_model.py:278` declares
     `('month','quarter','year')` but `core/infrastructure/db/models/financial_statement_model.py:49`
     declares `('monthly','quarterly','yearly','custom')`. DB has the former, so
     `POST /api/fiscal-periods` fails when the caller sends `monthly`.
   Fix: give each enum a unique name, or align the value sets, then migrate the DB enum.

4. **Missing repo methods**: `PostgresCustomerRepository.get_all_customers` and
   `PostgresSupplierRepository.get_all_suppliers` are called by
   `api_routers/reports.py` aging endpoints but never defined.

5. **Unregistered routers**: `api_routers/sales_cycle/*` (quotations, orders, deliveries,
   returns) and `api_routers/purchasing_returns_router.py` are never `include_router`-ed in
   `api_routers/router.py`, so `/api/sales-returns` and `/api/purchasing/returns` return 404.
   `quotations_router.py` is additionally all `TODO` stubs.

6. **Frontend↔backend contract drift** (frontend calls that 405/404):
   - `POST branches` (backend has only GET), `GET customers/{id}/branches` (only POST)
   - `GET inventory/movements`, `GET inventory/transfers` (only POST)
   - `DELETE invoices/{id}`, `DELETE purchase-orders/{id}`, `PUT payments/{id}`,
     `DELETE|PUT journal-entries/{id}`
   - `PUT accounts/{code}` (backend has no PUT — only GET/POST)
   - `POST reports/trial-balance` (backend is GET)
   - `GET dashboard/kpi-summary|monthly-chart|alerts` — no dashboard router exists at all
     (`frontend/lib/data/repositories/dashboard_repository.dart`,
     `frontend/lib/presentation/providers/dashboard_provider.dart` are dead code)

7. **Other broken core modules**: `core.domain.sales_cycle.*` (missing
   `core.domain.base_entity`), `core.infrastructure.db.uow` (missing),
   `core.domain.accounting.reconciliation_interfaces` (missing),
   `core/bootstrap/middleware/*` (`NameError: List`), `core.domain.accounting.aggregates`
   (`PeriodClosedModificationError` missing), `core.domain.accounting.reconciliation_service`
   (`NameError: field`), `core.domain.accounting.tax_integration` (`TaxRule` missing),
   `core.infrastructure.db.postgres.journal_entry_repository` (`StaleDataError` not in
   `sqlalchemy.exc`).

8. Root-level `test_*.py` scripts are stale: most use `starlette.testclient` (needs `httpx`),
   some log in with the 9-char `Admin@123`, and `test_sales_return*.py` import
   `core.domain.sales.value_objects.InvoiceId` / `CustomerId` from wrong modules.

## Claimed-but-not-working (docs are aspirational)

`SALES_RETURN_IMPLEMENTATION.md` and `AGING_REPORTS_IMPLEMENTATION.md` both claim ✅ complete.
Reality after running the server:
- Sales returns: domain/app/infra layers exist, but `api_routers/sales_cycle/returns_router.py`
  is never registered (404) and the handler chain cannot import at all (item 1).
- Aging reports: both endpoints return `success:false` — `/api/reports/aging/*` hits the
  missing `get_all_customers`/`get_all_suppliers` methods, `/api/customers/aging` and
  `/api/suppliers/aging` hit the `payment_type_enum` collision (item 3).

Verified health of 88 path+method pairs on the live server: 28 fully working, 38 reachable and
validating input correctly (422 on empty body), 17 blocked by the import chain, 5 runtime errors.
Note that handler failures return **HTTP 200** with `success:false`, so status-code-only
monitoring will not catch them.

## Conventions

- API envelope: `{"success": bool, "message": str, "data": ..., "errors": [...]}`.
  List endpoints put rows under `data.items`. Note: handler failures still return HTTP 200.
- Frontend has two HTTP layers: `ApiClient` (singleton, `_extractData` unwraps `data`)
  and `ApiService` (instance + static helpers). Prefer `ApiService` instance methods.
- `core/bootstrap/startup.py` raises `RuntimeError` if `init_bootstrap()` was not called.
- `.jwt_secret` is written at repo root and is NOT in `.gitignore` — keep it out of commits.
