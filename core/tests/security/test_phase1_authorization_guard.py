"""Phase 1 authorization guards (P0-01..P0-07).

WHY THIS FILE IS PURELY STATIC
-----------------------------
Importing any router pulls in ``api_routers.shared`` -> ``bootstrap``, which
performs heavy work at import time. Measured on this machine:

    import core.bootstrap.config      -> 23.6 s
    import api_routers.shared.config  -> > 30 s (does not return)

A test that imports the app therefore cannot run in CI. Everything here is
therefore a source-level (AST) assertion, which is also a better guard: it
needs no database, no server, and no JWT secret.

WHAT IS ASSERTED
----------------
1. Every POST/PUT/PATCH/DELETE route requires authentication.
2. Every permission-gated route is fail-CLOSED, so a missing UserContext is
   DENIED rather than allowed through.
3. The specific P0 routes carry the expected permission names.
4. A ratchet: the number of authenticated-but-unpermissioned routes may only
   shrink (see AUTHORIZATION_DEBT_BASELINE).
5. P0-01 / P0-02 / P0-06 configuration guards are present in source.

Fail-open vs fail-closed
------------------------
    if _ctx and not _ctx.has_permission(p):   FAIL-OPEN  (bug)
    if not (_ctx and _ctx.has_permission(p)):  FAIL-CLOSED (correct)

``_ctx and ...`` short-circuits on a ``None`` context, so the guard is skipped
entirely and the request is allowed. The fail-closed form denies.
"""

import ast
import io
import re
import tokenize
from functools import lru_cache
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[3]
ROUTERS_DIR = PROJECT_ROOT / "api_routers"

# Routes that are public by design. NOTE: routers in this codebase declare
# paths inconsistently -- some relative ("/login"), some absolute
# ("/api/funds"), because some are mounted with a prefix and some are not.
# Both spellings must be listed.
PUBLIC_ROUTES = frozenset({
    "/login", "/refresh", "/logout",
    "/api/auth/login", "/api/auth/refresh", "/api/auth/logout",
    "/api/docs", "/openapi.json", "/redoc",
})

# Unauthenticated liveness probe. NOTE: "/api/health/db" is deliberately NOT
# exempt -- P0-06 requires it to be authenticated.
PUBLIC_PREFIXES = ("/api/health")

MUTATING_METHODS = {"POST", "PUT", "PATCH", "DELETE"}

# Routes that are authenticated but intentionally have NO permission gate,
# because they act only on the caller's own data. They are excluded from the
# authorization-debt count -- but the exclusion is not taken on trust:
# test_notification_read_routes_are_scoped_to_the_caller asserts that each of
# these still filters on the caller's user id, and fails if that filter is
# ever removed. Gating them would break the notification bell for every
# non-admin user.
SELF_SCOPED_ROUTES = frozenset({
    "/api/notifications/{notif_id}/read",
    "/api/notifications/read-all",
    # Self-service: a user changing their OWN password must not require a
    # permission, or nobody without settings.manage_users could ever rotate
    # their password. Safe because it verifies the caller's current password
    # and writes only that user's hash -- asserted by
    # test_change_password_is_scoped_to_the_caller().
    "/change-password",
})

# Read routes that are authenticated but intentionally have NO permission gate
# because they return only the CALLER's own data. Excluded from the read
# ratchet, and justified by test_permissions_me_is_scoped_to_the_caller().
SELF_SCOPED_READS = frozenset({
    "/api/permissions/me",
})

# Tokens that indicate a route is behind authentication.
AUTH_TOKENS = (
    "get_current_user",
    "get_current_user_context",
    "get_user_context",
    "current_user",
    "require_permission",
)

# Tokens that indicate a route applies a permission gate.
#
# Three idioms are in use in this codebase:
#   1. require_permission("x")  -- FastAPI dependency, fail-closed by
#      construction, used in settings.py / accounting.py / workflows.py
#   2. has_permission(...)      -- inline guard, used in funds/customers
#   3. _check_perm(...) / _require(...) -- the router's own fail-closed
#      helper, used across api_routers/sales_cycle/* and pos/*
#
# NOTE: idiom 3 was initially missing from this list, which made ~30 already
# protected routes look like debt. When adding a new gate idiom, add it here
# too, or the debt ratchet silently over-reports.
GATE_TOKENS = (
    "has_permission(",
    "_require(",
    "require_permission(",
    "_check_perm(",
)

# Fail-closed guard form.
FAIL_CLOSED = "if not (_ctx and "
# Fail-open guard form.
FAIL_OPEN = "if _ctx and not "

