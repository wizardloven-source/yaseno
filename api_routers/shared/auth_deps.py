"""
YAseen ERP - API Authorization Dependencies
FastAPI dependencies for permission and role checking.

IMPORTANT: These must be used AFTER get_current_user in the endpoint signature,
because they rely on the UserContext being set by get_current_user.
"""
from fastapi import HTTPException, Depends
import logging

from core.application.security.authorization import get_current_user_context

logger = logging.getLogger(__name__)


def _deny(what: str, value: str):
    """Raise a 403 with a generic, client-safe message.

    The required permission/role is logged server-side but NOT returned to the
    client. It used to be returned as
    ``f"ليس لديك صلاحية: {permission}"``, which meant the user-facing text
    depended on which guard style the route used -- the inline guards all say
    "ليس لديك الصلاحية المطلوبة" -- and it leaked internal permission codes
    to the client, where they surface verbatim in the Flutter SnackBar.
    """
    logger.warning(
        "Access denied: %s=%s (path not logged to keep this helper context-free)",
        what, value,
    )
    raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")


def require_permission(permission: str):
    """
    FastAPI dependency factory - requires a specific permission.
    The endpoint MUST also have get_current_user as a dependency (listed BEFORE this).
    Usage:
        @router.post("/users")
        async def create_user(..., current_user: dict = Depends(get_current_user), _auth: object = require_permission("settings.manage_users")):
    """
    async def dependency():
        ctx = get_current_user_context()
        if ctx is None:
            raise HTTPException(status_code=401, detail="غير مصرح - يرجى تسجيل الدخول")
        if not ctx.has_permission(permission):
            _deny("permission", permission)
        return ctx
    return Depends(dependency)


def require_role(role: str):
    """FastAPI dependency - requires a specific role."""
    async def dependency():
        ctx = get_current_user_context()
        if ctx is None:
            raise HTTPException(status_code=401, detail="غير مصرح - يرجى تسجيل الدخول")
        if not ctx.has_role(role):
            _deny("role", role)
        return ctx
    return Depends(dependency)


def require_any_role(*roles: str):
    """Require any of the specified roles."""
    async def dependency():
        ctx = get_current_user_context()
        if ctx is None:
            raise HTTPException(status_code=401, detail="غير مصرح - يرجى تسجيل الدخول")
        if not ctx.has_any_role(*roles):
            _deny("any of roles", ", ".join(roles))
        return ctx
    return Depends(dependency)
