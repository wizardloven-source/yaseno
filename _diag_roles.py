"""تشخيص قراءة-فقط: هل دور admin مزروع؟ يطبع عدّادات فقط، بلا أسرار."""
import os
import sys
from pathlib import Path

root = Path(__file__).resolve().parent


def read_env_url():
    p = root / ".env"
    if not p.exists():
        return ""
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if s.startswith("DATABASE_URL="):
            return s.split("=", 1)[1].strip()
    return ""


url = os.environ.get("DATABASE_URL") or read_env_url()
if not url:
    print("NO DATABASE_URL")
    sys.exit(0)

# نطبع المخطّط والمضيف والمنفذ واسم القاعدة فقط — لا كلمة سر.
try:
    from sqlalchemy.engine import make_url

    u = make_url(url)
    print("scheme=%s host=%s port=%s db=%s user=%s" % (
        u.drivername, u.host, u.port, u.database, u.username))
except Exception as e:
    print("url parse failed: %s" % type(e).__name__)

from sqlalchemy import create_engine, text

eng = create_engine(url, future=True)
with eng.connect() as c:
    for q, label in (
        ("SELECT count(*) FROM roles", "roles_total"),
        ("SELECT count(*) FROM roles WHERE name='admin'", "roles_admin"),
        ("SELECT count(*) FROM roles WHERE name='admin' AND is_active=TRUE", "roles_admin_active"),
        ("SELECT count(*) FROM permissions", "permissions_total"),
        ("SELECT count(*) FROM users", "users_total"),
        ("SELECT count(*) FROM currencies WHERE is_base=TRUE", "base_currency"),
        ("SELECT count(*) FROM settings WHERE key='setup_locked'", "setup_locked_key"),
    ):
        try:
            print("%-22s %s" % (label, c.execute(text(q)).scalar()))
        except Exception as e:
            print("%-22s ERR %s" % (label, type(e).__name__))
    try:
        names = [r[0] for r in c.execute(text("SELECT name FROM roles ORDER BY name"))]
        print("role_names           %s" % (", ".join(names) or "(none)"))
    except Exception as e:
        print("role_names             ERR %s" % type(e).__name__)
