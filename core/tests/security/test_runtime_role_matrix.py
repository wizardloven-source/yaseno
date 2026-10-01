"""Runtime role matrix: does the authorization layer actually work?

The rest of this suite is static analysis over the source. It can prove a
route *mentions* a permission, but it cannot prove that the account sitting
in front of it gets the right answer. That gap is not theoretical -- during
this work two real defects were found by running the app, neither of which
any static check would have noticed:

  * funds.py and suppliers.py used require_permission without importing it,
    so importing the app raised NameError and nothing booted.
  * The route guards use dotted string codes ("invoicing.post_invoice")
    while the domain services below them check a legacy Permission enum
    (Permission.POST_ENTRY). A request can clear the gate and then be
    refused further down, and the caller sees a 200 whose body says
    success=false.

These tests drive the REAL routes through TestClient with the REAL role
grants read from the database, so they answer the only question that
matters: given this role, is this action allowed?

Read-only against the database. It creates no rows and issues no writes.
"""
import pathlib
import re

import pytest
from dotenv import load_dotenv
from sqlalchemy import text

load_dotenv()

# Representative sensitive surface. Each entry was read off the route
# decorator, not guessed -- the catalogue test enforces that these codes
# exist, and this one enforces that they are enforced at runtime.
MATRIX = [
    ("POST",   "/api/invoices/{id}/post",   "invoicing.post_invoice"),
    ("POST",   "/api/invoices/{id}/cancel", "invoicing.cancel_invoice"),
    ("POST",   "/api/invoices/{id}/return", "invoicing.return_invoice"),
    ("DELETE", "/api/products/{id}",        "products.delete_product"),
    ("DELETE", "/api/suppliers/{id}",       "suppliers.delete_supplier"),
]

FAKE_ID = "00000000-0000-0000-0000-000000000000"

# Permissions the domain layer checks below the route gate. Holding only the
# route's code is not enough to reach the handler: the invoice paths also check
# legacy Permission enum values downstream (POST_ENTRY, MODIFY_DRAFT, ...).
# Without these this test passed for the wrong reason -- a deep denial was
# reported as 200, so "status != 403" proved only that nothing had been
# refused. Now that a deep denial correctly surfaces as 403, the probe must
# clear both layers for the assertion to mean what it says.
#
# Loaded from the database rather than hardcoded, because that enum has more
# members and adding them one per red test run is a losing game.
def _domain_companions():
    try:
        from api_routers.shared import bootstrap
        with bootstrap.uow() as uow:
            return {r[0] for r in uow.session.execute(text(
                "SELECT code FROM permissions WHERE code LIKE 'accounting.%'"
            )).fetchall()}
    except Exception:
        return {"accounting.post_entry"}


DOMAIN_COMPANIONS = _domain_companions()


def _load_roles():
    """(role_name -> set(permission_codes)) straight from the database."""
    from api_routers.shared import bootstrap

    out = {}
    with bootstrap.uow() as uow:
        rows = uow.session.execute(text(
            "SELECT r.name, p.code FROM roles r "
            "LEFT JOIN role_permissions rp ON rp.role_id = r.id "
            "LEFT JOIN permissions p ON p.id = rp.permission_id"
        )).fetchall()
    for name, code in rows:
        out.setdefault(name, set())
        if code:
            out[name].add(code)
    return out


def _client_for(permissions, is_super_admin=False):
    from api import app
    from api_routers.shared.dependencies import get_current_user
    from core.application.security.authorization import (
        UserContext, set_current_user_context)
    from fastapi.testclient import TestClient

    def override():
        ctx = UserContext(
            user_id=FAKE_ID,
            username="matrix-probe",
            roles=set(),
            permissions=set(permissions),
            is_super_admin=is_super_admin,
        )

        async def _dep():
            set_current_user_context(ctx)
            return {"id": ctx.user_id, "username": ctx.username}

        return _dep

    app.dependency_overrides[get_current_user] = override()
    return TestClient(app, raise_server_exceptions=False)


@pytest.fixture(scope="module")
def roles():
    try:
        data = _load_roles()
    except Exception as exc:  # no database in this environment
        pytest.skip(f"database unavailable: {exc}")
    if not data:
        pytest.skip("no roles in the database")
    return data


def test_roles_exist_in_the_database(roles):
    for expected in ("admin", "accountant", "auditor"):
        assert expected in roles, f"role {expected!r} is missing from the database"


