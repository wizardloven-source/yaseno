"""Phase 0.8 -- Dart <-> FastAPI contract boundaries.

The 0.2 defect class was: a Dart request body carried a field the server
never declared, and Pydantic silently ignored it. HTTP returned 201 and
the value vanished. This module fails when that recurs.

It reads the server contract from the OpenAPI schema (authoritative and
version-independent) and the client contract from the Dart sources.
"""
import io, re, sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
DART_ROOT = ROOT / "frontend" / "lib"

_WRITE = ("POST", "PUT", "PATCH")
_KEY = re.compile(r"['\"]([A-Za-z_]\w*)['\"]\s*:")
_CALL = re.compile(r"\.(post|put|patch)\(\s*'([^']+)'")


def _normalise(path: str) -> str:
    path = path.split("?")[0]
    path = re.sub(r"\$\{[^}]+\}", "{}", path)
    path = re.sub(r"\$([A-Za-z_]\w*)", "{}", path)
    path = re.sub(r"\{[^}]+\}", "{}", path)
    if not path.startswith("/api"):
        path = "/api" + path
    return path


def _server_bodies():
    from api import app
    spec = app.openapi()
    schemas = spec.get("components", {}).get("schemas", {})

    def props(op):
        schema = ((op or {}).get("requestBody") or {}).get("content", {}) \
            .get("application/json", {}).get("schema", {})
        if "$ref" in schema:
            schema = schemas.get(schema["$ref"].split("/")[-1], {})
        return set((schema.get("properties") or {}).keys())

    out = {}
    for p, ops in spec.get("paths", {}).items():
        for verb, op in ops.items():
            if verb.upper() in _WRITE:
                out[(verb.upper(), p)] = props(op)
    return out


def _dart_bodies():
    out = []
    for f in sorted(DART_ROOT.rglob("*.dart")):
        lines = f.read_text(encoding="utf-8", errors="replace").splitlines()
        for i, line in enumerate(lines):
            m = _CALL.search(line)
            if not m:
                continue
            verb, path = m.group(1).upper(), _normalise(m.group(2))
            keys, started = set(), False
            for j in range(i, min(i + 18, len(lines))):
                s = lines[j]
                if "data:" in s:
                    # `data: someVariable` is not an inline literal, so its
                    # keys are unknown here. Counting keys from the following
                    # method invented two phantom mismatches.
                    if not s.rstrip().endswith("{"):
                        break
                    started = True
                if started:
                    keys |= set(_KEY.findall(s))
                if started and ("})" in s or "});" in s):
                    break
            if keys:
                out.append((verb, path, keys, f.name, i + 1))
    return out


# Endpoints that deliberately accept a raw dict body (`request: dict`), so
# OpenAPI declares no properties and any key is valid. Each entry carries its
# reason: an unexplained allowlist is just a deferred bug.
RAW_DICT_ENDPOINTS = {
    ("POST", "/api/auth/refresh"): "auth.py:100 refresh_token(request: dict)",
    ("POST", "/api/auth/change-password"): "auth.py:217 request: dict",
    ("POST", "/api/auth/logout"): "auth.py:187 logout(request: dict = None)",
}


def _mismatches():
    server = _server_bodies()
    bad = []
    for verb, path, keys, fname, line in _dart_bodies():
        if (verb, path) in RAW_DICT_ENDPOINTS:
            continue
        cands = [k for k in server if k[0] == verb and k[1] == path]
        if not cands:
            continue
        allowed = set()
        for c in cands:
            allowed |= server[c]
        extra = sorted(keys - allowed)
        if extra:
            bad.append((verb, path, fname, line, extra))
    return bad


def test_contract_all_fields_match():
    """Every field a Dart request body sends is declared by the server."""
    bad = _mismatches()
    assert not bad, "undeclared fields sent by the client:\n" + "\n".join(
        f"  {v} {p} [{f}:{l}] extra={e}" for v, p, f, l, e in bad)


def test_contract_detects_missing_field():
    """The checker must FLAG a planted violation -- not merely do arithmetic.

    Guards against lesson 17: a test that passes because it inspected
    nothing. Feeds the real machinery a synthetic Dart call carrying an
    undeclared camelCase key -- the exact 0.2 shape -- and requires it
    to be reported.
    """
    import core.tests.test_contract_boundaries as self_mod
    server = _server_bodies()
    verb, path = next(k for k in server
                      if k[0] == "POST" and k[1].endswith("/journal-entries"))
    planted = (verb, path, {"transactionType"}, "planted_probe.dart", 1)
    original = self_mod._dart_bodies
    self_mod._dart_bodies = lambda: [planted]
    try:
        bad = _mismatches()
    finally:
        self_mod._dart_bodies = original
    assert any("transactionType" in b[4] for b in bad), (
        "checker did not flag a planted undeclared field -- it is not testing")


def test_no_duplicate_post_handler():
    """0.7: exactly one PostJournalEntryHandler definition exists."""
    from pathlib import Path as P
    hits = []
    for base in ("core", "api_routers"):
        for f in (ROOT / base).rglob("*.py"):
            hits += re.findall(r"^class PostJournalEntryHandler\b",
                               f.read_text(encoding="utf-8", errors="replace"),
                               re.M)
    assert len(hits) == 1, f"expected 1 PostJournalEntryHandler, found {len(hits)}"


def test_journal_entry_dto_has_no_dead_fields():
    """0.2: the response DTO must carry what the entity stores."""
    from core.application.accounting.dtos import JournalEntryResponseDTO as D
    fields = set(D.__dataclass_fields__)
    assert "transaction_type" in fields and "reference" in fields
    assert "notes" not in fields, "notes has no column and no entity field"
