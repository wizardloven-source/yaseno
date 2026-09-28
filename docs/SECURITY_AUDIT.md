# Security, Auth, Transactions, Concurrency, Audit Trail

Audit scope: `C:\Users\MTC\Desktop\yaseeno` (branch `main`, commit `c34bf93`). Read-only review — no source file was modified.

---

## 1. P0 — Critical Findings

| ID | Area | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| P0-01 | Secret Management | `api_routers/shared/config.py` | `_load_or_generate_secret_key` | 54, 80 | JWT signing secret is read from a **tracked file** `.jwt_secret` in the repo root (`git ls-files` lists it); `.gitignore` lines 54-57 ignore only `.env*`. `SECRET_KEY = os.getenv(...) or _load_or_generate_secret_key()` (line 80) silently prefers the file. | Token forgery for every clone: attacker mints `role=super_admin` tokens — full authentication bypass. | Rotate the key, ignore/purge `.jwt_secret`, and make startup **fail** when `JWT_SECRET_KEY` is unset with `ENV=production`. |
| P0-02 | Auth Bypass Flag | `core/bootstrap/config.py`, `core/bootstrap/startup.py` | `enable_auth` resolution / `authenticate_user` | `config.py:54`, `startup.py:1116` | `ENABLE_AUTH` defaults to `'true'`, but when `false` the `authenticate_user()` guard returns `None` after only a warning log. No environment guard, no hard stop. | One stray env var in a production manifest disables authentication for the whole ERP, including all financial endpoints. | Remove the toggle from production builds; refuse to boot when `ENABLE_AUTH=false` and `ENV=production`. |
| P0-03 | Authorization | `api_routers/funds.py` | `deposit_to_fund`, `withdraw_from_fund` | 93, 121 | Money-moving endpoints take only `current_user: dict = Depends(get_current_user)` — **no `require_permission(...)`**. Contrast `api_routers/accounting.py:19-27`, which gates with `require_permission("view_journal_entry")`; only 23 `require_permission` usages exist across all of `api_routers/`. | Any authenticated user (e.g. a read-only clerk) can deposit/withdraw arbitrary amounts from any fund. Direct financial loss. | Add `require_permission("funds.manage")` to every mutating `funds.py` route plus a route-lint test that fails when a mutating route lacks a permission dependency. |
| P0-04 | Authorization | `api_routers/projects.py` | `record_project_expense`, `set_project_budget`, `change_project_status` | 236, 255, 217 | Expense posting and budget mutation have no permission check (only `get_current_user`). | Privilege escalation: any logged-in user posts expenses and rewrites budgets. | Add `require_permission("projects.manage")` / `"projects.manage_budget"`. |
| P0-05 | Authorization / Data Exposure | `api_routers/customers.py` | `customer_statement` | 314 | The financial statement for any `customer_id` is returned with authentication but no permission check and no ownership scoping. | Any authenticated user can dump any customer's full financial statement. | Add `require_permission("view_customer")` and enforce company/branch scoping. |
| P0-06 | Unauthenticated Endpoints | `api_routers/health.py` | `health_check`, `health_check_db` | 7, 16 | Neither health route has `Depends(get_current_user)`, and `/api/health/db` opens a live UoW and queries the database. | Unauthenticated DB reachability/DoS probe and infrastructure fingerprinting. | Gate `/api/health/db` behind auth or a shared secret; keep `/api/health` free of internal detail. |
| P0-07 | IDOR | `api_routers/inventory.py` | `get_stock_quantity`, `get_stock_movements`, `get_stock_valuation`, `consume_stock_batch` | 232, 255, 287, 361 | `entity_type` / `entity_id` / `batch_id` come straight from the path with no ownership or company check. | Cross-tenant stock reads and — at line 361 — **consuming another company's batch**, corrupting inventory valuation. | Resolve the entity through a repository scoped to the caller's company; return 404 for out-of-scope IDs. |
| P0-08 | SQL Injection Surface | `api_routers/pos/pos_service.py` | list/count helpers | 1016, 1021, 1065, 1070, 1096, 1101, 1260, 1265 | `text(f"SELECT COUNT(*) c FROM pos_sessions{w}")` — the `WHERE` fragment `w` is built by string concatenation of a `where` list and interpolated into raw SQL. Same pattern at `api_routers/sales_cycle/deliveries_router.py:303`, `orders_router.py:265`, `picking_router.py:71`, `quotations_router.py:296`, `shipping_router.py:95`. | Any filter value reaching `where` unbound becomes SQL injection on POS and sales-cycle tables — the highest-value transactional data. | Bind every filter with named parameters; allow only a fixed set of literal condition templates. |
| P0-09 | SQL Injection Surface | `api_routers/settings.py` | audit/role/permission listing | 1984, 1988, 1370, 1406, 1557, 1562 | Same f-string SQL construction, e.g. `f"SELECT COUNT(*) FROM audit_logs WHERE {where_sql}"` and `f"SELECT r.id::text ... FROM roles r {where}"`. | Injection in the audit-logs query also permits tampering with the evidence trail. | Fully parameterised construction, as in P0-08. |