def test_missing_permission_yields_403(roles):
    """A role that lacks the permission must be refused."""
    from api import app
    try:
        client = _client_for(set())
        for method, path, permission in MATRIX:
            resp = client.request(method, path.format(id=FAKE_ID), json={})
            assert resp.status_code == 403, (
                f"{method} {path} should refuse a user with no permissions, "
                f"got {resp.status_code}"
            )
    finally:
        app.dependency_overrides.clear()


def test_ungated_route_is_not_refused():
    """Control case: the 403s above come from guards, not blanket rejection.

    Without this, a regression that made every authenticated request fail
    would still satisfy test_missing_permission_yields_403, and the suite
    would report a healthy authorization layer that in fact denies
    everything. One user, empty permissions, two routes: the gated one must
    be refused and the intentionally-ungated one must not.
    """
    from api import app
    try:
        client = _client_for(set())

        gated = client.request("DELETE", f"/api/products/{FAKE_ID}")
        assert gated.status_code == 403, "the gated route should refuse"

        # /api/permissions/me is authentication-only by design: it returns
        # the caller's own authorization data and nothing else.
        ungated = client.get("/api/permissions/me")
        assert ungated.status_code == 200, (
            "an ungated authenticated route must not be refused; "
            f"got {ungated.status_code}"
        )
    finally:
        app.dependency_overrides.clear()


def test_enum_permission_resolves_for_non_super_admin():
    """The legacy Permission enum must not silently deny real permissions.

    Permission.POST_ENTRY.value is the bare "post_entry", while the database
    stores the namespaced "accounting.post_entry". Before the fix,
    has_permission() only did an exact string match, so this returned False
    for every non-super-admin -- including accountants who genuinely held
    the permission. Any domain-layer check written against the enum then
    refused the request no matter what the role actually had.

    This is the regression test for that. The negative half matters just as
    much: normalization must not turn into an unconditional allow.
    """
    from core.application.security.authorization import Permission, UserContext

    holder = UserContext(
        user_id="u", username="acct", roles={"accountant"},
        permissions={"accounting.post_entry"}, is_super_admin=False,
    )
    stranger = UserContext(
        user_id="u", username="guest", roles=set(),
        permissions={"suppliers.delete_supplier"}, is_super_admin=False,
    )

    assert holder.has_permission(Permission.POST_ENTRY), (
        "a user holding accounting.post_entry must satisfy "
        "Permission.POST_ENTRY"
    )
    assert not stranger.has_permission(Permission.POST_ENTRY), (
        "normalizing the namespace must not grant the permission to everyone"
    )


def test_full_codes_are_not_widened():
    """A namespaced code must stay exact.

    _matches() widens only the bare form. If a full code were also widened,
    "accounting.post_entry" could satisfy an unrelated
    "billing.accounting.post_entry" simply by sharing a suffix.
    """
    from core.application.security.authorization import UserContext

    ctx = UserContext(
        user_id="u", username="acct", roles=set(),
        permissions={"billing.post_entry"}, is_super_admin=False,
    )
    assert not ctx.has_permission("accounting.post_entry"), (
        "a namespaced code matched against an unrelated namespace"
    )


def test_bare_names_are_unambiguous():
    """Guard the assumption _matches() depends on.

    A bare name that exists under two namespaces makes the namespace-less
    enum unresolvable: it would match whichever namespace the caller
    happens to hold, which is a coin flip, not an authorization decision.
    If someone adds such a collision this must fail so they resolve it
    deliberately rather than inheriting the guess.
    """
    roles = _load_roles()
    catalogue = set().union(*roles.values()) if roles else set()

    from collections import defaultdict
    by_tail = defaultdict(set)
    for code in catalogue:
        tail = code.rsplit(".", 1)[-1] if "." in code else code
        by_tail[tail].add(code)

    collisions = {t: codes for t, codes in by_tail.items() if len(codes) > 1}
    assert not collisions, (
        "These bare names now resolve to more than one permission code, so "
        "the legacy namespace-less enum cannot distinguish them:\n  "
        + "\n  ".join(
            "%s -> %s" % (tail, ", ".join(sorted(codes)))
            for tail, codes in sorted(collisions.items())
        )
    )


