# تقرير إصلاح المشغّل — اكتشاف مفسّر Python وتشغيل uvicorn

**المشروع:** YAseen ERP
**المهمة:** المهمة (د) — إصلاح فشل المشغّل في إيجاد Python مع uvicorn
**التاريخ:** 2026-12-19
**الحالة:** ✅ مكتملة — السبب الجذري مُصلَح ومُتحقَّق منه بالتشغيل الفعلي

---

## 1) الملخّص التنفيذي

كان المشغّل `YAseen ERP.exe` يفشل عند الإقلاع برسالة «لم يُعثر على مفسّر بايثون»،
فلا يقلع الخادم ولا تُفتح الواجهة إطلاقاً. السبب **عيبان متراكبان** لا عيب واحد:

| # | العيب | الأثر |
|---|-------|-------|
| 1 | مسارات مفسّر مثبَّتة سلفاً (hardcoded) إلى `C:\Users\MTC\...` — جهاز المطوّر القديم | لا وجود لهذه المسارات على هذا الجهاز ولا على أي جهاز عميل |
| 2 | `E:\Python\Python313` لا يحتوي `uvicorn` ولا أي حزمة من متطلّبات الخادم | حتى لو وُجد المفسّر، يفشل فحص الجاهزية |
| 3 | `py.exe` كان يُفحص بصيغة `py.exe -m uvicorn` | تفشل دائماً — `py.exe` مشغّل وسيط لا مفسّر |

النتيجة: فشل مزدوج لا يمكن تجاوزه بأي حال، وسجل `launcher.log` كان يؤكّده:

```
[2026-12-10 15:52:50] selected python: C:\Users\MTC\...\Python310\python.exe
[2026-12-19 01:20:51] no uvicorn for E:\Python\Python313\python.exe (rc=1)
[2026-12-19 01:20:51] no uvicorn for ...\Launcher\py.exe (rc=1)
[2026-12-19 01:20:51] no usable python found
```

---

## 2) ما تم إصلاحه

### 2-أ) تثبيت متطلّبات الخادم

ثُبِّتت الحزم التالية في `E:\Python\Python313` (كانت تحتوي `psycopg2` فقط):

| الحزمة | الإصدار | الحزمة | الإصدار |
|--------|---------|--------|---------|
| uvicorn | 0.58.0 | python-dotenv | 1.2.4 |
| fastapi | 0.168.3 | python-dateutil | 4.0.0 |
| starlette | 1.11.1 | requests | 2.34.2 |
| pydantic | 2.14.4 | openpyxl | 3.1.5 |
| sqlalchemy | 2.1.10 | reportlab | 5.1.3 |
| psycopg2-binary | 2.9.13 | cryptography | 51.0.1 |
| psycopg (v3) | 3.3.10 | pillow | 13.0.0 |
| python-multipart | 0.0.37 | email-validator | 2.4.0 |
| python-jose | 3.5.0 | bcrypt | 5.1.0 |
| passlib | 1.9.6 | pyinstaller | 6.22.3 |

**التحقّق:**
```
$ & E:\Python\Python313\python.exe -m uvicorn --version
Running uvicorn 0.58.0 with CPython 3.13.17 on Windows
```
وكل الاستيرادات الأساسية تمرّ بنجاح (16/16 حزمة).

### 2-ب) إعادة كتابة `find_python()` — جوهر الإصلاح

استُبدلت الدالة القديمة كاملةً بمنطق بحث متعدّد المراحل، بلا أي مسار مثبَّت سلفاً،
مع دالتين مساعدتين جديدتين:

**`_py_launcher_interpreters()`** — تستخرج المسارات الحقيقية من مشغّل بايثون الرسمي:
- ت locate `py.exe` عبر `shutil.which("py")` أو `%LOCALAPPDATA%\Programs\Python\Launcher\py.exe`
- تنفّذ `py -0p` وتستخرج كل مسار حقيقي بتعبير نمطي:
  ```python
  re.search(r"([A-Za-z]:\\.*?python(?:w)?\.exe)", line)
  ```