# Number of mutating routes that are authenticated but have no permission
# gate. This is real, known authorization debt: any logged-in user can call
# them (e.g. a read-only clerk invoking DELETE /api/...). It is a privilege
# escalation risk, but strictly less severe than the fail-open bug, which was
# reachable without any permission context at all.
#
# Tracked as a RATCHET. The test fails if this count INCREASES and passes
# whenever it drops. Lower this number as routers are hardened.
#
# ---------------------------------------------------------------------------
# Hard gate: every mutating route must be permission-gated.
#
# AUTHORIZATION_DEBT_BASELINE is 0: the whole codebase has been hardened, so
# this is a hard gate, not a ratchet with headroom. Any new mutating route
# added without a permission check fails the build.
#
# The only ungated routes left are SELF_SCOPED_ROUTES (the caller's own
# notifications, and changing one's own password), each backed by a test that
# asserts the scoping still holds.
#
# How it got to 0, in order:
#   settings.py 30 | workflows.py 18 | centers.py 9 | inventory.py 8
#   | payments.py 5 | google_sync.py 5 | invoices.py 4 | reconciliation.py 4
#   | reports.py 4 | customers.py 2 | purchasing.py 2 | products.py 1
#   | onboarding.py 1
#
# Two corrections made along the way, both of which had inflated the count:
#   * 30 routes in sales_cycle/* and pos/* were already gated through the
#     `_check_perm(...)` helper, but that idiom was missing from GATE_TOKENS,
#     so they were miscounted as debt.
#   * the opening count of 126 was therefore overstated; the real figure at
#     that point was 46.
#
# WHO holds a permission is the application buyer's decision, made in
# Settings -> Roles (GET /api/permissions + PUT /api/roles with
# permission_ids). The grants in seed.py are only initial defaults, written
# once when a role is first created -- see `if not accountant_role:`.
AUTHORIZATION_DEBT_BASELINE = 0

# ---------------------------------------------------------------------------
# Read surface: GET routes are invisible to the mutating-route tests, yet a
# read can exfiltrate just as effectively as a write.
#
# Sensitive reads (audit log, GL account statement, cash balance/ledger, trial
# balance, reconciliations, supplier statement, opening balances) are ALL now
# gated -- enforced by test_sensitive_reads_are_permission_gated.
#
# 80 of 111 GET routes still have authentication but no permission gate. That
# is deliberate and tracked, not forgotten: closing it needs a per-module
# decision on who may read what, which is a product call. This ratchet
# prevents the number from growing.
READ_AUTHORIZATION_DEBT_BASELINE = 80


def _router_files():
    if not ROUTERS_DIR.is_dir():
        return []
    return sorted(ROUTERS_DIR.rglob("*.py"))


def _iter_routes():
    """Yield (file, path, method, decorator_lineno, func_node) for every route.

    Uses ``ast`` rather than importing, so the test needs no database, no
    server, and no JWT secret.
    """
    for file in _router_files():
        try:
            tree = ast.parse(file.read_text(encoding="utf-8", errors="replace"))
        except SyntaxError:  # pragma: no cover - defensive
            continue
        for node in ast.walk(tree):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for dec in node.decorator_list:
                if not isinstance(dec, ast.Call):
                    continue
                func = dec.func
                if not (isinstance(func, ast.Attribute)
                        and isinstance(func.value, ast.Name)
                        and func.value.id == "router"):
                    continue
                if func.attr.upper() not in MUTATING_METHODS:
                    continue
                if not dec.args or not isinstance(dec.args[0], ast.Constant):
                    continue
                path = dec.args[0].value
                if not isinstance(path, str):
                    continue
                # Route strings are inconsistently indented here,
                # e.g. " /api/funds/{id}". Normalise before matching.
                yield file, path.strip(), func.attr.upper(), dec.lineno, node


def _is_public(path: str) -> bool:
    if path in PUBLIC_ROUTES:
        return True
    # Only the bare liveness probe is public; /api/health/db must be guarded.
    return path == "/api/health" or path.startswith("/api/health/live")


def _rel(file: Path, lineno: int) -> str:
    return "%s:%s" % (file.relative_to(PROJECT_ROOT), lineno)


