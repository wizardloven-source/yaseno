# Inventory & Purchasing — Verified Findings

Scope: purchase order → receipt → invoice → costing, stock enforcement, test coverage.
Method: static read of Python sources only; every citation is a real file:line.

## P0

| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| INV-P0-1 | Purchasing / Inventory | `core/application/handlers/purchasing/post_purchase_order_handler.py` | `PostPurchaseOrderHandler.handle` | 275 | Inbound `StockMovement` (PURCHASE) is created at **post** time, i.e. goods are stocked before any receipt | Stock on hand inflated for the whole open period; physical-vs-book divergence, wrong valuation and wrong COGS | Create movements only in the receive handler; post should only create the GL entry (lines 223-254) |
| INV-P0-2 | Purchasing / Inventory | `core/application/handlers/purchasing/receive_purchase_order_handler.py` | `ReceivePurchaseOrderHandler.handle` | 145 | Receiving creates a **second** inbound movement for the same line already stocked by INV-P0-1 | Quantity double-counted; layered cost duplicated; every PO doubles inventory | Delete movement creation in post; keep receive as the single point of stock-in |
| INV-P0-3 | Costing | `core/application/handlers/invoicing/post_invoice_handler.py` | `_update_inventory_with_movements` | 609 | On any FIFO exception the cost silently becomes `unit_price * Decimal('0.7')` (30% margin guess) and the sale still posts | COGS/inventory/GL wrong; error is only a `logger.warning` (line 608); margins fabricated | Fail the post (or mark line un-costable) instead of inventing a cost; remove the constant |
| INV-P0-4 | Costing | `core/infrastructure/db/models/inventory_models.py` | `StockLayerModel` | 236 | `stock_layers` table exists but **no code references it** (repo-wide search for `StockLayerModel` returns only its definition) | FIFO layers never persisted nor consumed; costing replays all movements per request; history edits silently rewrite past COGS | Persist/consume layers, or drop the table and document movement-replay as the single source of truth |
| INV-P0-5 | Costing | `core/domain/inventory/valuation_service.py` | `_calculate_cogs_fifo` | 219 | Returns `sum(remaining layer value)` as "COGS" (comment line 221 admits simplification); `_calculate_cogs_lifo` (270) and `_calculate_cogs_weighted_average` (319) are the same formula | `cogs` on every valuation result is remaining stock value, not cost of goods sold | Compute COGS from consumed outbound movements, or return `None` |
| INV-P0-6 | Costing | `core/domain/inventory/valuation_service.py` | `_build_layers` | 117 | Layers sorted by `movement_date or datetime.min`; outbound rows with NULL date sort first and are consumed before any inbound layer exists | FIFO order breaks; `_consume_layers` only logs "Insufficient stock" (174) and returns short layers | Order deterministically (`movement_date`, then `created_at`/`id`); treat NULL dates as errors |
| INV-P0-7 | Inventory API | `api_routers/inventory.py` | `SaleMovementRequest` | 60 | Client supplies `unit_cost` on a sale movement; passed straight to the outbound movement (sale branch, `stock_movement_handlers.py` ~line 170) | Any API caller can post arbitrary COGS / inventory credit | Remove `unit_cost` from sale requests; derive cost server-side via FIFO |
| INV-P0-8 | Purchasing | `api_routers/purchasing.py` | `return_purchase_order` | 242 | Return always creates a new DRAFT PO with negated lines; no idempotency, no check a return already exists | Unlimited duplicate purchase returns inflating stock and reversing GL repeatedly | Add `return_of_order_id` + unique constraint; reject duplicates |


## P1

