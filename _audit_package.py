# -*- coding: utf-8 -*-
"""تدقيق أمان حزمة التوزيع: أسرار، بصمات مُصرَّفة، ملفات تشخيص، قواعد بيانات."""
import pathlib
import re

PKG = pathlib.Path(r"E:\yaseeno\dist\YAseen_ERP_Release")

SECRET_NAMES = {".env", ".jwt_secret", ".db", "pgpass.conf", "id_rsa"}
TEMP_ROOT_RE = re.compile(r"^_[A-Za-z0-9_]+\.py$")
LOG_NAMES = {"launcher.log", "server_error.log"}

hits = {"secret": [], "compiled": [], "temp_root": [], "db": [], "logs": []}

for p in PKG.rglob("*"):
    if not p.is_file():
        continue
    rel = p.relative_to(PKG).as_posix()
    if p.name in SECRET_NAMES:
        hits["secret"].append(rel)
    if p.suffix.lower() in {".pyc", ".pyo"}:
        hits["compiled"].append(rel)
    if p.parent == PKG and TEMP_ROOT_RE.match(p.name):
        hits["temp_root"].append(rel)
    if p.suffix.lower() in {".db", ".sqlite", ".sqlite3", ".dump", ".sql"}:
        hits["db"].append(rel)
    if p.name in LOG_NAMES:
        hits["logs"].append(rel)

for k, v in hits.items():
    print("%-10s %d %s" % (k, len(v), v[:12]))

# .env.example مقصود (قالب فارغ) — تأكيد أنه ليس .env حقيقي
ex = PKG / ".env.example"
print()
print("package .env present :", (PKG / ".env").exists())
print("package .jwt_secret  :", (PKG / ".jwt_secret").exists())
print(".env.example present :", ex.exists(), ex.stat().st_size if ex.exists() else 0)

# أي مفتاح حقيقي داخل .env.example؟
if ex.exists():
    txt = ex.read_text(encoding="utf-8", errors="replace")
    leak = [ln for ln in txt.splitlines()
            if re.search(r"(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_\-]{20,})", ln)]
    print("hardcoded key-like values in .env.example:", len(leak))
    dbline = [ln.split("=", 1)[1].strip() for ln in txt.splitlines()
              if ln.strip().startswith("DATABASE_URL=")]
    print("DATABASE_URL in example:", dbline[:1])

# ملفات بيانات التشغيل داخل الحزمة
data = PKG / "data"
if data.exists():
    files = [p.relative_to(PKG).as_posix() for p in data.rglob("*") if p.is_file()]
    print("files under data/:", len(files), files[:8])
