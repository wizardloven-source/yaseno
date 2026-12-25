# YAseen ERP — المخطّط المعماري الشامل (Project Blueprint)

> **الجذر:** `E:\yaseeno` · **الفرع:** `wip/rbac-hardening` · **آخر Commit:** `d2c6c6f` (M3.8 HR/Payroll + M3.10 Excel Interop)
> **الإصدار المُعلن:** `3.0.0` (بانر `run.py`) · **الإصدار المُثبَّت:** `dist\YAseen_ERP_Setup_3.0.0_x64.exe`
> **تاريخ الجرد:** 2026-12-25 · **مصدر الحقيقة:** قراءة الكود وفحص `git` (لا تقديرات).
> **حدود الفحص:** `read_image` متعذّر ⇒ **لا فحص بصري** للواجهة أو المثبّت. اختبار تثبيت نظيف **لم يُجرَ**.

---

## 1. الهوية والنظرة العامة

**YAseen ERP** نظام محاسبي/ERP عربي (RTL) أحادي المستأجر (Single-Tenant) مبني على معمارية طبقية نظيفة (DDD-lite) بواجهة سطح مكتب/ويب Flutter وخادم FastAPI يعمل محلياً على `127.0.0.1:8000`، وقاعدة PostgreSQL محلية يُقلعها المشغّل (Launcher) على جهاز العميل. التوزيع للعميل النهائي عبر مثبّت Inno Setup يضمّ Python runtime وPostgreSQL 15.

| المبدأ الحاكم | التطبيق في الكود |
|---|---|
| فصل طبقات صريح | `core\domain` ← `core\application` (+`handlers`) ← `core\infrastructure` ← `api_routers` (presentation) |
| عزل بيانات العميل | `core\paths.py` (`data_root()`, `PROTECTED_DIR_NAMES`) — لا يلمسها التحديث |
| لا أسرار في المستودع | `.env` / `.jwt_secret` / `credentials.json` مُستثناة؛ الأسرار في DPAPI vault |
| القوالب = بيانات لا كود | `TemplateRegistry` في Flutter: بيانات وصفية فقط بلا PDF ولا UI |
| المزوّد المحلي افتراضي | `build_default_registry()` يُسجّل `opencode` محلياً أوّلاً بلا مفتاح ولا إنترنت |
| الفشل الصريح عند الإقلاع | `validate_database_url()` يرفض النائب `__DATABASE_URL__` قبل `create_engine` |

### 1.1 شجرة المجلدات (عمق 2–3، بلا `data/`, `build/`, `__pycache__/`, `node_modules/`, `.dart_tool/`)

```
E:\yaseeno\
├── api.py                  ← نقطة دخول uvicorn (29 سطراً)
├── run.py                  ← نقطة دخول تطويرية (reload=development)
├── launcher.py             ← المشغّل (174 KB): runtime_dir، PG bootstrap، repair DATABASE_URL
├── requirements.txt        ← 16 حزمة Python (Qt مُزال)
├── .env / .env.example / .jwt_secret / credentials.json   ← أسرار (gitignored)
├── docs/                   ← 17 تقريراً تقنياً + 13 تقريراً عربياً
├── installer/              ← YAseenERP.iss (321 سطراً) + env.client.example
├── dist/                   ← YAseen_ERP_Setup_3.0.0_x64.exe (77.8 MB) + Release
├── tools/                  ← build_installer.py، build_runtime.py
├── tests/                  ← 4 ملفات عقود (unittest)
├── api_routers/            ← 36 ملف راوتر · 397 Endpoint
│   ├── shared/             ← config.py (412)، auth_deps.py (72)، models.py (585)، deletion_guard.py
│   ├── pos/                ← sessions · receipts · sync · pos_service.py (1248)
│   └── sales_cycle/        ← quotations · orders · deliveries · picking · shipping · service.py
├── core/                   ← 822 ملف .py
│   ├── application/        ← 33 وحدة (invoicing, inventory, customers, purchasing, reports, ...)
│   │   └── handlers/       ← 23 مجلد معالجات
│   ├── domain/             ← 28 مجلد كيانات وقواعد
│   ├── infrastructure/     ← db{models, migrations, postgres}, bus, messaging, sales_cycle
│   ├── bootstrap/          ← startup.py، db_url.py، seed.py، container.py + middleware/ + modules/
│   ├── security/           ← secret_store.py (378) — DPAPI/ACL vault
│   ├── services/           ← ai/ (10 ملفات)، presets/ (definitions.py)، updater_service.py
│   ├── i18n/               ← ar/en/fr JSON + translator
│   ├── paths.py، settings.py، currency_fetcher.py
│   └── tests/              ← 44 ملف اختبار (unit / integration / security)
└── frontend/               ← 187 ملف .dart
    ├── lib/
    │   ├── main.dart، routes/app_router.dart
    │   ├── presentation/{screens(37), widgets(29), providers(8)}
    │   ├── services/       ← api_client.dart، api_service.dart، templates/(7)، pdf_*(5)
    │   ├── theme/، utils/، data/{models, repositories}، domain/entities/
    └── test/               ← 22 ملف اختبار عقود
```

---

## 2. المكدّس التقني

