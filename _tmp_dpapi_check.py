import json
import os
import pathlib
import shutil
import sys

sys.path.insert(0, r"E:\yaseeno")
from core.security import secret_store as ss

d = pathlib.Path(os.environ["YASEEN_SECRETS_DIR"])
shutil.rmtree(d, ignore_errors=True)
print("scheme:", ss.encryption_scheme())
print("set:", ss.set_secret("ai_provider_key_deepseek_harness", "sk-abcdef123456"))
raw = (d / "secrets.json").read_text(encoding="utf-8")
print("file_is_plaintext:", "sk-abcdef123456" in raw)
print("raw_head:", raw[:90].replace("\n", " "))
print("get:", ss.get_secret("ai_provider_key_deepseek_harness"))
print("has:", ss.has_secret("ai_provider_key_deepseek_harness"))
print("mask:", ss.mask(ss.get_secret("ai_provider_key_deepseek_harness")))
print("names:", ss.list_secret_names())
print("del:", ss.delete_secret("ai_provider_key_deepseek_harness"))
print("after_del:", repr(ss.get_secret("ai_provider_key_deepseek_harness")))

(d / "secrets.json").write_text(
    json.dumps({"ai_provider_key_gpt": "sk-legacy-999"}), encoding="utf-8"
)
print("legacy_read:", ss.get_secret("ai_provider_key_gpt"))
ss.set_secret("ai_provider_key_claude", "sk-ant-1")
print("migrated_raw_has_legacy:", "sk-legacy-999" in (d / "secrets.json").read_text(encoding="utf-8"))
print("both:", ss.get_secret("ai_provider_key_gpt"), ss.get_secret("ai_provider_key_claude"))
shutil.rmtree(d, ignore_errors=True)
