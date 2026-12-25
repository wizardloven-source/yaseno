# -*- coding: utf-8 -*-
"""مزامنة الملفات المعدّلة إلى التثبيت القائم D:\\YAseenERP.

لا يمسّ شيئاً تحت data\\ ولا .env ولا server_error.log.
يقارن البصمة قبل النسخ ويطبع تقريراً.
"""
import hashlib
import pathlib
import shutil

SRC = pathlib.Path(r"E:\yaseeno")
DST = pathlib.Path(r"D:\YAseenERP")

FILES = [
    r"core\bootstrap\db_url.py",
    r"core\bootstrap\startup.py",
    r"api_routers\shared\config.py",
    r"core\infrastructure\db\postgres\repositories_invoice.py",
    r"core\infrastructure\db\postgres\repositories_purchase_order.py",
    r"launcher.py",
]


def sha(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


for rel in FILES:
    src = SRC / rel
    dst = DST / rel
    if not src.exists():
        print("MISSING-SRC %s" % rel)
        continue
    dst.parent.mkdir(parents=True, exist_ok=True)
    before = sha(dst) if dst.exists() else "(absent)"
    shutil.copy2(src, dst)
    after = sha(dst)
    same = after == sha(src)
    print("%-64s %s -> %s  %s" % (rel, before[:12], after[:12], "OK" if same else "FAIL"))

# المشغّل التنفيذي المبني
exe_src = SRC / "dist" / "YAseenERP_Launcher.exe"
exe_dst = DST / "YAseen ERP.exe"
print("exe src  %s  %d" % (sha(exe_src)[:16], exe_src.stat().st_size))
shutil.copy2(exe_src, exe_dst)
print("exe dst  %s  %d  %s" % (sha(exe_dst)[:16], exe_dst.stat().st_size,
                              "OK" if sha(exe_dst) == sha(exe_src) else "FAIL"))