@lru_cache(maxsize=None)
def _strip(token_kinds, file: Path):
    """Lines with the given token kinds blanked out (spaces only).

    Preserves line numbers and column positions. See _code_lines() for why
    blanking is per-character rather than per-line.
    """
    source = file.read_text(encoding="utf-8", errors="replace")
    lines = source.splitlines()
    try:
        tokens = list(tokenize.generate_tokens(io.StringIO(source).readline))
    except (tokenize.TokenError, IndentationError):  # pragma: no cover
        return lines

    blanked = [list(line) for line in lines]
    for tok in tokens:
        if tok.type not in token_kinds:
            continue
        (r0, c0), (r1, c1) = tok.start, tok.end
        for row in range(r0, min(r1, len(blanked)) + 1):
            if row - 1 >= len(blanked):
                break
            line = blanked[row - 1]
            start = c0 if row == r0 else 0
            end = c1 if row == r1 else len(line)
            for col in range(start, min(end, len(line))):
                line[col] = " "
    return ["".join(chars) for chars in blanked]


@lru_cache(maxsize=None)
def _code_lines(file: Path):
    """Lines with comments AND string literals blanked out.

    Use this to match executable code only. A plain text scan is not enough: a
    guard's own explanatory comment legitimately mentions the fail-OPEN pattern
    (e.g. funds.py explains why `if _ctx and not ...` is a bug), and a naive
    substring match would then report the very guard that documents the bug as
    an offender.

    Only the *characters* of the token are replaced, never the whole line.
    That matters because several routes are written as a one-line def:

        async def f(request, current_user=Depends(get_current_user),
                    _auth=require_permission("x")):

    Blanking per-line would erase the Depends(...) on that line and make an
    authenticated route look unauthenticated.
    """
    return _strip((tokenize.COMMENT, tokenize.STRING), file)


@lru_cache(maxsize=None)
def _comment_free_lines(file: Path):
    """Lines with only comments blanked; string literals are KEPT.

    Needed when the thing being searched for lives inside a string -- e.g. a
    permission code in require_permission("code"), or a SQL fragment such as
    "AND user_id = :uid" -- while comments must still be ignored so that a
    comment explaining the old broken code is not mistaken for live code.
    """
    return _strip((tokenize.COMMENT,), file)


def _function_source(file: Path, node) -> str:
    """Executable source of a function, including its decorator line.

    Comments and string literals are stripped, so only real code is matched.
    The decorator is included so a gate written in the signature
    (``dependencies=[...]``) is visible.
    """
    lines = _code_lines(file)
    first = node.decorator_list[-1].lineno if node.decorator_list else node.lineno
    start = max(1, first)
    end = min(len(lines), (node.end_lineno or node.lineno))
    return "\n".join(lines[start - 1:end])


def _mutating_routes():
    for file, path, method, lineno, node in _iter_routes():
        if _is_public(path):
            continue
        yield file, path, method, lineno, node



# ---------------------------------------------------------------------------
# Sanity: the linter itself must work
# ---------------------------------------------------------------------------

def test_linter_discovers_routes():
    """Guards against a vacuous pass if the AST walk silently finds nothing."""
    routes = list(_iter_routes())
    assert len(routes) > 100, (
        "route linter found only %d routes; it is almost certainly broken"
        % len(routes)
    )
    assert len(list(_mutating_routes())) > 50


# ---------------------------------------------------------------------------
# 1. Authentication: every mutating route must require it
# ---------------------------------------------------------------------------

def test_every_mutating_route_requires_authentication():
    """No POST/PUT/PATCH/DELETE route may be reachable without a credential."""
    offenders = []
    for file, path, method, lineno, node in _mutating_routes():
        src = _function_source(file, node)
        if not any(token in src for token in AUTH_TOKENS):
            offenders.append("%s %s %s" % (_rel(file, lineno), method, path))

    assert not offenders, (
        "Mutating routes with NO authentication dependency:\n  "
        + "\n  ".join(offenders)
    )


# ---------------------------------------------------------------------------
# 2. Authorization: a permission gate must be fail-CLOSED
# ---------------------------------------------------------------------------

def test_permission_gates_are_fail_closed():
    """A missing UserContext must be DENIED, never waved through.

    ``if _ctx and not _ctx.has_permission(...)`` short-circuits when _ctx is
    None, so the guard is skipped and the request is ALLOWED. That is the
    P0-03/04/05 bypass.
    """
    offenders = []
    for file, path, method, lineno, node in _mutating_routes():
        src = _function_source(file, node)
        if "has_permission(" not in src:
            continue
        if FAIL_OPEN in src:
            offenders.append(
                "%s %s %s uses the fail-OPEN form `%s`"
                % (_rel(file, lineno), method, path, FAIL_OPEN.strip())
            )
        elif FAIL_CLOSED not in src and "_require(" not in src:
            offenders.append(
                "%s %s %s gates on a permission but has no fail-closed guard"
                % (_rel(file, lineno), method, path)
            )

    assert not offenders, (
        "Permission gates that are not fail-CLOSED:\n  " + "\n  ".join(offenders)
    )


