from fastapi import APIRouter, Query, Depends, status, HTTPException
from typing import Optional
from datetime import date
from decimal import Decimal

from api_routers.shared import (
    bootstrap, logger, ApiResponse,
    CreateJournalEntryRequest, CreateAccountRequest,
    CreateJournalTemplateRequest, CreateRecurringEntryRequest,
    get_current_user, filter_fields,
)
from api_routers.shared.auth_deps import require_permission

from core.application.security.authorization import PermissionDeniedError
from core.application.security.authorization import PermissionDeniedError, get_current_user_context
router = APIRouter(prefix="", tags=["accounting"])


# =============================================================================
# 3. ACCOUNTING - Journal Entries
# =============================================================================

@router.get("/api/journal-entries", response_model=ApiResponse)
async def list_journal_entries(
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    is_posted: Optional[bool] = Query(None),
    from_date: Optional[date] = Query(None),
    to_date: Optional[date] = Query(None),
    current_user: dict = Depends(get_current_user),
    # SECURITY: was require_permission("view_journal_entry"), which is not in
    # the seed catalogue, so this gate could never pass for a non-super-admin.
    # The catalogue code is "accounting.view_entry".
    _auth: object = require_permission("accounting.view_entry"),
):
    try:
        with bootstrap.uow() as uow:
            repo = uow.journal_entries
            entries = repo.list_all(
                limit=limit, offset=offset,
                is_posted=is_posted,
                from_date=from_date,
                to_date=to_date,
            )

            from core.infrastructure.db.models.account_model import JournalEntryModel
            from sqlalchemy import select, func
            count_query = select(func.count()).select_from(JournalEntryModel)
            if is_posted is not None:
                count_query = count_query.where(JournalEntryModel.is_posted == is_posted)
            if from_date:
                count_query = count_query.where(JournalEntryModel.entry_date >= from_date)
            if to_date:
                count_query = count_query.where(JournalEntryModel.entry_date <= to_date)
            total = uow.session.execute(count_query).scalar() or 0
            
            result = []
            for entry in entries:
                result.append({
                    'id': str(entry.id) if hasattr(entry, 'id') else None,
                    'date': entry.date.isoformat() if hasattr(entry, 'date') else None,
                    'description': entry.description if hasattr(entry, 'description') else '',
                    'is_posted': entry.is_posted if hasattr(entry, 'is_posted') else False,
                    'total_debit': float(entry.total_debit) if hasattr(entry, 'total_debit') else 0,
                    'total_credit': float(entry.total_credit) if hasattr(entry, 'total_credit') else 0,
                    'line_count': len(entry.lines) if hasattr(entry, 'lines') else 0,
                    'version': entry.version if hasattr(entry, 'version') else 1,
                })
            
            return ApiResponse(
                success=True,
                message="تم جلب القيود بنجاح",
                data={
                    'items': result,
                    'total': total,
                    'limit': limit,
                    'offset': offset,
                    'has_more': offset + limit < total,
                }
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing journal entries: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/journal-entries/{entry_id}", response_model=ApiResponse)
async def get_journal_entry(entry_id: str, current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.view_entry")):
    try:
        with bootstrap.uow() as uow:
            repo = uow.journal_entries
            entry = repo.get_by_id(entry_id)
            
            if not entry:
                return ApiResponse(success=False, message="القيد غير موجود")
            
            result = {
                'id': str(entry.id),
                'date': entry.date.isoformat(),
                'description': entry.description,
                'is_posted': entry.is_posted,
                'total_debit': float(entry.total_debit),
                'total_credit': float(entry.total_credit),
                'lines': [
                    {
                        'line_id': str(line.line_id),
                        'account_code': str(line.account_code),
                        'account_name': line.account_name if hasattr(line, 'account_name') else '',
                        'debit': float(line.debit.amount),
                        'credit': float(line.credit.amount),
                        'description': line.description if hasattr(line, 'description') else '',
                    }
                    for line in entry.lines
                ],
                'version': entry.version,
                'created_at': entry.created_at.isoformat() if hasattr(entry, 'created_at') else None,
                'created_by': entry.created_by if hasattr(entry, 'created_by') else None,
            }
            
            return ApiResponse(success=True, message="تم جلب القيد بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting journal entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/journal-entries", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_journal_entry(request: CreateJournalEntryRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.create_entry")):
    _ctx = get_current_user_context()
    if not (_ctx and _ctx.has_permission("accounting.create_entry")):
        raise HTTPException(status_code=403, detail="ليس لديك الصلاحية المطلوبة")
    try:
        from core.application.accounting.commands import CreateJournalEntryCommand
        
        command = CreateJournalEntryCommand(
            date=request.date,
            description=request.description,
            lines=[
                {
                    "account_code": line.account_code,
                    "debit": line.debit,
                    "credit": line.credit,
                    "description": line.description,
                    "currency": line.currency,
                    "cost_center": line.cost_center,
                    "profit_center": line.profit_center,
                }
                for line in request.lines
            ],
            transaction_type=request.transaction_type,
            reference_id=request.reference_id,
            created_by=current_user["username"],
        )
        
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(command)
        
        return ApiResponse(success=True, message="تم إنشاء القيد بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating journal entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/journal-entries/{entry_id}/post", response_model=ApiResponse)
async def post_journal_entry(entry_id: str, force: bool = Query(False), current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.post_entry")):
    try:
        from sqlalchemy import text
        from core.application.accounting.commands import PostJournalEntryCommand
        
        # ملاحظة (إصلاح TOCTOU): فحص قفل الفترة المالية نُقل إلى
        # PostJournalEntryHandler._assert_period_open داخل معاملة الترحيل نفسها.
        # كان هنا داخل نطاق uow يُغلق قبل command_bus.dispatch، فينفّذ المعالج
        # في نطاق/جلسة جديدة — أي إمكانية إقفال الفترة بين الفحص والترحيل.
        # نُبقي هنا فحص وجود القيد فقط لتغذية الرسالة الودّية المبكرة.
        with bootstrap.uow() as uow:
            exists = uow.session.execute(
                text("SELECT 1 FROM journal_entries WHERE id::text = :eid"),
                {"eid": entry_id}
            ).scalar()
            if not exists:
                return ApiResponse(success=False, message="القيد غير موجود", errors=["entry not found"])
        
        command = PostJournalEntryCommand(
            entry_id=entry_id,
            posted_by=current_user["username"],
            force=force,
        )
        
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(command)
        
        return ApiResponse(success=True, message="تم ترحيل القيد بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error posting journal entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/journal-entries/{entry_id}/reverse", response_model=ApiResponse)
async def reverse_journal_entry(entry_id: str, reason: str = Query(...), current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.reverse_entry")):
    try:
        from core.application.accounting.commands import ReverseJournalEntryCommand
        
        command = ReverseJournalEntryCommand(
            entry_id=entry_id,
            reason=reason,
            reversed_by=current_user["username"],
        )
        
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(command)
        
        return ApiResponse(success=True, message="تم عكس القيد بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error reversing journal entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# 4. ACCOUNTING - Accounts
# =============================================================================

@router.get("/api/accounts", response_model=ApiResponse)
async def list_accounts(
    account_type: Optional[str] = Query(None),
    include_inactive: bool = Query(False),
    current_user: dict = Depends(get_current_user),
    # SECURITY: was require_permission("view_account_balance"), which is not
    # in the seed catalogue. The catalogue code is
    # "accounting.view_account_balance".
    _auth: object = require_permission("accounting.view_account_balance"),
):
    try:
        with bootstrap.uow() as uow:
            repo = uow.accounts
            accounts = repo.get_all_accounts(account_type=account_type, include_inactive=include_inactive)
            
            result = []
            for acc in accounts:
                result.append({
                    'code': str(acc.code) if hasattr(acc, 'code') else '',
                    'name': acc.name if hasattr(acc, 'name') else '',
                    'account_type': acc.account_type if hasattr(acc, 'account_type') else '',
                    'is_active': acc.is_active if hasattr(acc, 'is_active') else True,
                    'currency': acc.currency if hasattr(acc, 'currency') else 'USD',
                    'parent_code': str(acc.parent_code) if hasattr(acc, 'parent_code') and acc.parent_code else None,
                    'description': acc.description if hasattr(acc, 'description') else None,
                })
            
            return ApiResponse(success=True, message="تم جلب الحسابات بنجاح", data={'accounts': result})
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing accounts: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/accounts", response_model=ApiResponse, status_code=status.HTTP_201_CREATED)
async def create_account(request: CreateAccountRequest, current_user: dict = Depends(get_current_user), _auth: object = require_permission("accounting.manage_accounts")):
    try:
        from core.application.accounts.commands import CreateAccountCommand
        
        # P1-5: الرصيد الافتتاحي لا يُسجَّل عند إنشاء الحساب (لا قيد محاسبي
        # يمكن بناؤه هنا لأن الطرف المقابل غير معروف) ⇒ رفض صريح بدل الإسقاط
        # الصامت، وإحالة إلى المسار المخصّص الذي يُنشئ قيداً متوازناً.
        if request.opening_balance is not None and request.opening_balance != 0:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail=(
                    "لا يمكن تحديد رصيد افتتاحي عند إنشاء الحساب — "
                    "استخدم شاشة الأرصدة الافتتاحية (POST /api/opening-balances) "
                    "ليُسجَّل بقيد محاسبي متوازن"
                ),
            )

        command = CreateAccountCommand(
            code=request.code,
            name=request.name,
            account_type=request.account_type,
            parent_code=request.parent_code,
            description=request.description,
            currency=request.currency,
            is_active=request.is_active,
            created_by=current_user["username"],
        )
        
        command_bus = bootstrap.container.resolve("command_bus")
        result = command_bus.dispatch(command)
        
        return ApiResponse(success=True, message="تم إنشاء الحساب بنجاح", data=result)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating account: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])

# =============================================================================
# 4. ACCOUNTING - Journal Entry Templates (قوالب القيود المحاسبية)
# =============================================================================
# تُتيح هذه المسارات للمحاسب حفظ قيد متكرر كقالب ثم استيراده لاحقاً
# وتعبئة المبالغ فقط. القوالب لا تُرحَّل ولا تُنشئ قيوداً بذاتها.

@router.get("/api/journal-templates", response_model=ApiResponse)
async def list_journal_templates(
    category: Optional[str] = Query(None),
    include_inactive: bool = Query(False),
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.view_entry"),
):
    """جلب جميع قوالب القيود مع بنودها"""
    try:
        from sqlalchemy import select
        from core.infrastructure.db.models import (
            JournalTemplateModel,
            JournalTemplateLineModel,
        )

        with bootstrap.uow() as uow:
            stmt = select(JournalTemplateModel)
            if category:
                stmt = stmt.where(JournalTemplateModel.category == category)
            if not include_inactive:
                stmt = stmt.where(JournalTemplateModel.is_active.is_(True))
            stmt = stmt.order_by(JournalTemplateModel.name)

            templates = uow.session.execute(stmt).scalars().all()

            result = []
            for tpl in templates:
                lines_stmt = (
                    select(JournalTemplateLineModel)
                    .where(JournalTemplateLineModel.template_id == tpl.id)
                    .order_by(JournalTemplateLineModel.line_order)
                )
                lines = uow.session.execute(lines_stmt).scalars().all()

                result.append({
                    "id": tpl.id,
                    "name": tpl.name,
                    "description": tpl.description,
                    "category": tpl.category,
                    "require_balance": tpl.require_balance,
                    "is_active": tpl.is_active,
                    "created_at": tpl.created_at.isoformat() if tpl.created_at else None,
                    "created_by": tpl.created_by,
                    "lines": [
                        {
                            "account_code": line.account_code,
                            "account_name": line.account_name,
                            "debit": float(line.debit_amount or 0),
                            "credit": float(line.credit_amount or 0),
                            "currency": line.currency,
                            "description": line.description,
                        }
                        for line in lines
                    ],
                })

            return ApiResponse(
                success=True,
                message="تم جلب قوالب القيود بنجاح",
                data={"items": result, "total": len(result)},
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing journal templates: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.get("/api/journal-templates/{template_id}", response_model=ApiResponse)
async def get_journal_template(
    template_id: int,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.view_entry"),
):
    """جلب قالب قيد واحد بالتفصيل"""
    try:
        from sqlalchemy import select
        from core.infrastructure.db.models import (
            JournalTemplateModel,
            JournalTemplateLineModel,
        )

        with bootstrap.uow() as uow:
            tpl = uow.session.get(JournalTemplateModel, template_id)
            if tpl is None:
                raise HTTPException(status_code=404, detail="القالب غير موجود")

            lines_stmt = (
                select(JournalTemplateLineModel)
                .where(JournalTemplateLineModel.template_id == tpl.id)
                .order_by(JournalTemplateLineModel.line_order)
            )
            lines = uow.session.execute(lines_stmt).scalars().all()

            return ApiResponse(
                success=True,
                message="تم جلب القالب بنجاح",
                data={
                    "id": tpl.id,
                    "name": tpl.name,
                    "description": tpl.description,
                    "category": tpl.category,
                    "require_balance": tpl.require_balance,
                    "is_active": tpl.is_active,
                    "lines": [
                        {
                            "account_code": line.account_code,
                            "account_name": line.account_name,
                            "debit": float(line.debit_amount or 0),
                            "credit": float(line.credit_amount or 0),
                            "currency": line.currency,
                            "description": line.description,
                        }
                        for line in lines
                    ],
                },
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error getting journal template: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post(
    "/api/journal-templates",
    response_model=ApiResponse,
    status_code=status.HTTP_201_CREATED,
)
async def create_journal_template(
    request: CreateJournalTemplateRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """إنشاء قالب قيد جديد"""
    try:
        from sqlalchemy import select
        from core.infrastructure.db.models import (
            JournalTemplateModel,
            JournalTemplateLineModel,
        )

        with bootstrap.uow() as uow:
            # منع تكرار الاسم
            exists = uow.session.execute(
                select(JournalTemplateModel.id).where(
                    JournalTemplateModel.name == request.name
                )
            ).first()
            if exists:
                return ApiResponse(
                    success=False,
                    message=f"يوجد قالب بهذا الاسم مسبقاً: {request.name}",
                )

            # جلب أسماء الحسابات للعرض
            account_names = {}
            from core.infrastructure.db.models import AccountModel

            codes = [line.account_code for line in request.lines]
            rows = uow.session.execute(
                select(AccountModel.code, AccountModel.name).where(
                    AccountModel.code.in_(codes)
                )
            ).all()
            account_names = {str(code): name for code, name in rows}

            tpl = JournalTemplateModel(
                name=request.name,
                description=request.description,
                category=request.category,
                require_balance=request.require_balance,
                is_active=True,
                created_by=current_user.get("username"),
            )
            uow.session.add(tpl)
            uow.session.flush()

            for idx, line in enumerate(request.lines):
                uow.session.add(
                    JournalTemplateLineModel(
                        template_id=tpl.id,
                        account_code=line.account_code,
                        account_name=account_names.get(line.account_code),
                        debit_amount=line.debit,
                        credit_amount=line.credit,
                        currency=line.currency or "USD",
                        description=line.description,
                        line_order=idx,
                    )
                )

            uow.session.commit()

            return ApiResponse(
                success=True,
                message="تم حفظ القالب بنجاح",
                data={"id": tpl.id, "name": tpl.name, "line_count": len(request.lines)},
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating journal template: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.put("/api/journal-templates/{template_id}", response_model=ApiResponse)
async def update_journal_template(
    template_id: int,
    request: CreateJournalTemplateRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """تحديث قالب قيد موجود (يستبدل البنود بالكامل)"""
    try:
        from sqlalchemy import delete, select
        from core.infrastructure.db.models import (
            JournalTemplateModel,
            JournalTemplateLineModel,
        )

        with bootstrap.uow() as uow:
            tpl = uow.session.get(JournalTemplateModel, template_id)
            if tpl is None:
                raise HTTPException(status_code=404, detail="القالب غير موجود")

            duplicate = uow.session.execute(
                select(JournalTemplateModel.id).where(
                    JournalTemplateModel.name == request.name,
                    JournalTemplateModel.id != template_id,
                )
            ).first()
            if duplicate:
                return ApiResponse(
                    success=False,
                    message=f"يوجد قالب آخر بهذا الاسم: {request.name}",
                )

            tpl.name = request.name
            tpl.description = request.description
            tpl.category = request.category
            tpl.require_balance = request.require_balance

            uow.session.execute(
                delete(JournalTemplateLineModel).where(
                    JournalTemplateLineModel.template_id == template_id
                )
            )

            for idx, line in enumerate(request.lines):
                uow.session.add(
                    JournalTemplateLineModel(
                        template_id=template_id,
                        account_code=line.account_code,
                        debit_amount=line.debit,
                        credit_amount=line.credit,
                        currency=line.currency or "USD",
                        description=line.description,
                        line_order=idx,
                    )
                )

            uow.session.commit()

            return ApiResponse(
                success=True,
                message="تم تحديث القالب بنجاح",
                data={"id": template_id, "name": tpl.name},
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error updating journal template: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete("/api/journal-templates/{template_id}", response_model=ApiResponse)
async def delete_journal_template(
    template_id: int,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """
    حذف قالب قيد.

    الحذف نهائي لأن القوالب ليست مستندات محاسبية ولا تؤثر على الأرصدة.
    """
    try:
        from core.infrastructure.db.models import JournalTemplateModel

        with bootstrap.uow() as uow:
            tpl = uow.session.get(JournalTemplateModel, template_id)
            if tpl is None:
                raise HTTPException(status_code=404, detail="القالب غير موجود")

            name = tpl.name
            uow.session.delete(tpl)
            uow.session.commit()

            return ApiResponse(
                success=True,
                message=f"تم حذف القالب: {name}",
                data={"id": template_id},
            )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error deleting journal template: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


# =============================================================================
# القيود الدورية المجدولة تلقائياً - Recurring Entries
# =============================================================================


def _date_str(value) -> Optional[str]:
    """تحويل حقل تاريخ (datetime أو date أو نص) إلى نص ISO للعرض."""
    from core.application.accounting.recurring_service import _as_datetime

    if value is None:
        return None
    dt = _as_datetime(value)
    return dt.date().isoformat() if dt else None


def _recurring_to_dict(rec) -> dict:
    """تحويل نموذج القيد الدوري إلى قاموس للعرض"""
    from core.application.accounting.recurring_service import parse_lines

    lines = parse_lines(rec.lines_json)
    return {
        "id": rec.id,
        "title": rec.title,
        "description": rec.description,
        "frequency": rec.frequency,
        "frequency_label": {
            "monthly": "شهري",
            "quarterly": "ربع سنوي",
            "yearly": "سنوي",
        }.get(rec.frequency, rec.frequency),
        "day_of_month": rec.day_of_month,
        "start_date": _date_str(rec.start_date),
        "end_date": _date_str(rec.end_date),
        "next_run_date": _date_str(rec.next_run_date),
        "last_run_date": _date_str(rec.last_run_date),
        "is_active": bool(rec.is_active),
        "auto_post": bool(rec.auto_post),
        "run_count": int(rec.run_count or 0),
        "total_amount": str(rec.total_amount or 0),
        "currency": rec.currency,
        "created_by": rec.created_by,
        "lines": [
            {
                "account_code": line["account_code"],
                "account_name": line["account_name"],
                "debit": str(line["debit"]),
                "credit": str(line["credit"]),
                "description": line["description"],
            }
            for line in lines
        ],
        "lines_count": len(lines),
    }


@router.get("/api/accounting/recurring", response_model=ApiResponse)
async def list_recurring_entries(
    is_active: Optional[bool] = Query(None),
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """جلب كل القيود الدورية المجدولة"""
    try:
        from sqlalchemy import select
        from core.infrastructure.db.models import RecurringEntryModel

        with bootstrap.uow() as uow:
            stmt = select(RecurringEntryModel)
            if is_active is not None:
                stmt = stmt.where(
                    RecurringEntryModel.is_active.is_(bool(is_active))
                )
            rows = uow.session.execute(
                stmt.order_by(
                    RecurringEntryModel.is_active.desc(),
                    RecurringEntryModel.next_run_date,
                )
            ).scalars().all()
            items = [_recurring_to_dict(r) for r in rows]

        return ApiResponse(
            success=True,
            message="تم جلب القيود الدورية بنجاح",
            data={"items": items, "total": len(items)},
        )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error listing recurring entries: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post(
    "/api/accounting/recurring",
    response_model=ApiResponse,
    status_code=status.HTTP_201_CREATED,
)
async def create_recurring_entry(
    request: CreateRecurringEntryRequest,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """
    إنشاء قيد دوري مجدول جديد.

    يُحسب ``next_run_date`` تلقائياً من تاريخ البداية والتكرار، وتُحفظ
    الخطوط كقالب في ``lines_json`` ولا تُرحَّل إلا عند الاستحقاق.
    """
    try:
        import json
        from sqlalchemy import select
        from core.infrastructure.db.models import (
            AccountModel,
            RecurringEntryModel,
        )
        from core.application.accounting.recurring_service import (
            first_run_date,
            total_amount_of,
        )

        with bootstrap.uow() as uow:
            dup = uow.session.execute(
                select(RecurringEntryModel.id).where(
                    RecurringEntryModel.title == request.title
                )
            ).first()
            if dup:
                return ApiResponse(
                    success=False,
                    message=f"يوجد قيد دوري بهذا الاسم مسبقاً: {request.title}",
                )

            codes = [line.account_code for line in request.lines]
            rows = uow.session.execute(
                select(AccountModel.code, AccountModel.name).where(
                    AccountModel.code.in_(codes)
                )
            ).all()
            account_names = {str(code): name for code, name in rows}

            missing = [c for c in codes if c not in account_names]
            if missing:
                return ApiResponse(
                    success=False,
                    message=f"حسابات غير موجودة في دليل الحسابات: {', '.join(missing)}",
                )

            lines_payload = [
                {
                    "account_code": line.account_code,
                    "account_name": account_names.get(line.account_code, ""),
                    "debit": str(line.debit),
                    "credit": str(line.credit),
                    "description": line.description or "",
                }
                for line in request.lines
            ]

            rec = RecurringEntryModel(
                title=request.title,
                description=request.description,
                frequency=request.frequency,
                day_of_month=request.day_of_month,
                start_date=request.start_date,
                end_date=request.end_date,
                next_run_date=first_run_date(
                    request.start_date, request.day_of_month
                ),
                is_active=True,
                auto_post=request.auto_post,
                lines_json=json.dumps(lines_payload, ensure_ascii=False),
                total_amount=sum(
                    (Decimal(str(line.debit)) for line in request.lines),
                    Decimal("0"),
                ),
                currency=request.currency,
                run_count=0,
                created_by=current_user.get("username"),
            )
            uow.session.add(rec)
            uow.session.flush()
            result = _recurring_to_dict(rec)
            uow.commit()

        return ApiResponse(
            success=True,
            message=f"تم إنشاء القيد الدوري: {request.title}",
            data=result,
        )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error creating recurring entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.patch(
    "/api/accounting/recurring/{recurring_id}/toggle", response_model=ApiResponse
)
async def toggle_recurring_entry(
    recurring_id: int,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """تفعيل أو إيقاف قيد دوري"""
    try:
        from core.infrastructure.db.models import RecurringEntryModel

        with bootstrap.uow() as uow:
            rec = uow.session.get(RecurringEntryModel, recurring_id)
            if rec is None:
                raise HTTPException(
                    status_code=404, detail="القيد الدوري غير موجود"
                )
            rec.is_active = not bool(rec.is_active)
            state = "تفعيل" if rec.is_active else "إيقاف"
            result = _recurring_to_dict(rec)
            uow.commit()

        return ApiResponse(
            success=True, message=f"تم {state} القيد الدوري بنجاح", data=result
        )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error toggling recurring entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.delete(
    "/api/accounting/recurring/{recurring_id}", response_model=ApiResponse
)
async def delete_recurring_entry(
    recurring_id: int,
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.create_entry"),
):
    """حذف قيد دوري مجدول"""
    try:
        from core.infrastructure.db.models import RecurringEntryModel

        with bootstrap.uow() as uow:
            rec = uow.session.get(RecurringEntryModel, recurring_id)
            if rec is None:
                raise HTTPException(
                    status_code=404, detail="القيد الدوري غير موجود"
                )
            title = rec.title
            uow.session.delete(rec)
            uow.commit()

        return ApiResponse(
            success=True, message=f"تم حذف القيد الدوري: {title}"
        )
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error deleting recurring entry: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])


@router.post("/api/accounting/recurring/run-due", response_model=ApiResponse)
async def run_due_recurring_entries(
    current_user: dict = Depends(get_current_user),
    _auth: object = require_permission("accounting.post_entry"),
):
    """
    تنفيذ كل القيود الدورية المستحقة الآن (توليد وترحيل يدوي).

    يُستخدم زر «تنفيذ القيود المستحقة الآن» في شاشة القيود الدورية.
    """
    try:
        # ✅ P4: التنفيذ عبر مدير المهام الموحّد (نفس مسار الإقلاع) — الجلسة
        # والمعاملة والإحصاءات تأتي من هناك، والأخطاء تُجمع لا تُرفع.
        from core.application.jobs.manager import run_job

        command_bus = bootstrap.container.resolve("command_bus")
        session_factory = bootstrap.container.resolve("session_factory")
        result = run_job("due_recurring_entries", session_factory, command_bus)
        stats = result.stats

        message = (
            f"تم توليد {stats['generated']} قيد دوري"
            if stats["generated"]
            else "لا توجد قيود دورية مستحقة الآن"
        )
        return ApiResponse(success=True, message=message, data=stats)
    except (HTTPException, PermissionDeniedError):
        raise
    except Exception as e:
        logger.error(f"Error running due recurring entries: {e}", exc_info=True)
        return ApiResponse(success=False, message=str(e), errors=[str(e)])