| الطبقة | التقنية | ملاحظات |
|---|---|---|
| الخادم | Python 3.13 (تطوير) · FastAPI ≥0.100 · Uvicorn ≥0.22 | `api.py` يقرأ `PORT` |
| ORM/DB | SQLAlchemy 2.x · psycopg2-binary ≥2.9 · `psycopg[binary]` ≥3.1 | SQLAlchemy 2.1 يوجّه `postgresql://` لـ psycopg v3 |
| الهوية | python-jose[cryptography] · passlib[bcrypt] · bcrypt ≥4 | JWT HS256 + Refresh |
| البيانات | pydantic ≥2 · python-dotenv · python-dateutil | |
| التصدير | openpyxl ≥3.1 · reportlab ≥4 | Excel/PDF من الخادم |
| الشبكة | requests · urllib (مزوّدات AI) | **بلا** SDK خارجي |
| الواجهة | Flutter (Dart SDK ≥3.2 <4) | `pubspec version: 1.0.0+1` |
| إدارة الحالة | `provider` ^6.1 (bloc **معطّل**) | `MultiProvider` في `main.dart` |
| التوجيه | `go_router` (`routes/app_router.dart`، ~110 مساراً) | |
| الشبكة (UI) | `dio` ^5.4 + `retry` + `connectivity_plus` | Interceptor للتوثيق |
| التخزين المحلي | `shared_preferences` + `flutter_secure_storage` | التوكن في SecureStorage |
| العرض | `fl_chart`, `syncfusion_flutter_charts 34.2.4`, `data_table_2`, `pdf`, `printing`, `excel`, `file_picker` | |
| النشر | Inno Setup 7 (`ISCC.exe`) · PyInstaller (`YAseenERP_Launcher.spec`) | `SignTool` **معلَّق** |

---

## 3. خريطة الوحدات والكيانات

### 3.1 الكيان العام (Single-Tenant)

| العنصر | التفاصيل |
|---|---|
| المستأجر | مثبّت واحد = شركة واحدة = قاعدة واحدة (`erpya`) |
| التسلسل الهرمي | `Site` (فرع/موقع) ← `CustomerBranch` ← `CostCenter` (شجرة) |
| العملة | عملة أساسية واحدة + `currency/exchange-rate` + `revaluation` |
| الفترة | `fiscal_periods` (close / reopen / close-year) تحكم كل ترحيل |
| الصلاحيات | `Permission` enum + كتالوج **169** صلاحية في `seed.py` |
| الأدوار المُهيّأة | `admin` (مدير النظام، كل الصلاحيات) · `accountant` (محاسب) · `auditor` (مدقق) · `financial_analyst` (محلل مالي) |
| الحارس | `require_permission(code)` / `require_role` / `require_any_role` — **159** موضع استخدام |

### 3.2 القوالب والباقات