| P0-10 | Plaintext / Hardcoded Credentials | `core/application/security/password_hasher.py` | module-level demo code | 27, 30, 60 | The default admin credential `Admin@123` is hardcoded inside the security module itself (`PasswordHasher.hash("Admin@123")` / `verify("Admin@123", hashed)`) and in docstrings. | Establishes a known default admin password; smoke scripts log in with `admin / Admin@123` (`test_api.py:24`, `test_payments_flow.py:25`, `test_po_flow.py`). | Remove the literals, force a password change on first boot, disable the seed admin outside dev. |
| P0-11 | Transaction Integrity | `core/application/accounting/orchestrator.py` | posting orchestration | 501 | `if commit: self._uow.commit()` is a **conditional mid-operation commit** inside the posting flow; balance validation happens earlier (~449-457) and cost enrichment continues after partial state may already be flushed. | A failure between commit and response leaves a partially-posted journal entry whose tax/cost lines diverge from persisted state — unacceptable in double-entry accounting. | One transaction boundary per posting request: build, fully validate, then commit exactly once; roll back on any enrichment error. |
| P0-12 | Concurrency | `core/infrastructure/db/models/account_model.py` | `__mapper_args__` | 64, 106 | Only **2 of ~73** model classes declare `__mapper_args__ = {"version_id_col": version}`; the rest have no SQLAlchemy optimistic-locking configuration. | Optimistic locking is decorative. Concurrent edits to invoices, payments, journal entries and settings silently last-write-win — lost updates in financial records. | Add `__mapper_args__` to every mutable model, or enforce `SELECT ... FOR UPDATE` / explicit `WHERE version = :v` in financial-aggregate repositories. |
| P0-13 | Idempotency — CORRECTION (verified by orchestrator, not the sub-auditor) | `api_routers/shared/config.py` | `idempotency_middleware` | 216-269 | **The sub-auditor claimed this middleware is "never registered". That is FALSE and is retracted.** `@app.middleware("http")` at line 216 DOES register it, and the logic is correct: atomic claim via `ON CONFLICT (idempotency_key) DO NOTHING ... RETURNING` (246-255) with a documented race path (258-269). The real limitation is narrower: protection is **opt-in** — it only engages when the client sends an `Idempotency-Key` header (223-225) and the path is in `IDEMPOTENCY_ENDPOINTS` (210-214), which covers only ~5 endpoints. | POS clients that do not send the header get no protection; a timeout+retry can still duplicate a journal entry or payment. | Make the header mandatory for `POST /api/pos/receipts` and `POST /api/funds/transfer`, and add an integration test proving a repeated POST returns the cached response. |

---

## 2. P1 — Medium / Hardening Findings

