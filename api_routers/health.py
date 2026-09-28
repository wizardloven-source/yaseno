from fastapi import APIRouter, Depends
from api_routers.shared import ApiResponse, bootstrap, logger, get_current_user

router = APIRouter(prefix="", tags=["health"])


@router.get("/api/health", response_model=ApiResponse)
async def health_check():
    """Liveness probe.

    SECURITY (P0-06): intentionally unauthenticated so orchestrators and load
    balancers can reach it. It must therefore reveal nothing beyond "the
    process is up" -- no database, version, or internal detail.
    """
    return ApiResponse(
        success=True,
        message="الخادم يعمل بشكل صحيح",
        data={"status": "healthy"}
    )


@router.get("/api/health/db", response_model=ApiResponse)
async def health_check_db(current_user: dict = Depends(get_current_user)):
    """Database reachability probe.

    SECURITY (P0-06): was unauthenticated and opened a live Unit of Work on
    every call, exposing DB reachability and error text to anonymous callers.
    Now requires a valid token. The generic exception branch is removed so a
    database failure can never echo driver detail to the client.
    """
    try:
        with bootstrap.uow() as uow:
            from sqlalchemy import text
            uow.session.execute(text("SELECT 1"))
            return ApiResponse(
                success=True,
                message="قاعدة البيانات متصلة بشكل صحيح",
                data={"status": "connected"}
            )
    except Exception as e:
        # Log the detail; return a generic message to the caller.
        logger.error(f"Database health check failed: {e}")
        return ApiResponse(
            success=False,
            message="فشل الاتصال بقاعدة البيانات",
        )