| ID | Module | File | Function | Line | Problem | Impact | Fix |
|---|---|---|---|---|---|---|---|
| INV-P1-1 | Purchasing | `core/application/handlers/purchasing/receive_purchase_order_handler.py` | `handle` | 212 | Builds `result = replace(order_to_dto(order), stock_movements=...)` (line 210) then returns `order_to_dto(order)` — `result` is dead | `api_routers/purchasing.py:201` reads `result.stock_movements` and always gets `[]`; receipt cannot be traced to movements | `return result` |
| INV-P1-2 | PO→Invoice | `api_routers/purchasing.py` | router (1-273) | 144 | No purchase-invoice/vendor-bill stage exists: endpoints are create / get / post / receive / return only, and repo-wide search for `purchase_invoice|vendor_invoice|supplier_invoice` returns nothing | 3-way match (PO ↔ bill ↔ receipt) impossible; accrual and price variance not represented | Add purchase-invoice entity + endpoint linked to PO and receipt |
| INV-P1-3 | Reports | `core/application/handlers/reports/get_inventory_valuation_report_handler.py` | `handle` | 48 | Calls `calculate_valuation(entity_id=...)` but the first parameter is positional `entity` (`valuation_service.py:54`); result indexed as dict (58-63) although it is `InventoryValuationResult` | Valuation report raises `TypeError` at runtime | Pass `entity=EntityId(...)`; use dataclass attributes |
| INV-P1-4 | Costing | `core/domain/inventory/services.py` / `core/domain/inventory/valuation_service.py` | two classes both named `InventoryValuationService` | 77 / 32 | Duplicate engines; POS uses `_build_layers` of the domain one (`pos_service.py:187`, `post_invoice_handler.py:596`), query handler builds the other (`stock_query_handlers.py:108`) | Divergent costing for POS vs invoice vs report on the same data; private-method coupling | Keep one service; make the layer builder public |
| INV-P1-5 | Costing | `api_routers/pos/pos_service.py` | `_compute_lines` | 190 | Whole FIFO block wrapped in `try/except` that swallows the error and leaves `unit_cost` at default | POS sales booked with zero/unknown cost | Fail the receipt or mark the line |
| INV-P1-6 | Stock enforcement | `core/domain/inventory/services.py` | `create_outbound_movement` | 269 | Only guard is read-then-write (`get_current_quantity` < quantity → `ValueError`, 270-273), no row lock | Concurrent sales both pass → negative on hand | `SELECT ... FOR UPDATE` on balance, or per-entity lock / serializable isolation |
| INV-P1-7 | Stock enforcement | `core/application/handlers/invoicing/post_invoice_handler.py` | `_update_inventory_with_movements` | 613 | Short stock returns `(False, [])`; caller may skip or partially issue (640-666); missing product only warned (583) | Invoices can post with no stock movement, or a partial movement no ledger line reflects | Make shortage a hard failure of the invoice post |
| INV-P1-8 | Stock enforcement | `core/application/handlers/inventory/stock_query_handlers.py` | `GetStockSummaryHandler.handle` | 215 | `total_cost = latest.unit_cost.amount * current_quantity` (last movement cost, not layer cost) | Summary inventory value wrong for any multi-cost product | Use the valuation service |

## PO → Receipt → Invoice flow (as implemented)

| stage | file | function | DB op | transaction |
|---|---|---|---|---|
| 1. Create PO (draft) | `api_routers/purchasing.py:59` | `create_purchase_order` | `uow.purchase_orders.save(order)` (line 100) | `with bootstrap.uow()` + `uow.commit()` (line 101) |
| 2. Post PO (GL + stock-in) | `api_routers/purchasing.py:144` → `core/application/handlers/purchasing/post_purchase_order_handler.py:162` | `PostPurchaseOrderHandler.handle` | orchestrator `create_journal_entry` (229); `create_inbound_movement` per line (275); `order_repo.save(order)` (332) | `with self._uow` (165) + `self._commit()` (333); `order.post(...)` (254) |
| 3. Receive PO | `api_routers/purchasing.py:171` → `core/application/handlers/purchasing/receive_purchase_order_handler.py:83` | `ReceivePurchaseOrderHandler.handle` | `create_inbound_movement` (145); `order.receive_line` (180); `order_repo.save(order)` (200) | `with self._uow` (100) + `self._commit()` (201) |
| 4. Purchase invoice | — | — | **does not exist** (INV-P1-2) | — |
| 5. Sales invoice posting | `core/application/handlers/invoicing/post_invoice_handler.py:543` | `_update_inventory_with_movements` | `FIFOCostCalculator.calculate_cogs` (599) → `create_outbound_movement` (618); `products.stock_quantity` (670) | shares invoice-post UoW; catches everything, returns `(False, [])` (677) |
| 6. POS sale | `api_routers/pos/pos_service.py:226` | `create_pos_receipt` | `create_outbound_movement` (325); raw `UPDATE products SET stock_quantity` (336-339); raw `INSERT INTO invoices` (370) / `invoice_lines` (395) | `with bootstrap.uow()` in `api_routers/pos/receipts_router.py:65` |

