# مرجع المخطط -- مقروء من information_schema (2026-09-23)

**الأعمدة REQ هي NOT NULL. كل عمود REQ لا يُعطى = INSERT يفشل.**
قاعدة ثابتة: **اقرأ هذا الملفّ قبل أي INSERT. لا تفترض عموداً ولا قيمته الافتراضية.**

## products -- 22 عموداً REQ
id uuid | code varchar | name varchar | unit_price numeric | currency varchar
tax_rate numeric | purchase_price numeric | wholesale_price numeric
stock_quantity numeric | min_stock numeric | max_stock numeric
base_unit varchar | weight numeric | weight_unit varchar | length numeric
width numeric | height numeric | is_active bool | is_featured bool
allow_backorder bool | batch_tracking bool | low_stock_alert bool
created_at timestamptz | updated_at timestamptz | version int

## stock_movements -- 14 REQ
id uuid | entity_type varchar | entity_id varchar | movement_type USER-DEFINED
quantity numeric | unit_cost numeric | total_cost numeric | currency varchar
reference_type varchar | reference_id varchar | movement_date timestamptz
created_at timestamptz | created_by varchar | version int

## customers -- 16 REQ
id uuid | code varchar | name varchar | country varchar | credit_limit numeric
currency varchar | status varchar | is_deleted bool | created_at timestamptz
created_by varchar | updated_at timestamptz | updated_by varchar | version int
is_active bool

## invoices -- 15 REQ
id uuid | number varchar | invoice_date timestamptz | customer_id varchar
customer_name varchar | currency varchar | payment_currency varchar
payment_type USER-DEFINED | subtotal numeric | tax_amount numeric
total_amount numeric | status USER-DEFINED | created_at timestamptz
created_by varchar | version int

## journal_entries
id uuid | entry_date timestamptz | description text | is_posted bool
created_at timestamptz | version int
*(transaction_type, reference, posted_at, posted_by, created_by اختيارية)*

## journal_lines
id uuid | journal_entry_id uuid | account_id uuid | debit_amount numeric
credit_amount numeric | line_order int | currency varchar (default 'USD')
## enums -- لا تظهر في information_schema.columns

`USER-DEFINED` يعني enum، و`information_schema.columns` **لا يعطي قيمَها**.
مثالٌ عملي: `stock_movement_type_enum` رفض `'in'` وطلب قيمةً صريحة.

```
stock_movement_type_enum:
  purchase · sale · return
  adjustment_in · adjustment_out
  transfer_in · transfer_out
  damage · expired
```

**قاعدة:** عمود `USER-DEFINED` يُقرأ من `pg_enum`/`pg_type`:
```sql
SELECT e.enumlabel FROM pg_enum e
JOIN pg_type t ON t.oid = e.enumtypid
WHERE t.typname = '<enum_name>' ORDER BY e.enumsortorder;
```