| ID | Area | File | Function | Line | Problem | Impact | Fix |
| P1-01 | Audit Trail — schema | `core/infrastructure/db/models/account_model.py` | `AuditLogModel` | 314-345 | The audit row carries `operation`, `entity_type`, `old_state`, `new_state`, `changes` — but has **no reason/justification ("WHY") field** and no approver reference. | Auditors cannot tell *why* a journal entry was reversed, a payment voided, or a role granted; weak evidence for disputes and SOX-style review. | Add `reason TEXT NOT NULL` (plus `approved_by` / `ticket_ref`) and require it on every state-changing audit write. |
| P1-02 | Audit Trail — coverage | `api_routers/settings.py` (1984, 1988), `core/infrastructure/db/models/fund_advanced_models.py` (510), `core/bootstrap/startup.py` (234) | audit read paths | as listed | `audit_logs` is only ever **read** — there is no `INSERT INTO audit_logs` anywhere in the tree, and a separate `fund_audit_logs` table exists at `fund_advanced_models.py:510`, fragmenting the trail. | The audit log is effectively empty for the main entity types; zero forensic coverage of financial mutations. | Introduce one `AuditService.record(...)` invoked from repositories inside the same UoW as the change; retire `fund_audit_logs`. |
| P1-03 | Secrets hygiene | `api_routers/shared/config.py` | `_load_or_generate_secret_key` | 65-77 | Failure to persist the secret raises (good), but the success path only logs a `warning` and starts anyway. | Deployments silently run with a file-based key. | Log at CRITICAL and require the env var when `ENV=production`. |
| P1-04 | Password policy | `api_routers/auth.py` | user create/update | 336, 444 | `get_password_hash(data.get('password', ''))` — the create path defaults a missing password to the empty string and the update path (444) rehashes without re-validating the `min_length=10` rule declared in `api_routers/shared/models.py:21`. | Empty and weak passwords, bypassing the DTO constraint. | Route both through one validation service; reject empty and <10-char passwords. |
| P1-05 | Session handling | `api_routers/auth.py` | `refresh_token` | 99-167 | Refresh rotation and family revocation on reuse are good (133-134), but revocation depends on the commit at line 167; if that commit fails, an un-revoked refresh token stays valid. | Stolen refresh tokens survive. | Commit revocation and issuance in a single transaction; add a reuse-detection integration test. |
| P1-06 | Transport / CORS | `api_routers/shared/config.py` | CORS setup | 123-133 | `allow_origins` defaults to `http://127.0.0.1:3000,http://127.0.0.1:8080` with `allow_credentials=True`, and the default is not tied to `ENV`. | A misconfigured deploy may ship permissive CORS. | Fail startup if `CORS_ORIGINS` is unset in production. |
| P1-07 | OAuth callback | `api_routers/google_sync.py` | `oauth_callback` | 459 | `/callback` is `include_in_schema=False` and takes `state: str = ""` with no visible server-side state validation. | CSRF on the Google sync binding; token exfiltration to an attacker-controlled account. | Validate and single-use the `state` value server-side. |
| P1-08 | API surface | `api_routers/shared/config.py` | FastAPI init | 115-121 | `/docs` and `/redoc` are disabled only when `ENV == "production"` exactly; any other value (`prod`, `PROD`) exposes the full schema. | Schema and endpoint enumeration. | Use an explicit allowlist with default-deny. |
| P1-09 | Test credentials | `test_api.py:24`, `test_payments_flow.py:25`, `test_po_flow.py` (login block) | login helpers | as listed | Scripts hardcode `admin / Admin@123` and use `TestClient(api.app)` or `urlopen("http://127.0.0.1:8000")`, so they can be aimed at any environment. | Accidental writes to a real database; credential disclosure in the repo. | Read credentials from env; refuse to run unless `ENV=test`. |
| P1-10 | Test bootstrap | `core/tests/conftest.py` | path setup | 3, 17-23 | `project_root` is derived as `Path(__file__).parent.parent`, the header comment still references `C:\Users\MTC\Desktop\core`, and the module prints diagnostics on import. | Fragile import resolution; tests may silently import the wrong `core`. | Derive the root reliably and drop the prints. |

