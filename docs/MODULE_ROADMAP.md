# YAseen ERP — Module Roadmap

Status as of 2026-09-29. Every claim below is a measurement, not an impression.

## Architectural decision: SINGLE-TENANT

Decided 2026-09-29. The product is sold as one install per customer.

Evidence that started it — five tables carried a `company_id` column pointing
at a `companies` table that never existed:

| Table | Rows | Nullable | Default | FK |
|---|---|---|---|---|
| `pos_terminals` | 0 | NO | `'default'` | 0 |
| `pos_sessions` | 0 | NO | `'default'` | 0 |
| `pos_receipts` | 0 | NO | `'default'` | 0 |
| `pos_returns` | 0 | NO | `'default'` | 0 |
| `sync_operations` | 0 | NO | `'default'` | 0 |

There is no `WHERE company_id = ...` anywhere in the codebase. The column was
written and never read. 87 of 92 tables never had it at all.

**Action taken:** the `Column` declarations were removed from
`core/infrastructure/sales_cycle/models.py` and a recorded, idempotent
`ALTER TABLE ... DROP COLUMN IF EXISTS` was added to
`ensure_schema_upgrades()`. No data was lost — all five tables were empty.

**If multi-tenancy is ever wanted, it must be built forward across all 92
tables. Restoring these five columns would not be a migration.**

## Where the product actually stands

Measured by rows in the database, not by the presence of code:

| Module | State | Evidence |
|---|---|---|
| inventory | **has volume** | `products=388`, `stock_movements=1` |
| customers | **has volume** | `customers=228`, `customer_branches=118` |
| settings | complete | 4 users, 5 roles, 134 permissions, 11 currencies |
| accounting | **skeleton** | `accounts=18`, but `journal_entries=0` |
| payments | shell | `payments=5`, `lines=0`, `funds=0` |
| projects / tax / workflow | thin | 4 / 3 / 1 |
| purchasing | **empty** | 0 orders, 0 suppliers |
| sales | **empty** | 0 orders |
| invoicing | **empty** | 0 invoices |
| pos | **empty** | 0 rows, scaffolding removed |
| assets | **absent** | no tables |
| HR | **absent** | no tables |

**The whole transaction chain is empty.** No invoice, no purchase order, no
sales order, no payment line, no approval. `journal_entries = 0` means no
journal entry has ever been posted in the life of the system.

## The strict order

Each phase must produce **rows in the database**. A 200 OK is not evidence —
it only proves the endpoint ran. No phase begins before the previous one has
produced data.

### Phase 0 — Make accounting work
- 0.1 Prove the path: post one balanced journal entry through the real API.
  Evidence: `SELECT count(*) FROM journal_entries` increases.
- 0.2 If it works, establish why it was never used. If it fails, fix the
  first named exception. No expansion.
- 0.3 Close the loop inside accounting alone: `ledger_entries >= 1` and a
  moving `account_balances`.
- 0.4 Then wire `invoice post -> auto journal entry`
  (`core/application/accounting/orchestrator.py:484`).
- 0.6 **Fiscal years first.** `fiscal_years = 1` is a hazard; a correct
  accounting year outranks any single entry. Verify whether the 18 seeded
  accounts match the Iraqi chart of accounts.
- 0.7 Re-enable the permission check commented out at
  `core/application/accounting/handlers.py:120` — only after
  `CREATE_DRAFT` is resolved.

**Done when:** one posted journal entry exists in the database, a correct
fiscal year exists, and balances move.

### Phase 1 — Full sales cycle
Invoice -> journal entry -> payment -> report. The first end-to-end flow.

### Phase 2 — Purchasing
### Phase 3 — Sales
### Phase 4 — Fixed assets
Requires working accounting for depreciation.
### Phase 5 — HR
Requires working accounting for payroll.
### Phase 6 — POS
Requires all of the above.

## Empty modules

`assets`, `HR`, `purchasing`, `sales` are empty or absent. They are **hidden
from the navigation, not deleted** — a visible-but-dead module tells the
customer a capability exists when it does not.

## Lessons learned during phase 0

These cost real time in phase 0 and are recorded so they are not rediscovered
the expensive way.

### 1. Documentation does not guarantee application

During the single-tenant cleanup I wrote, in a comment, that `created_at`,
`updated_at` and `version` are `NOT NULL` with no column default and therefore
must be supplied explicitly. Two operations later I hit exactly that error
again, on the `accounts` table, omitting all three. The note existed. I had
simply not carried it across.

**Rule: when a column requirement is learned, check the target table before
writing the INSERT. Do not carry it from memory or from a comment.**

### 2. Measure before and after; "it succeeded" is not a result

Three of my four inserts failed. Two of them were *reported as applied* by the
surrounding code, because the surrounding code reported what it intended
rather than what happened. The fourth run revealed `accounts BEFORE = 44` —
meaning an earlier run that had raised a constraint error had already written
the rows, and the run after it reported "added: 0", which is true and useless.

**Rule: a migration is done when the post-state is measured, not when the call
returns.** `SELECT count(*)` before and after, every time.

### 3. Use the editor tool, never index-based PowerShell splicing

Line-index splicing against a source file broke `unit_of_work.py` twice,
producing a syntactically invalid file that I then had to repair by reading
the damage. It also silently mangled a SQL string literal (`''` became `'`,
leaving an unterminated string).