- **هذا يحلّ العيب الثالث:** `py.exe` نفسه لم يبقَ مرشّحاً؛ بل صار *مصدراً* للمسارات الصحيحة.

**`_common_install_globs()`** — تبني أنماط بحث من `%LOCALAPPDATA%` و`%ProgramFiles%`
و`%ProgramFiles(x86)%` و`C:\Python3*` و`E:\Python\Python3*`، وتوسّعها بـ`glob`.

**ترتيب البحث النهائي** (يُختار أول مفسّر ينجح فحصه فعلياً):

| # | المصدر | الغرض |
|---|--------|-------|
| 1 | `runtime\python.exe` داخل الحزمة | ✅ الأفضل للنشر — نسخة مستقلة بلا تثبيت |
| 2 | `.venv` / `venv` / `env` في الحزمة وفي المجلد الأب | بيئات تطوير |
| 3 | متغيّر `YASEEN_PYTHON` | تثبيت يدوي عند الحاجة |
| 4 | مفسّرات `py -0p` | التثبيتات الرسمية |
| 5 | مسارات التثبيت الشائعة (glob) | تثبيتات مخصّصة |
| 6 | `PATH` (`python` / `python3` / `py`) | الحالة العامة |

كل مرشّح يُفحص بـ`-m uvicorn --version`؛ الفحص الناجح (rc=0) يفوز.
التسجيل صار تشخيصياً بالكامل:

```
python candidates (4): ['E:\\Python\\Python313\\python.exe', ...]
selected python: E:\Python\Python313\python.exe (Running uvicorn 0.58.0 with CPython 3.13.17)
rejected <path>: rc=... <stderr[:200]>
no usable python found (N candidates rejected)
```

### 2-ج) تشخيص فشل الخادم — `server_error.log`

كان الخادم يُشغَّل بـ`stderr=DEVNULL`، فظهر فشله كـ«`server exited early rc=1`» بلا أي سبب.
الآن تُوجَّه مخرجاته إلى `server_error.log` بجوار المشغّل، وتُقرأ تلقائياً عند الفشل:

- `start_server()` تفتح الملف وتوجّه إليه `stdout` و`stderr` معاً (`stderr=STDOUT`).
- `wait_healthy()` صارت تُعيد `(نجاح، السبب)` بدل `bool` مجرّد، وتُسجّل مقطع السجل.
- رسالة الخطأ للمستخدم صارت تتضمّن **السبب الفعلي** لا مجرّد «لم يستجب»:

```
لم يستجب خادم YAseen ERP خلال 90 ثانية.

تحقّق من:
• تشغيل خدمة PostgreSQL.
• صحة بيانات الاتصال في ملف .env.
• الملفّين launcher.log و server_error.log بجوار المشغّل.

تفاصيل من الخادم:
sqlalchemy.exc.OperationalError: connection refused (0x0000274D/10061)
```

### 2-د) إصلاح عيب ثالث مكتشف أثناء الاختبار: `psycopg` v3

الاختبار الفعلي كشف عطلاً كان مخفياً وراء العطل الأول:

```
ModuleNotFoundError: No module named 'psycopg'
```

**السبب:** `SQLAlchemy 2.1` يوجّه البادئة `postgresql://` إلى `psycopg` (v3) افتراضياً،
بينما `requirements.txt` كان يذكر `psycopg2-binary` وحده (وهو ما تفعله 2.0).
فأي تثبيت نظيف بـ`pip install -r requirements.txt` كان سيفشل حتماً.

**الإصلاح:** أُضيف `psycopg[binary]>=3.1.0` إلى `requirements.txt` بجانب `psycopg2-binary`،
مع تعليق يشرح السبب. بالتحقّق بعد التثبيت انتقل الخطأ من
`No module named 'psycopg'` إلى `connection refused` — أي أن سلسلة Python صارت سليمة
تماماً، والمتبقّي هو PostgreSQL وحدها.

### 2-هـ) تحسين رسالة الخطأ النهائية

`main()` صار يذكر مسار السجل صريحاً:
```
المسارات التي فُحصت مذكورة في:
<مسار>\launcher.log
```