def _live_gating_codes():
    """Permission codes that actually guard a route, comments excluded.

    Comments must be stripped or the result is fiction. Two findings in the
    original audit were phantom: "view_journal_entry" and
    "view_account_balance" appeared only inside SECURITY comments explaining
    that those bare names had already been replaced with namespaced codes.
    The live gates use the correct codes; reading the raw text reported them
    as broken and sent the fix in the wrong direction.
    """
    import io
    import tokenize

    routers = pathlib.Path(__file__).resolve().parents[3] / "api_routers"
    targets = {"require_permission", "has_permission"}

    found = {}
    for path in routers.rglob("*.py"):
        src = path.read_text(encoding="utf-8")
        try:
            toks = [
                t for t in tokenize.generate_tokens(io.StringIO(src).readline)
                if t.type != tokenize.COMMENT
            ]
        except (tokenize.TokenError, IndentationError, SyntaxError):
            continue
        # Match the token SEQUENCE NAME ( STRING -- never by joining the token
        # strings. Joining with a space yields "require_permission ( \"x\" )",
        # which a naive regex written for the un-spaced source form silently
        # fails to match: the first version of this helper extracted 1 of 87
        # codes and the test passed anyway.
        for i, tok in enumerate(toks[:-3]):
            if tok.type != tokenize.NAME or tok.string not in targets:
                continue
            if toks[i + 1].type != tokenize.OP or toks[i + 1].string != "(":
                continue
            arg = toks[i + 2]
            if arg.type != tokenize.STRING:
                continue
            code = arg.string.strip("\"'")
            found.setdefault(code, set()).add(path.name)
    return found


def test_every_gated_permission_exists_in_the_database():
    """The drift check the static suite could not be.

    The old test_every_referenced_permission_exists_in_the_catalogue parsed
    seed.py and compared it against seed.py. It compared the source to itself
    and could never see the database, so it passed 26/26 while 46 codes
    gating real routes did not exist -- and a code absent from the database
    is one no role can hold, so those routes were super-admin-only.

    This reads the real table.
    """
    try:
        from api_routers.shared import bootstrap
        with bootstrap.uow() as uow:
            catalogue = {
                r[0] for r in uow.session.execute(
                    text("SELECT code FROM permissions")).fetchall()
            }
    except Exception as exc:
        pytest.skip(f"database unavailable: {exc}")

    assert catalogue, "the permissions table is empty"

    gated = _live_gating_codes()
    # A floor, because a helper that silently extracts nothing (or almost
    # nothing) makes this test pass while checking nothing at all. The first
    # version extracted 1 of 87 codes and reported success. If the router
    # layout genuinely changes, this number is what should move.
    assert len(gated) >= 40, (
        "only %d permission gates were extracted from api_routers/ -- the "
        "extraction is broken, not the routers. With a broken extractor this "
        "test passes vacuously." % len(gated)
    )

    missing = {c: f for c, f in gated.items() if c not in catalogue}
    assert not missing, (
        "These permission codes gate live routes but do not exist in the "
        "permissions table, so no role can ever satisfy them and the route "
        "is super-admin-only in practice:\n  "
        + "\n  ".join(
            "%s  <- %s" % (code, ", ".join(sorted(files)))
            for code, files in sorted(missing.items())
        )
    )


def test_permission_denied_handler_returns_clean_403():
    """Phase 1: the global handler. No route changes yet.

    auth.py already re-raises HTTPException past its blanket handler, and
    that is the shape every route will follow in phase 2. This proves the
    handler itself is correct before it is relied on 323 times.
    """
    from api import app
    from fastapi.responses import JSONResponse
    from core.application.security.authorization import PermissionDeniedError

    handler = app.exception_handlers.get(PermissionDeniedError)
    assert handler is not None, "PermissionDeniedError has no global handler"

    import asyncio
    exc = PermissionDeniedError(permission="invoicing.post_invoice")
    resp = asyncio.get_event_loop().run_until_complete(
        handler(None, exc))
    assert isinstance(resp, JSONResponse)
    assert resp.status_code == 403
    body = resp.body.decode()
    assert "invoicing.post_invoice" not in body, (
        f"the handler leaked the permission code: {body}"
    )
    assert "PermissionDeniedError" not in body
    assert "ليس لديك الصلاحية المطلوبة" in body


