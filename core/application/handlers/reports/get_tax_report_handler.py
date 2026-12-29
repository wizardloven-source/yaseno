# core/application/handlers/reports/get_tax_report_handler.py
"""
Get Tax Report Handler - معالج تقرير الضرائب

النسخة السابقة كانت تُرجع أصفاراً ثابتة ورقماً وهمياً (100) لكل قاعدة ضريبية،
وهو ما يخالف مبدأ التقارير المالية المبني على البيانات المرحّلة فعلياً.

الآن يقرأ المعالج الأرقام من مصادرها الحقيقية:
- المبيعات الخاضعة للضريبة والضريبة المحصّلة: جدول invoices بحالة posted.
- الضريبة المدفوعة على المشتريات: جدول supplier_invoices بحالة posted.
- صافي الضريبة المستحقة = المحصّلة − المدفوعة.

كل استعلام محمي بـ try/except حتى لا يتعطل التقرير كلياً إذا كان أحد الجدولين
غير موجود في قاعدة البيانات، بل يهبط بهدوء إلى الصفر.
"""

import logging
from datetime import datetime
from decimal import Decimal

from sqlalchemy import text

from core.application.handlers.base_handler import BaseQueryHandler
from core.application.security.authorization import UserContext, require_permission, Permission

logger = logging.getLogger(__name__)

# استعلام ضريبة المبيعات المحصّلة من الفواتير المرحّلة
_SALES_TAX_SQL = text(
    "SELECT COALESCE(SUM(subtotal), 0) AS taxable, "
    "COALESCE(SUM(tax_amount), 0) AS collected "
    "FROM invoices "
    "WHERE status = 'posted' "
    "AND invoice_date::date >= :from_date AND invoice_date::date <= :to_date "
    "AND UPPER(COALESCE(currency, 'USD')) = :currency"
)

# استعلام ضريبة المشتريات المدفوعة من فواتير الموردين المرحّلة (جدول SQL خام)
_PURCHASE_TAX_SQL = text(
    "SELECT COALESCE(SUM(tax_amount), 0) AS paid "
    "FROM supplier_invoices "
    "WHERE status = 'posted' "
    "AND invoice_date::date >= :from_date AND invoice_date::date <= :to_date "
    "AND UPPER(COALESCE(currency, 'USD')) = :currency"
)


