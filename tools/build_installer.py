# -*- coding: utf-8 -*-
"""
بناء مثبّت YAseen ERP لسطح مكتب ويندوز (ملف .exe واحد للعميل).

    python tools\\build_installer.py            # بناء كامل
    python tools\\build_installer.py --check    # فحص المتطلبات فقط

يفترض السكربت أن حزمة الإطلاق جاهزة في dist\\YAseen_ERP_Release
(يُنشئها package_release.py). إن لم تكن موجودة يشرح كيف يُنشئها بدل
أن يفشل بخطأ غامض من المترجم.

الخروج:
    0 = نجح البناء
    1 = فشل البناء
    2 = متطلب ناقص (Inno Setup أو الحزمة)
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ISS = ROOT / "installer" / "YAseenERP.iss"
RELEASE_DIR = ROOT / "dist" / "YAseen_ERP_Release"
DIST = ROOT / "dist"

APP_VERSION = "3.0.0"
OUTPUT_NAME = "YAseen_ERP_Setup_%s_x64.exe" % APP_VERSION

#: مواقع ISCC.exe المعتادة، بالترتيب. التثبيت لكل مستخدم (%%LOCALAPPDATA%%)
#: هو الافتراضي منذ Inno Setup 6، لذا يأتي أولاً.
ISCC_CANDIDATES = (
    Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Inno Setup 7" / "ISCC.exe",
    Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Inno Setup 6" / "ISCC.exe",
    Path(r"C:\Program Files\Inno Setup 7") / "ISCC.exe",
    Path(r"C:\Program Files (x86)\Inno Setup 7") / "ISCC.exe",
    Path(r"C:\Program Files\Inno Setup 6") / "ISCC.exe",
    Path(r"C:\Program Files (x86)\Inno Setup 6") / "ISCC.exe",
)


def find_iscc() -> Path | None:
    """العثور على مترجم Inno Setup."""
    for p in ISCC_CANDIDATES:
        if p.is_file():
            return p
    found = shutil.which("ISCC") or shutil.which("iscc")
    return Path(found) if found else None


def _human(n: int) -> str:
    return "%.1f م.ب" % (n / 1024 / 1024)


def check_requirements() -> tuple[bool, list[str]]:
    """
    فحص المتطلبات قبل البناء.

    الرسائل بالعربية وكاملة: المستخدم قد لا يكون مطوّراً، و«الملف غير
    موجود» لا تخبره أنه يحتاج تثبيت برنامج بضغطة زر.
    """
    problems: list[str] = []

    iscc = find_iscc()
    if iscc is None:
        problems.append(
            "مترجم Inno Setup غير مثبَّت.\n"
            "   المطلوب: Inno Setup 6 أو 7 (مجاني).\n"
            "   التنزيل: https://jrsoftware.org/isdl.php\n"
            "   أو من الطرفية:  winget install --id JRSoftware.InnoSetup.7 -e"
        )

    if not ISS.is_file():
        problems.append(
            "ملف تعريف المثبّت مفقود:\n   %s" % ISS
        )

    if not RELEASE_DIR.is_dir():
        problems.append(
            "حزمة الإطلاق غير جاهزة:\n   %s\n"
            "   أنشئها أولاً:  python package_release.py" % RELEASE_DIR
        )
    else:
        exe = RELEASE_DIR / ("YAseen ERP.exe" if os.name == "nt" else "")
        if os.name == "nt" and not exe.is_file():
            problems.append(
                "ملف الواجهة التنفيذي مفقود داخل الحزمة:\n   %s" % exe
            )
        # البيئة المدمجة شرط «يعمل بلا Python»
        if not (RELEASE_DIR / "runtime" / "python.exe").is_file():
            problems.append(
                "البيئة المدمجة غير مشحونة في الحزمة:\n   %s\n"
                "   أنشئها:  python tools\\build_runtime.py\n"
                "   ثم:      python package_release.py"
                % (RELEASE_DIR / "runtime" / "python.exe")
            )

    return (not problems, problems)


def build() -> int:
    """تشغيل ISCC وبناء المثبّت."""
    iscc = find_iscc()
    assert iscc is not None

    out = DIST / OUTPUT_NAME
    if out.exists():
        try:
            out.unlink()
            print("• أُزيل المثبّت السابق")
        except OSError as e:
            print("✗ تعذّر حذف المثبّت السابق (قد يكون مفتوحاً): %s" % e)
            return 1

    print("\n=== بناء مثبّت YAseen ERP %s ===" % APP_VERSION)
    print("المترجم: %s" % iscc)
    print("الملف:   %s" % ISS)
    print("الخرج:   %s\n" % out)

    started = time.time()
    cmd = [str(iscc), "/Qp", str(ISS)]
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
            timeout=3600,
        )
    except subprocess.TimeoutExpired:
        print("✗ تجاوز البناء ساعة كاملة — أُوقف.")
        return 1
    except OSError as e:
        print("✗ تعذّر تشغيل المترجم: %s" % e)
        return 1

    output = (proc.stdout or "").strip()
    if output:
        print(output)

    if proc.returncode != 0:
        print("\n✗ فشل البناء (رمز %d)." % proc.returncode)
        print("   اقرأ الرسائل أعلاه — عادةً مسار مفقود أو خطأ صياغة في .iss.")
        return 1

    if not out.is_file():
        print("\n✗ المترجم أعاد النجاح لكن الملف غير موجود: %s" % out)
        return 1

    size = out.stat().st_size
    print("\n✓ نجح البناء في %.1f ثانية" % (time.time() - started))
    print("  الملف: %s" % out)
    print("  الحجم: %s (%s بايت)" % (_human(size), format(size, ",")))
    print("\n  التثبيت بصلاحيات مسؤول (المسار الافتراضي Program Files).")
    print("  بدونه: /CURRENTUSER إلى %%LOCALAPPDATA%%\\Programs — بلا خدمة PostgreSQL نظامية.")
    print("  التوقيع الرقمي غير مُفعّل — SmartScreen سيعرض تحذيراً حتى تُضاف شهادة.")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="بناء مثبّت YAseen ERP")
    ap.add_argument("--check", action="store_true", help="فحص المتطلبات فقط")
    args = ap.parse_args()

    ok, problems = check_requirements()
    if not ok:
        print("\n✗ لا يمكن البناء — متطلبات ناقصة:\n")
        for i, p in enumerate(problems, 1):
            print("%d) %s\n" % (i, p))
        return 2

    iscc = find_iscc()
    print("✓ المتطلبات مكتملة")
    print("  المترجم: %s" % iscc)
    if args.check:
        return 0
    return build()


if __name__ == "__main__":
    sys.exit(main())
