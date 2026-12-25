# -*- coding: utf-8 -*-
"""
package_release.py — تجميع حزمة التوزيع dist\\YAseen_ERP_Release بأمان.

قواعد صارمة مقصودة:
  1) لا /MIR ولا أي حذف شامل: النسخ إضافي (additive) فقط.
  2) data\\ معزول تماماً: لا يُنسخ من المشروع، ولا يُحذف، ولا يُمحى محتواه.
  3) قائمة استثناءات صريحة: لا اختبارات، ولا __pycache__، ولا ملفات عملاء.
  4) كل حذف يقع داخل مجلد _tmp_stage خاص بالحزمة، لا في المستودع.
  5) تقرير نهائي يثبت سلامة data\\ قبل وبعد.
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

# طرفية Windows العربية (cp1256) لا تُرمّز «✓/✗» فتسقط الطباعة بخطأ UnicodeEncodeError.
# نفرض UTF-8 على المخرجات حتى يعمل السكربت دون تدخّل يدوي.
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:  # noqa: BLE001
        pass

ROOT = Path(r"E:\yaseeno")
RELEASE = ROOT / "dist" / "YAseen_ERP_Release"

# ── ما يُنسخ من الخادم (مجلدات) ────────────────────────────────────────────
# ⚠️ .env أُزيل عن قصد: نسخه يعني شحن كلمة سر قاعدة بيانات واحدة ومفتاح
# توقيع جلسات واحد لكل عملاء العالم. يُنشأ .env على جهاز العميل أول تشغيل
# من installer\env.client.example بقيم عشوائية فريدة (انظر launcher.py:
# bootstrap_env_from_template و ensure_app_secrets).
SERVER_DIRS = ["api_routers", "core", "app"]

# ── ما يُنسخ من الجذر (ملفات) ──────────────────────────────────────────────
ROOT_FILES = [
    "api.py",
    "run.py",
    "launcher.py",
    "requirements.txt",
    "README_التشغيل.txt",
]

# ── قالب .env الذي يُشحن بدل .env الحقيقي ──────────────────────────────────
# يُنسخ إلى installer\ داخل الحزمة، ويقرأه المشغّل عند التثبيت الأول فقط.
ENV_TEMPLATE_SRC = ROOT / "installer" / "env.client.example"
ENV_TEMPLATE_REL = Path("installer") / "env.client.example"

# ── ملفات سرّية يجب ألا تُشحن إطلاقاً ──────────────────────────────────────
# .jwt_secret كان مُتتبَّعاً في git رغم وجوده في .gitignore؛ شحنه يعني
# أن كل نسخة عميل توقّع الجلسات بنفس المفتاح.
SECRET_FILES = {".env", ".jwt_secret", ".env.production", ".env.local"}

# ── استثناءات صريحة (لا تُنسخ أبداً) ───────────────────────────────────────
EXCLUDE_DIR_NAMES = {
    "__pycache__",
    ".pytest_cache",
    ".mypy_cache",
    ".git",
    "tests",
    "test",
    "node_modules",
    ".dart_tool",
    "build",
    "dist",
    "backups",
    "logs",
    "attachments",
    "updates",
    ".venv",
    "venv",
    # ⚠️ runtime مُستثنى عن قصد من هذا القائمة: البيئة المدمجة (122.8 م.ب)
    # هي جوهر «التثبيت بلا Python» — استبعادها يُبطل المهمة كلها.
    # تُنسخ في خطوة منفصلة بنسخ كامل (copy_full_tree) لا بالتصفية.
    ".cache",
}

EXCLUDE_SUFFIXES = {
    ".pyc",
    ".pyo",
    ".pyd.orig",
    ".bak",
    ".backup",
    ".diff",
    ".orig",
    ".log",
    ".tmp",
}

EXCLUDE_FILE_NAMES = {
    ".env.example",
    ".gitignore",
    "local_settings.json",
    "REVIEW.diff",
    ".scan_pos_state.txt",
    # تنبيه: هذا الاستثناء لا يمسّ واجهة Flutter المشحونة. الخطوة 4 تنسخ
    # محتوى `runner\Release` كاملاً بمسار مستقل عن هذه القائمة، و
    # `ya_seen_erp_flutter.exe` هو المشغّل الحقيقي للواجهة الذي يُطلقه
    # "YAseen ERP.exe" (انظر launcher.py: RELATIVE_APP_EXE/APP_EXE_NAME).
    # يُبقى هنا كشبكة أمان للنسخ المُصفّى فقط (api_routers/core/app) كي لا
    # تتسرّب نسخة قديمة من المشغّل إن ظهرت هناك يوماً.
    "ya_seen_erp_flutter.exe",
}

# مجلدات محمية: لا تُمسّ إطلاقاً
PROTECTED = {"data"}


def should_skip_dir(name: str) -> bool:
    return name.lower() in EXCLUDE_DIR_NAMES


def copy_runtime() -> tuple[int, int]:
    """
    نسخ البيئة المدمجة runtime\\ كاملة (بلا أي تصفية).

    لماذا دالة منفصلة لا copy_tree؟
      لأن أي تصفية هنا قاتلة: python313._pth, *.pyd, *.dll, ملفات
      الحزم داخل site-packages — كلها ضرورية ولا تحمل امتداداً مميّزاً
      يسمح بتصفية آمنة. الحجم الكبير (122.8 م.ب) ثمن مقبول مقابل
      «يعمل بلا تثبيت Python» وهو المطلب الأساسي.

    الاستثناء الوحيد: __pycache__ و .pyc — تُحذف لتوفير ~20 م.ب، ويُعاد
    توليدها تلقائياً عند أول تشغيل.
    """
    src = ROOT / "runtime"
    dst = RELEASE / "runtime"
    if not src.exists():
        print("! runtime\\ غير موجود — نفّذ: python tools\\build_runtime.py")
        return (0, 0)

    copied = skipped = 0
    for item in src.rglob("*"):
        rel = item.relative_to(src)
        if any(p == "__pycache__" for p in rel.parts):
            skipped += 1
            continue
        if item.is_dir():
            continue
        if item.suffix.lower() in (".pyc", ".pyo"):
            skipped += 1
            continue
        try:
            target = dst / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(item, target)
            copied += 1
        except Exception as exc:  # noqa: BLE001
            print(f"  ! تعذّر نسخ runtime\\{rel}: {exc}")
            skipped += 1
    return (copied, skipped)


def copy_vc_redist() -> bool:
    """
    شحن مثبّت VC++ Redistributable x64 داخل الحزمة.

    لماذا مضمَّن لا مُنزَّل: جهاز العميل قد يكون بلا إنترنت، وبدون
    msvcp140.dll يفشل استيراد psycopg برسالة DLL غامضة لا تُشير إلى
    السبب الحقيقي. launcher.py يبحث عن الملف في base_dir() ويتحقّق من
    بصمته (VC_REDIST_SHA256) قبل تشغيله.

    البصمة تُفحص دائماً: ملف تالف أو محرَّف أخطر من غيابه، لأن تشغيل
    ملف تنفيذي مجهول المصدر هو بالضبط ما يجب ألا يفعله مثبّت.
    """
    from hashlib import sha256

    target = RELEASE / "VC_redist.x64.exe"
    expected = "cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b"

    if target.is_file():
        try:
            if sha256(target.read_bytes()).hexdigest() == expected:
                print("= VC_redist.x64.exe (موجود وسليم)")
                return True
            print("! VC_redist.x64.exe الموجود تالف — سيُستبدل")
        except OSError:
            pass

    candidates = [
        ROOT / "VC_redist.x64.exe",
        Path(os.environ.get("TEMP", "")) / "vc_redist.x64.exe",
    ]
    for src in candidates:
        if not src.is_file():
            continue
        try:
            data = src.read_bytes()
            if sha256(data).hexdigest() != expected:
                print(f"! بصمة غير مطابقة، تُجوهل: {src}")
                continue
            target.write_bytes(data)
            print(f"✓ VC_redist.x64.exe ({len(data)} بايت)")
            return True
        except OSError as exc:
            print(f"! تعذّر نسخ {src}: {exc}")

    print("! VC_redist.x64.exe غير متوفّر — سيتولّى المشغّل تنزيله عند العميل")
    return False


def copy_env_template() -> bool:
    """نسخ قالب .env إلى installer\\ داخل الحزمة."""
    if not ENV_TEMPLATE_SRC.exists():
        print(f"! قالب .env مفقود: {ENV_TEMPLATE_SRC}")
        return False
    try:
        target = RELEASE / ENV_TEMPLATE_REL
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ENV_TEMPLATE_SRC, target)
        print(f"✓ installer\\env.client.example ({target.stat().st_size} بايت)")
        return True
    except Exception as exc:  # noqa: BLE001
        print(f"! تعذّر نسخ قالب .env: {exc}")
        return False


def purge_secrets() -> int:
    """
    حذف أي ملف سرّي تسرّب إلى الحزمة (من بناء سابق أو نسخ يدوي).

    هذا دفاع ثانٍ لا أول: الملفات لم تُنسخ أصلاً. لكن حزمة قديمة في
    dist\\ قد تحتفظ بـ .env من تشغيل سابق للسكربت، فيجب تطهيرها.
    """
    removed = 0
    for name in SECRET_FILES:
        p = RELEASE / name
        if p.exists() and p.is_file():
            try:
                p.unlink()
                removed += 1
                print(f"  ⌫ أُزيل ملف سرّي: {name}")
            except Exception as exc:  # noqa: BLE001
                print(f"  ! تعذّر إزالة {name}: {exc}")
    return removed


def should_skip_file(path: Path) -> bool:
    if path.name in SECRET_FILES:
        return True
    if path.name in EXCLUDE_FILE_NAMES:
        return True
    if path.name.startswith("test_") or path.name.endswith("_test.py"):
        return True
    if path.suffix.lower() in EXCLUDE_SUFFIXES:
        return True
    return False


def snapshot_data() -> tuple[int, int]:
    """بصمة data\\ داخل الحزمة: (عدد الملفات، الحجم الكلي)."""
    d = RELEASE / "data"
    if not d.exists():
        return (0, 0)
    files = [p for p in d.rglob("*") if p.is_file()]
    return (len(files), sum(p.stat().st_size for p in files))


def copy_tree(src: Path, dst: Path) -> tuple[int, int]:
    """نسخ إضافي لمجلد مع الاستثناءات. يعيد (منسوخ، متجاوَز)."""
    copied = skipped = 0
    if not src.exists():
        return (0, 0)

    for item in src.rglob("*"):
        rel = item.relative_to(src)
        # أي مسار يمرّ عبر مجلد محمي أو مستثنى ⇒ تجاوز
        if any(should_skip_dir(part) for part in rel.parts):
            continue
        if item.is_dir():
            continue
        if should_skip_file(item):
            skipped += 1
            continue
        target = dst / rel
        try:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(item, target)
            copied += 1
        except Exception as exc:  # noqa: BLE001
            print(f"  ! تعذّر نسخ {rel}: {exc}")
            skipped += 1
    return (copied, skipped)


def main() -> int:
    if not RELEASE.exists():
        print(f"✗ حزمة التوزيع غير موجودة: {RELEASE}")
        return 1

    before = snapshot_data()
    print(f"data\\ قبل التجميع: {before[0]} ملف / {before[1]} بايت")

    # ── 0) تنظيف مخلفات بناء سابقة ─────────────────────────────────────────
    # الحزمة تُبنى فوق نفسها (لا تُحذف أولاً) كي لا نُفقد app\ المبني من
    # Flutter عند إعادة التشغيل. الثمن: ملفات قديمة تبقى للأبد — ومنها
    # __pycache__ بملفات .pyc لمفسّرين مختلفين، وهي عديمة الفائدة على
    # جهاز العميل وقد تُربك التشخيص عند قراءة سجلات قديمة. نُزيلها الآن.
    stale = 0
    for cache in list(RELEASE.rglob("__pycache__")):
        if cache.is_dir():
            shutil.rmtree(cache, ignore_errors=True)
            stale += 1
    for pyc in list(RELEASE.rglob("*.py[co]")):
        if pyc.is_file():
            try:
                pyc.unlink()
                stale += 1
            except OSError:
                pass
    if stale:
        print(f"✓ نُظِّف {stale} من مخلفات البناء السابقة (__pycache__/.pyc)")

    # ── 1) المشغّل التنفيذي ────────────────────────────────────────────────
    exe_src = ROOT / "YAseen ERP.exe"
    if exe_src.exists():
        shutil.copy2(exe_src, RELEASE / "YAseen ERP.exe")
        print(f"✓ المشغّل: YAseen ERP.exe ({exe_src.stat().st_size} بايت)")
    else:
        print("! المشغّل غير موجود في الجذر — تخطٍّ")

    # ── 2) مجلدات الخادم ───────────────────────────────────────────────────
    for rel in ["api_routers", "core", "app"]:
        c, s = copy_tree(ROOT / rel, RELEASE / rel)
        print(f"✓ {rel}\\ : نُسخ {c} / تُجوزل {s}")

    # ── 3) ملفات الجذر ─────────────────────────────────────────────────────
    for name in ROOT_FILES:
        src = ROOT / name
        if not src.exists():
            # README_التشغيل.txt مُعتمد داخل الحزمة نفسها (لا نظير في الجذر)
            if (RELEASE / name).exists():
                print(f"= {name} (محفوظ من الحزمة)")
            else:
                print(f"! مفقود: {name}")
            continue
        try:
            shutil.copy2(src, RELEASE / name)
            print(f"✓ {name}")
        except Exception as exc:  # noqa: BLE001
            print(f"! تعذّر نسخ {name}: {exc}")

    # ── 3ب) البيئة المدمجة: قلب «يعمل بلا Python» ──────────────────────────
    rc, rs = copy_runtime()
    if rc:
        print(f"✓ runtime\\ : نُسخ {rc} / تُجوزل {rs}")
    else:
        print("✗ تحذير: الحزمة بلا runtime\\ — ستحتاج Python مثبّتاً على جهاز العميل")

    # ── 3ج) قالب .env (بدل .env الحقيقي) ───────────────────────────────────
    copy_env_template()

    # ── 3د) VC++ Redistributable: شرط عمل psycopg على جهاز نظيف ────────────
    copy_vc_redist()

    # ── 4) واجهة Flutter (الملفات التنفيذية فقط) ───────────────────────────
    fe_src = ROOT / "frontend" / "build" / "windows" / "x64" / "runner" / "Release"
    fe_dst = RELEASE / "app"
    if fe_src.exists():
        c = 0
        for item in fe_src.iterdir():
            if item.is_dir():
                continue
            try:
                fe_dst.mkdir(parents=True, exist_ok=True)
                shutil.copy2(item, fe_dst / item.name)
                c += 1
            except Exception as exc:  # noqa: BLE001
                print(f"  ! {item.name}: {exc}")
        # مجلد data الخاص بـ Flutter (أصول الواجهة فقط)
        fd = fe_src / "data"
        if fd.exists():
            # `copy_tree` نسخ إضافي لا يُطهّر الهدف، فأي أصل حُذف من
            # pubspec (مثل assets/icons/ بعد إسقاطه) يبقى في الحزمة
            # ويُشحن ميتاً (~2.16 م.ب). نُفرّغ مجلد أصول Flutter أولاً.
            stale = fe_dst / "data" / "flutter_assets"
            if stale.exists():
                shutil.rmtree(stale, ignore_errors=True)
            c2, _ = copy_tree(fd, fe_dst / "data")
            c += c2
        print(f"✓ app\\ : نُسخ {c} ملف واجهة")
    else:
        print("! بناء Flutter غير موجود — تخطٍّ")

    # ── 5) تطهير أي ملفات اختبار متبقّية من إصدارات سابقة ─────────────────
    purged = 0
    for p in list(RELEASE.rglob("*")):
        if not p.is_file():
            continue
        if p.name.startswith("test_") or p.name.endswith("_test.py"):
            try:
                p.unlink()
                purged += 1
                print(f"  ⌫ أُزيل تسرّب: {p.relative_to(RELEASE)}")
            except Exception as exc:  # noqa: BLE001
                print(f"  ! تعذّر إزالة {p.name}: {exc}")
    if purged:
        print(f"✓ طُهِّر {purged} ملف اختبار من الحزمة")

    # ── 5ب) تطهير الأسرار المسرّبة ─────────────────────────────────────────
    secrets_removed = purge_secrets()
    if secrets_removed:
        print(f"✓ طُهِّر {secrets_removed} ملف سرّي من الحزمة")

    # ── 6) التحقق النهائي من عزل data ──────────────────────────────────────
    after = snapshot_data()
    print(f"data\\ بعد التجميع: {after[0]} ملف / {after[1]} بايت")

    if after != before:
        print("✗ خلل: data\\ تغيّر أثناء التجميع!")
        return 2

    if after[0] != 0:
        print("✗ خلل: data\\ يحتوي ملفات — يجب أن يكون فارغاً في الحزمة!")
        return 3

    # ── 7) فحص تسرّب الاختبارات ────────────────────────────────────────────
    leaks = [
        p for p in RELEASE.rglob("*")
        if p.is_file() and (p.name.startswith("test_") or p.name.endswith("_test.py"))
    ]
    if leaks:
        print(f"✗ خلل: {len(leaks)} ملف اختبار تسرّب إلى الحزمة")
        for p in leaks[:10]:
            print(f"   - {p.relative_to(RELEASE)}")
        return 4

    # ── 7ب) فحص عدم تسرّب الأسرار ──────────────────────────────────────────
    secret_leaks = [
        p for p in RELEASE.rglob("*")
        if p.is_file() and p.name in SECRET_FILES
    ]
    if secret_leaks:
        print(f"✗ خلل أمني: {len(secret_leaks)} ملف سرّي في الحزمة")
        for p in secret_leaks[:10]:
            print(f"   - {p.relative_to(RELEASE)}")
        return 5
    print("✓ لا ملفات سرّية في الحزمة (.env / .jwt_secret)")

    # ── 7ج) فحص جاهزية البيئة المدمجة ──────────────────────────────────────
    rt_py = RELEASE / "runtime" / "python.exe"
    if not rt_py.exists():
        print("✗ خلل: runtime\\python.exe غائب — الحزمة لن تعمل على جهاز بلا Python")
        return 6
    rt_files = sum(1 for p in (RELEASE / "runtime").rglob("*") if p.is_file())
    rt_mb = round(
        sum(p.stat().st_size for p in (RELEASE / "runtime").rglob("*") if p.is_file())
        / 1024 / 1024, 1
    )
    print(f"✓ runtime\\python.exe موجود ({rt_files} ملف / {rt_mb} MB)")

    # ── 8) فحص اعتماد المشغّل على مفسّر بايثون ─────────────────────────────
    # الـ exe لا يحتوي بايثون: يبحث عن مفسّر خارجي فيه uvicorn.
    # نطبع تحذيراً واضحاً إن لم يوجد مفسّر صالح على جهاز البناء، حتى لا
    # تُشحَن حزمة يعمل ملفها التنفيذي ثم يفشل فوراً على جهاز العميل.
    _report_python_dependency()

    # ── 8ب) مسحة نهائية: أي .pyc وُلّدت أثناء الفحوص أعلاه ─────────────────
    # فحص الاعتماد يشغّل المفسّر المدمج على حزم الحزمة نفسها، وتلك الحزم
    # تكتب __pycache__ عند الاستيراد. نمسحها بعد الفحص لا قبلها، وإلا
    # بقيت في المثبّت.
    residue = 0
    for cache in list(RELEASE.rglob("__pycache__")):
        if cache.is_dir():
            shutil.rmtree(cache, ignore_errors=True)
            residue += 1
    for pyc in list(RELEASE.rglob("*.py[co]")):
        if pyc.is_file():
            try:
                pyc.unlink()
                residue += 1
            except OSError:
                pass
    if residue:
        print(f"  ✓ مُسحت {residue} مخلفات مولَّدة أثناء الفحص")

    leftovers = [p for p in RELEASE.rglob("*.pyc") if p.is_file()]
    if leftovers:
        print(f"✗ خلل: {len(leftovers)} ملف .pyc ما زال في الحزمة")
        return 7

    total = sum(p.stat().st_size for p in RELEASE.rglob("*") if p.is_file())
    count = sum(1 for p in RELEASE.rglob("*") if p.is_file())
    print(f"\n✓ الحزمة سليمة: {count} ملف / {round(total/1024/1024, 2)} MB")
    print("✓ data\\ معزول وفارغ، ولا ملفات اختبار، ولا أسرار")
    return 0


def _report_python_dependency() -> None:
    """تقرير حالة مفسّر بايثون الذي سيعتمد عليه YAseen ERP.exe."""
    import shutil
    import subprocess

    exe = RELEASE / "YAseen ERP.exe"
    print("\n── اعتماد المشغّل على بايثون ──")
    if not exe.exists():
        print("! YAseen ERP.exe غير موجود في الحزمة — لم يُبنَ بعد")
        return

    try:
        exe_mb = round(exe.stat().st_size / 1024 / 1024, 2)
        print(f"  YAseen ERP.exe: {exe_mb} MB")
        if exe_mb > 20:
            print("  ℹ الحجم كبير نسبياً — قد يكون مبنياً بوضع --onefile مع بايثون مضمّن")
    except Exception:
        pass

    # الترتيب مقصود: البيئة المشحونة أولاً. جهاز العميل لا يملك بايثون
    # في PATH، فإن بدأنا بـ which("python") نُصادق بيئة المطوّر ونطبع
    # «سيعمل» بينما الحزمة قد تكون بلا runtime\\ — وهو أسوأ خطأ ممكن هنا.
    runtime = RELEASE / "runtime" / "python.exe"
    if not runtime.exists():
        print("  ✗ البيئة المدمجة غائبة: runtime\\python.exe")
        print("    جهاز العميل بلا Python لن يُشغّل البرنامج. نفّذ:")
        print("      python tools\\build_runtime.py")
        print("      python package_release.py")
        return

    candidates: list[str] = [str(runtime)]
    which = shutil.which("python")
    if which:
        candidates.append(which)

    usable = None
    # -B يمنع كتابة .pyc. بدون ذلك يُولّد هذا الفحص عشرات الملفات داخل
    # runtime\Lib\site-packages\__pycache__ بعد خطوة التطهير، فتُشحن مع
    # الحزمة بلا فائدة (النسخة الاحتياطية للمفسّر لا تُستخدم) وتُضخّم الحجم.
    # PYTHONDONTWRITEBYTECODE احتياطٌ للنسخ التي تتجاهل -B.
    probe_env = dict(os.environ)
    probe_env["PYTHONDONTWRITEBYTECODE"] = "1"
    for cand in candidates:
        try:
            r = subprocess.run(
                [cand, "-B", "-m", "uvicorn", "--version"],
                capture_output=True,
                timeout=20,
                env=probe_env,
            )
            if r.returncode == 0:
                usable = cand
                break
        except Exception:
            continue

    if usable:
        print(f"  ✓ مفسّر صالح به uvicorn: {usable}")
        if usable == str(runtime):
            print("  ✓ البيئة المدمجة سليمة — لا حاجة إلى تثبيت Python على جهاز العميل.")
        else:
            print("  ! البيئة المدمجة فشلت الفحص؛ اعتُمد مفسّر جهاز البناء (لن يعمل عند العميل).")
    else:
        print("  ✗ تنبيه: لا مفسّر بايثون به uvicorn (لا المدمج ولا المحلي).")
        print("    المشغّل سيعرض رسالة خطأ عند التشغيل. قبل التسليم نفّذ:")
        print("      python -m pip install -r requirements.txt")
        print("    أو أرفق مفسّراً في runtime\\python.exe داخل الحزمة.")


if __name__ == "__main__":
    sys.exit(main())