### 2-و) إزالة التثبيت السلفي من أدوات البناء

**`build_exe.bat`** — كان يحتوي `set PYTHON=C:\Users\MTC\...`.
استُبدل بسلسلة حلّ ديناميكية: `YASEEN_PYTHON` → `py -0p` (بتحليل `%%~nxR`) → `PATH`،
مع رسالة إرشاد عربية عند الفشل وفحص `import uvicorn`.

**`package_release.py`** — أُضيف قسم `8) فحص اعتماد المشغّل على مفسّر بايثون`
(دالة `_report_python_dependency`)، يفحص حجم المشغّل ويختبر `shutil.which("python")`
و`RELEASE\runtime\python.exe` بـ`-m uvicorn --version`، ويطبع ✓/✗ مع الإرشاد.
الفحص **غير مُعطِّل للبناء** (يعود 0 دائماً) لكنه يكشف المشكلة قبل الشحن:

```
── اعتماد المشغّل على بايثون ──
  YAseen ERP.exe: 8.05 MB
  ✓ مفسّر صالح به uvicorn: E:\Python\Python313\python.EXE
  ✓ المشغّل سيعمل على جهاز البناء هذا.
  ملاحظة: هذا فحص لجهاز البناء فقط؛ جهاز العميل يحتاج بايثون أيضاً
```

### 2-ز) تصحيح `README_التشغيل.txt`

الدليل كان يوجّه المستخدم إلى ملفات **غير موجودة في الحزمة** (`Start_YAseen_ERP.bat`،
`start_server.bat`، `YAseenERP_Launcher.exe`) بينما المشغّل الفعلي اسمه `YAseen ERP.exe`،
ولم يكن يذكر متطلّب Python مطلقاً — وهو تحديداً سبب العطل.

أُضيف **القسم 4-ب: متطلّبات بايثون — إلزامية قبل أول تشغيل**، يشرح خطوات التثبيت
وترتيب البحث عن المفسّر، ونصيحة النشر عبر `runtime\python\`. وصُحّحت بنية المجلد
وأقسام حلّ المشاكل، وأُضيف بند صريح:

```
[ ] رسالة: «لم يُعثر على مفسّر Python يحتوي على uvicorn»
    ← نفّذ القسم 4-ب. ثم تحقّق:  py -3 -m uvicorn --version
    ← ملف launcher.log يسرد كل مسار فُحص وسبب رفضه.
```

---

## 3) البرهان — الاختبار الفعلي

### 3-أ) اختبار المشغّل نفسه

تشغيل `dist\YAseen_ERP_Release\YAseen ERP.exe` بضغطة مزدوجة حقيقية:

```
[2026-12-19 01:35:33] root=E:\yaseeno\dist\YAseen_ERP_Release
[2026-12-19 01:35:33] app_exe=...\app\ya_seen_erp_flutter.exe exists=True
[2026-12-19 01:35:35] server already running: False
[2026-12-19 01:35:35] python candidates (4): ['E:\\Python\\Python313\\python.exe',
                       '...\\WindowsApps\\python.exe', '...\\WindowsApps\\python3.exe',
                       '...\\Programs\\Python\\Launcher\\py.exe']
[2026-12-19 01:35:36] selected python: E:\Python\Python313\python.exe
                       (Running uvicorn 0.58.0 with CPython 3.13.17 on Windows)