def test_no_fail_open_permission_guard_remains_in_source():
    """Belt-and-braces raw scan of every router, independent of the AST walk."""
    offenders = []
    for file in _router_files():
        for num, line in enumerate(_code_lines(file), 1):
            if FAIL_OPEN in line and "has_permission(" in line:
                offenders.append("%s: %s" % (_rel(file, num), line.strip()))

    assert not offenders, (
        "Fail-open permission guards still present:\n  " + "\n  ".join(offenders)
    )



# ---------------------------------------------------------------------------
# 3. Ratchet: known authorization debt may only shrink
# ---------------------------------------------------------------------------

def _unpermissioned_routes():
    """Mutating routes that require auth but have no permission gate."""
    for file, path, method, lineno, node in _mutating_routes():
        if path in SELF_SCOPED_ROUTES:
            continue
        src = _function_source(file, node)
        if any(token in src for token in GATE_TOKENS):
            continue
        yield file, path, method, lineno


def test_authorization_debt_does_not_grow():
    """Ratchet on the known authorization debt.

    These routes require a valid login but apply no permission check, so ANY
    authenticated user can invoke them (e.g. a read-only clerk calling
    ``DELETE /api/...``). That is a privilege-escalation risk, but strictly
    less severe than the fail-open bug: it is not reachable anonymously.

    Closing it fully is a separate, larger change. This test locks the
    current number so it can never INCREASE, and passes whenever it drops
    (lower AUTHORIZATION_DEBT_BASELINE in that case).
    """
    debt = sorted(
        "%s %s %s" % (_rel(f, ln), m, p) for f, p, m, ln in _unpermissioned_routes()
    )
    assert len(debt) <= AUTHORIZATION_DEBT_BASELINE, (
        "Authorization debt grew from %d to %d routes. Every new mutating "
        "route must carry a permission gate. New offenders:\n  %s"
        % (AUTHORIZATION_DEBT_BASELINE, len(debt), "\n  ".join(debt[:40]))
    )


# ---------------------------------------------------------------------------
# 4. P0-01 / P0-02: production configuration guards
# ---------------------------------------------------------------------------

def _read(rel_path: str) -> str:
    return (PROJECT_ROOT / rel_path).read_text(encoding="utf-8", errors="replace")


def test_p0_01_production_requires_jwt_secret_key():
    """P0-01: production must not fall back to a file/default JWT key."""
    src = _read("api_routers/shared/config.py")
    assert "JWT_SECRET_KEY" in src
    assert "production" in src
    # There must be an explicit failure path mentioning the variable name.
    assert "RuntimeError" in src, (
        "config.py must raise rather than silently default the JWT secret"
    )


def test_p0_02_production_refuses_auth_disabled():
    """P0-02: ENABLE_AUTH=false must be fatal in production."""
    src = _read("core/bootstrap/config.py")
    assert "ENABLE_AUTH" in src
    assert "RuntimeError" in src, (
        "bootstrap/config.py must raise when auth is disabled in production"
    )


def test_p0_02_guard_is_scoped_to_production():
    """The ENABLE_AUTH rejection must live inside a production-only branch.

    A naive text search is not enough: the file mentions "production" and
    "ENABLE_AUTH" in several places (docstrings, unrelated config keys). This
    asserts structurally that some `if` statement tests for production AND
    raises on disabled auth, so the dev convenience path still works.
    """
    source = _read("core/bootstrap/config.py")
    tree = ast.parse(source)
    lines = source.splitlines()

    def _text(node) -> str:
        start = node.lineno - 1
        end = getattr(node, "end_lineno", node.lineno) or node.lineno
        return "\n".join(lines[start:end])

    matched = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.If):
            continue
        test_src = _text(node.test).lower()
        if "production" not in test_src:
            continue
        body_src = "\n".join(_text(stmt) for stmt in node.body)
        if "ENABLE_AUTH" in body_src and "RuntimeError" in body_src:
            matched.append(node.lineno)

    assert matched, (
        "core/bootstrap/config.py must raise RuntimeError when ENABLE_AUTH is "
        "disabled inside a production-only branch (P0-02)"
    )


# ---------------------------------------------------------------------------
# 5. P0-06: /api/health/db must require a token and leak no internals
# ---------------------------------------------------------------------------


