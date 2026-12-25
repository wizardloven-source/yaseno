import re
import pathlib

p = pathlib.Path(r"D:\YAseenERP\.env")
raw = p.read_text(encoding="utf-8", errors="replace")
for line in raw.splitlines():
    s = line.strip()
    if s.startswith("DATABASE_URL"):
        val = s.split("=", 1)[1].strip()
        print("len=%d placeholder=%s" % (len(val), val == "__DATABASE_URL__"))
        print("masked=%s" % re.sub(r"(//[^:]+:)([^@]*)@", r"\1***@", val))

print("--- connectivity test with project url ---")
proj = pathlib.Path(r"E:\yaseeno\.env").read_text(encoding="utf-8", errors="replace")
u = ""
for line in proj.splitlines():
    if line.strip().startswith("DATABASE_URL"):
        u = line.split("=", 1)[1].strip()
from urllib.parse import urlsplit, unquote
sp = urlsplit(u)
print("host=%s port=%s user=%s pwlen=%d db=%s" % (sp.hostname, sp.port, sp.username, len(sp.password or ""), sp.path.lstrip("/")))
try:
    import psycopg
    conn = psycopg.connect(host=sp.hostname, port=sp.port, user=sp.username,
                           password=unquote(sp.password or ""), dbname=sp.path.lstrip("/"),
                           connect_timeout=8)
    conn.close()
    print("CONNECT OK (project credentials)")
except Exception as e:
    print("CONNECT FAIL: %s" % str(e).splitlines()[0][:200])