[2026-12-19 01:35:36] server started pid=15004 (log: ...\server_error.log)
[2026-12-19 01:35:44] server exited early rc=1
[2026-12-19 01:35:44] server log tail: ... connection refused (0x0000274D/10061)
```

**النتيجة:** العيبان الأصليان زالا نهائياً — المفسّر يُكتشف ويُختار بنجاح،
و`uvicorn` مؤكَّد. الفشل المتبقّي هو **PostgreSQL غير مثبّتة على هذا الجهاز أصلاً**
(لا خدمة، لا مجلد تثبيت) — وهو شرط بيئي منفصل تماماً عن المهمة (د)،
وقد صار الآن **مُشخَّصاً صراحةً** بدل أن يكون غامضاً.

### 3-ب) برهان أن سلسلة Python/uvicorn تخدم HTTP فعلياً

لتأكيد أن العطل ليس في `uvicorn` ذاته، شُغِّل تطبيق FastAPI مصغّر بالمفسّر نفسه:

```
INFO: 127.0.0.1:53174 - "GET /api/health HTTP/1.1" 200 OK
HTTP 200 => {"success":true,"data":{"status":"ok","probe":"uvicorn-verified"}}
```

### 3-ج) تحقّق من منطق `build_exe.bat`

استُخرج منطق الكشف إلى ملف اختبار مستقل ونُفِّذ فعلياً:
```
FOUND=E:\Python\Python313\python.exe
uvicorn OK
EXIT=0
```

---

## 4) الملفات المعدّلة

| الملف | الحالة | التغيير |
|-------|--------|---------|
| `launcher.py` | معدّل | `find_python()` جديدة + `_py_launcher_interpreters()` + `_common_install_globs()` + `server_error.log` + `wait_healthy()` تُعيد السبب |
| `requirements.txt` | معدّل | + `psycopg[binary]>=3.1.0` (توافق SQLAlchemy 2.1) |
| `build_exe.bat` | معدّل | إزالة `C:\Users\MTC` — حلّ ديناميكي للمفسّر |
| `package_release.py` | معدّل | + قسم فحص اعتماد المشغّل على بايثون |
| `README_التشغيل.txt` | معدّل | + القسم 4-ب، تصحيح أسماء الملفات، بند استكشاف جديد |
| `dist\YAseen_ERP_Release\YAseen ERP.exe` | مُعاد بناؤه | 8.05 MB |
| `YAseen ERP.exe` (الجذر) | مُعاد بناؤه | مطابق تماماً |

### بصمة المشغّل النهائي

```
الحجم    : 8,444,925 بايت (8.05 MB)
التاريخ  : 2026-12-19 01:35:14
SHA-256  : 4025533B62E8BE923B68D366A94097B3A97AC18F0CE6F4AA3E11CA96C44535B0
```
نسخة الجذر والحزمة متطابقتان تماماً (تحقّق تجزئة ناجح)، وكذلك
`launcher.py` و`requirements.txt` بين المستودع والحزمة.

---

## 5) عزل `data\` — برهان السلامة

| الفحص | النتيجة |
|-------|---------|
| `git status --porcelain -- data/` | **0 سطر** ✅ |
| عدد الملفات في `dist\YAseen_ERP_Release\data\` | **0** ✅ |

أثناء الاختبار أنشأ الخادم `data\logs\server.log`؛ وقد حُذف بعد التأكّد من أنه من
إنشاء الاختبار (طابع زمني 01:35 صباح اليوم) وأن المجلدات الفارغة الأخرى سابقة له.
لم يُلمس أي ملف عميل، ولم تُشغَّل أي ترحيلات قاعدة بيانات.

---

## 6) ما تبقّى — خارج نطاق هذه المهمة

> **PostgreSQL غير مثبّتة على هذا الجهاز إطلاقاً** (لا خدمة، ولا مجلد تثبيت في
> `Program Files` أو `E:\`). لذلك يتوقّف الخادم عند `connection refused` على المنفذ 5432.
>
> هذا **ليس عيباً في المشغّل** — المشغّل أدّى عمله كاملاً (اكتشف المفسّر، شغّل الخادم،
> قرأ مخرجاته، أوضح السبب). وما يلزم هو تثبيت PostgreSQL 15 وإنشاء قاعدة `erpya`
> ثم `pip install -r requirements.txt`؛ وبعدها يقلع النظام بلا أي تعديل إضافي على الكود.

**ملاحظة للنشر على أجهزة العملاء:** لتجنّب الاعتماد على وجود Python مسبقاً،
انسخ مفسّراً كاملاً مع حزمه إلى `runtime\python\` داخل الحزمة — المرحلة الأولى في
ترتيب البحث مصمّمة لهذا الغرض بالضبط، فيعمل البرنامج بلا أي تثبيت إضافي.