def test_health_db_route_requires_authentication():
    """Static check: the DB health probe must declare get_current_user."""
    text = (ROUTERS_DIR / "health.py").read_text(encoding="utf-8", errors="replace")
    idx = text.find("/api/health/db")
    assert idx != -1, "health_check_db route not found"
    block = text[idx: idx + 800]
    assert "Depends(get_current_user)" in block, (
        "/api/health/db must require authentication (P0-06)"
    )


def test_health_db_does_not_leak_exception_detail():
    """The failure path must not echo the driver error back to the caller."""
    text = (ROUTERS_DIR / "health.py").read_text(encoding="utf-8", errors="replace")
    assert "errors=[str(e)]" not in text, (
        "health.py must not return raw exception text to the client"
    )


# ---------------------------------------------------------------------------
# 6. P0-03/04/05 regression: the specific routes that were fixed
# ---------------------------------------------------------------------------

def test_funds_money_routes_are_gated():
    """P0-03: deposit/withdraw move money and must be permission-gated."""
    src = _read("api_routers/funds.py")
    for permission in (
        "funds.deposit",
        "funds.withdraw",
        "funds.transfer",
        "funds.create_fund",
        "funds.update_fund",
        "funds.delete_fund",
    ):
        assert 'has_permission("%s")' % permission in src, (
            "funds.py is missing the %s permission gate" % permission
        )


def test_projects_routes_use_the_shared_fail_closed_gate():
    """P0-04: project mutations go through _require(), which is fail-closed."""
    src = _read("api_routers/projects.py")
    assert "def _require(" in src
    assert "if not (_ctx and _ctx.has_permission(permission)):" in src, (
        "_require() must be fail-closed: a missing context must be denied"
    )
    assert src.count("_require(") >= 2, (
        "_require() is defined but never used by any route"
    )


def test_customer_financial_statement_is_gated():
    """P0-05: the customer statement exposes invoices and payments."""
    src = _read("api_routers/customers.py")
    assert 'has_permission("customers.view_customer")' in src


def test_projects_permissions_exist_in_seed_catalogue():
    """A gate is useless if the permission is never granted to any role."""
    seed = _read("core/bootstrap/seed.py")
    assert "projects." in seed, (
        "seed.py must define the projects.* permissions used by the router"
    )


# ---------------------------------------------------------------------------
# 7. Catalogue integrity: every gate must reference a real permission
# ---------------------------------------------------------------------------

def _catalogue_codes():
    """Permission codes defined in the seed catalogue."""
    import re
    seed = _read("core/bootstrap/seed.py")
    return set(re.findall(r'^\s*\("([^"]+)"\s*,', seed, re.M))


def test_every_gated_permission_is_declared_in_the_catalogue():
    """A gate on a permission nobody holds silently locks the role out.

    When a router is hardened with a new permission but the catalogue does not
    declare it, every non-super-admin gets a 403 and the feature looks
    broken. Super admins bypass via is_super_admin, so the bug only shows up
    for real users.

    This checks the routers against the declared catalogue
    (core.bootstrap.seed.PERMISSION_CATALOGUE). It used to regex-scrape
    seed.py's source text instead, which was both fragile and misleading:
    it compared the source against itself and could not see the database,
    so it passed 26/26 while 46 codes gating real routes did not exist.

    Declared is not the same as provisioned. For the authoritative check --
    does the code actually exist in the permissions table -- see
    test_every_gated_permission_exists_in_the_database in
    test_runtime_role_matrix.py. The two together are the whole invariant:
    declared here, provisioned there.
    """
    import re

    from core.bootstrap.seed import PERMISSION_CATALOGUE

    catalogue = {code for code, _name, _category in PERMISSION_CATALOGUE}

    missing = {}
    for file in _router_files():
        # Comments are stripped but string literals kept: the permission code
        # lives inside require_permission("..."), yet a comment explaining a
        # previously broken code must not be mistaken for live code.
        source = "\n".join(_comment_free_lines(file))
        for permission in re.findall(
            r'(?:require_permission|has_permission)\(\s*"([^"]+)"\s*\)', source
        ):
            if permission not in catalogue:
                missing.setdefault(permission, set()).add(file.name)

    assert not missing, (
        "These permissions gate a route but are not declared in "
        "PERMISSION_CATALOGUE (core/bootstrap/seed.py), so no non-admin role "
        "can ever satisfy them:\n  "
        + "\n  ".join(
            "%s  (used in %s)" % (perm, ", ".join(sorted(files)))
            for perm, files in sorted(missing.items())
        )
    )