---

## 3. TEST MAP

"Asserts real DB state" = the test queries the actual database (direct SQL via `psycopg`, or the HTTP/integration layer against a live app) rather than asserting on `Mock`/`MagicMock` objects.

| Test file | Category | Asserts real DB state | Verdict |
|---|---|---|---|
| `core/tests/conftest.py` | pytest bootstrap | NO | Support only; hardcoded root, noisy import prints. |
| `core/tests/accounting/test_closing.py` | Unit (Mock-based) | NO | Passes as a unit test, but proves nothing about persisted period closure. |
| `core/tests/accounting/test_double_entry.py` | Unit (Mock-based) | NO | Same — no balance is ever persisted. |
| `core/tests/unit/domain/test_posting_engine.py` | Unit (Mock/MagicMock) | NO | Passes in memory; does not cover the commit semantics in P0-11. |
| `core/tests/unit/domain/test_rule_engine.py` | Unit (Mock-based) | NO | Pass for pure rule logic. |
| `core/tests/unit/domain/test_tax_engine.py` | Unit (Mock-based) | NO | Pass for tax computation only. |
| `core/tests/unit/handlers/test_payment_handlers.py` | Unit (Mock-based) | NO | Payment idempotency (P0-13) untested. |
| `core/tests/integration/test_invoice_integration.py` | Integration (TestClient) | NO | Named "integration" but performs no DB-level assertion. |
| `core/tests/integration/test_sales_cycle.py` | Integration (DB referenced) | PARTIAL | Only file in `core/tests` touching a session/engine; contains **no `assert` statements**, so it verifies by print and passes unconditionally. |
| `test_api.py` | Smoke script | NO | `TestClient` + `print()` only, zero assertions — cannot fail. |
| `test_api2.py` | Smoke script | NO | Same as `test_api.py`. |
| `test_basic_units.py` | HTTP script (`urlopen`) | NO | Asserts HTTP codes, not DB state; requires a server on 127.0.0.1:8000. |
| `test_financial_statements.py` | HTTP script (`urlopen`) | NO | Statement figures not verified against the ledger. |
| `test_fixed_assets.py` | HTTP script (`urlopen`) | NO | No depreciation persistence check. |
| `test_funds_flow.py` | HTTP script (`TestClient`) | NO | Fund balance correctness not asserted in SQL. |
| `test_inventory.py` | HTTP script (`urlopen`) | NO | No stock-quantity SQL assertion. |
| `test_invoices.py` | HTTP script (`TestClient`) | NO | Print-only. |
| `test_payments_flow.py` | HTTP + `psycopg` direct SQL | **YES** (lines 94-102) | The only genuine end-to-end financial verification: checks `is_posted`, line count, and fund balance. Use as the template. |
| `test_po_flow.py` | HTTP + `psycopg` direct SQL | **YES** (lines 118-123) | Verifies posting and stock movements. Note line 122 has a broken f-string (`f"...{cur.fetchone()[0] if False else ''}"`) so the diagnostic never prints. |
| `test_workflow.py` | HTTP script (`urlopen`) | NO | Workflow state transitions not verified in the database. |

**Overall:** 8 of 19 files are genuine assertion-based unit tests (all Mock-based); 2 of 19 verify real DB state; 9 are non-asserting smoke scripts. `core/tests/integration/test_sales_cycle.py` has no `assert` at all, so it passes unconditionally.

---

### Suggested remediation order
1. P0-01 (rotate + purge `.jwt_secret`) and P0-10 (kill the default admin password).
2. P0-03 / P0-04 / P0-05 / P0-06 / P0-07 (authorization sweep + auth-gate the health/DB route).
3. P0-11 and P0-13 (single-commit posting; make the `Idempotency-Key` header mandatory on financial POSTs — the middleware is already registered, see P0-13) — the accounting-correctness blockers.
4. P0-12 (optimistic locking across all models).
5. Convert the remaining smoke scripts to the `psycopg` verification pattern already proven in `test_payments_flow.py`.