## Cost engine verdict

**The 30% fallback is live; FIFO is not persisted.**

- FIFO *is* computed: `FIFOCostCalculator.calculate_cogs` (`core/domain/inventory/services.py:36`) walks in-memory layers, rebuilt from the ledger on every call (`_build_layers`, `services.py:383`; second copy `valuation_service.py:104`).
- FIFO is **not persisted**: `stock_layers` / `StockLayerModel` (`core/infrastructure/db/models/inventory_models.py:236`) is defined and referenced nowhere. No layer consumption record exists; costing is a full history replay per line.
- FIFO *is* consumed for posting, but with a live escape hatch: on exception cost becomes 70% of sale price (`post_invoice_handler.py:609`), and the profitability report applies the same constant unconditionally (`core/application/handlers/reports/get_profitability_report_handler.py:63`). The valuation endpoint's `cogs` is remaining-layer value (`valuation_service.py:219-224`).
- Net: gross margin is not derived from real costs whenever FIFO raises (no layers, ordering/date anomaly) — the common case, since layers are never stored and sale requests still carry a client-supplied `unit_cost` (`api_routers/inventory.py:60`).

## Negative-stock enforcement point

Single point: `StockMovementService.create_outbound_movement` — `core/domain/inventory/services.py:269-273` (`get_current_quantity` then `ValueError("Insufficient stock: ...")`). Non-locking read-then-write → not concurrency-safe (INV-P1-6).

Callers that bypass or soften it:
- `api_routers/pos/pos_service.py:215` `check_stock` — pre-flight on previously computed values.
- `api_routers/sales_cycle/picking_service.py:169` — reservation check on `order_items.reserved_quantity`, a different quantity from on-hand.
- `post_invoice_handler.py:613-666` — converts shortage into a partial movement instead of a rejection.
- `valuation_service.py:172-176` — `_consume_layers` logs the shortage and returns short layers.

No DB-level guard: `stock_movements` carries cost check constraints only (`core/infrastructure/db/models/inventory_models.py:89`), and no balance row is locked or updated.

## Inventory test verdict

**No automated inventory or purchasing tests exist.**

- `core/tests/` contains only `accounting/test_closing.py`, `accounting/test_double_entry.py`, `integration/test_invoice_integration.py`, `integration/test_sales_cycle.py`, `unit/domain/test_posting_engine.py`, `unit/domain/test_rule_engine.py`, `unit/domain/test_tax_engine.py`, `unit/handlers/test_payment_handlers.py`. Only `integration/test_sales_cycle.py` touches stock (creates a movement at line 155, asserts one FIFO sale movement at line 335) — nothing covers `FIFOCostCalculator`, valuation, PO post/receive, or negative stock.
- `test_inventory.py` is a manual smoke script, not a pytest module: entry point `main()` (line 22), hard-coded base URL (line 6) and hard-coded admin credentials (line 23); no `test_` functions, so pytest collects nothing.
- Consequence: INV-P0-1/2 (double stock-in), INV-P0-3 (30% fallback) and INV-P1-3 (broken report call signature) all pass a green suite today.

| INV-P1-9 | Tests | `core/tests/` | — | — | Only accounting, posting/tax/rule engines, payments and two integration tests; **no inventory, purchasing or FIFO test file** | Costing, receipt and negative-stock logic untested at unit and integration level | Add unit tests for `FIFOCostCalculator` and both valuation services + PO→post→receive integration test |
| INV-P1-10 | Tests | `test_inventory.py` | `main` | 22 | Manual script: hard-coded `BASE` (line 6), hard-coded credentials (line 23), only `main()` so pytest collects nothing | Zero automated coverage; assertions never run in CI | Replace with pytest + fixtures/TestClient on an in-memory DB |
