# -*- coding: utf-8 -*-
"""مزامنة الملفات المعدّلة إلى حزمة الإطلاق dist\\YAseen_ERP_Release.

الحزمة كانت تحمل نسخاً قديمة من core/api_routers، ولا تحتوي db_url.py أصلاً —
فالمثبّت المُعاد بناؤه كان سيشحن المشغّل الجديد مع خادم بلا وحدة التحقق.
"""
import hashlib
import pathlib
import shutil

SRC = pathlib.Path(r"E:\yaseeno")
DST = pathlib.Path(r"E:\yaseeno\dist\YAseen_ERP_Release")

FILES = [
    r"core\bootstrap\db_url.py",
    r"core\bootstrap\startup.py",
    r"api_routers\shared\config.py",
    r"core\infrastructure\db\postgres\repositories_invoice.py",
    r"core\infrastructure\db\postgres\repositories_purchase_order.py",
    r"launcher.py",
]


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


for rel in FILES:
    s = SRC / rel
    d = DST / rel
    d.parent.mkdir(parents=True, exist_ok=True)
    before = sha(d)[:12] if d.exists() else "(absent)"
    shutil.copy2(s, d)
    print("%-64s %s -> %s  %s" % (rel, before, sha(d)[:12],
                                  "OK" if sha(d) == sha(s) else "FAIL"))

# importlib: تأكيد أن الوحدة الجديدة قابلة للاستيراد داخل الحزمة
import subprocess
import sys

code = (
    "import sys; sys.path.insert(0, r'E:\\yaseeno\\dist\\YAseen_ERP_Release');"
    "from core.bootstrap.db_url import validate_database_url, mask_url;"
    "print('import ok ->', mask_url('postgresql://u:pw@h:5432/d'))"
)
r = subprocess.run([sys.executable, "-X", "utf8", "-B", "-c", code],
                   capture_output=True, text=True)
print("release import rc=%s: %s %s" % (r.returncode, r.stdout.strip(), r.stderr.strip()[:200]))
