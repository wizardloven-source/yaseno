# -*- coding: utf-8 -*-
"""إصلاح DATABASE_URL في .env للتثبيت القائم (D:\\YAseenERP).

يقرأ الرابط الصالح من .env المستودع، يتحقّق منه، ويكتبه في .env المثبَّت مع
الحفاظ على التعليقات. لا يطبع كلمة المرور إطلاقاً.
"""
import pathlib
import sys
from urllib.parse import urlsplit, urlunsplit

sys.path.insert(0, r"E:\yaseeno")
from core.bootstrap.db_url import mask_url, validate_database_url  # noqa: E402

REPO_ENV = pathlib.Path(r"E:\yaseeno\.env")
INSTALLED_ENV = pathlib.Path(r"D:\YAseenERP\.env")


def read_env(path):
    values = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, _, val = stripped.partition("=")
        values[key.strip()] = val.strip()
    return values


repo_values = read_env(REPO_ENV)
validated = validate_database_url(
    repo_values.get("DATABASE_URL", ""), source="DATABASE_URL (من .env المستودع)"
)
print("repo url ok ->", mask_url(validated))
parts = urlsplit(validated)
print("host=%s port=%s user=%s db=%s" % (parts.hostname, parts.port, parts.username,
                                        (parts.path or "").lstrip("/")))

before = read_env(INSTALLED_ENV).get("DATABASE_URL", "")
print("installed before ->", mask_url(before))

lines = INSTALLED_ENV.read_text(encoding="utf-8").splitlines()
out, updated = [], False
for line in lines:
    if line.strip().startswith("DATABASE_URL"):
        out.append("DATABASE_URL=%s" % validated)
        updated = True
    else:
        out.append(line)
if not updated:
    out.append("DATABASE_URL=%s" % validated)

if out and out[-1] != "":
    out.append("")
INSTALLED_ENV.write_text("\n".join(out) + "\n", encoding="utf-8")

after = read_env(INSTALLED_ENV).get("DATABASE_URL", "")
print("installed after  ->", mask_url(after))
print("MATCH" if after == validated else "MISMATCH")

# إخفاء الرابط في أي مخرجات لاحقة
_ = urlunsplit(parts)