def test_permission_denied_handler_does_not_claim_success():
    """A refusal must not look like a success envelope to the client."""
    from api import app
    from core.application.security.authorization import PermissionDeniedError
    import asyncio
    import json

    handler = app.exception_handlers.get(PermissionDeniedError)
    resp = asyncio.get_event_loop().run_until_complete(
        handler(None, PermissionDeniedError(permission="x.y")))
    payload = json.loads(resp.body.decode())
    assert payload["success"] is False


def test_control_non_permission_errors_are_untouched():
    """Phase 1 must not change anything else.

    Guards against over-correcting later into "every error is a 403". A
    ValueError is not an authorization decision and must keep whatever
    handling it had.
    """
    from api import app
    from core.application.security.authorization import PermissionDeniedError

    registered = set(app.exception_handlers)
    # The generic catch-all must still be registered and distinct.
    assert Exception in registered, "global catch-all handler disappeared"
    assert PermissionDeniedError in registered
    assert PermissionDeniedError is not Exception


def _blanket_except_sites(path):
    """Try blocks that catch Exception without first re-raising denials."""
    import ast

    tree = ast.parse(path.read_text(encoding="utf-8"))
    bad = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Try):
            continue
        reraises = False
        blanket = False
        for h in node.handlers:
            names = []
            if isinstance(h.type, ast.Name):
                names = [h.type.id]
            elif isinstance(h.type, ast.Tuple):
                # each element is a Name NODE, not a string -- .id is what
                # carries the name, and comparing the node to a str is always
                # False, which silently reported zero re-raises.
                names = [e.id for e in h.type.elts
                         if isinstance(e, ast.Name)]
            elif h.type is not None:
                names = [getattr(h.type, "id", "")]
            if "PermissionDeniedError" in names and len(h.body) == 1 \
                    and isinstance(h.body[0], ast.Raise):
                reraises = True
            if "Exception" in names:
                blanket = True
        if blanket and not reraises:
            bad.append(node.lineno)
    return bad


def test_financial_routers_do_not_swallow_permission_denials():
    """Phase 2: a refusal must escape as a 403, not as HTTP 200.

    The financial routers are the ones where this matters most, so they were
    migrated first. This checks the re-raise actually exists in the AST --
    a comment claiming it is not enough, and a regex cannot tell a
    re-raise from a bare except.
    """
    root = pathlib.Path(__file__).resolve().parents[3] / "api_routers"
    offenders = {}
    for name in ("payments", "invoices", "accounting", "workflows"):
        bad = _blanket_except_sites(root / f"{name}.py")
        if bad:
            offenders[name] = bad

    assert not offenders, (
        "These routers still convert a PermissionDeniedError into HTTP 200 "
        "with the permission code in the body. Insert, above each blanket "
        "except:\n"
        "    except (HTTPException, PermissionDeniedError):\n        raise\n"
        + "\n".join(
            "  %s.py at line(s) %s" % (n, ", ".join(map(str, ls)))
            for n, ls in offenders.items()
        )
    )


def test_held_permission_clears_the_route_gate(roles):
    """Holding the permission must get past the gate.

    The response may still be a failure -- these routes then touch the
    database, and a missing record is not an authorization problem. What
    matters is that it is NOT 403, because 403 is the answer the guard
    gives. Distinguishing the two is the whole point of this file.
    """
    from api import app
    try:
        for method, path, permission in MATRIX:
            client = _client_for({permission} | DOMAIN_COMPANIONS)
            resp = client.request(method, path.format(id=FAKE_ID), json={})
            assert resp.status_code != 403, (
                f"{method} {path} refused a user holding {permission!r}"
            )
    finally:
        app.dependency_overrides.clear()


def test_super_admin_bypasses_every_gate():
    from api import app
    try:
        client = _client_for(set(), is_super_admin=True)
        for method, path, _ in MATRIX:
            resp = client.request(method, path.format(id=FAKE_ID), json={})
            assert resp.status_code != 403, (
                f"{method} {path} refused the super admin"
            )
    finally:
        app.dependency_overrides.clear()


def test_403_does_not_leak_the_permission_code(roles):
    """The refusal must not name the internal code it failed on."""
    from api import app
    try:
        client = _client_for(set())
        for _, path, permission in MATRIX:
            resp = client.request("POST", path.format(id=FAKE_ID), json={})
            body = resp.text
            assert permission not in body, (
                f"{path} leaked {permission!r} in its 403 body: {body[:200]}"
            )
    finally:
        app.dependency_overrides.clear()