**المصدر (Flutter):** `frontend\lib\services\templates\` — ثلاثة ملفات بيانات + سجل + خدمة استحقاق.

| الصنف/الدالّة | الموقع | الدور |
|---|---|---|
| `AppTemplate` | `template_registry.dart:186` | 16 حقلاً: `id, kind, version, titleAr, category, defaultCurrency, entitlement, descriptionAr, iconKey, costCenters, lineItems, units, suggestedInvoiceDesign, suggestedReportDesign, defaults` |
| `TemplateRegistry` | `template_registry.dart:313` | `all` (31 قالباً) · `projects/invoices/reports` · `byId` · `search` (عنوان/وصف/تصنيف/معرّف) · `categoriesFor` |
| `TemplateEntitlement` | `template_registry.dart:55` | `access: free \| paid_addon` · `packId` · `packTitle` · `previewMode` |
| `PreviewMode` | `template_registry.dart:40` | `watermarked` (افتراضي) · `structureOnly` · `none` |
| `TemplateEntitlementService` | `template_entitlement_service.dart:65` | بلا حالة (`ownedPacks`)؛ `TemplateEntitlementService.none` = كل المدفوع مقفل |
| `TemplateFactory` | `template_factory.dart:103` | يبني `TemplateDraft` (63) من القالب: `CostCenterDraft` (19) · `LineItemDraft` (36) · `UnitDraft` (55) |
| `InvoiceDesignBridge` | `invoice_design_bridge.dart:34` | ربط تصميم الفاتورة بمسار الطباعة |

**محتوى السجل — 31 قالباً (مؤكَّد بالعدّ):**

| النوع | العدد | المعرّفات |
|---|---|---|
| مشاريع (`project_templates.dart`) | **20** | `proj_poultry_layers, proj_poultry_broilers, proj_feed_mill, proj_vet_services, proj_dairy, proj_sheep, proj_greenhouse, proj_wholesale_food, proj_supermarket, proj_electronics, proj_building_materials, proj_contracting, proj_workshop, proj_restaurant, proj_bakery, proj_pharmacy, proj_printing, proj_logistics, proj_training_center, proj_service_agency` |
| تصاميم فواتير (`invoice_designs.dart`) | **6** | `invoice_classic · invoice_modern · invoice_tax · invoice_warehouse · invoice_pos80 · invoice_quote` |
| قوالب تقارير (`report_designs.dart`) | **5** | `report_executive · report_audit · report_period · report_aging · report_project_sheet` |

**الباقات المدفوعة (5) — `packId` + `packTitle`:**

| packId | العنوان العربي | القوالب المرتبطة |
|---|---|---|
| `livestock_pack` | باقة الثروة الحيوانية | قوالب المزارع/الدواجن/الأغنام/الأبقار |
| `manufacturing_pack` | باقة التصنيع والإنتاج | `proj_feed_mill` وغيره |
| `services_pack` | باقة الخدمات والمهن | `proj_vet_services`, `proj_service_agency`, `proj_training_center` |
| `ops_pack` | باقة التشغيل والمستودع | `invoice_warehouse` |
| `sales_pack` | باقة المبيعات المتقدمة | `invoice_quote` |

> **الحالة:** القوالب **مُنفَّذة كبيانات** + خدمة الاستحقاق **جاهزة لكن بلا نظام شراء/ترخيص** (لا مفاتيح، لا تحقّق خادمي) ⇒ **جزئي**.

**قوالب النشاط (Presets) في الخادم:** `core\services\presets\definitions.py` — **4 قوالب** (`commercial_wholesale`, `service_office`, `clinic_veterinary`, `farm_cost_centers`) مع `PROTECTED_SETTING_KEYS` (ضرائب، عملة، حسابات مرتبطة، ترقيم) لا يلمسها أي قالب. القالب **لا يكتب DB أبداً** — يُنتج `PresetDraft` فقط.

### 3.3 الوحدات (منفَّذة)

| الوحدة | Domain | Application | API | الواجهة | الحالة |
|---|---|---|---|---|---|
| الفواتير/المبيعات | `invoicing, sales` | ✅ + `handlers/invoicing` | `invoices.py` (10) | `invoicing/, sales/` | **منفَّذ** |
| العملاء | `customers, customer_branch` | ✅ | `customers.py` (10) | `customers/` | **منفَّذ** |
| الموردون | `suppliers` | ✅ | `suppliers.py` (7) | `suppliers/` | **منفَّذ** |
| المخزون | `inventory` | ✅ | `inventory.py` (14) | `inventory/` | **منفَّذ** |
| المشتريات | `purchasing` | ✅ | `purchasing.py` (11) | `purchasing/` | **منفَّذ** |
| التقارير | `financial_statements, reports` | ✅ | `reports.py` (11) | `reports/` | **منفَّذ** |
| المحاسبة | `accounting, fiscal, tax` | ✅ + `handlers/{fiscal,tax}` | `accounting.py` (17) | `accounting/` | **منفَّذ** |
| الصلاحيات | `auth` | `security/authorization.py` | `settings.py` (roles/permissions) | `roles/, users/` | **منفَّذ** |
| نقاط البيع | — | `pos/pos_service.py` | `pos/*` (13) | `pos/` | **منفَّذ** |
| دورة البيع | `sales_cycle` | `sales_cycle/service.py` | `sales_cycle/*` (36) | `sales/` | **منفَّذ** |
| التصنيع | `manufacturing` | ✅ | `manufacturing.py` (12) | `manufacturing/` | **منفَّذ** |
| الرواتب/HR | `hr` | ✅ + `migrations/m38` | `hr.py` (12) + `payroll.py` (10) | `hr/, payroll/` | **منفَّذ** |
| الأصول الثابتة | `fixed_assets` | ✅ | `workflows.py` (7) | `assets/` | **منفَّذ** |
| الشيكات | — | `models/cheque_model` | `cheques.py` (7) | `cheques/` | **منفَّذ** |
| المشاريع | `projects` | ✅ | `projects.py` (16) | `projects/` | **منفَّذ** |
| التكامل/الاستيراد | `interop` | ✅ | `interop.py` (7) + `imports.py` (1) | `interop/, import-center` | **منفَّذ** |
| سير العمل | `workflow` | ✅ + `handlers/workflow` | `workflows.py` (27) | `workflows/, approvals` | **منفَّذ** |
| CRM | `modules\crm` (مستقل) | ✅ | — | — | **جزئي (بلا راوتر)** |
| مراكز الكلفة | `centers` | ✅ | `centers.py` (13) — **غير مُسجَّل في `router.py`** | `centers/` | **جزئي** (المنطق داخل `settings.py` عبر `/api/centers`) |

---

## 4. خريطة الـ API

**الإجمالي:** 397 Endpoint · 36 ملف راوتر · مُركَّبة في `api_routers\router.py` (35 راوتراً).

### 4.1 الجدول الرئيسي (راوتر ← بادئة ← أهم Endpoints ← الحارس)

| الراوتر | البادئة | أهم Endpoints | الحارس |
|---|---|---|---|
| `health.py` | `""` | `GET /api/health`, `/api/health/db` | بلا مصادقة |
| `auth.py` | `/api/auth` | `login`, `refresh`, `me`, `selectable-users`, `logout`, `change-password`, `users` CRUD (11) | `get_current_user` + `settings.manage_users` |
| `setup.py` | `/api/setup` | `GET status` (rate-limit 600/60) · `POST bootstrap` (201) · `GET wizard` · `POST wizard/{visibility,ai,ai/test,complete}` | `_require_wizard_admin()` (عدا `status`) |
| `ai_assistant.py` | `""` | 15 مساراً — انظر 7 | `require_ai_visible` / `_require_wizard_admin` |
| `invoices.py` | `""` | `GET /api/invoices` · `GET /api/invoices/sales-grid` · `POST /api/invoices` · `post` · `lines` (POST/PATCH/DELETE) · `cancel` · `return` | `require_permission("sales.*")` |
| `customers.py` | `""` | `/api/customers` (list/create/search/aging) · `status` · `statement` · `branches` | `customers.*` |
| `products.py` | `""` | `/api/products`, `low-stock`, `barcode-lookup`, `{id}/stock`, `{id}/units`, `warehouse-stock` | `products.*` |
| `inventory.py` | `""` | `movements` (+purchase/sale/adjustment) · `quantities` · `valuation` · `low-stock` · `batches/consume` · `transfers/complete` · `item-card/{id}` | `inventory.*` |
| `purchasing.py` | `""` | `/api/purchase-orders` (+cancel/post/receive/return) · `/api/grns` · `/api/purchase-matching` | `purchasing.*` |
| `payments.py` | `""` | `/api/payments` (+submit/approve/reject/complete/cancel/allocate) | `payments.*` |
| `funds.py` | `""` | `/api/funds` (+deposit/withdraw/balance/movements/ledger) · `transfer` | `funds.*` |
| `accounting.py` | `""` | `/api/journal-entries` (+post/reverse) · `/api/accounts` · `/api/journal-templates` · `/api/accounting/recurring/run-due` | `accounting.*` |
| `reports.py` | `""` | `trial-balance`, `accounts`, `income-statement`, `balance-sheet`, `cash-flow`, `financial-statements`, `budget-vs-actual`, `budgets` CRUD, `/api/accounts/{code}/statement` | `accounting.view_*` |
| `settings.py` | `""` | **72 Endpoint**: `/api/currency*` · `/api/sites*` · `/api/centers*` · `/api/settings` (+ui) · `/api/branches*` · `/api/roles` · `/api/permissions` (+groups, `/me`) · `/api/fiscal-periods` (+close/reopen/close-year) · `/api/notifications` · `/api/audit` · `/api/opening-balances` · `/api/settings/backup*` · `/restore` · `maintenance-info` | `settings.*` |
| `workflows.py` | `""` | `/api/assets` (+run-depreciation/dispose) · `/api/workflows` (+by-entity) · approvals | `assets.*`, `approvals.*` |
| `projects.py` | `""` | `/api/projects` (+overview, status, expenses, budget, dashboard, costs, progress, milestones, billing-schedule, bill) | `projects.*` |
| `manufacturing.py` | `""` | `boms`, `explode`, `work-orders` (+release/start/complete/cancel), `variance`, `planning` | `manufacturing.*` |
| `hr.py` | `""` | `/api/hr/employees`, `payruns`, `attendance`, `leave-balances`, `leave-requests` (+approve) | `hr.*` |
| `payroll.py` | `""` | `/api/payroll/employees`, `advances`, `runs` (+items/generate/approve) | `payroll.*` |
| `cheques.py` | `""` | `/api/cheques` (+deposit/collect/bounce), `alerts/due-soon` | `cheques.*` |
| `reconciliation.py` | `""` | `/api/reconciliations` (+match/complete), `/api/currency/revaluation` | `reconciliation.*` |
| `interop.py` | `""` | `/api/interop/batches` (+validate/preview/confirm), `export`, `tokens` | `interop.*` |
| `imports.py` | `""` | `POST /api/import/{entity}` (790 سطراً، `SUPPORTED_ENTITIES`) | `imports.*` (غير ممنوحة لأي دور افتراضياً) |
| `onboarding.py` | `/api/onboarding` | 2 مساران (بلا مسار صريح) | — |
| `system_update.py` | `/api/system-update` | `version`, `check-update`, `apply-update`, `apply-local-update`, `update-history`, `isolation-info` | admin |
| `google_sync.py` | `/api/google-sync` | `callback`, `status`, `credentials`, `auth/start`, `auth/reset`, `toggle`, `sync-now` | admin |
| `pos/sessions_router.py` | `""` | `/api/pos/sessions` (+close), `/api/pos/terminals` | `pos.open_session` / `pos.close_session` |
| `pos/receipts_router.py` | `""` | `/api/pos/receipts` (+return/void) | `pos.sell` / `pos.credit_sale` / `pos.view_sales` |
| `pos/sync_router.py` | `""` | `sync/receipts`, `sync/operations` (+retry) | `pos.*` |
| `sales_cycle/quotations_router.py` | `/sales` | `/api/sales/quotes` (+send/accept/reject/convert, statistics) | `sales.create_quotation` |
| `sales_cycle/orders_router.py` | `/sales` | `/api/sales/orders` (+confirm/ship/deliver/cancel/invoice) | `sales.create_order` |
| `sales_cycle/deliveries_router.py` | `/sales` | `/api/sales/deliveries` (+complete/fail/cancel) | `sales.create_delivery` |
| `sales_cycle/picking_router.py` | `/sales` | `/api/sales/picking-lists` (+pick/pack/cancel) | `sales.view_picking` |
| `sales_cycle/shipping_router.py` | `/sales` | `/api/sales/picking-lists/{id}/ship`, `/api/sales/shippings` (+confirm) | `sales.create_shipping` |
| `centers.py` | `""` | 13 Endpoint — **غير مُركَّب في `router.py`** | — |

> **نمط ثابت:** الراوترات ذات البادئة الفارغة تكتب المسار كاملاً داخل `@router.*`.
> **الفواتير المجمّعة (Batch):** لا توجد نقطة نهاية `batch` مستقلة. المكافئ الفعلي هو **`GET /api/invoices/sales-grid`** (`invoices.py:62`) + شاشة **`sales_grid_screen.dart`** (وضع الشبكة/التحرير الدفعي — موثّق في `docs\SALES_GRID_MODE.md`).

---

## 5. قاعدة البيانات والتهيئة والأمان

### 5.1 الاتصال

| العنصر | الحقيقة |
|---|---|
| المتغيّر الحاكم | `DATABASE_URL` (من `.env` أو البيئة) |
| النائب الخطر | `__DATABASE_URL__` → يرفضه `validate_database_url()` برسالة عربية قبل SQLAlchemy |
| المخطّطات المقبولة | `postgresql`, `postgres`, `postgresql+psycopg` |
| الترميز | `build_database_url()` يرمّز كلمة المرور بـ `quote(..., safe="")` |
| الإخفاء | `mask_url()` — **لا تُطبع كلمة المرور أبداً** |
| الوحدات | `core\bootstrap\db_url.py` (221) · `startup.py` · `pg_bootstrap.py` · `api_routers\shared\config.py` |
| إصلاح ذاتي | `launcher.py:1412 repair_database_url()` ← `database_url_usable()` ← `_psql_password_works()` ← `_find_pg_bin()` |
| Migrations | 13 ملفاً في `core\infrastructure\db\migrations\` (m2 … m503) تُستدعى في `startup.py:1544+` |
| النماذج | 31 ملفاً في `core\infrastructure\db\models\` (فاتورة، دفع، مخزون، شيك، أصل، ضريبة، سير عمل، …) |

### 5.2 التهيئة والإقلاع

- **`Bootstrap`** (`startup.py:31`): يبني المحرّك، يشغّل الـ migrations، ثم `seed_auth_structure()` **دائماً** (بنية لا بيانات)، و`seed_default_data()` عند `SEED_DATA=true` فقط.
- **`init_bootstrap(database_url, echo_sql, seed_data)`** (`startup.py:1784`).
- **`api_routers\shared\config.py`**: يحمّل `.env` (سطر 17-19)، يُسجّل السجل قبل أي شيء (31-36)، ويُسجّل معالجات الاستثناء (403/401/HTTP) برسائل عربية موحّدة.
- **CORS** من `CORS_ORIGINS` (comma-separated) — لا نجوم في الإنتاج.
- **المتغيّرات الفعّالة:** `DATABASE_URL`, `ECHO_SQL`, `SEED_DATA`, `ENV`, `DEBUG`, `CORS_ORIGINS`, `JWT_SECRET_KEY`/`SECRET_KEY`, `ACCESS_TOKEN_EXPIRE_MINUTES=30`, `REFRESH_TOKEN_EXPIRE_DAYS=30`, `ADMIN_PASSWORD`, `PORT`, `YASEEN_APP_ROOT`, `YASEEN_DATA_DIR`, `YASEEN_RUNTIME_DIR`, `YASEEN_SECRETS_DIR`.

### 5.3 الأسرار والتشفير

| الطبقة | التفاصيل |
|---|---|
| `.env` | 694 بايت · gitignored · قالب `installer\env.client.example` |
| `.jwt_secret` | 64 بايت · **تطوير فقط**: في الإنتاج (`ENV=production`) يرفض الخادم الإقلاع بلا `JWT_SECRET_KEY` (`config.py:93-98`) |
| `core\security\secret_store.py` | خزنة **v2** (`_VAULT_MARKER`, `_VAULT_VERSION`) · `encryption_scheme()` = `dpapi` \| `acl_only` · `dpapi_available()` · `_dpapi()` بـ `CRYPTPROTECT_UI_FORBIDDEN=0x1` · `%LOCALAPPDATA%\YAseenERP` (تجاوز `YASEEN_SECRETS_DIR`) |
| مفاتيح المزوّدات | تُخزَّن في الخزنة باسم `secret_name_for(provider_id)` — لا تُرجعها أي نقطة نهاية |
| توليد الأسرار (المشغّل) | `JWT`/`SECRET` ← `secrets.token_urlsafe(48)` · كلمة مرور admin ← `token_urlsafe(12)` · كلمة مرور PostgreSQL ← `token_urlsafe(18)` |

### 5.4 عزل البيانات (`core\paths.py`)

```
APP_ROOT/data  ←  YASEEN_DATA_DIR  (تجاوز)
  ├── backups/   attachments/   logs/   updates/{staging, rollback}
  ├── installed_version.json   local_settings.json   pending_restart.json
```

- `PROTECTED_DIR_NAMES` / `PROTECTED_FILE_NAMES` / `PROTECTED_SUFFIXES` + `is_protected_path()` يمنعان محرّك التحديث من لمس بيانات العميل.
- `ensure_runtime_dirs()` Idempotent، ويُنادى عند الاستيراد (310-313).
- **🔒 التحقّق:** `git status --porcelain -- data/` ⇒ **فارغ**.

### 5.5 التوقيع والمثبّت

| العنصر | الحالة |
|---|---|
| مثبّت | `dist\YAseen_ERP_Setup_3.0.0_x64.exe` · 77,779,311 بايت · SHA-256 `1E96A9C40019E1562647EF532B912307C2E5D2E17A30387CDF0767FE04D55C17` |
| التوقيع الرقمي | **NotSigned** — `SignTool` معلَّق في `installer\YAseenERP.iss:89` ⇒ **غير منفَّذ (مخاطرة)** |
| صلاحيات المثبّت | `PrivilegesRequired=admin` · `UsePreviousAppDir=yes` · `DisableDirPage=no` |
| ما يثبّته | Python runtime + PostgreSQL 15 + VC_redist + المشغّل |
| التشغيل الأول | `launcher.py` يجهّز PostgreSQL (يتطلب ~350 م.ب)، يولّد الأسرار، يكتب `.env`، ثم يُقلع الخادم |
| شهادة | `README_التشغيل.txt` (22.6 KB) **نصّ قديم** يذكر 1.1.0 و`.env`/`.jwt_secret` يدوياً |

---

## 6. خريطة الواجهة (Flutter)

### 6.1 الأساس

| العنصر | الحقيقة |
|---|---|
| نقطة الدخول | `frontend\lib\main.dart` — `MultiProvider` (auth + theme) ثم `runApp` |
| اللغة | `locale: const Locale('ar')` + `GlobalMaterial/Widgets/CupertinoLocalizations` ⇒ **RTL كامل** |
| الثيم | `theme\app_theme.dart` + `theme_provider.dart` (`ThemeMode`، `fontFamily`، `highContrast`، تبنّي ثيم الخادم) |
| التوجيه | `routes\app_router.dart` — **~110 مساراً** بلا تكرار: `/splash`, `/login`, `/login/password`, `/first-run[/processing|/wizard]`, `/setup`, `/setup/tour`, `/`, `/ai-assistant`, `/journal-entries*`, `/chart-of-accounts`, `/customers*`, `/suppliers*`, `/products*`, `/categories`, `/invoices` (+`/create`, **`/grid`**, `/:id`), `/funds*`, `/purchase-orders*`, `/sales/{quotes,orders,deliveries,picking,shipping}*`, `/pos`, `/pos/receipts`, `/returns/{sales,purchases}`, `/payments*`, `/users*`, `/roles`, `/reports/*`, `/workflows`, `/approvals`, `/notifications`, `/audit`, `/currencies`, `/sites`, `/centers`, `/projects*`, `/manufacturing/*`, `/hr/*`, `/interop/*`, `/inventory*`, `/assets`, `/cheques`, `/payroll*`, `/settings`, `/import-center`, `/:path` |
| إدارة الحالة | **8 مزوّدات**: `auth`, `theme`, `accounting`, `dashboard`, `fiscal_period`, `funds`, `invoicing`, `purchasing` |
| `ApiClient` | Singleton `Dio` · `baseUrl` = `API_BASE_URL` أو `http://127.0.0.1:8000/api` (أندرويد: `10.0.2.2`) · timeouts 30s · Interceptor للتوثيق + Refresh mutex · **`_permissionCache` + `_isSuperAdminCache`** (تخفي الأزرار قبل إرسال الطلب، تُصفَّر عند الخروج) |
| الصلاحيات في UI | `hasPermission` مُستخدمة **85** موضعاً؛ `ModuleVisibility` (Singleton ChangeNotifier) يحوّل مفاتيح وحدات ← بادئات مسارات (`purchasing, inventory, pos, manufacturing, sales, reports, projects`) ويخفي الشاشات المعطّلة |

### 6.2 الشاشات (37 مجلداً)

| المجموعة | الشاشات البارزة |
|---|---|
| الإعداد الأولى | `auth\{splash, login, user_picker, first_run, setup_wizard, setup_processing, profile}` · `setup\{onboarding, setup_tour}` |
| الإعدادات | `settings\settings_screen.dart` (6,551 سطراً — تبويبات: عام/ضريبة/فواتير/**AI**/نسخ احتياطي/…) · `import_center_screen.dart` |
| المساعد الذكي | `ai\ai_chat_screen.dart` — «محادثة جديدة» (548) + «السجل المحفوظ» (554) |
| المحاسبة | `accounting\*` (10 شاشات: دليل حسابات، قيود، دفتر أستاذ، أرصدة افتتاحية، قيود متكرّرة) · `fiscal_periods` |
| المبيعات | `invoicing\` (بها **`sales_grid_screen.dart`**) · `sales\{quotations, orders, deliveries, picking, shipping}_*` · `returns\sales_return_screen` |
| المخزون/الشراء | `inventory\*` · `products\*` · `categories\*` · `purchasing\*` · `suppliers\*` |
| المال | `funds\*` (4) · `payments\*` · `cheques\*` · `currencies` |
| أخرى | `manufacturing\*` · `hr\*` (3) · `payroll\*` · `assets\*` · `projects\*` · `reports\*` · `workflows\*` · `roles\*` · `users\*` · `sites\*` · `centers\*` · `branches\*` · `audit\*` · `notifications\*` · `interop\*` · `pos\*` · `dashboard` · `errors\not_found` |

### 6.3 `batch_invoice_window.py` — **غير موجود**

| الفحص | النتيجة |
|---|---|
| `Get-ChildItem -Recurse -Filter batch_invoice_window.py` | **لا نتائج** |
| `Get-ChildItem -Recurse -Filter *batch_invoice*` | **لا نتائج** |
| `launcher.py` (بحث «batch») | **0 نتائج** |
| Qt | **مُزال** من `requirements.txt` (تعليق 4-5) ⇒ لا نوافذ PyQt في المشروع أصلاً |

**المكافئ الفعلي للتحرير الدفعي للفواتير** = `frontend\lib\presentation\screens\invoicing\sales_grid_screen.dart` + `GET /api/invoices/sales-grid` (وضع الشبكة: تحرير سطري، فصل إعادة التسمية عن تغيير السعر، حفظ دفعة، حماية الفترات المقفلة، سجل تدقيق — موثّق في `docs\SALES_GRID_MODE.md`).

---

## 7. منظومة الـ AI

### 7.1 المزوّدات المدعومة فعلياً (6)

| provider_id | الاسم | kind | adapter_family | base_url | النموذج الافتراضي | يحتاج مفتاح |
|---|---|---|---|---|---|---|
| `opencode` | OpenCode (محلي) | `local_binary` | `local_harness` | `127.0.0.1:4096` | — | **لا** (افتراضي دائماً) |
| `deepseek_harness` | DeepSeek | `remote_api` | `openai_compatible` | `api.deepseek.com` | `deepseek-chat` | نعم |
| `claude` | Claude | `remote_api` | `anthropic_messages` | `api.anthropic.com` | `claude-sonnet-4-5` | نعم |
| `gpt` | GPT | `remote_api` | `openai_compatible` | `api.openai.com/v1` | `gpt-4o-mini` | نعم |
| `gemini` | Gemini | `remote_api` | `gemini` | `generativelanguage.googleapis.com` | `gemini-2.0-flash` | نعم |
| `custom_openai_compatible` | متوافق (عنوان يدوي) | `remote_api` | `openai_compatible` | — | — | نعم |

**ملاحظات قيود مثبَتة:**
- `claude` → ترويسة `x-api-key` + `anthropic-version: 2023-06-01` (**لا Bearer**).
- `gemini` → **المفتاح في الترويسة لا في المسار** (تعليق `remote_provider.py:662`)، والحمولة `generationConfig.maxOutputTokens`.
- `custom_openai_compatible` يتطلب عنواناً يدوياً؛ الفارغ = غير قابل للاستخدام.
- **لا بثّ (streaming)** — نداء واحد `_post_json` بـ `urllib` فقط.
- `supports_vision=False` للمزوّد المتوافق بـ OpenAI.
- تصنيف الأخطاء: `unauthorized` (401/403) · `not_found` (404) · `rate_limited` (429) · `http_error`.

### 7.2 النقاط والحُرّاس

| Endpoint | الحارس | الوظيفة |
|---|---|---|
| `GET /api/ai/status` | `get_current_user` | حالة الربط (`visible`, `enabled`) |
| `POST /api/ai/connect` · `/disconnect` | `require_ai_visible` | ربط/فصل مزوّد بمفتاح |
| `GET /api/ai/models` | `require_ai_visible` | `free_only`, `include_paid`؛ يعيد `policy_blocks_paid`, `selectable`, `free_count`, `paid_count`, `local_count` |
| `GET /api/ai/providers` | `require_ai_visible` | قائمة المزوّدات + النشط + `fallback_provider_id` |
| `POST /api/ai/chat` · `/explain-record` | `require_ai_visible` | المحادثة وشرح سجل |
| `GET`/`PUT /api/ai/settings` | `require_ai_visible` | السياسة: مجاني حصراً / مدفوع / مسودات فقط / مشاركة السياق |
| `PUT /api/ai/config` · `POST /api/ai/test` | `_require_wizard_admin()` | إعداد المزوّد واختباره |
| `GET /api/ai/presets` · `POST /api/ai/presets/{key}/draft` | `require_ai_visible` | 4 قوالب نشاط → مسودّة |
| `GET /api/ai/whatsapp/templates` · `/statement` | `require_ai_visible` | 3 قوالب واتساب (بيانات صرفة، تعمل بلا اتصال) |

- **سياسة النماذج:** `ai_paid_models_enabled` (افتراضي `false`) — يحجب المدفوع عن الواجهة قبل الطلب.
- **الترتيب الاحتياطي:** `FALLBACK_ORDER = ("opencode", "deepseek_harness", "custom_openai_compatible")` + `ai_fallback_provider_id`.
- **السجل المشترك:** `registry = build_default_registry()` على مستوى التطبيق.
- **إضافة مزوّد جديد:** صنف يرث `AIProvider` + `reg.register(...)` — **بلا تعديل** في `ai_chat_screen.dart` ولا `ai_assistant.py`.
- **لا يُرجع أي مفتاح** في أي استجابة (`_model_payload` / `_status_payload`).

---

## 8. الاختبارات والحالة الراهنة

| الفحص | الأمر | النتيجة |
|---|---|---|
| اختبارات الخادم | `python -X utf8 -B -m unittest discover -s tests` | **125 اختباراً — OK** (9.06s) |
| اختبارات الواجهة | `flutter test --no-pub` | **+238 / −3** — الثلاثة الفاشلة تطلب خادماً حيّاً على `127.0.0.1:8000` (`live_connect_test.dart`, `live_connect_failure_test.dart`) |
| عقود الواجهة | `flutter test` (ai_tab, assistant_scope, settings_ai_layout) | **37/37** |
| التحليل الساكن | `flutter analyze --no-pub lib test` | **0 error / 0 warning / 154 info** |
| عزل البيانات | `git status --porcelain -- data/` | **فارغ** |

**توزيع الاختبارات:** `tests\` 4 ملفات عقود (ai_providers، database_url_validation، seed_auth_structure، setup_wizard_contract) · `core\tests\` 44 ملفاً (unit/domain، unit/handlers، integration 26، security 2، + 8 عقود) · `frontend\test\` 22 ملفاً.

### 8.1 منفَّذ / جزئي / غير منفَّذ

| الحالة | البنود |
|---|---|
| ✅ **منفَّذ** | 397 Endpoint · RBAC بـ169 صلاحية و4 أدوار · دورة بيع كاملة (عرض←أمر←تسليم←تجهيز←شحن) · POS (جلسات/إيصالات/مزامنة) · محاسبة مزدوجة + فترات مالية · مخزون بتقييم وتشغيلات · مشتريات + GRN + مطابقة ثلاثية · تصنيع BOM/أوامر عمل/انحراف · HR/رواتب · أصول ثابتة · شيكات · مشاريع · **31 قالباً** (20 مشروع + 6 فواتير + 5 تقارير) · 6 مزوّدات AI · Setup Wizard · تحديث آمن معزول · نسخ احتياطي/استرجاع |
| 🟡 **جزئي** | الاستحقاق المدفوع (بيانات جاهزة، **بلا ترخيص/شراء**) · CRM (بلا راوتر) · `centers.py` (غير مُركَّب) · قوالب الخادم (4 فقط، بلا واجهة اختيار) · Google Drive Sync (كود موجود، يحتاج OAuth) · تطبيق الخادم للتحديثات (`apply-local-update` بلا اختبار مثبَّت) · توقيع رقمي |
| ❌ **غير منفَّذ** | `batch_invoice_window.py` (**لا وجود له**) · التوقيع الرقمي للمثبّت `SignTool` · بثّ ردود AI · اختبار تثبيت نظيف آلي · CI/CD · اختبارات E2E مع خادم حيّ في المسار الافتراضي · 3 اختبارات حيّة معطّلة بلا خادم · `README_التشغيل.txt` مُحدَّث · نظام ترخيص/أكواد تفعيل |

### 8.2 الديون التقنية والمخاطر (صادقة)

| # | الدين/المخاطرة | الأثر |
|---|---|---|
| 1 | **26 ملف `_*.py` مؤقّت** في الجذر (`_audit_package`, `_probe*`, `_recover_sources`, `_restore`, `_sync_*` …) | ضجيج + خطر تنفيذ سكربتات مدمّرة بالخطأ |
| 2 | **`test_*.py` مبعثرة في الجذر** (12 ملفاً) بجانب `tests\` | ازدواجية مصدر الحقيقة |
| 3 | `.env` / `.jwt_secret` / `credentials.json` في الجذر | مقبول تطويراً، **خطر** إن نُسخ المجلد كما هو |
| 4 | `server_error.log` **725 KB** + `launcher.log` في الجذر بلا تدوير | نمو غير محدود |
| 5 | `dist\YAseen_ERP_Release\README_التشغيل.txt` يذكر 1.1.0 | إرشاد خاطئ للعميل |
| 6 | `centers.py` غير مُسجَّل في `router.py` | 13 Endpoint ميتة |
| 7 | `sales_cycle\__init__.py` بادئة `/sales` **بلا `/api`** | ازدواج اصطلاحي مع بقية الراوترات |
| 8 | `whatsapp_statement_dialog.dart` و`activity_preset_dialog.dart` بلا استيراد | كود يتيم (الميزة تعمل عبر نقاط النهاية فقط) |
| 9 | `docker-compose.yml` + `Dockerfile.backend` + `.tmp_anchor.txt` + `.tmp_pos_index.txt` داخل `frontend\` | تسرّب بنية نشر في مشروع الواجهة |
| 10 | `pubspec version: 1.0.0+1` مقابل `3.0.0` في الخادم والمثبّت | عدم تطابق إصدارات |
| 11 | `erpya`/`postgres`/`postgres` كقيم افتراضية في `core\settings.py` | افتراضي ضعيف (يُتجاوَز بـ `DATABASE_URL`) |
| 12 | 3 اختبارات Flutter تفشل بلا خادم | لا يمكن تشغيلها في CI بلا خدمة |
| 13 | `SignTool` معلَّق | تحذير SmartScreen للمستخدم النهائي |
| 14 | 154 `info` في `flutter analyze` | دين أسلوبي غير محسوم |
| 15 | `data\` و`backups\` و`runtime\` بلا سياسة تدوير/تقادم موثّقة | نمو القرص |

---

## 9. دليل التشغيل السريع

```powershell
# 1) الخادم (تطوير)
cd E:\yaseeno
python -X utf8 -B run.py           # http://127.0.0.1:8000/docs في وضع development
# أو: python api.py                 # يقرأ PORT (افتراضي 8000)