class GetTaxReportHandler(BaseQueryHandler):
    """
    معالج تقرير الضرائب

    يقوم بتوليد تقرير شامل عن الضرائب لفترة محددة بناءً على المستندات المرحّلة
    """

    def __init__(self, tax_repo, tax_period_repo, ledger_engine, uow):
        self._tax_repo = tax_repo
        self._tax_period_repo = tax_period_repo
        self._ledger_engine = ledger_engine
        self._uow = uow

    # ------------------------------------------------------------------
    # قراءة الأرقام الحقيقية من قاعدة البيانات
    # ------------------------------------------------------------------

    def _read_sales_tax(self, from_date, to_date, currency):
        """
        قراءة المبيعات الخاضعة للضريبة والضريبة المحصّلة.

        Returns:
            (Decimal, Decimal): (المبيعات الخاضعة, الضريبة المحصّلة)
            يُعيد (0, 0) عند أي فشل في القراءة بدل إسقاط التقرير كله.
        """
        try:
            row = self._uow.session.execute(
                _SALES_TAX_SQL,
                {"from_date": from_date, "to_date": to_date, "currency": currency},
            ).mappings().first()
            if not row:
                return Decimal('0'), Decimal('0')
            return (
                Decimal(str(row.get('taxable') or 0)),
                Decimal(str(row.get('collected') or 0)),
            )
        except Exception as exc:  # جدول مفقود أو جلسة غير مهيّأة
            logger.warning(f"تعذّرت قراءة ضريبة المبيعات: {exc}")
            return Decimal('0'), Decimal('0')

    def _read_purchase_tax(self, from_date, to_date, currency):
        """
        قراءة الضريبة المدفوعة على المشتريات.

        Returns:
            Decimal: الضريبة المدفوعة، أو صفر عند الفشل.
        """
        try:
            row = self._uow.session.execute(
                _PURCHASE_TAX_SQL,
                {"from_date": from_date, "to_date": to_date, "currency": currency},
            ).mappings().first()
            if not row:
                return Decimal('0')
            return Decimal(str(row.get('paid') or 0))
        except Exception as exc:
            logger.warning(f"تعذّرت قراءة ضريبة المشتريات: {exc}")
            return Decimal('0')

    @staticmethod
    def _attributed_rule(tax_rules):
        """
        القاعدة التي تُنسب إليها الضريبة المحصّلة.

        الفواتير لا تحمل حقل «نوع الضريبة»، لذا تُنسب الضريبة المحصّلة إلى نوع
        القاعدة الضريبية الافتراضية النشطة (أو أول قاعدة إن لم توجد افتراضية).
        """
        for rule in tax_rules:
            if getattr(rule, 'is_default', False):
                return rule
        return tax_rules[0] if tax_rules else None

    @require_permission(Permission.VIEW_TRIAL_BALANCE)
    def handle(self, query, user_context: UserContext = None):
        """
        تنفيذ توليد تقرير الضرائب

        Args:
            query: GetTaxReportQuery
            user_context: سياق المستخدم

        Returns:
            dict: تقرير الضرائب
        """
        logger.info(f"Generating tax report for period: {query.from_date} to {query.to_date}")

        # جلب القواعد الضريبية
        tax_rules = self._tax_repo.get_all(include_inactive=False)

        # جلب الفترة الضريبية
        tax_period = self._tax_period_repo.get_by_date(query.to_date) if query.to_date else None

        # عملة التقرير: كل رقم في التقرير بعملة واحدة حتى تكون المقارنة ذات معنى
        currency = str(getattr(query, 'currency', None) or 'USD').strip().upper()
        if len(currency) != 3:
            currency = 'USD'

        # ========== الأرقام الحقيقية من المستندات المرحّلة ==========
        total_taxable_sales = Decimal('0')
        total_tax_collected = Decimal('0')
        total_tax_paid = Decimal('0')

        if query.from_date and query.to_date:
            total_taxable_sales, total_tax_collected = self._read_sales_tax(
                query.from_date, query.to_date, currency
            )
            total_tax_paid = self._read_purchase_tax(
                query.from_date, query.to_date, currency
            )

        # صافي الضريبة المستحقة = المحصّلة − المدفوعة
        tax_summary = {
            'total_taxable_sales': total_taxable_sales,
            'total_tax_collected': total_tax_collected,
            'total_tax_paid': total_tax_paid,
            'net_tax_due': total_tax_collected - total_tax_paid,
        }

        # تفصيل حسب نوع الضريبة
        tax_by_type = {}
        for rule in tax_rules:
            tax_type = rule.tax_type.value
            if tax_type not in tax_by_type:
                tax_by_type[tax_type] = {
                    'tax_type': tax_type,
                    'total_amount': Decimal('0'),
                    'total_tax': Decimal('0')
                }

        # الضريبة المحصّلة تُنسب إلى نوع القاعدة المطبَّقة (القاعدة الافتراضية النشطة)
        attributed = self._attributed_rule(tax_rules)
        tax_type_filter = (getattr(query, 'tax_type', None) or '').strip().lower()
        if attributed is not None:
            attributed_type = attributed.tax_type.value
            matches_filter = (not tax_type_filter) or (tax_type_filter == attributed_type)
            if matches_filter and attributed_type in tax_by_type:
                tax_by_type[attributed_type]['total_amount'] = total_taxable_sales
                tax_by_type[attributed_type]['total_tax'] = total_tax_collected

        return {
            "success": True,
            "report_type": "tax",
            "from_date": query.from_date.isoformat() if query.from_date else None,
            "to_date": query.to_date.isoformat() if query.to_date else None,
            "period": tax_period.code if tax_period else None,
            "data": {
                "currency": currency,
                "summary": {
                    "total_taxable_sales": float(tax_summary['total_taxable_sales']),
                    "total_tax_collected": float(tax_summary['total_tax_collected']),
                    "total_tax_paid": float(tax_summary['total_tax_paid']),
                    "net_tax_due": float(tax_summary['net_tax_due'])
                },
                "by_type": list(tax_by_type.values()),
                "rules": [{
                    'code': rule.code.value,
                    'name': rule.name,
                    'rate': float(rule.rate.rate),
                    'tax_type': rule.tax_type.value,
                    'calculation_type': rule.calculation_type.value,
                    'is_active': rule.is_active
                } for rule in tax_rules]
            },
            "generated_at": datetime.now().isoformat()
        }
