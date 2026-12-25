# core/bootstrap/seed.py
"""
إدخال البيانات الافتراضية - مستخرجة من bootstrap.py
"""

import logging
from datetime import date, datetime
from decimal import Decimal
from typing import Optional, Dict, Any, List

logger = logging.getLogger(__name__)



# The permission catalogue is REFERENCE DATA, not schema -- but the routes
# gate on these codes, so a code that is not in the database is a code no
# role can ever hold, and the route becomes super-admin-only by accident.
#
# It is kept at module scope (not inside _seed_permissions) so the startup
# migration can import it. Provisioning the catalogue must not depend on
# seed_all() having run: that was the cause of the drift this fixes.
PERMISSION_CATALOGUE = [
        # Accounting
        ("accounting.view_entry", "عرض القيد المحاسبي", "accounting"),
        ("accounting.create_entry", "إنشاء قيد محاسبي", "accounting"),
        ("accounting.post_entry", "ترحيل قيد محاسبي", "accounting"),
        ("accounting.reverse_entry", "عكس قيد محاسبي", "accounting"),
        ("accounting.view_trial_balance", "عرض ميزان المراجعة", "accounting"),
        ("accounting.view_account_balance", "عرض رصيد الحساب", "accounting"),
        ("accounting.close_period", "إغلاق الفترة المالية", "accounting"),
        ("accounting.open_period", "فتح الفترة المالية", "accounting"),
        ("accounting.view_audit_log", "عرض سجل التدقيق", "accounting"),
        # Added in Phase 1 hardening: accounting.py gated POST /api/accounts
        # on "manage_accounts", a code that does not exist in the catalogue,
        # so the endpoint was unreachable for every non-super-admin. Kept
        # admin/accountant-level: creating the chart of accounts is a
        # privileged operation.
        ("accounting.manage_accounts", "إدارة الحسابات", "accounting"),
        
        # Invoicing
        ("invoicing.view_invoice", "عرض الفاتورة", "invoicing"),
        ("invoicing.create_invoice", "إنشاء فاتورة", "invoicing"),
        ("invoicing.post_invoice", "ترحيل فاتورة", "invoicing"),
        ("invoicing.cancel_invoice", "إلغاء فاتورة", "invoicing"),
        # Added in Phase 1: line-item add/edit/delete on a draft invoice,
        # and returning an invoice (a credit movement, not a cancellation).
        ("invoicing.edit_invoice", "تعديل بنود الفاتورة", "invoicing"),
        ("invoicing.return_invoice", "إرجاع فاتورة", "invoicing"),
        
        # Products
        ("products.view_product", "عرض المنتج", "products"),
        ("products.create_product", "إنشاء منتج", "products"),
        ("products.update_product", "تحديث منتج", "products"),
        ("products.delete_product", "حذف منتج", "products"),
        ("products.update_stock", "تحديث المخزون", "products"),
        
        # Customers
        ("customers.view_customer", "عرض العميل", "customers"),
        ("customers.create_customer", "إنشاء عميل", "customers"),
        ("customers.update_customer", "تحديث عميل", "customers"),
        ("customers.delete_customer", "حذف عميل", "customers"),
        
        # Suppliers
        ("suppliers.view_supplier", "عرض المورد", "suppliers"),
        ("suppliers.create_supplier", "إنشاء مورد", "suppliers"),
        ("suppliers.update_supplier", "تحديث مورد", "suppliers"),
        ("suppliers.delete_supplier", "حذف مورد", "suppliers"),
        
        # Funds
        ("funds.view_fund", "عرض الصندوق", "funds"),
        ("funds.create_fund", "إنشاء صندوق", "funds"),
        ("funds.update_fund", "تحديث صندوق", "funds"),
        ("funds.delete_fund", "حذف صندوق", "funds"),
        ("funds.deposit", "إيداع في الصندوق", "funds"),
        ("funds.withdraw", "سحب من الصندوق", "funds"),
        ("funds.transfer", "تحويل بين الصناديق", "funds"),
        
        # Projects
        # Added in Phase 1 security fix (P0-04): api_routers/projects.py
        # had no permission checks on its mutating routes, and no
        # projects.* permission existed to check against. Follows the same
        # "module.action" convention as every other entry above.
        ("projects.view_project", "عرض المشروع", "projects"),
        ("projects.create_project", "إنشاء مشروع", "projects"),
        ("projects.update_project", "تحديث مشروع", "projects"),
        ("projects.delete_project", "حذف مشروع", "projects"),
        ("projects.change_status", "تغيير حالة المشروع", "projects"),
        ("projects.record_expense", "تسجيل مصروف المشروع", "projects"),
        ("projects.set_budget", "تعيين ميزانية المشروع", "projects"),

        # Inventory
        # Added in Phase 1: the stock movement / batch / transfer routes had
        # no permission check, so any logged-in user could write stock,
        # which flows straight into inventory valuation and COGS.
        ("inventory.create_movement", "إنشاء حركة مخزون", "inventory"),
        ("inventory.create_batch", "إنشاء دفعة مخزون", "inventory"),
        ("inventory.consume_batch", "استهلاك دفعة مخزون", "inventory"),
        ("inventory.create_transfer", "إنشاء تحويل مخزون", "inventory"),
        ("inventory.complete_transfer", "إتمام تحويل مخزون", "inventory"),

        # Fixed Assets
        # Added in Phase 1: api_routers/workflows.py had no permission
        # checks. Depreciation and disposal post to the accounting ledger,
        # so these are granted to the accountant (see _seed_roles).
        ("assets.create_asset", "إضافة أصل ثابت", "assets"),
        ("assets.run_depreciation", "تشغيل الإهلاك الشهري", "assets"),
        ("assets.post_depreciation", "ترحيل إهلاك أصل", "assets"),
        ("assets.dispose_asset", "استبعاد أصل ثابت", "assets"),

        # Workflows
        # Workflow definitions are administrative configuration, so these
        # are admin-level (no non-admin role is granted them).
        ("workflows.create_workflow", "إنشاء سير عمل", "workflows"),
        ("workflows.update_workflow", "تحديث سير عمل", "workflows"),
        ("workflows.delete_workflow", "حذف سير عمل", "workflows"),
        ("workflows.activate_workflow", "تفعيل سير عمل", "workflows"),
        ("workflows.deactivate_workflow", "تعطيل سير عمل", "workflows"),

        # Approval Requests
        # Added in Phase 1: the approval endpoints had no permission check,
        # so any logged-in user could approve a financial request.
        ("approvals.create_request", "إنشاء طلب موافقة", "approvals"),
        ("approvals.submit_request", "تقديم طلب موافقة", "approvals"),
        ("approvals.approve_request", "الموافقة على طلب", "approvals"),
        ("approvals.reject_request", "رفض طلب موافقة", "approvals"),
        ("approvals.cancel_request", "إلغاء طلب موافقة", "approvals"),
        ("approvals.escalate_request", "تصعيد طلب موافقة", "approvals"),
        ("approvals.reassign_request", "إعادة تعيين طلب موافقة", "approvals"),
        ("approvals.batch_approve", "اعتماد دفعة من الطلبات", "approvals"),
        ("approvals.batch_reject", "رفض دفعة من الطلبات", "approvals"),
        
        # Settings
        ("settings.view_settings", "عرض الإعدادات", "settings"),
        ("settings.update_settings", "تحديث الإعدادات", "settings"),
        ("settings.manage_users", "إدارة المستخدمين", "settings"),
        ("settings.manage_roles", "إدارة الأدوار", "settings"),
        # Added in Phase 1 hardening: these configuration sub-resources
        # (currencies, sites, cost centers, branches, fiscal periods) are
        # administered from the Settings screen but their mutating routes
        # had no permission check at all. They follow the existing
        # `settings.manage_*` convention and are admin-level: the seeded
        # accountant/auditor/analyst roles intentionally hold no
        # `settings.*` permission, so this introduces no regression for
        # them. The admin role is unaffected -- it receives every
        # permission via permission_repo.list_all() and additionally
        # bypasses checks through is_super_admin.
        ("settings.manage_currencies", "إدارة العملات", "settings"),
        ("settings.manage_sites", "إدارة المواقع", "settings"),
        ("settings.manage_centers", "إدارة مراكز التكلفة", "settings"),
        ("settings.manage_branches", "إدارة الفروع", "settings"),
        ("settings.manage_fiscal_periods", "إدارة الفترات المالية", "settings"),
        ("system_config", "إعدادات النظام", "settings"),
        
        # Financial Statements
        ("financial_statements.view_income_statement", "عرض قائمة الدخل", "financial"),
        ("financial_statements.view_balance_sheet", "عرض الميزانية العمومية", "financial"),
        ("financial_statements.view_cash_flow", "عرض قائمة التدفقات النقدية", "financial"),
        ("financial_statements.generate_reports", "توليد التقارير المالية", "financial"),
        
        # Purchasing
        ("purchasing.view_order", "عرض أمر الشراء", "purchasing"),
        ("purchasing.create_order", "إنشاء أمر شراء", "purchasing"),
        ("purchasing.post_order", "ترحيل أمر شراء", "purchasing"),
        ("purchasing.receive_order", "استلام أمر شراء", "purchasing"),
        # Added in Phase 1: a purchase return is a distinct action from
        # receiving -- it moves stock back out and reverses the receipt.
        ("purchasing.return_order", "إرجاع أمر شراء", "purchasing"),
        
        # Payments
        ("payments.view_payment", "عرض الدفعة", "payments"),
        ("payments.create_payment", "إنشاء دفعة", "payments"),
        # Added in Phase 1: editing a DRAFT/PENDING payment. Gated because
        # mutating an amount on a completed payment would desynchronise the
        # payments table from the ledger; the route enforces status, and this
        # code only decides WHO may call it (Settings -> Roles).
        ("payments.update_payment", "تعديل دفعة", "payments"),
        ("payments.complete_payment", "إكمال دفعة", "payments"),
        ("payments.approve_payment", "اعتماد دفعة", "payments"),
        # Added in Phase 1. These codes exist so the route can be gated at
        # all; WHO holds them is decided by the application buyer in
        # Settings -> Roles, not by the seed data. The grants further down
        # are only initial defaults applied when a role is first created
        # (`if not accountant_role:`), so the buyer overrides them at will.
        ("payments.submit_payment", "تقديم دفعة", "payments"),
        ("payments.reject_payment", "رفض دفعة", "payments"),
        ("payments.cancel_payment", "إلغاء دفعة", "payments"),
        ("payments.delete_payment", "حذف دفعة", "payments"),
        ("payments.allocate_payment", "توزيع دفعة", "payments"),
        
        # Reports
        ("reports.view_reports", "عرض التقارير", "reports"),
        ("reports.export_reports", "تصدير التقارير", "reports"),
        # Added in Phase 1: creating a budget writes a plan of record.
        ("reports.manage_budgets", "إدارة الموازنات", "reports"),

        # Reconciliation
        # Added in Phase 1. The FX revaluation route reuses
        # accounting.post_entry because it writes ledger entries.
        ("reconciliations.create_reconciliation", "إنشاء تسوية", "reconciliations"),
        ("reconciliations.view_reconciliation", "عرض التسويات", "reconciliations"),
        ("reconciliations.match_reconciliation", "مطابقة بنود تسوية", "reconciliations"),
        ("reconciliations.complete_reconciliation", "إتمام تسوية", "reconciliations"),

        # Integrations
        # Added in Phase 1: one code covers the whole Google sync surface
        # (credentials, OAuth start/reset, toggle, manual run). It is
        # admin-level: it hands the app access to the buyer's Google data.
        ("integrations.manage_google_sync", "إدارة مزامنة Google", "integrations"),
        
        # Sales Cycle
        ("sales.view_quotation", "عرض عرض سعر", "sales"),
        ("sales.create_quotation", "إنشاء عرض سعر", "sales"),
        ("sales.update_quotation", "تحديث عرض سعر", "sales"),
        ("sales.convert_quotation", "تحويل عرض سعر لأمر بيع", "sales"),
        ("sales.view_order", "عرض أمر بيع", "sales"),
        ("sales.create_order", "إنشاء أمر بيع", "sales"),
        ("sales.update_order", "تحديث أمر بيع", "sales"),
        ("sales.confirm_order", "تأكيد أمر بيع", "sales"),
        ("sales.cancel_order", "إلغاء أمر بيع", "sales"),
        ("sales.create_invoice", "إصدار فاتورة من أمر بيع", "sales"),
        ("sales.view_delivery", "عرض إشعار تسليم", "sales"),
        ("sales.create_delivery", "إنشاء إشعار تسليم", "sales"),
        ("sales.complete_delivery", "إكمال إشعار تسليم", "sales"),
        ("sales.cancel_delivery", "إلغاء إشعار تسليم", "sales"),
        ("sales.view_picking", "عرض قوائم الانتقاء", "sales"),
        ("sales.pick_picking", "انتقاء الأصناف", "sales"),
        ("sales.pack_picking", "تغليف قائمة الانتقاء", "sales"),
        ("sales.cancel_picking", "إلغاء قائمة انتقاء", "sales"),
        ("sales.view_shipping", "عرض الشحنات", "sales"),
        ("sales.create_shipping", "إنشاء شحنة", "sales"),
        ("sales.confirm_shipping", "تأكيد شحنة", "sales"),
        
        # Point of Sale (POS)
        ("pos.open_session", "فتح جلسة نقطة بيع", "pos"),
        ("pos.close_session", "إغلاق جلسة نقطة بيع", "pos"),
        ("pos.reconcile_cash", "مطابقة النقدية لجلسة نقطة البيع", "pos"),
        ("pos.sell", "إجراء عملية بيع من نقطة البيع", "pos"),
        ("pos.credit_sale", "بيع آجل من نقطة البيع", "pos"),
        ("pos.apply_discount", "تطبيق خصم في نقطة البيع", "pos"),
        ("pos.return", "إرجاع مبيع من نقطة البيع", "pos"),
        ("pos.void_receipt", "إلغاء إيصال نقطة البيع", "pos"),
        ("pos.view_sales", "عرض مبيعات نقطة البيع", "pos"),
        ("pos.manage_holds", "إدارة الأصناف المعلقة", "pos"),
    # Data import. Added because api_routers/imports.py gated its single
    # bulk-import route on "system_config" -- a bare name with no namespace,
    # unlike all 132 other catalogue codes, and absent from the catalogue
    # entirely, so that route could never pass for a non-super-admin. The
    # name also described it wrongly: the endpoint takes a file, an entity
    # and a column mapping and writes business records, so it is not system
    # configuration. Granted to no role -- who may bulk-import is the
    # buyer's call in Settings -> Roles, not something a catalogue entry
    # decides.
    ("imports.manage_import", "استيراد بيانات", "imports"),

    # Cheques / commercial papers (الحزمة المتقدمة الثانية - M5.00)
    ("cheques.create_cheque", "تسجيل شيك جديد", "cheques"),
    ("cheques.deposit_cheque", "إيداع شيك للتحصيل", "cheques"),
    ("cheques.collect_cheque", "تأكيد تحصيل شيك", "cheques"),
    ("cheques.bounce_cheque", "تسجيل ارتداد شيك", "cheques"),
    ("cheques.view_cheques", "عرض الشيكات", "cheques"),

    # Payroll & advances (الحزمة المتقدمة الثانية - M5.02)
    ("payroll.manage_employees", "إدارة بطاقات الموظفين", "payroll"),
    ("payroll.create_advance", "تسجيل سلفة أو مكافأة للموظف", "payroll"),
    ("payroll.generate_run", "توليد مسير رواتب", "payroll"),
    ("payroll.approve_run", "اعتماد مسير الرواتب وترحيل القيد", "payroll"),
    ("payroll.view_payroll", "عرض مسيرات الرواتب", "payroll"),
]