def test_ui_can_perform_codes_exist_in_the_catalogue():
    """A canPerform() typo hides a button from every non-super-admin, silently.

    The UI reads the same catalogue the server enforces, but the failure mode
    is the mirror image of the router one above: an unknown code never matches,
    so the action is hidden from every real user while super admins -- who
    bypass the catalogue -- still see it. That makes the bug invisible in
    testing and impossible to spot in production.

    This is not hypothetical. Invoicing lives under the "invoicing." namespace
    while the router file is invoices.py, which makes "invoices.*" a very
    natural typo to write.
    """
    import re
    catalogue = _catalogue_codes()

    lib = PROJECT_ROOT / "frontend" / "lib"
    if not lib.is_dir():
        return  # frontend not vendored in this checkout

    unknown = {}
    for dart in lib.rglob("*.dart"):
        source = _read(dart)
        for permission in re.findall(
            r"canPerform\(\s*'([^']+)'\s*\)", source
        ):
            if permission not in catalogue:
                unknown.setdefault(permission, set()).add(dart.name)

    assert not unknown, (
        "These canPerform() codes are not defined in core/bootstrap/seed.py, "
        "so the matching action is hidden from every non-super-admin:\n  "
        + "\n  ".join(
            "%s  (used in %s)" % (perm, ", ".join(sorted(files)))
            for perm, files in sorted(unknown.items())
        )
    )


def test_security_helpers_are_imported_where_used():
    """A guard added without its import takes the whole app down.

    Every other check in this file is static text analysis over the source.
    None of them import the module, so none can notice that a name is merely
    *used*. require_permission(...) in a route signature is a NameError at
    import time -- the module never loads, the routers after it in
    api_routers/router.py are never reached, and the server refuses to boot.

    That is not hypothetical: funds.py and suppliers.py both shipped that way,
    and only importing the app surfaced it.

    has_permission() is deliberately excluded -- it is always reached as
    _ctx.has_permission(), a method on the context object, never a bare name.
    """
    helpers = ("require_permission", "get_current_user", "get_current_user_context")

    missing = {}
    for file in _router_files():
        tree = ast.parse(_read(file), filename=str(file))

        bound = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.ImportFrom):
                for alias in node.names:
                    if alias.name != "*":
                        bound.add(alias.asname or alias.name)
            elif isinstance(node, ast.Import):
                for alias in node.names:
                    bound.add((alias.asname or alias.name).split(".")[0])

        used = {
            n.id
            for n in ast.walk(tree)
            if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Load)
        }
        for helper in helpers:
            if helper in used and helper not in bound:
                missing.setdefault(file.name, set()).add(helper)

    assert not missing, (
        "These router modules use a security helper without importing it, so "
        "importing them raises NameError and the API cannot start:\n  "
        + "\n  ".join(
            "%s  (missing: %s)" % (name, ", ".join(sorted(h)))
            for name, h in sorted(missing.items())
        )
    )


def test_settings_new_permissions_are_in_the_catalogue():
    """Regression guard for the settings hardening (currencies/sites/centers...)."""
    catalogue = _catalogue_codes()
    for permission in (
        "settings.manage_currencies",
        "settings.manage_sites",
        "settings.manage_centers",
        "settings.manage_branches",
        "settings.manage_fiscal_periods",
    ):
        assert permission in catalogue, (
            "settings.py gates on %s but seed.py never defines it" % permission
        )


# ---------------------------------------------------------------------------
# 8. Self-scoped routes: notification read endpoints need no permission
# ---------------------------------------------------------------------------

def test_change_password_is_scoped_to_the_caller():
    """Justifies leaving POST /change-password without a permission gate.

    Rotating your own password must not require settings.manage_users, or a
    non-admin could never change their own password. That exemption is only
    safe because the handler (a) verifies the CURRENT password against the
    caller's stored hash and (b) writes only the caller's own record. Both are
    asserted here so that removing either one fails the build.
    """
    text = "\n".join(_comment_free_lines(ROUTERS_DIR / "auth.py"))

    start = text.find("async def change_password(")
    assert start != -1, "change_password not found"
    end = text.find("\n@router.", start)
    body = text[start:end if end != -1 else len(text)]

    assert "verify_password(" in body, (
        "change_password must verify the current password before setting a new "
        "one; without this, any session could take over the account"
    )
    assert "current_user[\"id\"]" in body, (
        "change_password must load the user via current_user, never from the "
        "request body (otherwise one user could reset another's password)"
    )
    assert "user_repo.get_by_id(" in body, (
        "change_password must fetch the user by the caller's id"
    )