# 2) الواجهة
cd E:\yaseeno\frontend
flutter pub get
flutter run -d windows             # أو: chrome / android

# 3) الاختبارات
python -X utf8 -B -m unittest discover -s tests
cd frontend; flutter test --no-pub
flutter analyze --no-pub lib test

# 4) بناء المثبّت
python tools\build_runtime.py
python tools\build_installer.py
& "C:\Users\World Tech\AppData\Local\Programs\Inno Setup 7\ISCC.exe" installer\YAseenERP.iss
```

- **أول تشغيل للعميل:** `Start_YAseen_ERP.bat` أو `YAseen ERP.exe` ← `launcher.py` يجهّز PostgreSQL، يولّد الأسرار، يكتب `.env`، ثم يفتح معالج التهيئة (`/setup`).
- **قاعدة ذهبية:** لا تفتح `data\` ولا تعدّل `.env` يدوياً بعد التثبيت — إلا عبر المشغّل أو `Settings → Backup`.

---

## 10. قواعد التعامل مع هذا المشروع (تُنسخ كـ System Prompt)

1. **الطبقية مقدّسة:** منطق العمل في `core\domain` ← `core\application`، والوصول للبيانات في `core\infrastructure`، والتعرّض في `api_routers`. لا تكتب استعلام SQL أو شرطاً تجارياً داخل راوتر.
2. **الصلاحية على الخادم لا في الواجهة:** كل Endpoint حسّاس يجب أن يحمل `Depends(get_current_user)` + `require_permission("<code>")`. إخفاء الزرّ في Flutter **ترفيهي لا أمني**.
3. **`data\` خطّ أحمر:** لا كتابة ولا حذف ولا نقل. مسار البيانات يُشتقّ من `core\paths.py` فقط (`data_root()`)، ولا تُبنَ مسارات بـ `"data/..."` يدوياً.
4. **لا تُخرج سرّاً:** ممنوع طباعة `.env` أو `DATABASE_URL` أو `.jwt_secret` أو مفاتيح المزوّدات — استخدم `mask_url()` حصراً. الأسرار في خزنة DPAPI عبر `secret_store`.
5. **`DATABASE_URL` يُتحقَّق منه أوّلاً:** أي تعديل في الإقلاع يمرّ عبر `validate_database_url()`؛ لا تعديل على `psycopg` مباشرة قبل التحقق.
6. **القوالب بيانات لا سلوك:** لا تُضافة منطق PDF/UI داخل `template_registry.dart`؛ كل قالب يحمل `id + version`، وتغيّر المخرجات يوجب رفع `version`.
7. **المزوّد المحلي يبقى الافتراضي:** أي مزوّد AI جديد = صنف يرث `AIProvider` + تسجيل في `SIP` فقط. لا تمسّ `ai_chat_screen.dart` ولا `ai_assistant.py`، ولا تُبنِ مسار مساعد يفرض إنترنت.
8. **إذا حذفت ميزة، احذفها كاملة:** لا تُزل الاستيراد وتترك الملف (كـ `whatsapp_statement_dialog.dart`) — إمّا تُوصَل أو تُحذف، ولا تُبقِ Endpoint بلا مستهلك.
9. **التوثيق يجب أن يطابق الإصدار:** أي تغيير في الإصدار أو متغيّرات البيئة يوجب تحديث `README_التشغيل.txt` و`.env.example` في نفس الـ commit.
10. **الإفصاح قبل الادّعاء:** إن كان العنصر غير موجود (مثل `batch_invoice_window.py`) أو الفحص غير متاح (مثل الفحص البصري)، قل ذلك صراحةً ولا تؤلّف مساراً.