class SeedData:
    """
    إدخال البيانات الافتراضية للنظام
    
    الميزات:
        1. إدخال الصلاحيات (Permissions)
        2. إدخال الأدوار (Roles)
        3. إدخال مستخدم Admin
        4. إدخال الحسابات المحاسبية الافتراضية
        5. إدخال السنة المالية
        6. إدخال قواعد الضرائب
        7. إدخال العملات
    """
    
    def __init__(self):
        self._seeded = False
    
    def seed_all(self, uow) -> None:
        """إدخال جميع البيانات الافتراضية"""
        if self._seeded:
            logger.info("Data already seeded, skipping")
            return
        
        logger.info("🌱 Starting data seeding...")
        
        self.seed_auth_structure(uow)
        # راية اختيارية: تثبيت عميل جديد يبدأ **بلا مستخدمين** حتى يُنشئ
        # مديره من معالج الإعداد الأولي (المشغّل يكتب SEED_ADMIN_USER=false).
        # الأدوار والصلاحيات والعملات والتقويم تُزرع دائماً — هي بنية لا
        # بيانات دخول، ويحتاجها المعالج ليربط المدير بدور admin.
        if self._seed_admin_user_enabled():
            self._seed_admin_user(uow)
        else:
            logger.info("   ℹ️ Admin user seeding skipped (SEED_ADMIN_USER=false)")
        self._seed_fiscal_year(uow)
        self._seed_tax_rules(uow)
        self._seed_currencies(uow)
        
        self._seeded = True
        logger.info("✅ Data seeding completed")

    def seed_auth_structure(self, uow) -> None:
        """
        زرع بنية المصادقة: الصلاحيات ثم الأدوار — بلا أي حساب دخول.

        تُفصل عن `seed_all` لأنها ليست «بيانات افتراضية» بل **بنية لازمة**
        للتشغيل: معالج الإعداد الأولي يبحث عن دور `admin` ليربط به المدير،
        وغيابه يجعله يرفض كل محاولة بخطأ «النظام غير جاهز» إلى الأبد.

        الدالتان آمنتان للتكرار (تتحقّقان من الوجود قبل الإدراج)، فاستدعاؤها
        عند كل إقلاع لا يضاعف الصفوف ولا يمسّ أدواراً عدّلها المستخدم.
        """
        self._seed_permissions(uow)
        self._seed_roles(uow)

    def seed_reference_currencies(self, uow) -> None:
        """
        زرع العملات المرجعية فقط — بلا سنة مالية ولا قواعد ضريبية.

        تفصلها عن `seed_all` لأنها مرجع لا بيانات تشغيل: المنشأة تحتاج
        عملة أساسية لتظهر مبالغها، ومعالج الإعداد الأولي يثبّت عملة
        المستخدم على صف موجود. آمنة للتكرار (تتحقّق من الكود أولاً).
        """
        self._seed_currencies(uow)
    
    @staticmethod
    def _seed_admin_user_enabled() -> bool:
        """
        هل يُزرع حساب admin الافتراضي؟
        
        الافتراضي True حفاظاً على التوافق (اختبارات، نشر تطويري، عميل قائم
        لا يملك الراية في .env). التثبيت الرسمي للعميل يضبطها false لأن
        المعالج الأولي هو من ينشئ المدير، وكلمة سر معروفة منشورة في الكود
        (Admin@123!) ليست مقبولة لحساب سوبر أدمن على جهاز عميل.
        """
        import os
        flag = os.getenv("SEED_ADMIN_USER", "").strip().lower()
        # الراية الصريحة هي المرجع الأول: .env قد يحمل ADMIN_PASSWORD قديماً،
        # ولا يجوز أن يُبطل قرار «لا مدير افتراضي».
        if flag in ("false", "0", "no", "off"):
            return False
        if flag in ("true", "1", "yes", "on"):
            return True
        # بلا راية: ADMIN_PASSWORD صريح في البيئة = طلب صريح لإنشاء الحساب.
        if os.getenv("ADMIN_PASSWORD", "").strip():
            return True
        return True
    
    # =========================================================================
    # الصلاحيات (Permissions)
    # =========================================================================
    
    def _seed_permissions(self, uow) -> None:
        """إدخال الصلاحيات"""
        from core.domain.auth.entities import Permission
        from core.domain.auth.value_objects import PermissionId
        
        permission_repo = uow.permissions
        
        default_permissions = PERMISSION_CATALOGUE
        
        for code, name, category in default_permissions:
            existing = permission_repo.get_by_code(code)
            if not existing:
                permission = Permission(
                    id=PermissionId.generate(),
                    code=code,
                    name=name,
                    category=category,
                    is_active=True,
                    created_by="system"
                )
                permission_repo.save(permission)
        
        logger.info(f"   ✅ Seeded {len(default_permissions)} permissions")
    
    # =========================================================================
    # الأدوار (Roles)
    # =========================================================================
    
    def _seed_roles(self, uow) -> None:
        """إدخال الأدوار"""
        from core.domain.auth.entities import Role
        from core.domain.auth.value_objects import RoleId
        
        role_repo = uow.roles
        permission_repo = uow.permissions
        
        # 1. Admin Role
        admin_role = role_repo.get_by_name("admin")
        if not admin_role:
            admin_role = Role(
                id=RoleId.generate(),
                name="admin",
                display_name="مدير النظام",
                description="صلاحيات كاملة على النظام",
                is_admin=True,
                is_active=True,
                created_by="system"
            )
            all_permissions = permission_repo.list_all()
            for perm in all_permissions:
                admin_role.permissions.append(perm)
            role_repo.save(admin_role)
            logger.info("   ✅ Admin role created")
        
        # 2. Accountant Role
        accountant_role = role_repo.get_by_name("accountant")
        if not accountant_role:
            accountant_role = Role(
                id=RoleId.generate(),
                name="accountant",
                display_name="محاسب",
                description="صلاحيات المحاسبة",
                is_admin=False,
                is_active=True,
                created_by="system"
            )
            perm_codes = [
                "accounting.view_entry", "accounting.create_entry", "accounting.post_entry",
                "accounting.view_trial_balance", "accounting.view_account_balance",
                # Added in Phase 1: POST /api/accounts is gated on this code, so
                # without it accountants cannot create chart-of-accounts entries.
                "accounting.manage_accounts",
                # Added in Phase 1: fixed assets and approval requests are
                # part of the accountant's daily workflow (depreciation and
                # disposal post to the ledger, approvals release payments).
                "assets.create_asset", "assets.run_depreciation",
                "assets.post_depreciation", "assets.dispose_asset",
                "approvals.create_request", "approvals.submit_request",
                "approvals.approve_request", "approvals.reject_request",
                "approvals.cancel_request", "approvals.escalate_request",
                "approvals.reassign_request", "approvals.batch_approve",
                "approvals.batch_reject",
                # Added in Phase 1: stock writes drive inventory valuation and
                # COGS. NOTE there is no warehouse / stock-clerk role in the
                # seed data, so the accountant is the closest fit; if such a
                # role is added later, move these codes to it.
                "inventory.create_movement", "inventory.create_batch",
                "inventory.consume_batch", "inventory.create_transfer",
                "inventory.complete_transfer",
                # Added in Phase 1: the payment submit/reject/cancel/delete/
                # allocate routes had no permission check. These are INITIAL
                # DEFAULTS ONLY, written once when the accountant role is first
                # created. The application buyer can grant, move or revoke every
                # one of them in Settings -> Roles at any time, which is where
                # this decision actually belongs.
                "payments.submit_payment", "payments.reject_payment",
                "payments.cancel_payment", "payments.delete_payment",
                "payments.allocate_payment",
                # Added in Phase 1: bank reconciliations are financial records.
                "reconciliations.view_reconciliation",
                "invoicing.view_invoice", "invoicing.create_invoice", "invoicing.post_invoice",
                "products.view_product", "customers.view_customer", "suppliers.view_supplier",
                "funds.view_fund", "funds.deposit", "funds.withdraw",
                "financial_statements.view_income_statement",
                "financial_statements.view_balance_sheet",
                "financial_statements.view_cash_flow",
                "purchasing.view_order", "purchasing.create_order", "purchasing.post_order",
                "payments.view_payment", "payments.create_payment",
                "payments.update_payment",
            ]
            for code in perm_codes:
                perm = permission_repo.get_by_code(code)
                if perm:
                    accountant_role.permissions.append(perm)
            role_repo.save(accountant_role)
            logger.info("   ✅ Accountant role created")
        
        # 3. Auditor Role
        auditor_role = role_repo.get_by_name("auditor")
        if not auditor_role:
            auditor_role = Role(
                id=RoleId.generate(),
                name="auditor",
                display_name="مدقق",
                description="صلاحيات القراءة فقط",
                is_admin=False,
                is_active=True,
                created_by="system"
            )
            perm_codes = [
                "accounting.view_entry", "accounting.view_trial_balance",
                "accounting.view_account_balance", "accounting.view_audit_log",
                "invoicing.view_invoice", "products.view_product",
                "customers.view_customer", "suppliers.view_supplier",
                "funds.view_fund", "settings.view_settings",
                "financial_statements.view_income_statement",
                "financial_statements.view_balance_sheet",
                "financial_statements.view_cash_flow",
                "reports.view_reports",
            ]
            for code in perm_codes:
                perm = permission_repo.get_by_code(code)
                if perm:
                    auditor_role.permissions.append(perm)
            role_repo.save(auditor_role)
            logger.info("   ✅ Auditor role created")
        
        # 4. Financial Analyst Role
        analyst_role = role_repo.get_by_name("financial_analyst")
        if not analyst_role:
            analyst_role = Role(
                id=RoleId.generate(),
                name="financial_analyst",
                display_name="محلل مالي",
                description="صلاحيات التقارير المالية",
                is_admin=False,
                is_active=True,
                created_by="system"
            )
            perm_codes = [
                "accounting.view_entry", "accounting.view_trial_balance",
                "accounting.view_account_balance",
                "financial_statements.view_income_statement",
                "financial_statements.view_balance_sheet",
                "financial_statements.view_cash_flow",
                "financial_statements.generate_reports",
                "reports.view_reports", "reports.export_reports",
                "products.view_product", "customers.view_customer",
                "suppliers.view_supplier", "funds.view_fund",
            ]
            for code in perm_codes:
                perm = permission_repo.get_by_code(code)
                if perm:
                    analyst_role.permissions.append(perm)
            role_repo.save(analyst_role)
            logger.info("   ✅ Financial Analyst role created")
    
    # =========================================================================
    # مستخدم Admin
    # =========================================================================
    
    def _seed_admin_user(self, uow) -> None:
        """إدخال مستخدم Admin"""
        from core.domain.auth.entities import User
        from core.domain.auth.value_objects import UserId
        from core.application.security.password_hasher import PasswordHasher
        
        user_repo = uow.users
        role_repo = uow.roles
        
        existing = user_repo.get_by_username("admin")
        if existing:
            logger.info("   ℹ️ Admin user already exists")
            return
        
        admin_role = role_repo.get_by_name("admin")
        if not admin_role:
            logger.warning("   ⚠️ Admin role not found, skipping admin user")
            return
        
        import os
        admin_password = os.getenv('ADMIN_PASSWORD', 'Admin@123!')
        
        user = User(
            id=UserId.generate(),
            username="admin",
            email="admin@yaseen-erp.com",
            full_name="مدير النظام",
            password_hash=PasswordHasher.hash(admin_password),
            is_active=True,
            is_super_admin=True,
            created_by="system"
        )
        user.roles.append(admin_role)
        user_repo.save(user)
        logger.info(f"   ✅ Admin user created (username: admin)")
    
    # =========================================================================
    # الحسابات المحاسبية
    # =========================================================================
    
    def _seed_accounts(self, uow) -> None:
        """إدخال الحسابات المحاسبية الافتراضية"""
        from core.domain.accounting.interfaces import Account
        from core.domain.shared.value_objects import AccountCode
        
        account_repo = uow.accounts
        
        default_accounts = [
            ("1010", "الصندوق", "asset", "USD", "حساب الصندوق النقدي الرئيسي"),
            ("1011", "الصندوق الفرعي", "asset", "USD", "حساب الصندوق الفرعي"),
            ("1020", "المدينون", "asset", "USD", "حساب العملاء والمدينون"),
            ("1030", "المخزون", "asset", "USD", "حساب المخزون"),
            ("1040", "البنك", "asset", "USD", "الحساب البنكي"),
            ("1050", "الأصول الثابتة", "asset", "USD", "الأصول الثابتة"),
            ("1060", "الإهلاك المتراكم", "asset", "USD", "الإهلاك المتراكم للأصول"),
            ("2010", "الدائنون", "liability", "USD", "حساب الموردين والدائنون"),
            ("2020", "الضرائب المستحقة", "liability", "USD", "الضرائب المستحقة الدفع"),
            ("2030", "رواتب مستحقة", "liability", "USD", "الرواتب المستحقة الدفع"),
            ("3010", "رأس المال", "equity", "USD", "رأس المال المدفوع"),
            ("3020", "الأرباح المحتجزة", "equity", "USD", "الأرباح المحتجزة"),
            ("3990", "ملخص الدخل", "equity", "USD", "حساب ملخص الدخل للإقفال"),
            ("4010", "إيرادات المبيعات", "revenue", "USD", "إيرادات المبيعات"),
            ("4020", "إيرادات أخرى", "revenue", "USD", "إيرادات أخرى"),
            ("5010", "تكلفة البضاعة المباعة", "expense", "USD", "تكلفة البضاعة المباعة"),
            ("5020", "مصروفات الرواتب", "expense", "USD", "مصروفات الرواتب والأجور"),
            ("5030", "مصروفات الإيجار", "expense", "USD", "مصروفات الإيجار"),
            ("5040", "مصروفات الكهرباء", "expense", "USD", "مصروفات الكهرباء والمياه"),
            ("5050", "مصروفات التسويق", "expense", "USD", "مصروفات التسويق والإعلان"),
            ("5060", "مصروفات إدارية", "expense", "USD", "مصروفات إدارية وعمومية"),
            ("5070", "الإهلاك", "expense", "USD", "مصروفات الإهلاك"),
            ("5100", "مصروفات متنوعة", "expense", "USD", "مصروفات متنوعة"),
            ("2100", "ضريبة القيمة المضافة", "liability", "USD", "ضريبة القيمة المضافة المستحقة"),
        ]
        
        for code, name, acc_type, currency, desc in default_accounts:
            existing = account_repo.get_by_code(AccountCode(code))
            if not existing:
                account = Account(
                    code=AccountCode(code),
                    name=name,
                    account_type=acc_type,
                    currency=currency,
                    description=desc,
                    is_active=True
                )
                account_repo.save(account)
        
        logger.info(f"   ✅ Seeded {len(default_accounts)} accounts")
    
    # =========================================================================
    # ✅ السنة المالية - الإصدار المُصلح بالكامل
    # =========================================================================
    
    def _seed_fiscal_year(self, uow) -> None:
        """
        إدخال السنة المالية مع فتراتها
        
        ✅ تم الإصلاح: تعيين اسم لكل فترة مالية لحل مشكلة NOT NULL
        """
        from core.domain.fiscal.entities import FiscalYear
        from core.domain.fiscal.value_objects import FiscalPeriodType
        from core.domain.shared.clock import get_clock
        
        fiscal_repo = uow.fiscal_years
        
        # التحقق من وجود سنة مالية بالفعل
        existing = fiscal_repo.get_current()
        if existing:
            logger.info(f"   ℹ️ Fiscal year already exists: {existing.code}")
            return
        
        clock = get_clock()
        current_year = clock.today().year
        
        # إنشاء السنة المالية
        fiscal_year = FiscalYear.create(
            code=f"FY{current_year}",
            name=f"السنة المالية {current_year}",
            start_date=date(current_year, 1, 1),
            end_date=date(current_year, 12, 31),
            periods_per_year=12,
            period_type=FiscalPeriodType.MONTH,
            created_by="system"
        )
        
        # ✅ ✅ ✅ الإصلاح الأساسي: تعيين اسم لكل فترة مالية
        # هذا يحل مشكلة NOT NULL في عمود name بجدول fiscal_periods
        months_ar = [
            "يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو",
            "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"
        ]
        
        for i, period in enumerate(fiscal_year.periods):
            month_name = months_ar[i] if i < len(months_ar) else f"شهر {i+1}"
            period_name = f"{month_name} {current_year}"
            
            # تعيين name للفترة بطرق متعددة لضمان النجاح
            if hasattr(period, 'name'):
                period.name = period_name
            elif hasattr(period, '__dict__'):
                period.__dict__['name'] = period_name
            else:
                try:
                    setattr(period, 'name', period_name)
                except AttributeError:
                    logger.warning(f"   ⚠️ Could not set name for period {i+1}")
        
        # فتح السنة المالية
        fiscal_year.open("system")
        
        # حفظ السنة المالية (سيتم حفظ الفترات تلقائياً)
        fiscal_repo.save(fiscal_year)
        
        logger.info(f"   ✅ Fiscal year created: {fiscal_year.code} with {len(fiscal_year.periods)} periods")
    
    # =========================================================================
    # قواعد الضرائب
    # =========================================================================
    
    def _seed_tax_rules(self, uow) -> None:
        """إدخال قواعد الضرائب"""
        from core.domain.tax.entities import TaxRule
        from core.domain.tax.value_objects import TaxType, TaxCalculationType, TaxJurisdiction
        
        tax_repo = uow.taxes
        
        existing = tax_repo.get_all()
        if existing:
            logger.info("   ℹ️ Tax rules already exist")
            return
        
        default_rules = [
            {
                "code": "VAT-15",
                "name": "ضريبة القيمة المضافة 15%",
                "tax_type": TaxType.VAT,
                "calculation_type": TaxCalculationType.EXCLUSIVE,
                "rate": 15.0,
                "jurisdiction": TaxJurisdiction.FEDERAL,
                "description": "ضريبة القيمة المضافة بنسبة 15%",
                "is_default": True,
            },
            {
                "code": "VAT-0",
                "name": "ضريبة القيمة المضافة 0%",
                "tax_type": TaxType.VAT,
                "calculation_type": TaxCalculationType.ZERO_RATED,
                "rate": 0.0,
                "jurisdiction": TaxJurisdiction.FEDERAL,
                "description": "معفى من ضريبة القيمة المضافة",
                "is_default": False,
            },
            {
                "code": "SALES-8",
                "name": "ضريبة المبيعات 8%",
                "tax_type": TaxType.SALES_TAX,
                "calculation_type": TaxCalculationType.EXCLUSIVE,
                "rate": 8.0,
                "jurisdiction": TaxJurisdiction.STATE,
                "description": "ضريبة المبيعات بنسبة 8%",
                "is_default": False,
            },
        ]
        
        for data in default_rules:
            rule = TaxRule.create(
                code=data["code"],
                name=data["name"],
                rate=Decimal(str(data["rate"])),
                tax_type=data["tax_type"],
                calculation_type=data["calculation_type"],
                jurisdiction=data["jurisdiction"],
                description=data["description"],
                is_default=data["is_default"],
                created_by="system"
            )
            tax_repo.save(rule)
        
        logger.info(f"   ✅ Seeded {len(default_rules)} tax rules")
    
    # =========================================================================
    # العملات
    # =========================================================================
    
    def _seed_currencies(self, uow) -> None:
        """إدخال العملات"""
        from core.domain.currency.entities import Currency
        from core.domain.currency.value_objects import CurrencyCode
        
        currency_repo = uow.currencies
        
        default_currencies = [
            {"code": "USD", "name": "دولار أمريكي", "symbol": "$", "is_base": True},
            {"code": "EUR", "name": "يورو", "symbol": "€", "is_base": False},
            {"code": "LBP", "name": "ليرة لبنانية", "symbol": "ل.ل", "is_base": False},
            {"code": "GBP", "name": "جنيه إسترليني", "symbol": "£", "is_base": False},
        ]
        
        for data in default_currencies:
            existing = currency_repo.get_by_code(CurrencyCode(data["code"]))
            if not existing:
                currency = Currency.create(
                    code=data["code"],
                    name=data["name"],
                    symbol=data["symbol"],
                    is_base=data["is_base"],
                    created_by="system"
                )
                currency_repo.save(currency)
        
        logger.info(f"   ✅ Seeded {len(default_currencies)} currencies")
