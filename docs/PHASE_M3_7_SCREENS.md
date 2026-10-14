# PHASE — M3.7 Project Accounting + 6 Screens (2026-10-13)

## النتيجة

### المهمة 2 — M3.7 Project Accounting ✅ (commit a219467)

**Backend:**
- `core/infrastructure/db/migrations/m37_project_accounting.py` — جداول
  `project_cost_entries` (dedupe بـ unique `(project_code, source_type, source_id)`),
  `project_progress` (unique `(project_code, period)` — يمنع إعادة الترحيل),
  `project_milestones` (عقد/محطات/فوتر). كلها idempotent DDL وتُستدعى من
  `startup.py` عند الإقلاع.
- `core/application/projects/project_accounting_facade.py` —
  `capture_cost` (التغذية أحادية المصدر polymorphic)، `post_progress`
  (نسبة الإنجاز: إيراد = عقد×% − مُعترف به سابقاً، تكلفة = مُنفق − COGS سابق،
  قيدان لكل فترة عبر `AccountingOrchestrator` الحقيقي)، `wip_balance`
  (مطابقة مباشرة للرصيد الفعلي لحساب 1420 في GL)، `add_milestone` /
  `bill_milestone` (سقف العقد مفروض server-side) / `billing_schedule`.
- `api_routers/projects.py` — 7 نقاط نهاية جديدة: dashboard, costs (GET/POST),
  progress, milestones, billing-schedule, bill.

**البرهان (قواعد الإثبات — صفوف حقيقية في القاعدة):**

```
PROOF projects: 18 | cost_entries: 33 | progress: 8 | project_JEs: 16 | milestones: 0
```

- `test_project_cost_capture.py` + `test_wip_posting.py` = **10/10 أخضر**.
- الرصيد المحسوب `wip_balance` == رصيد GL الفعلي لحساب 1420 (اختبار تساوي صريح).
- كل قيد متوازن (Dr == Cr)، وإعادة ترحيل نفس الفترة مرفوضة (ValueError).

### المهمة 1 — 6 شاشات ✅

البنية: **StatefulWidget + ApiService (dio) + go_router** — لا Riverpod ولا Bloc.

| # | الشاشة | الملف | Endpoint |
|---|--------|-------|----------|
| 1 | GRN entry (استلام البضاعة) | `purchasing/grn_entry_screen.dart` | POST `/api/grns` |
| 2 | Matching grid (المطابقة الثلاثية) | `purchasing/matching_grid_screen.dart` | GET `/api/purchase-matching` |
| 3 | BOM editor | `manufacturing/bom_editor_screen.dart` | GET/POST `/api/manufacturing/boms` |
| 4 | WO board (لوحة أوامر العمل) | `manufacturing/work_order_board_screen.dart` | `/api/manufacturing/work-orders` |
| 5 | Planning grid (شبكة التخطيط) | `manufacturing/planning_grid_screen.dart` | GET `/api/manufacturing/planning` |
| 6 | Variance report | `manufacturing/variance_report_screen.dart` | GET `/api/manufacturing/variance` |

**نقاط نهاية خلفية جديدة (قراءة مباشرة من القاعدة):**
- `POST /api/grns` — تستدعي `PurchasingFacade.receive` (تحقق من
  over-receipt، `grn_items` + `stock_movements` + قيد تراكمي 1030/2110 في UoW واحد).
- `GET /api/grns` — سطور GRN الأخيرة مع فلترة بالأمر.
- `GET /api/purchase-matching` — شبكة 3-way: PO vs GRN vs فاتورة المورد،
  `qty_match`/`price_match` محسوبة من الصفوف نفسها.
- `GET /api/manufacturing/planning` — MRP-lite: طلب المكوّنات من أوامر العمل
  المفتوحة (مع الهالك) مقابل `products.stock_quantity` → عجز = طلب − متاح.

**برهان الشبكات (SQL حقيقي ضد القاعدة الحيّة):**
`MATCH rows: 252 | PLAN rows: 22 | grn_items: 681`

### M3.7 Frontend ✅
- `projects/project_accounting_screen.dart` — 3 تبويبات:
  لوحة (عقد/منفق/WIP/مفوتر + تفصيل التكاليف)، التكاليف (سجل + حوار تسجيل)،
  الفوترة (جدول المحطات + فوترة مع سقف العقد server-side).
- مسار `/projects/:projectId/accounting` + بند «محاسبة المشروع» في قائمة المشروع.

### التوصيل (Routing/Sidebar)
- 7 مسارات جديدة في `app_router.dart` (جرّب المصفوفة أعلاه + مسار المشروع).
- قسم «التصنيع» جديد في `sidebar_widget.dart` + بندان GRN/Matching في
  «المبيعات والمشتريات».
- `screens_export.dart` محدّث.
- صلاحية المسارات: `/projects/*` يرث `system_config`؛ مسارات التصنيع بدون حظر
  (وحدات عرض/تشغيل تُحمى على مستوى endpoint بالـ RBAC).

## الاختبارات

```
M3.7 pair:            10 passed
three_way_match:      6 passed  (16 total مع المجموعة)
manufacturing (3 ملفات): 37 passed
```

## القواعد المطبَّقة

- **الدليل = صفّ في القاعدة**: كل ادعاء فوق مسنود باستعلام SELECT حي.
- **لا force:true**: كل الحركات idempotent (unique constraints + period guard).
- **اقرأ البنية الحقيقية قبل الكتابة**: العمود `journal_entries.entity_id`
  غير موجود فعلياً في القاعدة — الاختبارات تقرأ معرّفات القيود المخزّنة في
  `project_progress.journal_entry_ids` (مصدر الحقيقة) وتحقق توازنها من
  `journal_lines` مباشرةً بدل افتراض أعمدة.
- **أخضر فارغ = أعلى فشل**: حالات `EmptyState` الفارغة صُحّحت لتحمل
  title/message حقيقيين بدل رسائل زائفة.
