# -*- coding: utf-8 -*-
"""
build_runtime.py — بناء بيئة Python مدمجة معزولة في runtime\\ لحزمة البيع.

الهدف: ألا يعتمد التطبيق على Python المثبَّت في الجهاز ولا على PATH إطلاقاً.

الطريقة:
  1) تنزيل Python «embeddable» الرسمي (zip) ومطابق لإصدار مفسّر البناء،
     لأن حزم psycopg/cryptography تحمل ملفات .pyd مرتبطة بـ ABI محدد.
  2) استخراجه في runtime\\.
  3) تثبيت حزم requirements.txt **بمفسّر البناء** عبر pip --target داخل
     runtime\\Lib\\site-packages — أسهل وأكثر موثوقية من bootstrap pip
     داخل التوزيعة المدمجة، ويضمن توافق ABI.
  4) تفعيل site-packages في pythonXX._pth (التوزيعة المدمجة تعطّل site
     افتراضياً، فبدون هذه الخطوة لا تُرى الحزم إطلاقاً).
  5) تحقّق فعلي: runtime\\python.exe -m uvicorn --version

استخدام:
  python tools\\build_runtime.py [--force] [--keep-cache]
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

ROOT = Path(__file__).resolve().parent.parent
RUNTIME = ROOT / "runtime"
REQUIREMENTS = ROOT / "requirements.txt"

# حزم لا يجوز تضمينها في نسخة البيع (أدوات تطوير/بناء).
DEV_ONLY = {
    "pyinstaller",
    "pyinstaller-hooks-contrib",
    "pytest",
    "black",
    "ruff",
    "mypy",
    "flake8",
    "ipython",
}


def log(msg: str) -> None:
    print(msg, flush=True)


def build_python_version() -> str:
    """إصدار Python الحالي بصيغة X.Y.Z — يجب أن يطابق التوزيعة المدمجة."""
    return "%d.%d.%d" % sys.version_info[:3]


def embed_url(version: str) -> str:
    return (
        "https://www.python.org/ftp/python/%s/python-%s-embed-amd64.zip"
        % (version, version)
    )


def download(url: str, dest: Path) -> None:
    log("  تنزيل %s" % url)
    req = urllib.request.Request(url, headers={"User-Agent": "YAseenERP-build/1.0"})
    with urllib.request.urlopen(req, timeout=120) as resp:
        total = int(resp.headers.get("Content-Length") or 0)
        got = 0
        with dest.open("wb") as fh:
            while True:
                chunk = resp.read(256 * 1024)
                if not chunk:
                    break
                fh.write(chunk)
                got += len(chunk)
                if total:
                    pct = got * 100 // total
                    sys.stdout.write(
                        "\r    %3d%%  %.1f / %.1f MB" % (pct, got / 1048576, total / 1048576)
                    )
                    sys.stdout.flush()
        sys.stdout.write("\r    تم: %.1f MB\n" % (got / 1048576))


def enable_site_packages(runtime: Path) -> None:
    """
    تشغيل site-packages في التوزيعة المدمجة.

    ملف pythonXX._pth يعطّل site افتراضياً. بدونه لا يرى المفسّر
    Lib\\site-packages فيفشل `import uvicorn` رغم وجود الحزم على القرص.
    """
    major, minor = sys.version_info[:2]
    pth = runtime / ("python%d%d._pth" % (major, minor))
    if not pth.exists():
        # التوزيعات الأحدث قد تستخدم اسماً مختلفاً؛ نبحث عن أي *. _pth
        cands = sorted(runtime.glob("python*._pth"))
        if not cands:
            raise RuntimeError("لم يُعثر على ملف ._pth في التوزيعة المدمجة")
        pth = cands[0]

    lines = pth.read_text(encoding="utf-8", errors="replace").splitlines()
    out: list[str] = []
    seen_pkgs = False
    seen_site = False
    for ln in lines:
        s = ln.strip()
        if s in ("#import site", "import site"):
            seen_site = True
            out.append("import site")
            continue
        if s.replace("\\", "/").rstrip("/") == "Lib/site-packages":
            seen_pkgs = True
        out.append(ln)
    if not seen_pkgs:
        out.append("Lib\\site-packages")
    if not seen_site:
        out.append("import site")
    pth.write_text("\n".join(out) + "\n", encoding="utf-8")
    log("  فُعِّل site-packages في %s" % pth.name)


def install_packages(target: Path) -> None:
    """تثبيت حزم الخادم في مجلد الهدف بمفسّر البناء (توافق ABI مضمون)."""
    target.mkdir(parents=True, exist_ok=True)
    cmd = [
        sys.executable,
        "-m",
        "pip",
        "install",
        "--upgrade",
        "--no-warn-script-location",
        "--disable-pip-version-check",
        "--only-binary=:all:",
        "--target",
        str(target),
        "-r",
        str(REQUIREMENTS),
    ]
    log("  تثبيت الحزم (~1–3 دقائق)...")
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    tail = [ln for ln in (proc.stdout or "").splitlines() if ln.strip()][-6:]
    for ln in tail:
        log("    " + ln)
    if proc.returncode != 0:
        raise RuntimeError(
            "فشل تثبيت الحزم rc=%s\n%s" % (proc.returncode, (proc.stderr or "")[-2500:])
        )


def prune_dev_packages(target: Path) -> int:
    """حذف أي حزمة تطوير تسلّلت إلى site-packages."""
    removed = 0
    for entry in list(target.iterdir()):
        name = entry.name.lower().split("-")[0]
        if name in DEV_ONLY:
            try:
                if entry.is_dir():
                    shutil.rmtree(entry, ignore_errors=True)
                else:
                    entry.unlink()
                removed += 1
            except Exception:
                pass
    return removed


def verify(runtime: Path) -> bool:
    """تحقّق فعلي بأن المفسّر المدمج يستورد الخادم فعلاً."""
    py = runtime / "python.exe"
    if not py.exists():
        log("  ✗ runtime\\python.exe مفقود")
        return False
    ok = True
    checks = [
        ("إصدار المفسّر", [str(py), "-c", "import sys;print(sys.version.split()[0])"]),
        ("uvicorn", [str(py), "-m", "uvicorn", "--version"]),
        ("fastapi", [str(py), "-c", "import fastapi;print(fastapi.__version__)"]),
        ("sqlalchemy", [str(py), "-c", "import sqlalchemy;print(sqlalchemy.__version__)"]),
        ("psycopg", [str(py), "-c", "import psycopg;print(psycopg.__version__)"]),
        ("pydantic", [str(py), "-c", "import pydantic;print(pydantic.VERSION)"]),
        ("jose", [str(py), "-c", "import jose;print('ok')"]),
        ("passlib", [str(py), "-c", "import passlib;print(passlib.__version__)"]),
        ("openpyxl", [str(py), "-c", "import openpyxl;print(openpyxl.__version__)"]),
        ("reportlab", [str(py), "-c", "import reportlab;print(reportlab.Version)"]),
    ]
    for label, cmd in checks:
        try:
            r = subprocess.run(cmd, capture_output=True, text=True,
                               encoding="utf-8", errors="replace", timeout=60)
            val = (r.stdout or "").strip().splitlines()
            if r.returncode == 0:
                log("  ✓ %-14s %s" % (label, val[0] if val else ""))
            else:
                log("  ✗ %-14s %s" % (label, (r.stderr or "").strip()[:160]))
                ok = False
        except Exception as exc:
            log("  ✗ %-14s %s" % (label, exc))
            ok = False
    return ok


def dir_size(path: Path) -> int:
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--force", action="store_true", help="أعد البناء من الصفر")
    ap.add_argument("--keep-cache", action="store_true", help="أبقِ ملف zip المنزَّل")
    args = ap.parse_args()

    version = build_python_version()
    log("=" * 66)
    log("بناء بيئة Python مدمجة — YAseen ERP")
    log("  مفسّر البناء : %s" % sys.executable)
    log("  الإصدار      : Python %s (embeddable amd64)" % version)
    log("  الهدف        : %s" % RUNTIME)
    log("=" * 66)

    if RUNTIME.exists() and not args.force:
        log("\n[runtime موجودة مسبقاً — استخدم --force لإعادة البناء]")
        ok = verify(RUNTIME)
        return 0 if ok else 1

    cache = ROOT / ".cache"
    cache.mkdir(exist_ok=True)
    zip_path = cache / ("python-%s-embed-amd64.zip" % version)

    if not zip_path.exists():
        log("\n[1/5] تنزيل التوزيعة المدمجة")
        download(embed_url(version), zip_path)
    else:
        log("\n[1/5] ملف مؤقت موجود: %s" % zip_path.name)

    log("\n[2/5] استخراج إلى runtime\\")
    if RUNTIME.exists():
        shutil.rmtree(RUNTIME)
    RUNTIME.mkdir(parents=True)
    with zipfile.ZipFile(zip_path) as zf:
        zf.extractall(RUNTIME)
    log("  استُخرجت %d ملفات" % len(list(RUNTIME.rglob('*'))))

    log("\n[3/5] تفعيل site-packages")
    enable_site_packages(RUNTIME)

    log("\n[4/5] تثبيت حزم الخادم")
    install_packages(RUNTIME / "Lib" / "site-packages")
    pruned = prune_dev_packages(RUNTIME / "Lib" / "site-packages")
    if pruned:
        log("  حُذفت %d حزمة تطوير" % pruned)

    log("\n[5/5] تحقّق فعلي")
    ok = verify(RUNTIME)

    if not zip_path.name.startswith(".keep") and not args.keep_cache:
        try:
            zip_path.unlink()
        except Exception:
            pass

    size = dir_size(RUNTIME)
    log("\n" + "=" * 66)
    log("حجم runtime: %.1f م.ب (%d ملف)" % (size / 1048576, len(list(RUNTIME.rglob('*')))))
    log("النتيجة: %s" % ("نجح — البيئة المدمجة جاهزة" if ok else "فشل — راجع الأخطاء أعلاه"))
    log("=" * 66)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