def _read_routes():
    """Yield (file, path, method, lineno, node) for every GET route."""
    for file in _router_files():
        try:
            tree = ast.parse(file.read_text(encoding="utf-8", errors="replace"))
        except SyntaxError:  # pragma: no cover - defensive
            continue
        for node in ast.walk(tree):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for dec in node.decorator_list:
                if not isinstance(dec, ast.Call):
                    continue
                func = dec.func
                if not (isinstance(func, ast.Attribute)
                        and isinstance(func.value, ast.Name)
                        and func.value.id == "router"):
                    continue
                if func.attr.upper() != "GET":
                    continue
                if not dec.args or not isinstance(dec.args[0], ast.Constant):
                    continue
                path = dec.args[0].value
                if isinstance(path, str):
                    yield file, path.strip(), "GET", dec.lineno, node


def _ungated_reads():
    """GET routes that require auth but carry no permission gate."""
    for file, path, method, lineno, node in _read_routes():
        if path in SELF_SCOPED_READS:
            continue
        src = _function_source(file, node)
        if any(token in src for token in GATE_TOKENS):
            continue
        yield file, path, method, lineno


def test_permissions_me_is_scoped_to_the_caller():
    """/api/permissions/me must return only the caller's own permissions.

    It is deliberately ungated so the client can hide or disable actions
    before firing a request. That is only safe because it reads the caller's
    own UserContext and nothing else. If someone later made it accept a user
    id, or list another user's roles, this must fail.
    """
    text = "\n".join(_comment_free_lines(ROUTERS_DIR / "settings.py"))

    start = text.find("async def get_my_permissions(")
    assert start != -1, "get_my_permissions not found"
    end = text.find("\n@router.", start)
    body = text[start:end if end != -1 else len(text)]

    # Reads the caller's context, not a parameter supplied by the client.
    assert "get_current_user_context()" in body, (
        "the endpoint must read the caller's own UserContext"
    )
    assert "ctx.permissions" in body and "ctx.roles" in body, (
        "it must return the caller's own permissions and roles"
    )
    # No user selection from request data.
    for forbidden in ("request.user_id", "request.username", "Query(None)"):
        assert forbidden not in body, (
            "the endpoint must not accept a %s -- it would expose another "
            "user's permissions" % forbidden
        )
    # And it must handle the empty-context case rather than reporting
    # "no permissions", which the client would misread.
    assert "ctx is None" in body, (
        "must handle a missing UserContext explicitly; an empty permission "
        "list is indistinguishable from 'you have nothing' to the client"
    )


def test_sensitive_reads_are_permission_gated():
    """No GET route whose path suggests sensitive output may be ungated.

    The mutating-route tests cannot see this: a GET is invisible to them. Yet
    a read is just as capable of exfiltrating data as a write -- the audit
    log, the general-ledger account statement, a cash balance, the trial
    balance. Every path matched here carries financial or audit content.

    All 14 of these were ungated before this test existed.
    """
    pattern = re.compile(
        r"statement|audit|export|balance|profit|loss|salary|credential"
        r"|financial|reconcil|journal|ledger|tax|report|download|backup"
        r"|token|secret",
        re.I,
    )
    offenders = [
        "%s %s %s" % (_rel(f, ln), m, p)
        for f, p, m, ln in _ungated_reads()
        if pattern.search(p)
    ]
    assert not offenders, (
        "Sensitive GET routes with no permission check (data exfiltration "
        "risk):\n  " + "\n  ".join(offenders)
    )


def test_read_surface_debt_does_not_grow():
    """Ratchet on ungated GET routes.

    80 of 111 GET routes still rely on authentication alone. Closing them all
    needs a per-module decision about who may read what, so this locks the
    current number rather than pretending it is zero. Lower the baseline as
    routers are hardened.
    """
    debt = sorted("%s %s" % (_rel(f, ln), p) for f, p, m, ln in _ungated_reads())
    assert len(debt) <= READ_AUTHORIZATION_DEBT_BASELINE, (
        "Ungated GET routes grew from %d to %d. A new read endpoint should "
        "require a permission:\n  %s"
        % (READ_AUTHORIZATION_DEBT_BASELINE, len(debt), "\n  ".join(debt[:40]))
    )


