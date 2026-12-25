"""Extract embedded Dart source texts from a Flutter kernel .dill file.

The Dill format stores each Source as a UTF-8 byte sequence. We do not need a
full parser: we scan for the UTF-8 marker that precedes a source and slice the
declared length. This is a read-only recovery tool.
"""
import io
import re
import sys
import json
import pathlib

DILL = pathlib.Path(
    r"E:\yaseeno\frontend\.dart_tool\flutter_build"
    r"\16fa6efb8e6642a436bbf2b627e60205\app.dill"
)
OUT = pathlib.Path(r"E:\yaseeno\_recovered")
OUT.mkdir(exist_ok=True)

TARGETS = [
    "general_ledger_screen.dart",
    "item_stock_card_screen.dart",
    "invoice_detail_screen.dart",
    "payroll_run_detail_screen.dart",
    "pos_cart_screen.dart",
    "trial_balance_screen.dart",
    "pdf_purchase_order_service.dart",
]

data = DILL.read_bytes()
print("dill size:", len(data))

# Strategy: the URI string of each library appears as a plain UTF-8 string in
# the dill. Right after the URI, the source bytes of that library's main file
# are stored. Locate every target URI, then from its end scan forward for the
# first occurrence of a plausible source start and take a long slice.
results = {}
for name in TARGETS:
    needle = f"package:ya_seen_erp_flutter/".encode()
    # find all occurrences of the basename as a library uri tail
    basename = name.encode()
    idxs = [m.start() for m in re.finditer(re.escape(basename), data)]
    print(f"{name}: {len(idxs)} uri hits")
    results[name] = idxs

# Persist indices so the next step (parsing) can be done incrementally.
(OUT / "indices.json").write_text(
    json.dumps({k: v[:40] for k, v in results.items()}, indent=1), encoding="utf-8"
)
print("wrote indices.json")
