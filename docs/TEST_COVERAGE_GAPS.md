# YASeen ERP — Test Coverage Gaps

**Baseline:** audit at `c34bf93`. 19 test files exist. The detailed per-file map is `SECURITY_AUDIT.md` §3.

## 1. Headline

**8 of 19 files are genuine assertion-based unit tests — all Mock-based. 2 verify real database state. 9 are print-only smoke scripts that cannot fail. There is no inventory, purchasing, or FIFO test file at all.**

The critical consequence: **the suite is green while a 30% fake COGS margin, double-counted purchase receipts, and sales returns that never restore stock are live in production code.** A green suite here is evidence of nothing.

## 2. What Is Not Tested At All

| Area | Missing coverage | Consequence |
|---|---|---|
| **FIFO costing** | No test for `FIFOCostCalculator.calculate_cogs`; no test of layer consumption, partial-layer split, or remaining quantity | The 100@$10 / 100@$12 / sale 150 scenario is untested. INV-P0-3 (30% fallback) passes unnoticed. |
| **Inventory movements** | No test that a sale creates exactly one outbound movement; no valuation-vs-GL test | Double-counting bugs (INV-P0-1/2) are invisible. |
| **Negative stock** | No test that an oversell is rejected | The only guard is a non-locking check (`services.py:269-273`). |
| **Purchase flow** | `test_po_flow.py` exists but has a broken f-string at line 122 so its diagnostic never prints; the movement query is unscoped so it cannot fail | Stock double-counting is untested. |
| **Returns** | No test that a sales return restores stock or reverses revenue/COGS/AR | P0-4 (returns never restock) is untested. |
| **Double entry end-to-end** | `test_double_entry.py` uses Mocks; no test persists an unbalanced entry to prove the DB rejects it | The "no DB constraint" gap is unproven and therefore unguarded. |
| **Fiscal period** | No test posting into a closed period | `force=True` bypass is untested. |
| **Concurrency** | Zero concurrent-request tests anywhere | Duplicate numbering, lost updates, and double allocation are all untested. |
| **Authorization** | No test asserting that a cashier/manager role is refused a financial operation | `funds.py:93,121` has no permission check at all and no test notices. |
| **Audit trail** | No test asserting an audit row is written | The table is never written, and nothing fails. |
| **Subledger ↔ GL reconciliation** | No test of any reconciliation | The system cannot detect its own corruption. |

## 3. Tests That Give False Confidence

| File | Problem |
|---|---|
| `core/tests/integration/test_sales_cycle.py` | Contains **no `assert` statements at all** — verifies by printing, passes unconditionally. |
| `test_api.py`, `test_api2.py` | `TestClient` + `print()` only, zero assertions — cannot fail. |
| `test_inventory.py` | Manual script: `main()` at line 22, hardcoded `BASE` URL (line 6) and hardcoded `admin / Admin@123` (line 23). Pytest collects nothing. |
| `test_po_flow.py` | Line 122 double-consumes `fetchone()` behind an `if False` guard, so the count never prints. |
| `core/tests/conftest.py` | `project_root` derived as `Path(__file__).parent.parent`; header still references `C:\Users\MTC\Desktop\core`; prints on import. |
| `test_payments_flow.py`, `test_po_flow.py` | The **two** files that do assert real DB state — and both hardcode credentials and a fixed server URL, so they can be aimed at a live database. |

## 4. The Two Files That Do It Right

`test_payments_flow.py:94-102` and `test_po_flow.py:118-123` use `psycopg` to query the database directly and assert on `is_posted`, line counts, and fund balance. **These are the only tests in the repository that would catch a regression in the accounting engine.** They are also the template: convert the other nine scripts to this pattern, and read credentials from the environment with a hard `ENV=test` guard.

## 5. Recommended Test Work (Phase 1, in order)

1. **Golden-path financial integration test** on the `psycopg` pattern: opening stock 100@$10 → cash sale 20@$15 → assert Revenue 300, COGS 200, gross profit 100, inventory 80 units / $800, cash +300, and that Trial Balance debits equal credits.
2. **Unbalanced-entry rejection test** that persists directly and asserts the database refuses it — this is what will force a migrations directory and a real CHECK constraint.
3. **FIFO correctness test** for the 100@$10 / 100@$12 / sale-150 scenario, asserting the COGS split and the remaining layers.
4. **Returns test** asserting stock is restored and revenue/COGS/AR are reversed.
5. **Atomicity test** that injects a failure at journal-creation time and asserts no invoice, no stock movement, and no partial fund movement survive.
6. **Role authorization test** asserting a non-admin is refused deposit/withdraw/posting.
7. Convert the 9 print-only scripts to the `psycopg` assertion pattern, and make them refuse to run outside `ENV=test`.
