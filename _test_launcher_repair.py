# -*- coding: utf-8 -*-
"""اختبار مسار إصلاح DATABASE_URL في المشغّل على مجلد مؤقت."""
import importlib.util
import pathlib
import sys
import tempfile

sys.path.insert(0, r"E:\yaseeno")

spec = importlib.util.spec_from_file_location("launcher_mod", r"E:\yaseeno\launcher.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

tmp = pathlib.Path(tempfile.mkdtemp(prefix="yaseen_repair_"))
env_file = tmp / ".env"
env_file.write_text(
    "DATABASE_URL=__DATABASE_URL__\nENABLE_AUTH=true\nSEED_DATA=true\n", encoding="utf-8"
)

mod._env_path = lambda: env_file  # type: ignore[assignment]

print("usable before ->", mod.database_url_usable("__DATABASE_URL__"))
print("usable after  ->", mod.database_url_usable(
    "postgresql://postgres:pw@localhost:5432/erpya"))

# كلمة المرور الافتراضية ناجحة على هذا الجهاز (PG مثبّت ويعمل)
ok = mod.repair_database_url()
print("repair returned ->", ok)

values = mod.read_env_file()
url = values.get("DATABASE_URL", "")
print("url stored ->", mod._mask_url(url))
print("is usable ->", mod.database_url_usable(url))
print("SEED_DATA preserved ->", values.get("SEED_DATA"))
print("ENABLE_AUTH preserved ->", values.get("ENABLE_AUTH"))

# رابط عامل صالح لا يُلمس (نفس الدالة تعيد True بلا كتابة)
before_mtime = env_file.stat().st_mtime_ns
again = mod.repair_database_url()
print("second call ->", again, "| unchanged:",
      env_file.stat().st_mtime_ns == before_mtime)