def test_403_responses_do_not_leak_permission_codes():
    """A 403 body must not echo the internal permission or role code.

    require_permission() used to answer with
    ``f"ليس لديك صلاحية: {permission}"``, so a user without
    ``payments.delete_payment`` saw that code verbatim in the Flutter
    SnackBar. It leaks internal structure, and it made the message depend on
    which guard style the route uses, since the inline guards all send a plain
    "ليس لديك الصلاحية المطلوبة".

    The required code belongs in the server log, not the response.
    """
    offenders = []
    pattern = re.compile(
        r'HTTPException\(\s*status_code\s*=\s*403[^)]*detail\s*=\s*f["\']'
    )
    for file in _router_files():
        source = "\n".join(_comment_free_lines(file))
        for match in pattern.finditer(source):
            line = source[: match.start()].count("\n") + 1
            snippet = source[match.start(): match.start() + 160].split("\n")[0]
            offenders.append("%s  %s" % (_rel(file, line), snippet.strip()))

    assert not offenders, (
        "403 responses must not embed the permission/role code in `detail`; "
        "log it server-side instead:\n  " + "\n  ".join(offenders)
    )


def test_permission_helper_definitions_are_fail_closed():
    """The shared gate helpers themselves must deny on a missing context.

    Route-level checks cannot verify this: a handler that calls
    ``_check_perm(PERM["cancel"])`` contains no ``has_permission`` text, so the
    route-level fail-closed test skips it entirely. The security of every route
    that delegates to such a helper rests on the helper's own body, so assert
    it directly.
    """
    offenders = []
    checked = 0

    for file in _router_files():
        try:
            tree = ast.parse(file.read_text(encoding="utf-8", errors="replace"))
        except SyntaxError:  # pragma: no cover - defensive
            continue
        for node in ast.walk(tree):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            if not node.name.startswith("_"):
                continue  # helpers are private by convention
            src = _function_source(file, node)
            if "has_permission(" not in src:
                continue
            checked += 1
            if FAIL_OPEN in src:
                offenders.append(
                    "%s %s() is FAIL-OPEN" % (_rel(file, node.lineno), node.name)
                )
            elif FAIL_CLOSED not in src:
                offenders.append(
                    "%s %s() has no fail-closed guard"
                    % (_rel(file, node.lineno), node.name)
                )

    assert checked > 0, "no permission helpers were found; the check is broken"
    assert not offenders, (
        "Permission helpers that are not fail-closed:\n  " + "\n  ".join(offenders)
    )


def test_permission_dependencies_are_declared_after_get_current_user():
    """require_permission() reads the UserContext that get_current_user sets.

    api_routers/shared/auth_deps.py is explicit: the endpoint "MUST also have
    get_current_user as a dependency (listed BEFORE this)". FastAPI resolves
    parameters left to right, so a gate declared first would observe an empty
    context and reject every request -- or, if the gate were fail-open, let
    everything through. Either way it is a bug, so assert the ordering.
    """
    offenders = []
    for file, path, method, lineno, node in _mutating_routes():
        src = _function_source(file, node)
        gate = src.find("require_permission(")
        if gate == -1:
            continue
        auth = src.find("get_current_user")
        if auth == -1:
            offenders.append(
                "%s %s %s has require_permission but no get_current_user"
                % (_rel(file, lineno), method, path)
            )
        elif auth > gate:
            offenders.append(
                "%s %s %s declares require_permission BEFORE get_current_user"
                % (_rel(file, lineno), method, path)
            )

    assert not offenders, (
        "Permission dependency ordering is wrong:\n  " + "\n  ".join(offenders)
    )


def test_notification_read_routes_are_scoped_to_the_caller():
    """Justifies leaving the notification routes without a permission gate.

    Marking a notification read is a personal action: it must stay available to
    every authenticated user, otherwise the notification bell breaks for
    everyone who is not an admin. That is only safe because each query filters
    on the CURRENT user's id, so a caller can never touch someone else's
    notification. If that filter is ever removed, this test fails.
    """
    # Comments stripped, string literals kept: the filter lives inside a SQL
    # string literal, which _code_lines() would blank out by design.
    text = "\n".join(_comment_free_lines(ROUTERS_DIR / "settings.py"))

    for handler in ("mark_notification_read", "mark_all_notifications_read"):
        start = text.find("def %s(" % handler)
        assert start != -1, "%s not found" % handler
        # Take the function body up to the next top-level route.
        end = text.find("\n@router.", start)
        body = text[start:end if end != -1 else len(text)]

        assert "user_id = :uid" in body, (
            "%s must filter by the caller's user_id (user_id = :uid); without "
            "it, one user could mark another user's notifications as read"
            % handler
        )
        assert "current_user" in body, (
            "%s must bind the caller's identity" % handler
        )