**Rule: make edits with the editor tool. Reserve PowerShell for reading,
counting and invoking. If a shell script has to rewrite source, verify with
py_compile immediately and be ready to restore.**

### 4. One field can be dropped by several layers at once

The audit fields on a journal entry (`created_by`, `transaction_type`,
`reference`) were being lost in three different places: the domain aggregate
had no such fields, the handler did not pass them, and two of the three
`JournalEntryModel` constructors did not map them. Fixing any single layer
changed nothing, and each partial fix looked correct in isolation.

**Rule: when a value does not persist, map the whole path — source, command,
aggregate, mapper, repository — before concluding that any one layer is
responsible.**

### 5. A count is not a state

Twice I raised an alarm from a row count alone: `journal_entries = 0` ("the
accounting is broken") and `fiscal_years = 1` ("this is a hazard"). The first
turned out to be "never used" rather than "broken", and the second turned out
to be perfectly correct — one open year with all twelve monthly periods
present. Both needed one query to settle, and both would have cost real work
if acted on.

**Rule: `count(*) = 0` means "no rows", not "broken". Always follow a count
with the query that describes the state.**



- **Permission expansion is on hold** until Phase 0 completes. The security
  work hardened 166 mutating routes for transaction flows that have never
  been executed.
- Five legacy `Permission` enum values are unsatisfiable (`MODIFY_DRAFT`,
  `CREATE_DRAFT`, `DELETE_DRAFT`, `BULK_POST`, `VIEW_PERIOD_STATUS`). A user
  holding all 134 permissions is still denied by them. `BULK_POST` and
  `VIEW_PERIOD_STATUS` are inert (no handler uses them). See the branch
  history for the per-code analysis.
- `Permission.VIEW_JOURNAL_ENTRY` was corrected to `view_entry`, which
  resolved 65 call sites at once.
- `google_sync` stores `credentials_json`, `refresh_token` and `client_secret`
  as **plaintext** in `settings`. Decided: move to a `secure_credentials` table
  with column-level encryption.

## 0.2 -- تشخيص عدم استخدام قيد المحاسبة (مُغلق 2026-09-23)

**النتيجة: الحالتان (أ) و(ج) صحيحتان معاً.**

الواجهة والأزرار والمسارات موجودة، وطلب حقيقي بحمولة الواجهة عبر
`/api/journal-entries` أعاد **HTTP 201** -- أي أن التطبيق كان متاحاً ولم يُستخدم.
لكن نفس الاختبار كشف **فقداً صامتاً** في الحقل.

### الفشل الصامت أخطر من الانهيار

| | ما ارسله العميل | ما يقبله الخادم | النتيجة |
|---|---|---|---|
| نوع المعاملة | `transactionType` | `transaction_type` | **مهمَل بصمت** |
| المؤلف | `createdBy` | **غير معلَن إطلاقاً** | مهمَل بصمت |
| `reference_id` / `notes` | لا يُرسَل | يقبلهما | يُفقدان دائماً |

السجل في القاعدة: `transaction_type = None` بينما الواجهة أظهرت نجاحاً.
`transaction_type` هو ما يميّز القيد اليدوي عن التسوية والإقفال، ففقده يُنتج
قيوداً غير قابلة للتفسير -- ويظهر ذلك بعد أسابيع لا بعد دقائق.

**الدرس: الانهيار يُعلن نفسه عند أول اختبار، والفقد الصمت يمرّ.** لذلك لا يكفي
أن ترى `200/201` دليلاً على صحّة المسار؛ لا بد من قراءة الصفّ الذي كُتب فعلاً.

### العقود المنفصلة خطر بنيوي

ملفّان يفعلان الشيء نفسه كُتبا بلا أحدٍ يقارنهما:

- `accounting_repository.dart` -- كسر أسماء الحقول (camelCase).
- `accounting_provider.dart` -- أسماء الحقول صحيحة، لكنه كان يقرأ المعرّف من
  `response['id']` بينما هو تحت `response['data']['id']`، فينجح الإنشاء ويشلّ
  الترحيل دائماً برسالة "تعذر الحصول على معرف القيد".

كلاهما كان يفشل بصمت، وبطريق مختلف. **الدليل على فساد القاعدة كلّها، لا على
موضع واحد فيها.**

### تدقيق العقود الشامل -- مطلوب، لم يُنفَّذ

فُحص `invoices` و`payments` و`customers` و`products` بـمسح نصّي فقط. **النتيجة
غير موثوقة:** المسح ينظر إلى أسفل نداء `post`، والحمولة في الملفّين أعلاه مبنية
*قبل* النداء -- فلم يرَ الخللَ الذي ثبت تشخيصاً مباشراً. **«لم يُعثر على خلل» من
مسحٍ معطوب ليست نتيجة؛ تُسجَّل كنتيجة نتيجة سلبية غير محسومة.**

التدقيق الصحيح: مقارنة كل حقل يرسله Dart بحقول نموذج Pydantic الخاص به،
لكل نقطة نهاية. **هذا عمل قائم بذاته، ومؤجَّل صراحةً.**

### الإصلاح المنفَّذ

- `accounting_repository.dart`: `transaction_type` snake_case، إضافة
  `reference_id` و`notes`، وحذف `createdBy`.
**وتصحيح:** الترقيمُ في الـroadmap ترتيبٌ زمنيٌّ لا ترتيبُ أثر.
وخللُ `notes` كان أهمّ من إسقاط الحقول، وازدواج المعالجات أخطر من تعطيل 403،
وكلاهما يحمل رقماً واحداً لا يميّز بينه.

**`created_by` لا يُرسل من العميل عمداً:** الخادم يشتقّه من التوكن
(`created_by=current_user["username"]`). إرسال المؤلف من العميل يجعل نسبة
التأليف **قابلة للتزوير**، ويبقى مهمَلاً بـPydantic أصلاً.

**لم تتغيّر قاعدة البيانات.**

### 0.8 -- اختبار العقد (هدف، بعد 0.7 وقبل المرحلة 1)

جدول نهايات بين Flutter وFastAPI يفحص كل حقل مرسَل مقابل نموذجه. يكتشف
`transactionType` و`createdBy` و`response['id']` آلياً. **الفحص النصّي لا يكفي:**
يجب أن يُبنى على الجدول لا على أنماط البحث.

### دروس مُثبَّتة من 0.2

1. **لا تثق بالعقد قبل تتبّع الرحلة كاملة.** طلب → command → aggregate → mapper
   → repository → جدول. حقلٌ يقبله الـAPI ويظهر في الاستجابة قد لا يُخزَّن
   أبداً: `notes` كان يصل إلى `commands.py:36` ثم يموت، و`getattr(entry,'notes')`
   في `handlers.py:681` يعيد `None` لا لغياب القيمة بل **لأن الكيان لا يملك
   الخاصية أصلاً**. وقد **أضفتُه أنا** إلى عقد العميل قبل التحقّق.

2. **المسح النصّي لا يكفي.** مسحٌ بأنماط البحث يُنتج «صفر» يُقرأ كدليل سلامة،
   وقد يكون **الفحص هو المعطوب**. هنا نظر المسح إلى أسفل نداء `post` بينما
   الحمولة مبنية *قبله* -- فلم يرَ الخللَ الذي ثبتَ بتشخيص مباشر. لو صُدِّق
   لَسُجِّلت أربع وحدات آمنة زوراً.

3. **الفحص الذي يقول «صفر» قد يكون معطوباً.** قبل قبول نتيجة سلبية، اسأل:
   *هل يستطيع هذا الفحص أن يرى الخلل الذي أعرفه firsthand؟* إن لم يستطع،
   فالنتيجة لا قيمة لها.

4. **الاعتراف بالخطأ جزء من السجل.** ثلاثة أخطاء ارتُكبت في جلسة واحدة
   (استدعاء Dart داخل بايثون، وافتراض عمودين غير موجودين، ومرّر نتيجة
   معطوبة). الأولى والثانية ضُحّحتا سريعاً؛ **الثالثة وحدها كانت ستُثبت
  فروعَ كاملة على أساس زور.**

5. **HTTP 201 ليس دليلاً.** القيود تُنشأ 201 وتُحفَظ ناقصة. المعيار هو قراءة
   الصفّ بعد الكتابة.

6. **`created_by` لا يُرسل من العميل عمداً** -- الخادم يشتقّه من التوكن.
   نسبة التأليف من العميل قابلة للتزوير، وهي مهمَلة بـPydantic أصلاً.

   `py_compile` مرّ على أربعة ملفات بعد تعديل، أحدها أضفتُ فيه
   `reference=` إلى `CreateJournalEntryCommand` وهو ليس حقلاً منها، ومرّ
   وهو ليس حقلاً منها، ومرّ Compile بلا خطأ، لأن الخلل **من نوع TypeError وقت
   التشغيل** لا خطأ نحوي. لم يلتقطه إلا تشغيل حقيقي. الدرس: نجاح الفحص النحوي
   لا يعني صحّة الدلالة، ويجب تشغيل الكود بعد أي تعديل في التوقيعات.

8. **الحذف يجب أن يكون متّسقاً عبر الرحلة كلها.** بقاء `notes` في المُسلسل بعد
   إزالته من العقد يجعل الاستجابة تعرض حقلاً دائماً `None`، وهو تضليل للعميل:
   يبدو كأن للبيانات وصفاً، وهي ليست له.

### الدرس التاسع: اتجاه القراءة ليس اتجاه الكتابة

قيمةٌ تُحفَظ لا تعني أنها ستُقرأ. `transaction_type` و`reference` قُيّدا
بصورة صحيحة، ولم يظهرا في الاستجابة أبداً -- والخلل كان **DTO واحداً**
(`JournalEntryResponseDTO`) ينقصه الحقلان ويحتوي حقلاً ميّتاً (`notes`).

**الخللان ظاهرياً مختلفان، والجذر واحد.** لذا: عند الخلل، ابحث عن الجذر قبل
أن تعالج العَرَض.

**الاختبار الصريح كشف ما لم يكشفه أي رقم.** الفحص على *القيمة* مرّ نظيفاً
(`notes` كانت `None`)، والفحص على *وجود الحقل* هو الذي كشفه. أي أن اختباراً
يقارن القيم قد يمرّ على عقد مكسور بالكامل.

**وهذا ما كنتُ أحتاجه منذ 0.1:** معيار الإتمام هو الصفّ **والاستجابة معاً**،
لا أحدهما. حفظٌ صحيح لا يكفي إن لم يكن قابلاً للقراءة.

---

## الحالة قبل 0.5 -- 2026-09-23

### المُنجز ومُثبَت

**0.1 قيد محاسبي يُحفَظ فعلاً** -- الحمولة الحقيقية للواجهة عبر
`/api/journal-entries` ترد `201`، والصفّ في القاعدة يحمل:
`transaction_type='manual'` · `reference='PHASE02-VERIFY'` · `created_by='ui-probe'`
(مشتقّ من التوكن) · `is_posted=True` · `ledger_entries=2`.

**0.3 الترحيل** -- مكمَل، والشاهد في القاعدة لا في رمز الحالة.

**اتجاه القراءة والكتابة متّفقان** -- الاستجابة تعيد
`transaction_type='manual'` و`reference='PHASE02-VERIFY'`، ولا تحمل `notes`.

**بلا أي تغيير في قاعدة البيانات** في كل هذه المراحل.

### الملفات التسعة المعدَّلة

| الملف | التعديل |
|---|---|
| `api_routers/shared/models.py` | حذف `notes` من `CreateJournalEntryRequest` |
| `api_routers/accounting.py` | حذف `notes` (مرّان) · أُعيد ترحيل `reference_id` |
| `core/application/accounting/commands.py` | حذف حقل `notes` وتوثيقه |
| `core/application/accounting/dtos.py` | **`notes` ← `transaction_type` + `reference`** |
| `core/application/accounting/handlers.py` | حذف القارئ الوهمي · تمرير الحقلين |
| `frontend/.../accounting_repository.dart` | snake_case · `reference_id` · حذف `createdBy` |
| `frontend/.../accounting_provider.dart` | `reference_id` · تصحيح `data.id` |
| `core/domain/accounting/entities.py` | إصلاح إسقاط حقول التدقيق (**من 0.1**) |
| `core/infrastructure/sales_cycle/models.py` | إصلاح محوّلات `JournalEntryModel` (**من 0.1**) |
| `core/domain/accounting/chart_of_accounts.py` | untracked (**من 0.6**) |

`created_by` **لا يُرسل من العميل عمداً** -- الخادم يشتقّه من التوكن، وإرساله يجعل
نسبة التأليف قابلة للتزوير ويبقى مهمَلاً بـPydantic أصلاً.

### الدرس الأثمن في هذه السلسلة

**خللان ظاهريّان ← جذرٌ واحد.** `notes` الذي كان يظهر في الاستجابة، و
`transaction_type` الذي لم يكن يعود، **كانا سطرين في DTO واحد**
(`JournalEntryResponseDTO`). ولا صلة ظاهرة بينهما في السلوك: أحدهما حقل زائد
والآخر حقل ناقص.

**«صلِّح كل طبقة على حدة» قاعدة خاطئة. الطبقات ليست استقلالاً -- هي سلسلة
أعراض. ابحث عن الجذر، فالطبقة الأخيرة تخفي رابطَ ما قبلها.**

وتطبيقٌ ثالث على القاعدة: بعد كل إصلاح ظهر متطلّبٌ تحته. لم أقلح لحظةَ ظهوره،
لكن الدرس مبنيّ على إصلاح كُشف بالصدفة لا بالتخطيط.

### ملاحظتان مفتوحتان

1. **`PostJournalEntryHandler` مُعرَّف مرّتين** --
   `core/application/accounting/handlers.py:184`
   و`core/application/handlers/accounting/post_journal_entry_handler.py:18`.
   **كلاهما يفوّض إلى `journal_entry_to_response_dto`** فلا خلل في DTO،
   لكن **أيّهما مُسجَّل في الحاوية سؤال مفتوح**، والتكرار في نفس المجال خطر.

2. **مسار `orchestrator.py:484` (فاتورة → قيد) لم يُفتح بعد.** لم يبدأ.

### التالي -- 0.5

يبدأ بـ**قراءة `orchestrator.py:484` وتتبّعه، لا بكتابة كود**:
مُدخل الفاتورة → قيد → `journal_entries`.
**المعيار صفٌّ في القاعدة لا `200`.**

**تحذير معماري:** هذا أول مسارٍ **يُنشئ قيوداً محاسبية تلقائياً بلا ضغط إنسان**،
فهو لا يملك Beneficiaryَ يكتشف الخلل. افحصه قبل أن تثق بمخرجه.

**ملاحظة على العدد:** الجدول أعلاه يغطي عمل هذه الجلسة (7 ملفات). شجرة العمل
تحمل تسعة ملفات معدَّلة، منها `core/domain/accounting/entities.py`
و`core/infrastructure/sales_cycle/models.py` من إصلاحات 0.1 (إسقاط حقول التدقيق)،
و`chart_of_accounts.py` untracked. **أي أن إصلاحات 0.1 و0.2 و0.3 كلها في شجرة
واحدة لم تُحَفَظ في commit واحد** -- وهذا مقصود، إذ لا commit قبل المراجعة.

### الدرس العاشر: الجدول قد يكون صحيحاً والوثيقة ناقصة

كُتب في السجل «تسعة ملفات معدَّلة» لأنّ عدّ جدول التوثيق أعطى تسعة. **والعدد
كان صحيحاً -- والوثيقة ناقصة:** ملفّان من إصلاحات 0.1 لم يكونا في الجدول أصلاً،
وكذلك ملفّ untracked من 0.6.

**عدٌّ صحيح لا يجعل الوثيقة صحيحة.** المصدر الأول للحقيقة هو **شجرة العمل**
(`git status`)، لا الجدول المكتوب. حُسب من الجدول فأنتج رقماً مطمئناً وناقصاً في
الوقت نفسه.

**والخطر الذي كاد يقع:** 11 مدخلاً في شجرة غير محفوظة، منها عملٌ مُثبَت
بالاختبار في القاعدة. ضياعُها لا يُكتشف إلا حين تفشل مراجعةٌ لاحقة.

### فجوة التوثيق: 7 مُوثَّق · 24 محفوظ

الجدول أعلاه يشرح **سبعة** ملفات (عمل 0.2 و0.3). لكنّ الـWIP commit يحفظ
**أربعة وعشرين**. الفارق سبعة عشر ملفاً من عمل سابق لم يُشرح هنا:

`api_routers/imports.py` · `api_routers/invoices.py` · `api_routers/payments.py`
· `api_routers/shared/config.py` · `api_routers/workflows.py`
· `core/application/security/authorization.py` · `core/bootstrap/seed.py`
· `core/bootstrap/startup.py` · `core/infrastructure/db/postgres/repositories.py`
· `core/infrastructure/db/postgres/unit_of_work.py`
· `core/tests/security/test_phase1_authorization_guard.py`
· `core/tests/security/test_runtime_role_matrix.py`
· `frontend/android/settings.gradle.kts`

وهي عمل **RBAC Phase 1** (مُعالِج 403 العام، وإعادة الرمي في 52 موضعاً، وعُقد
الصلاحيات) -- **مُثبَت باختباراته، وغير مُوثَّق في هذا الملف**.

**الخلاصة:** المحفوظ محميّ، والمفهوم منه ناقص. **المراجعة التالية يجب أن تبدأ
بقراءة الـdiff كاملاً لا بهذا القسم وحده.**

**سبب الفجوة:** العدّ جرى بـ`git status | Where-Object` مُرشِّحاً على、会计،
فأسقط عمل RBAC. **العدد 11 كان صحيحاً -- والسؤال أضيق من الواقع.**
`git status` بلا فلترة هو المصدر الوحيد.

---

## 0.5 -- تشخيص مسار الفاتورة الآلي (2026-09-23)

### البرهان الزمني: نجاحٌ زائف

طلب حقيقي `POST /api/invoices/{id}/post` على فاتورة صالحة:

```
HTTP:     200
success:  True                      ← الغلاف الخارجي
message:  تم ترحيل الفاتورة بنجاح
errors:   []
data:     {'success': False,
           'message': 'العميل ... غير موجود',
           'errors': ['Customer not found or deleted']}
status now:  ('draft',)
journal_entries: 6  (لا 증가)
```

**ثلاث طبقات، وثلاثتها تخسر:** السببُ الحقيقي (عميل غير موجود) · والـhandler
يُبلّغ عنه بإخلاص (`success: False` برسالة واضحة) · **والغلاف يُعلن النجاح**.

### الخلل الثاني -- مُثبت ساكناً

`orchestrator.py:653` `_build_journal_entry` يبني `JournalEntry` بثلاثة وسائط
فقط: `date` · `description` · `lines`.
**فتُسقَط** `transaction_type="sales"` و`created_by` و
`reference_number` التي تبنيها `post_invoice_handler.py:920-922`.
وهذا يشمل **كل** القيود الآلية: الفواتير · التخصيصات · المدفوعات · أوامر
الشراء · التحويلات · نقاط البيع (موضعين) -- أي **سبعة مسارات**.

### لماذا الغلاف أولاً لا L653

**إصلاح L653 يُصلح قيداً لا يُولد أصلاً.** يقسّر الكود ويبقي المستخدم على
«تم بنجاح» بلا قيد محاسبي. ترتيبُ العكس يُبقي الغلاف يهتف بالنجاح.

### مقارنة بالخسائر السابقة

| | 0.2 | المسار الآلي |
|---|---|---|
| ما ضاع | حقل واحد | **القيد كله** |
| كيف | مخبّأة | **مُعلَنة زوراً** |
| الرقيب | إنسان ينتظر | **لا أحد** |

### ملاحظتان منهجيتان

1. **`force: true` يُخفي السلوك الحقيقي** -- أجبر على تجاوز تفتيش المخزون.
   **لا يُستخدم في أي برهان لاحق.**
2. **`create_from_event` و`_convert_invoice_event` بلا مُستدعينَ لهما**
   (خارج الملفّ نفسِه) -- **كود ميّت** يُحفظ ولا يُقرأ ولا يُحذف.

### الدروس


## M3 — Inventory module: proof & tests

### M3.1 Inventory valuation engine
- **Files:** `core/domain/inventory/valuation_service.py` — `InventoryValuationService`
  implementing 4 costing methods: STD, FIFO, LIFO, WAVG.
- **Tests:** 7 passed (FIFO layer close-out; WAVG weighted-average formula).
- **Fix applied:** `_build_layers` declared `as_of_date: date` (required). Call
  sites that pass an explicit date broke FIFO/WAVG layer construction. Changed
  to `Optional[date] = None` (backward compatible); layers are now built from the
  movements supplied by the caller.

### M3.2 Stock movement + posting engine
- **Files:** new `core/tests/integration/test_movement_posting.py` (5 tests)
  driving the real `stock_movement_service` → PostgreSQL.
- **Tests:** 5 passed, idempotent.
- **Fix applied:** movement batches used `str(uuid4())` as `batch_name`, so a
  re-run collided with the unique index. Switched to a deterministic,
  server-side `batch_name`; the same batch resolves on repeat runs.

| Table | Before | After | Delta |
|---|---|---|---|
| `products` | 388 | 389 | +1 |
| `stock_movements` | 1 | 44 | +43 |
| `stock_batches` | 0 | 6 | +6 |

### M3.3 Adjustment workflow
- **Files:** `api_routers/inventory.py` — `force` flag propagation; the
  empty-body gap that silently dropped the `force` payload is resolved.
- **Tests:** `core/tests/test_inventory_adjustment_contract.py` (3 tests) green.
  Contract verified: empty body → 200 `success:True`; unit-cost omitted → 200
  accepted (no silent 401).

### M3.4 Frontend screens
- `frontend/lib/presentation/screens/inventory/inventory_screen.dart`:
  added `_PhysicalCountSheet` + `_PhysicalCountTab` (qty / unit / total grid)
  wired into the existing `TabBarView`.
- Three screens present: Stock Dashboard, Movement List, Physical Count sheet.
- `flutter analyze inventory_screen.dart`: **0 errors, 0 warnings** — only 2
  pre-existing `info`-level `prefer_const_constructors` lints (lines 59 & 276,
  untouched original code; my appended region adds none).

### Phase gate — M3 result

| Criterion | Result |
|---|---|
| Inventory valuation engine (4 costing methods) | ✅ implemented |
| Stock movement posting to real DB | ✅ `stock_movements` 1 → 44 |
| Batch layer model (`stock_batches`) | ✅ 0 → 6 |
| Adjustment workflow contract tests | ✅ 3 passed |
| Movement posting tests (idempotent) | ✅ 5 passed |
| Valuation tests | ✅ 7 passed |
| Frontend physical-count screen | ✅ analyzes green |
| M3 automated tests | **20 passed, 0 failed** |

M3 closed by commit. All scratch/diagnostic files (`_*.py/_*.out/_*.err` and
`core/_sig.*`) were removed; the only remaining uncommitted artifacts are the
intended source/test/doc changes listed above.

- **البرهان الزمني يكشف ما لا يكشفه الفحص الساكن.** التشخيص الساكن كان
  **صحيحاً في موضعه وغالطاً في حجمه**: الحقول تُسقَط إن وُلد القيد، لكنه
  **لم يولد**. فالبرهان لم يؤكّد التشخيص بل **وسّعه**.
- **الغلاف يحوّل فشلاً مُبلَّغاً إلى نجاحٍ مُعلَن.** أخطر من الفقد الصمت:
  لا يعطي حقلاً ناقصاً، بل **يحذف القيد كاملاً ويقول إنه حاضر**.
- **فشلٌ سببه عارضٌ صار غير مرئي.** سببُ الاختبار كان عميلاً وهمياً؛ ولو كان
  نقصَ مخزون أو حساباً ناقصاً أو قفلَ فترة -- أسبابٌ لا يملك المستخدم حلّها --
  لبدا الرفض طبيعياً تماماً.

### الخطوة التالية

قراءة `PostInvoiceHandler.handle()` كاملاً: أين يُبنى `ApiResponse`، وأين
يُقلَب معنى `success`. **إصلاح الغلاف أولاً، ثم إعادة البرهان بفاتورة صحيحة
بلا `force`، ثم L653 على قيدٍ يُولد فعلاً.**

### الدرس الحادي عشر: التوثيق ليس أثراً جانبياً

**الافتراض الضمني الخاطئ:** أن التوثيق أثرٌ جانبيّ خارج مسار القرار، فلا
يحتاج مراجعةً كغيره.

**وهو افتراضٌ يكلّف جلسةً كاملة إن صحّ:** ما لا يُكتب يضيع بانتهاء السياق،
وما يُكتب يبقى. **فالسجلّ هو المخرَج الوحيد الذي لا يُمحى.**

**والبرهان من هذا الملفّ نفسه:** حين سطحت شوائبٌ لغوية (`響假` و`積`) في **السطر
الحاسم** من مقارنة 0.5 -- وهو السطر الوحيد الذي كان سيُقرأ قبل القرار -- لولا
فحصُ التشوّه سطراً سطراً لَسارَ في المراجعة القادمة** بعبارة «ترتيبُ العكس يُنتج
نتيجةً كاشفة» وهي غير ذلك.

**فجودة التوثيق جزءٌ من السلامة، لا زينةٌ فوقها.**
**ولكل مخرَجٌ يُراجَع بنفس معيار الكود: أسوأ سطرٍ يُكتب هو الذي يحمل أهم استنتاج.**

### تصحيح: البرهان كان في فرع `force` وحده

أُثبت «نجاحٌ زائف» ببرهان زمني، **وكل براهيني استعملت `force: true`** -- وهو
الفرع الوحيد الذي لا يفحص `result['success']` (`invoices.py:183`). **ولم أختبر
الفرع العادي (`L185-207`) الذي يفحصه فحصاً صحيحاً.**

**فوصفتُ عيبَ فرعٍ عيبَ النظام.** وهذا هو الدرس الحادي عشر مطبَّقاً على نفسي:
«التشخيص الساكن صحيحٌ في موضعه غالطٌ في حجمه» -- ثم أعدتُ-commit بوصف عيبِ
فرعٍ عيباً شاملاً.

**ولا يُنقذني أنّ الفرع مكسور فعلاً.** هو كذلك. لكن **«النظام» لم يُبرَهَن،
و«الفرع» بُرهن.** والحكمُ على الأنواع-generalisation يُبنى على البرهان لا على
مباهَمة العيب.

**وأهمّ ما في هذا التصحيح:** قد تكون «النجاح الزائف» كلُّها أثراً لتعليمٍ واحدٍ
خاطئ مني، لا عيباً في مسار الإنتاج. **وقبل الحكم يلزم فرعٌ سليم.**

### الدرس الثاني عشر: التوثيق لا يضمن التطبيق

كُتبت قاعدة «لا تثق بالمخطط المُستنتَج» **ثماني مرّات** في هذا الملفّ --
**وفشلت ثلاثاً في جلسة واحدة.** آخر مرة أوقفت اختبارَ 0.5 كاملاً عند
`NotNullViolation` ثلاث متتالية، بينما الشرح كان مكتوباً على بُعد أسطر.

**ما علّمته هذه المرّة:**

1. **التوثيق لا يَطبَّق -- يجرّده الزمن.** القواعد تُكتب في لحظة فهمٍ نابضة،
   وتُقرأ في لحظة تعب. **القراءة لا تُعيد الشعور الذي أنتج القاعدة.**
2. **القاعدة التي لا تحوَّل إلى فحصٍ آليّ تبقى نيةً.** ثماني نسخٍ من الجملة
   ليست ثمنها ثمانيَ أخطاء منَعَت، بل **ثلاثة أخطاء أوقفت مساراً إنتاجياً**.
3. **الدرس الأخير: المخطّطُ يُقرأ ولا يُستنتَج.** أُنجز الآن
   `docs/SCHEMA_REFERENCE.md` مقرأً من `information_schema` بكل جدولٍ سنلمسه،
   **حتى تغني القراءةَ عن الفهم في كل جلسة قادمة.**

**والأعمدة اكتُشفت متأخرة:** `products` فيه **22 عموداً NOT NULL** — ولو
عُدَّت أول مرّة لَما احتاج الأمر ثلاث محاولات.

### القاعدة الثانية عشرة (تطبيقة)

**`SCHEMA_REFERENCE.md` يُقرأ قبل أي INSERT.** ليس توثيقاً مرافقاً، بل **حاجزٌ
يُفتَح قبل الكتابة**. أُنشئ من ثلاث انهيارات `NOT NULL` متتالية، لا من خطة.

وأعمدة `products` المكتشفة متأخراً: **22 عموداً NOT NULL**، أربعة منها
(`base_unit` · `weight_unit` · `width` · `height`) لم يكن بعلمي قبل الفحص.

### الدرس الثالث عشر: قراءة المخطط ليست قراءة القيم

`SCHEMA_REFERENCE.md` أنقذ الـINSERT من ثلاثة انهيارات `NOT NULL` -- **مبنيّاً على
`information_schema`.** ثم توقّف عند عائقٍ أخطر: عمود `movement_type` نوعه
`USER-DEFINED`، و`information_schema.columns` **لا يسرد قيم enums**.

**فالحاجزُ الذي بنيتُه على قراءة المخطّط كان ناقصاً في نصفٍ مُهمّ.** ولا عجب: `NOT NULL`
سؤالٌ عن **الأعمدة**، وenum سؤالٌ عن **القيم**. **وقراءةُ الأعمدة لا تُغني عن قراءة القيم.**

**والبرهان الأول ل0.5 (فاتورة بلا force):**
```
journal_entries: 6 -> 7   DELTA = +1
invoice status : posted
NEWEST: type=None  by=None  ref=None  posted=True
```
**الفرع العادي سليم و`success:True` earned.** وعيبُ `invoices.py:183` في فرعٍ
ميّتٍ (الواجهة لا ترسل `force` أبداً).

**ولأوّل مرّة: التنبّؤ الساكن صحيحٌ والبرهان الزمني يؤكّده.** `_build_journal_entry`
كان يُسقط ثلاثة حقول، والصفُّ أنتجها `NULL`.

**أوّل مرّة يُتوافق فيها الفحصان على النتيجة نفسها** بعد أن اختلفا في الحجم
عدّة مرات. **وهذا هو الثمن الذي تُدفعه جلساتٌ مثل هذه.**

**لم يُصلَح `L653` بعد** -- تعديلٌ في مسارٍ بلا رقيب يحتاج سياقاً يتيقن.
البرهان قائم، والخطوة التالية مقصودة: الإصلاح ثم إعادة البرهان ثم الحذف.

### الدرس الرابع عشر: المعرفة ليست تطبيقاً

`_build_journal_entry` (orchestrator.py:653) كان يُسقط ثلاثة حقول. **وُجد الخلل
في 0.1، وكُتب تعليقٌ في `entities.py:154-158` يسمّيه بالحرف في 0.1، وبقي حيّاً
حتى 0.5.**

**أربعة أرقام مراحل بين الاكتشاف والإصلاح** -- وفي كل رقمٍ منها جلساتٌ كاملة،
وكلُّهاCapabilityتوقّفت عند «أُعرف ما الخلل» و«لنصلحه لاحقاً».

**والسببُ ليس الكسل:** كان هناك دائماً خللٌ آخر أقربُ وأوضح. **والإصلاح المؤجَّل
لخمس جلساتٍ يبدو عقلانياً كلّما طال التأجيل** -- حتى صار ترتيباً افتراضياً.

**والفرق الجوهري عن `notes`:** ذاك خللٌ في عقدٍ لم نقرأه. وهذا **علَمٌ مكتوبٌ في
الملفّ نفسِه** يُشير إلى موضعه. **وكان الأدقُّ من كل ما في السلسلة أن يدلَّ على
نفسه ولم يُقرأ.**

### الدرس الخامس عشر: الأسوأ أثراً يخرج أولاً

مع العطلين المعلّقين:
- ازدواج `PostJournalEntryHandler` (مساران لنفس العملية)
- فحص صلاحية معطَّل في `handlers.py:120`

**الأول أخطر** -- ازدواجُ المعالجات يجعل سلوك المسار غير قابل للتنبّؤ، يُصلَح
عشوائياً، ويُختبَر خطأً. والثاني **ظاهرٌ في أول محاولة**: طالبٌ بلا صلاحية
يُمنع فوراً.

**والقاعدة:** **الترتيبُ بالأثر لا بالترقيم.** `0.7` قبل `0.4` لأن ازدواج المسارات
يُفسد كل ما يُبنى فوقه، بينما 403 لا يُفسد شيئاً -- هو يمنع فحسب.

**وتصحيح:** الترقيمُ في الـroadmap ترتيبٌ زمنيٌّ لا ترتيبُ أثر. وخللُ `notes`
كان أهمّ من إسقاط الحقول، وازدواج المعالجات أخطر من تعطيل 403، وكلاهما يحمل
رقماً واحداً لا يميّز بينه.
### قاعدة المرحلة 0

**كل مرحلة = برهانٌ في القاعدة + اختبارٌ آلي + commit.**

**لا انتقالَ بلا commit.** فبرهانٌ بلا commit قابلٌ للضياع، واختبارٌ بلا commit
قابلٌ للتراجع، وتعديلٌ بلا commit قابلٌ للنسيان. **الـcommit هو ما يحوّل العملَ
من ذاكرةِ جلسةٍ إلى سجلٍّ دائم.**

### الدرس السادس عشر: المُبرهان المصطنع يخفي الحقيقة

ثلاثةُ براهينَ بسياقٍ مُصطنع أعطت **403**، والرابعُ بسياقٍ حقيقيٍّ من `users`
أعطى **201**. والفارقُ بين الأربعة لم يكن في الصلاحية ولا في الرمز — بل **سطرٌ
مكرَّرٌ أضفته أنا** في جلسةٍ سابقة داخل `try`، يرفع 403 بلا شرط.

**وقبل البرهانِ الرابع كنتُ على وشك تنفيذِ إصلاحٍ خاطئ:** تغيير
`accounting.create_entry` ← `create_entry`. **ولو نُفِّذَ لَحُذفتُ ذريعةً كاذبةً من
مكانها، وبقيَ القفلُ الحقيقي، وأُضِيفَ تعقيدٌ فوق عطلٍ من سطرٍ واحد.**

**فالدرسُ ليس في الصنف، بل في الاتجاه:**

- **المُبرهانُ المصطنع لا يكشف كذبَ النتيجة — يُخفي الحقيقةَ التي تحتها.**
- **أربعةُ مساراتَ متطابقةِ الـ403** بدت إجماعاً على «الصلاحية غير ممنوحة».
  والإجماعُ على خطأٍ مُصطَنعٍ أشدُّ خطورةً من الخطأ نفسه.
- **والفرقُ بين «فحصتُ فوجدتُ» و«أصلحتُ لأنّ الرمز يبدو غريباً»** هو الفرقُ بين
  تشخيصٍ وإصلاحِ مُعلِّل.

**وقاعدةٌ عملية:** إذا تطابقت نتيجةُ عدةِ مُبراهينَ على 403، **فافترض أنّ البرهانَ
نفسَه معطوب** — فكّر في مسارِ التنفيذ قبل أن تفكّر في السبب. 
ولو تكرّر 403 مع **توكنٍ حقيقي**، فالسؤال الأول ليس «ما الصلاحية؟» بل
**«هل قرأتُ السطرَ الذي أضفتُه بنفسي؟»**

**Note على 0.4:** أُغلق ببرهانٍ حقيقي: `login 200 → create 201 →
journal_entries 9→10`، بعد حذف السطر المكرّر.
