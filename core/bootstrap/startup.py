"""
بدء تشغيل التطبيق - Bootstrap الرئيسي
الإصدار المحسن - متوافق مع الحاوية الجديدة
✅ محدث: إضافة دعم FundsNotificationModel
✅ محدث: التحقق من جميع النماذج قبل إنشاء الجداول
"""

import logging
from typing import Optional, Dict, Any, Callable, Union
from datetime import datetime
import threading
import inspect
from contextlib import contextmanager

from .config import BootstrapConfig
from .db_url import validate_database_url
from .container import DependencyContainer, ServiceLifetime
from .modules import register_all_modules
from .seed import SeedData

# استيراد الخدمات الأساسية
from core.infrastructure.bus.in_memory_event_bus import InMemoryEventBus
from core.infrastructure.messaging.command_bus import CommandBus
from core.infrastructure.messaging.query_bus import QueryBus
from core.infrastructure.db.postgres.unit_of_work import SessionFactory, PostgresUnitOfWork
from core.domain.shared.clock import SystemClock, set_clock

logger = logging.getLogger(__name__)


class Bootstrap:
    """
    Bootstrap الرئيسي - تهيئة وتجميع جميع مكونات النظام
    """
    
    def __init__(self, config: Union[BootstrapConfig, Dict[str, Any]]):
        """تهيئة Bootstrap"""
        if isinstance(config, dict):
            self._config = BootstrapConfig(**config)
        else:
            self._config = config
        
        self._container = DependencyContainer()
        self._session_factory: Optional[SessionFactory] = None
        self._seed_data = SeedData()
        self._user_context = None
        self._initialized = False
        
        # التخزين المؤقت
        self._permission_cache: Dict[str, set] = {}
        self._user_cache: Dict[str, Any] = {}
    
    # =========================================================================
    # التهيئة الرئيسية
    # =========================================================================
    
    def initialize(self) -> None:
        """تهيئة جميع مكونات النظام"""
        if self._initialized:
            logger.warning("Bootstrap already initialized")
            return
        
        logger.info(" Initializing Bootstrap...")
        
        # 1. تهيئة خدمة الوقت
        self._initialize_clock()
        
        # 2. تهيئة قاعدة البيانات
        self._initialize_database()
        
        # ✅ التأكد من استيراد جميع النماذج قبل إنشاء الجداول
        self._ensure_all_models_imported()
        
        # ✅ إنشاء الجداول باستخدام الطريقة الآمنة
        self.create_tables()
        
        # ✅ التأكد من وجود جدول الإشعارات (حل المشكلة)
        self._ensure_notification_table()
        
        # ✅ التأكد من وجود جداول دورة المبيعات
        self._ensure_sales_cycle_tables()
        
        # ✅ التأكد من وجود جداول نقطة البيع (POS)
        self._ensure_pos_tables()
        
        logger.info("✅ Database tables created")
        
        # 3. تسجيل الخدمات الأساسية
        self._register_core_services()
        
        # 4. تسجيل جميع الوحدات
        register_all_modules(self._container, self._config.__dict__)
        
        # 5. تهيئة الأمان
        if self._config.enable_auth:
            self._initialize_security()
        
        # 6. تهيئة خدمة السنة المالية
        self._initialize_fiscal_service()

        # 🔁 M4.02 تنفيذ القيود الدورية المستحقة
        # ✅ P7: نُقلت إلى هنا بعد تهيئة السنة المالية. كانت قبلها، والسنة
        # المالية تُنشأ تلقائياً داخل الخطوة (6)، فكانت القيود الدورية
        # تُرحَّل قبل وجود سنة/فترة نشطة. الترتيب الآن:
        # الأمان ← السنة المالية ← القيود الدورية ← الزرع.
        self._run_due_recurring_entries()
        
        # 7. إدخال البيانات الافتراضية (بعد إنشاء الجداول)
        # بنية المصادقة (الصلاحيات والأدوار) تُزرع **دائماً** لا خلف راية
        # `seed_data`: هي بنية لا بيانات تجارية، ومعالج الإعداد الأولي يحتاج
        # دور admin ليربط به المدير. حجبها كان يجعل النظام يرفض التهيئة
        # برسالة «غير جاهز» على كل جهاز فيه PostgreSQL جاهز مسبقاً (حيث لا
        # يُفعّل المشغّل `SEED_DATA`). الزرع آمن للتكرار فلا يتضاعف شيء.
        self.seed_auth_structure()
        if self._config.seed_data:
            self.seed_default_data()
        
        self._initialized = True
        logger.info("✅ Bootstrap initialized successfully")
    
    # =========================================================================
    # 🔁 القيود الدورية المجدولة — تنفيذ المستحق عند الإقلاع
    # =========================================================================
    
    def _run_due_recurring_entries(self) -> None:
        """
        توليد القيود الدورية المستحقة مرة واحدة عند إقلاع الخادم.
        
        لا تُسقط هذه الخطوة الإقلاع عند الفشل: المحاسبة يجب أن تبقى متاحة
        حتى لو تعذّر توليد قيد دوري واحد، والأخطاء تُسجَّل فقط.

        ✅ P4: صار التنفيذ عبر مدير المهام الموحّد
        (``core.application.jobs.manager``) بدل منطق مكرّر هنا، حتى يكون
        للإقلاع والزر اليدوي والمُشغّل الخارجي المسار نفسه.
        """
        try:
            from core.application.jobs.manager import run_job

            command_bus = self._container.resolve("command_bus")
            result = run_job("due_recurring_entries", self._session_factory, command_bus)
            stats = result.stats

            if stats.get("generated"):
                print(
                    "\n[RECURRING] Generated {} recurring entries at startup".format(
                        stats["generated"]
                    )
                )
            for err in stats.get("errors", []):
                logger.warning(f"[RECURRING] {err}")
            if result.error:
                logger.warning(f"[RECURRING] Startup run skipped: {result.error}")
        except Exception as e:
            logger.warning(f"[RECURRING] Startup run skipped: {e}")
    
    # =========================================================================
    # تهيئة خدمة الوقت
    # =========================================================================
    
    def _initialize_clock(self) -> None:
        """تهيئة خدمة الوقت"""
        logger.info("⏰ Initializing Clock Service...")
        
        if self._config.fixed_time:
            from core.domain.shared.clock import FixedClock
            clock = FixedClock(self._config.fixed_time)
            logger.info(f"   Fixed clock set to: {self._config.fixed_time}")
        else:
            clock = SystemClock()
            logger.info("   System clock initialized")
        
        set_clock(clock)
        self._container.register_instance("clock", clock)
    
    @property
    def clock(self):
        return self._container.resolve("clock")
    
    # =========================================================================
    # تهيئة قاعدة البيانات
    # =========================================================================
    
    def _initialize_database(self) -> None:
        """تهيئة قاعدة البيانات"""
        logger.info("🗄️ Initializing Database...")

        # ✅ تجهيز ذاتي: إنشاء قاعدة البيانات إن لم تكن موجودة (PostgreSQL فقط).
        # المشغّل (launcher.exe) لا يملك سائق PostgreSQL، لذا تكون هذه الخطوة
        # هنا — قبل إنشاء SessionFactory — حتى لا يفشل الإقلاع عند أول تشغيل
        # على جهاز نُصِّب عليه PostgreSQL للتوّ ولم تُنشأ فيه قاعدة erpya بعد.
        try:
            from core.bootstrap.pg_bootstrap import ensure_database

            status = ensure_database(self._config.database_url, echo=logger.info)
            logger.info("   database provisioning: %s", status)
        except Exception as exc:  # noqa: BLE001 — لا نُسقط الإقلاع هنا
            logger.warning("⚠️ database provisioning skipped: %s", exc)
        
        try:
            self._session_factory = SessionFactory(
                connection_string=self._config.database_url,
                echo=self._config.echo_sql,
                pool_size=self._config.pool_size,
                max_overflow=self._config.max_overflow
            )
        except Exception as exc:
            # create_engine يرفع ArgumentError خاماً («Could not parse
            # SQLAlchemy URL from given URL string») وهو لا يقول للمستخدم أي
            # ملف يُصلح. نُضيف السياق ونُبقي السبب الأصلي مسجولاً.
            if "Could not parse SQLAlchemy URL" in str(exc):
                from .db_url import describe_env_sources, mask_url

                raise RuntimeError(
                    "تعذّر على النظام قراءة رابط قاعدة البيانات.\n"
                    "القيمة الحالية: %s\n%s"
                    % (
                        mask_url(self._config.database_url),
                        describe_env_sources(),
                    )
                ) from exc
            raise
        
        self._container.register_instance("session_factory", self._session_factory)
        
        # ✅ تسجيل Unit of Work كـ Scoped في الحاوية الجديدة
        self._container.register_scoped(
            "uow",
            PostgresUnitOfWork,
            dependencies=["session_factory", "event_bus"]
        )
        
        logger.info("   Database initialized")
    
    # =========================================================================
    # ✅ التأكد من استيراد جميع النماذج (محدث)
    # =========================================================================
    
    def _ensure_all_models_imported(self) -> None:
        """
        التأكد من استيراد جميع النماذج في Base.metadata قبل إنشاء الجداول.
        هذا يحل مشكلة الجداول المفقودة مثل notifications و funds_notifications.
        """
        try:
            # ✅ استيراد all_models لضمان تسجيل جميع النماذج في Base.metadata
            from core.infrastructure.db.models.all_models import Base as AllModelsBase
            
            # ✅ الحصول على الـ Base الأساسي
            from core.infrastructure.db.models.account_model import Base
            
            # =================================================================
            # 1. التحقق من وجود NotificationModel (جدول notifications)
            # =================================================================
            table = Base.metadata.tables.get("notifications")
            if table is None:
                logger.warning("⚠️ NotificationModel not found in Base.metadata, forcing import...")
                from core.infrastructure.db.models.notification_model import NotificationModel
                table = Base.metadata.tables.get("notifications")
                if table is not None:
                    logger.info("✅ NotificationModel successfully registered in Base.metadata")
                else:
                    logger.error("❌ Failed to register NotificationModel in Base.metadata")
            else:
                logger.debug("✅ NotificationModel already in Base.metadata")
            
            # =================================================================
            # 2. ✅ التحقق من وجود FundsNotificationModel (جدول funds_notifications)
            # =================================================================
            table_funds = Base.metadata.tables.get("funds_notifications")
            if table_funds is None:
                logger.warning("⚠️ FundsNotificationModel not found in Base.metadata, forcing import...")
                from core.infrastructure.db.models.notification_model import FundsNotificationModel
                table_funds = Base.metadata.tables.get("funds_notifications")
                if table_funds is not None:
                    logger.info("✅ FundsNotificationModel successfully registered in Base.metadata")
                else:
                    logger.error("❌ Failed to register FundsNotificationModel in Base.metadata")
            else:
                logger.debug("✅ FundsNotificationModel already in Base.metadata")
            
            # =================================================================
            # 3. ✅ التأكد من وجود جميع النماذج الأخرى المهمة
            # =================================================================
            # قائمة بالجداول التي يجب أن تكون موجودة
            required_tables = [
                "accounts",
                "journal_entries",
                "journal_lines",
                "ledger_entries",
                "fiscal_years",
                "fiscal_periods",
                "products",
                "customers",
                "suppliers",
                "invoices",
                "invoice_lines",
                "payments",
                "funds",
                "fund_movements",
                "fund_transfers",
                "stock_movements",
                "stock_batches",
                "stock_transfers",
                "tax_rules",
                "tax_exemptions",
                "tax_periods",
                "centers",
                "center_allocations",
                "sites",
                "users",
                "roles",
                "permissions",
                "audit_logs",
            ]
            
            missing_tables = []
            for table_name in required_tables:
                if Base.metadata.tables.get(table_name) is None:
                    missing_tables.append(table_name)
            
            if missing_tables:
                logger.warning(f"⚠️ Missing tables in Base.metadata: {', '.join(missing_tables)}")
                # محاولة استيراد النماذج الناقصة
                try:
                    # استيراد جميع النماذج من all_models
                    from core.infrastructure.db.models.all_models import Base as AllBase
                    # التحقق مرة أخرى
                    for table_name in missing_tables.copy():
                        if Base.metadata.tables.get(table_name) is not None:
                            missing_tables.remove(table_name)
                    if missing_tables:
                        logger.error(f"❌ Still missing tables: {', '.join(missing_tables)}")
                except Exception as e:
                    logger.error(f"❌ Failed to import all models: {e}")
            else:
                logger.debug("✅ All required tables are present in Base.metadata")
                    
        except Exception as e:
            logger.error(f"❌ Failed to ensure all models are imported: {e}")
    
    # =========================================================================
    # ✅ التأكد من وجود جدول الإشعارات (النسخة النهائية)
    # =========================================================================
    
    def _ensure_notification_table(self) -> None:
        """
        التأكد من وجود جدول الإشعارات وجميع الفهارس في قاعدة البيانات.
        يستخدم CREATE IF NOT EXISTS لتجنب أخطاء DuplicateTable.
        """
        from sqlalchemy import text
        
        if not self._session_factory:
            logger.warning("⚠️ Session factory not available")
            return
        
        try:
            with self._session_factory.engine.connect() as conn:
                # تعطيل التحقق من المفاتيح الخارجية مؤقتاً
                conn.execute(text("SET session_replication_role = 'replica';"))
                
                # ✅ إنشاء جدول notifications (إذا لم يكن موجوداً)
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS notifications (
                        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                        user_id VARCHAR(100) NOT NULL,
                        title VARCHAR(200) NOT NULL,
                        message TEXT NOT NULL,
                        notification_type VARCHAR(50) NOT NULL DEFAULT 'system',
                        is_read BOOLEAN NOT NULL DEFAULT FALSE,
                        data JSONB DEFAULT '{}'::jsonb,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        read_at TIMESTAMPTZ
                    )
                """))
                
                # ✅ إنشاء جدول funds_notifications (إذا لم يكن موجوداً)
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS funds_notifications (
                        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                        user_id VARCHAR(100) NOT NULL,
                        role VARCHAR(50),
                        title VARCHAR(200) NOT NULL,
                        message TEXT NOT NULL,
                        notification_type VARCHAR(50) NOT NULL DEFAULT 'system',
                        is_read BOOLEAN NOT NULL DEFAULT FALSE,
                        is_sent BOOLEAN NOT NULL DEFAULT FALSE,
                        data JSONB DEFAULT '{}'::jsonb,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        read_at TIMESTAMPTZ,
                        sent_at TIMESTAMPTZ
                    )
                """))
                
                # ✅ إنشاء فهارس notifications
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_user_id ON notifications (user_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_is_read ON notifications (is_read)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_type ON notifications (notification_type)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_user_read ON notifications (user_id, is_read)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_created ON notifications (created_at)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_notifications_created_at ON notifications (created_at)"))
                
                # ✅ إنشاء فهارس funds_notifications
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_funds_notifications_user_id ON funds_notifications (user_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_funds_notifications_is_read ON funds_notifications (is_read)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_funds_notifications_notification_type ON funds_notifications (notification_type)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_funds_notifications_role ON funds_notifications (role)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_funds_notifications_created_at ON funds_notifications (created_at)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_funds_notifications_user_read ON funds_notifications (user_id, is_read)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_funds_notifications_created ON funds_notifications (created_at)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_funds_notifications_type_sent ON funds_notifications (notification_type, is_sent)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_funds_notifications_role ON funds_notifications (role, is_read)"))
                
                # إنشاء جدول audit_log
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS audit_log (
                        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                        entity_type VARCHAR(100) NOT NULL,
                        entity_id VARCHAR(100),
                        action VARCHAR(50) NOT NULL,
                        performed_by VARCHAR(100),
                        old_values JSONB DEFAULT '{}'::jsonb,
                        new_values JSONB DEFAULT '{}'::jsonb,
                        ip_address VARCHAR(50),
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_audit_log_entity ON audit_log (entity_type, entity_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_audit_log_performed_by ON audit_log (performed_by)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_audit_log_created ON audit_log (created_at)"))
                
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS currencies (
                        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                        code VARCHAR(3) NOT NULL UNIQUE,
                        name VARCHAR(100) NOT NULL,
                        symbol VARCHAR(10) NOT NULL DEFAULT '',
                        decimal_places INT NOT NULL DEFAULT 2,
                        is_active BOOLEAN NOT NULL DEFAULT TRUE,
                        is_base BOOLEAN NOT NULL DEFAULT FALSE,
                        exchange_rates JSONB DEFAULT '[]'::jsonb,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        version INT NOT NULL DEFAULT 1
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_currencies_code ON currencies (code)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_currencies_is_active ON currencies (is_active)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_currencies_is_base ON currencies (is_base)"))
                
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS exchange_rate_history (
                        id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                        from_currency_code VARCHAR(3) NOT NULL,
                        to_currency_code VARCHAR(3) NOT NULL,
                        rate NUMERIC(18,8) NOT NULL,
                        changed_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                # جدول exchange_rate_history الموجود في قواعد البيانات المنشأة
                # يستخدم أسماء أعمدة مختلفة تماماً (from_currency, buy_rate,
                # mid_rate, provider...) عن هذه الـDDL المتقادمة أعلاه.
                # وCREATE TABLE IF NOT EXISTS لا يُرحّل جدولاً قائماً: ينجح
                # بلا أثر، ثم يفشل الفهرس أدناه على عمود غير موجود.
                #
                # أثر ذلك لم يكن التحذير الظاهر فقط: أول استثناء يوقف بقية
                # الكتلة، ومنها إعادة session_replication_role إلى 'origin'
                # (السطر 410)، أي أن اتصالاً يعود للمجموعة قد يبقى بقيود
                # المفاتيح الخارجية مُعطَّلة بصمت.
                #
                # نتحقق من الأعمدة قبل إنشاء الفهارس. قرار حذف الـDDL
                # المتقادمة أو ترحيل الجدول يعود لمالك وحدة العملة.
                erh_cols = {
                    row[0]
                    for row in conn.execute(text(
                        "SELECT column_name FROM information_schema.columns "
                        "WHERE table_name = 'exchange_rate_history'"
                    )).fetchall()
                }
                if {"from_currency_code", "to_currency_code"} <= erh_cols:
                    conn.execute(text("CREATE INDEX IF NOT EXISTS idx_erh_from_to ON exchange_rate_history (from_currency_code, to_currency_code)"))
                if "created_at" in erh_cols:
                    conn.execute(text("CREATE INDEX IF NOT EXISTS idx_erh_created ON exchange_rate_history (created_at)"))
                
                # ── العملات الافتراضية ────────────────────────────────────
                # الترتيب مقصود: الدولار أولاً وهو العملة الأساسية (is_base).
                # ثم الليرة السورية، الريال السعودي، الدينار الكويتي، وأخيراً
                # الدينار العراقي واليورو كعملات إضافية غير أساسية.
                #
                # القاعدة: الإدراج لا يمسّ صفّاً موجوداً (WHERE NOT EXISTS)،
                # فلا يُفقد أي تعديل أجراه المستخدم على عملة قائمة، ولا تُحذف
                # أي بيانات. تعيين العملة الأساسية يتم في خطوة منفصلة أدناه.
                default_currencies = [
                    # (code, name, symbol, decimal_places, rates_json)
                    (
                        "USD", "دولار أمريكي", "$", 2,
                        '[{"from_currency":"USD","to_currency":"SYP","rate":13000.00},'
                        '{"from_currency":"USD","to_currency":"IQD","rate":1310.00},'
                        '{"from_currency":"USD","to_currency":"SAR","rate":3.75},'
                        '{"from_currency":"USD","to_currency":"KWD","rate":0.3070},'
                        '{"from_currency":"USD","to_currency":"EUR","rate":0.9200}]',
                    ),
                    (
                        "SYP", "ليرة سورية", "ل.س", 2,
                        '[{"from_currency":"SYP","to_currency":"USD","rate":0.0000769},'
                        '{"from_currency":"SYP","to_currency":"IQD","rate":0.1008},'
                        '{"from_currency":"SYP","to_currency":"SAR","rate":0.000288}]',
                    ),
                    (
                        "SAR", "ريال سعودي", "ر.س", 2,
                        '[{"from_currency":"SAR","to_currency":"USD","rate":0.2667},'
                        '{"from_currency":"SAR","to_currency":"SYP","rate":3466.67},'
                        '{"from_currency":"SAR","to_currency":"IQD","rate":349.33}]',
                    ),
                    (
                        "KWD", "دينار كويتي", "د.ك", 3,
                        '[{"from_currency":"KWD","to_currency":"USD","rate":3.2573},'
                        '{"from_currency":"KWD","to_currency":"SYP","rate":42340.00},'
                        '{"from_currency":"KWD","to_currency":"SAR","rate":12.2150}]',
                    ),
                    (
                        "IQD", "دينار عراقي", "د.ع", 3,
                        '[{"from_currency":"IQD","to_currency":"USD","rate":0.000763},'
                        '{"from_currency":"IQD","to_currency":"EUR","rate":0.000702}]',
                    ),
                    (
                        "EUR", "يورو", "€", 2,
                        '[{"from_currency":"EUR","to_currency":"USD","rate":1.0870},'
                        '{"from_currency":"EUR","to_currency":"IQD","rate":1424.00}]',
                    ),
                ]

                for _code, _name, _symbol, _dp, _rates in default_currencies:
                    # ⚠️ يجب تحويل (CAST) كل مُعامِل إلى نوعه الصريح: PostgreSQL
                    # استنتج نوعاً متعارضاً للمُعامِل نفسه في قائمة SELECT
                    # (text) وفي شرط WHERE مقابل عمود varchar، فأفشل الإدراج
                    # بخطأ AmbiguousParameter وأُسقطت معه تهيئة الجداول.
                    conn.execute(text("""
                        INSERT INTO currencies (id, code, name, symbol, decimal_places, is_active, is_base, exchange_rates, created_at, created_by, updated_at, updated_by, version)
                        SELECT gen_random_uuid(),
                            CAST(:code AS VARCHAR(10)),
                            CAST(:name AS VARCHAR(200)),
                            CAST(:symbol AS VARCHAR(10)),
                            CAST(:dp AS INTEGER),
                            TRUE, FALSE,
                            CAST(:rates AS jsonb), NOW(), 'system', NOW(), 'system', 1
                        WHERE NOT EXISTS (
                            SELECT 1 FROM currencies
                            WHERE code = CAST(:code AS VARCHAR(10))
                        )
                    """), {
                        "code": _code,
                        "name": _name,
                        "symbol": _symbol,
                        "dp": _dp,
                        "rates": _rates,
                    })

                # ── تعيين العملة الأساسية ────────────────────────────────
                # لا نغيّر أساسية اختارها المستخدم. حالتان فقط تُعالجان:
                #   1) لا توجد أي عملة أساسية  →  نعيّن الدولار.
                #   2) الأساسية هي الدينار العراقي المُهيّأ آلياً من النظام
                #      (created_by = 'system') _و_ دفتر اليومية ما زال فارغاً
                #      →  ننقل الأساسية إلى الدولار. وجود أي قيد محاسبي يمنع
                #      النقل حفاظاً على سلامة الأرصدة.
                _base_row = conn.execute(text(
                    "SELECT code, created_by FROM currencies WHERE is_base = TRUE LIMIT 1"
                )).fetchone()

                _can_promote_usd = _base_row is None
                if _base_row is not None and _base_row[0] == "IQD" and (_base_row[1] or "") == "system":
                    # نتأكد من وجود جدول القيود **قبل** الاستعلام عنه: أي فشل
                    # داخل المعاملة يُجهضها كلّها في PostgreSQL، فتفشل UPDATE
                    # التالية برسالة "current transaction is aborted".
                    _je_exists = conn.execute(text(
                        "SELECT to_regclass('public.journal_entries') IS NOT NULL"
                    )).scalar()
                    _entries = 0
                    if _je_exists:
                        _entries = conn.execute(text(
                            "SELECT COUNT(*) FROM journal_entries"
                        )).scalar() or 0
                    _can_promote_usd = (_entries == 0) if _je_exists else False

                if _can_promote_usd:
                    conn.execute(text(
                        "UPDATE currencies SET is_base = FALSE, updated_at = NOW(), "
                        "updated_by = 'system', version = version + 1 "
                        "WHERE is_base = TRUE AND code <> 'USD'"
                    ))
                    conn.execute(text(
                        "UPDATE currencies SET is_base = TRUE, updated_at = NOW(), "
                        "updated_by = 'system', version = version + 1 "
                        "WHERE code = 'USD' AND is_base = FALSE"
                    ))
                
                # إعادة تفعيل التحقق من المفاتيح الخارجية
                conn.execute(text("SET session_replication_role = 'origin';"))
                conn.commit()
                
            logger.info("✅ Notifications, funds_notifications, and audit_log tables ensured")
            
        except Exception as e:
            # ✅ لا نرفع الاستثناء لمنع تعطل التطبيق
            logger.warning(f"⚠️ Failed to ensure notification tables: {e}")
            logger.warning("⚠️ Continuing despite notification table error")
    
    # =========================================================================
    # تسجيل الخدمات الأساسية
    # =========================================================================
    
    def _register_core_services(self) -> None:
        """تسجيل الخدمات الأساسية في الحاوية"""
        logger.info("🔧 Registering core services...")
        
        # Event Bus - Singleton
        event_bus = InMemoryEventBus()
        self._container.register_instance("event_bus", event_bus)
        
        # Command Bus - Singleton
        command_bus = CommandBus()
        self._container.register_instance("command_bus", command_bus)
        
        # Query Bus - Singleton
        query_bus = QueryBus()
        self._container.register_instance("query_bus", query_bus)
        
        # ✅ تثبيت حلّال المعالجات: يُنشئ نطاقاً جديداً (جلسة جديدة) لكل إرسال
        # وتبقى الجلسة مفتوحة طوال مدة تنفيذ المعالج.
        # هذا يمنع مشاركة جلسة قاعدة بيانات واحدة بين جميع الطلبات.
        # كما يحقن سياق المستخدم الحالي (من الـ API) في المعالج الذي يقبله.
        from core.application.security.authorization import get_current_user_context
        def bus_handler_resolver(handler_name: str):
            def execute(command):
                with self.scope() as scoped_container:
                    handler = scoped_container.resolve(handler_name)
                    handle = handler.handle
                    if "user_context" in inspect.signature(handle).parameters:
                        return handle(command, user_context=get_current_user_context())
                    return handle(command)
            return execute
        
        command_bus.set_handler_resolver(bus_handler_resolver)
        query_bus.set_handler_resolver(bus_handler_resolver)
        
        # Session Manager (للأمان) - Singleton
        from core.application.security.authentication import SessionManager
        session_manager = SessionManager(
            secret_key=self._config.secret_key,
            session_timeout=self._config.session_timeout
        )
        self._container.register_instance("session_manager", session_manager)
        
        # Login Tracker (للأمان) - Singleton
        from core.application.security.authentication import LoginAttemptTracker
        login_tracker = LoginAttemptTracker(
            max_attempts=self._config.max_login_attempts,
            lockout_minutes=self._config.lockout_minutes
        )
        self._container.register_instance("login_tracker", login_tracker)
        
        logger.info("   Core services registered")
    
    # =========================================================================
    # تهيئة الأمان
    # =========================================================================
    
    def _initialize_security(self) -> None:
        """تهيئة أنظمة الأمان"""
        logger.info("🔐 Initializing Security...")
        
        from core.application.security.authorization import PermissionManager
        
        # مزود الصلاحيات من قاعدة البيانات
        def get_permissions_provider(user_id: str) -> set:
            """جلب صلاحيات المستخدم من قاعدة البيانات"""
            if user_id in self._permission_cache:
                return self._permission_cache[user_id]
            
            try:
                from core.application.security.authorization import get_user_permissions_from_db
                # ✅ استخدام نطاق (scope) بدلاً من uow مباشرة
                with self.scope() as container:
                    uow = container.resolve("uow")
                    with uow:
                        permissions = get_user_permissions_from_db(user_id, uow)
                        self._permission_cache[user_id] = permissions
                        return permissions
            except Exception as e:
                logger.error(f"Error getting permissions for user {user_id}: {e}")
                return set()
        
        # تهيئة Permission Manager
        permission_manager = PermissionManager.instance()
        permission_manager.initialize(get_permissions_provider)
        self._container.register_instance("permission_manager", permission_manager)
        
        logger.info("   Security initialized")
    
    # =========================================================================
    # ✅ التأكد من وجود جداول دورة المبيعات (عروض الأسعار/أوامر البيع/التسليم)
    # =========================================================================
    
    def _ensure_sales_cycle_tables(self) -> None:
        """
        إنشاء جداول دورة المبيعات (sales cycle) إذا لم تكن موجودة:
        sales_quotations, quotation_items, sales_orders, order_items,
        delivery_notes, delivery_items
        """
        from sqlalchemy import text
        
        if not self._session_factory:
            logger.warning("⚠️ Session factory not available")
            return
        
        try:
            with self._session_factory.engine.connect() as conn:
                conn.execute(text("SET session_replication_role = 'replica';"))
                
                # -------------------------------------------------------------
                # عروض الأسعار - Quotations
                # -------------------------------------------------------------
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_quotations (
                        id VARCHAR(100) PRIMARY KEY,
                        quotation_number VARCHAR(50) NOT NULL UNIQUE,
                        customer_id VARCHAR(100) NOT NULL,
                        customer_name VARCHAR(255) NOT NULL,
                        currency VARCHAR(3) NOT NULL DEFAULT 'USD',
                        issue_date DATE NOT NULL DEFAULT CURRENT_DATE,
                        expiry_date DATE,
                        status VARCHAR(20) NOT NULL DEFAULT 'draft',
                        global_discount_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        global_discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        subtotal NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        amount_after_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total_tax NUMERIC(18,2) NOT NULL DEFAULT 0,
                        grand_total NUMERIC(18,2) NOT NULL DEFAULT 0,
                        billing_address JSONB,
                        shipping_address JSONB,
                        notes TEXT,
                        internal_notes TEXT,
                        sent_date TIMESTAMPTZ,
                        viewed_date TIMESTAMPTZ,
                        accepted_date TIMESTAMPTZ,
                        rejected_date TIMESTAMPTZ,
                        converted_date TIMESTAMPTZ,
                        order_id VARCHAR(100),
                        branch_id VARCHAR(100),
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_quotations_customer ON sales_quotations (customer_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_quotations_status ON sales_quotations (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_quotations_created ON sales_quotations (created_at)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_quotations_number ON sales_quotations (quotation_number)"))
                
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS quotation_items (
                        id VARCHAR(100) PRIMARY KEY,
                        quotation_id VARCHAR(100) NOT NULL,
                        product_id VARCHAR(100) NOT NULL,
                        product_code VARCHAR(100),
                        product_name VARCHAR(255) NOT NULL,
                        quantity NUMERIC(18,2) NOT NULL DEFAULT 1,
                        unit_price NUMERIC(18,2) NOT NULL DEFAULT 0,
                        discount_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        tax_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        unit VARCHAR(50) NOT NULL DEFAULT 'pcs',
                        notes TEXT,
                        subtotal NUMERIC(18,2) NOT NULL DEFAULT 0,
                        discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        amount_after_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        tax_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total NUMERIC(18,2) NOT NULL DEFAULT 0
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_quotation_items_quotation ON quotation_items (quotation_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_quotation_items_product ON quotation_items (product_id)"))
                
                # -------------------------------------------------------------
                # أوامر البيع - Sales Orders
                # -------------------------------------------------------------
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_orders (
                        id VARCHAR(100) PRIMARY KEY,
                        order_number VARCHAR(50) NOT NULL UNIQUE,
                        customer_id VARCHAR(100) NOT NULL,
                        customer_name VARCHAR(255) NOT NULL,
                        currency VARCHAR(3) NOT NULL DEFAULT 'USD',
                        source_type VARCHAR(50),
                        source_id VARCHAR(100),
                        quotation_id VARCHAR(100),
                        order_date DATE NOT NULL DEFAULT CURRENT_DATE,
                        expected_delivery_date DATE,
                        actual_delivery_date DATE,
                        status VARCHAR(20) NOT NULL DEFAULT 'draft',
                        priority VARCHAR(20) NOT NULL DEFAULT 'normal',
                        global_discount_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        global_discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        subtotal NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        amount_after_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total_tax NUMERIC(18,2) NOT NULL DEFAULT 0,
                        shipping_cost NUMERIC(18,2) NOT NULL DEFAULT 0,
                        grand_total NUMERIC(18,2) NOT NULL DEFAULT 0,
                        shipping_method VARCHAR(100),
                        tracking_number VARCHAR(100),
                        carrier VARCHAR(255),
                        payment_status VARCHAR(20) NOT NULL DEFAULT 'pending',
                        payment_terms VARCHAR(255),
                        due_date DATE,
                        invoice_id VARCHAR(100),
                        invoice_number VARCHAR(50),
                        invoiced_date TIMESTAMPTZ,
                        invoiced_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        billing_address JSONB,
                        shipping_address JSONB,
                        notes TEXT,
                        internal_notes TEXT,
                        branch_id VARCHAR(100),
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_orders_customer ON sales_orders (customer_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_orders_status ON sales_orders (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_orders_created ON sales_orders (created_at)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_orders_quotation ON sales_orders (quotation_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sales_orders_number ON sales_orders (order_number)"))

                # M3.1: أعمدة إضافية على أمر البيع (حالة الحجز + روابط الفواتير)
                conn.execute(text("""
                    ALTER TABLE sales_orders
                        ADD COLUMN IF NOT EXISTS reservation_status VARCHAR(30) NOT NULL DEFAULT 'none'
                """))
                conn.execute(text("""
                    ALTER TABLE sales_orders
                        ADD COLUMN IF NOT EXISTS invoice_ids JSONB
                """))
                conn.execute(text("""
                    ALTER TABLE sales_orders
                        ADD COLUMN IF NOT EXISTS fully_delivered BOOLEAN NOT NULL DEFAULT FALSE
                """))
                conn.execute(text("""
                    CREATE INDEX IF NOT EXISTS idx_sales_orders_reservation
                        ON sales_orders (reservation_status)
                """))
                
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS order_items (
                        id VARCHAR(100) PRIMARY KEY,
                        order_id VARCHAR(100) NOT NULL,
                        product_id VARCHAR(100) NOT NULL,
                        product_code VARCHAR(100),
                        product_name VARCHAR(255) NOT NULL,
                        quantity NUMERIC(18,2) NOT NULL DEFAULT 1,
                        unit_price NUMERIC(18,2) NOT NULL DEFAULT 0,
                        discount_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        tax_percent NUMERIC(10,2) NOT NULL DEFAULT 0,
                        unit VARCHAR(50) NOT NULL DEFAULT 'pcs',
                        delivered_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        returned_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        reserved_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        warehouse_id VARCHAR(100),
                        notes TEXT,
                        subtotal NUMERIC(18,2) NOT NULL DEFAULT 0,
                        discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        amount_after_discount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        tax_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total NUMERIC(18,2) NOT NULL DEFAULT 0,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_order_items_order ON order_items (order_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_order_items_product ON order_items (product_id)"))
                
                # -------------------------------------------------------------
                # إشعارات التسليم - Delivery Notes
                # -------------------------------------------------------------
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS delivery_notes (
                        id VARCHAR(100) PRIMARY KEY,
                        delivery_number VARCHAR(50) NOT NULL UNIQUE,
                        order_id VARCHAR(100) NOT NULL,
                        order_number VARCHAR(50) NOT NULL,
                        customer_id VARCHAR(100) NOT NULL,
                        customer_name VARCHAR(255) NOT NULL,
                        delivery_date DATE NOT NULL DEFAULT CURRENT_DATE,
                        scheduled_date DATE,
                        actual_delivery_time TIMESTAMPTZ,
                        status VARCHAR(20) NOT NULL DEFAULT 'draft',
                        carrier VARCHAR(255),
                        vehicle_number VARCHAR(50),
                        driver_name VARCHAR(255),
                        driver_phone VARCHAR(20),
                        delivery_address JSONB,
                        received_by VARCHAR(255),
                        received_by_title VARCHAR(100),
                        received_date TIMESTAMPTZ,
                        failure_reason TEXT,
                        notes TEXT,
                        branch_id VARCHAR(100),
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_notes_order ON delivery_notes (order_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_notes_customer ON delivery_notes (customer_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_notes_status ON delivery_notes (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_notes_waiting ON delivery_notes (status, order_id)"))
                
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS delivery_items (
                        id VARCHAR(100) PRIMARY KEY,
                        delivery_id VARCHAR(100) NOT NULL,
                        product_id VARCHAR(100) NOT NULL,
                        product_code VARCHAR(100),
                        product_name VARCHAR(255) NOT NULL,
                        ordered_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        delivered_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        unit VARCHAR(50) NOT NULL DEFAULT 'pcs',
                        notes TEXT
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_items_delivery ON delivery_items (delivery_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_delivery_items_product ON delivery_items (product_id)"))

                # -------------------------------------------------------------
                # M3.1: حجز المخزون + الانتقاء والشحن (Picking & Shipping)
                # -------------------------------------------------------------

                # عمود الحجز على بنود الأمر (متوافق مع قواعد البيانات القائمة)
                conn.execute(text("""
                    ALTER TABLE order_items
                        ADD COLUMN IF NOT EXISTS reserved_quantity NUMERIC(18,2) NOT NULL DEFAULT 0
                """))
                conn.execute(text("""
                    ALTER TABLE order_items
                        ADD COLUMN IF NOT EXISTS picked_qty NUMERIC(18,2) NOT NULL DEFAULT 0
                """))
                conn.execute(text("""
                    ALTER TABLE order_items
                        ADD COLUMN IF NOT EXISTS invoiced_qty NUMERIC(18,2) NOT NULL DEFAULT 0
                """))
                conn.execute(text("""
                    CREATE INDEX IF NOT EXISTS idx_order_items_reserved
                        ON order_items (product_id) WHERE reserved_quantity > 0
                """))

                # قوائم الانتقاء - Picking Lists
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_picking_lists (
                        id VARCHAR(100) PRIMARY KEY,
                        picking_number VARCHAR(50) NOT NULL UNIQUE,
                        order_id VARCHAR(100) NOT NULL,
                        order_number VARCHAR(50) NOT NULL,
                        customer_id VARCHAR(100) NOT NULL,
                        customer_name VARCHAR(255) NOT NULL,
                        status VARCHAR(20) NOT NULL DEFAULT 'pending',
                        warehouse_id VARCHAR(100),
                        picker_id VARCHAR(100),
                        cancellation_reason TEXT,
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_lists_order ON sales_picking_lists (order_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_lists_status ON sales_picking_lists (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_lists_created ON sales_picking_lists (created_at)"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_picking_items (
                        id VARCHAR(100) PRIMARY KEY,
                        picking_list_id VARCHAR(100) NOT NULL,
                        order_item_id VARCHAR(100) NOT NULL,
                        product_id VARCHAR(100) NOT NULL,
                        product_code VARCHAR(100),
                        product_name VARCHAR(255) NOT NULL,
                        requested_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        picked_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        unit VARCHAR(50) NOT NULL DEFAULT 'pcs',
                        warehouse_id VARCHAR(100),
                        notes TEXT
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_items_list ON sales_picking_items (picking_list_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_items_order_item ON sales_picking_items (order_item_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_picking_items_product ON sales_picking_items (product_id)"))

                # الشحنات - Shippings
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_shipping (
                        id VARCHAR(100) PRIMARY KEY,
                        shipping_number VARCHAR(50) NOT NULL UNIQUE,
                        order_id VARCHAR(100) NOT NULL,
                        order_number VARCHAR(50) NOT NULL,
                        picking_list_id VARCHAR(100),
                        customer_id VARCHAR(100) NOT NULL,
                        customer_name VARCHAR(255) NOT NULL,
                        status VARCHAR(20) NOT NULL DEFAULT 'created',
                        carrier VARCHAR(255),
                        tracking_number VARCHAR(100),
                        shipping_method VARCHAR(100),
                        shipping_cost NUMERIC(18,2) NOT NULL DEFAULT 0,
                        destination_address JSONB,
                        estimated_arrival DATE,
                        shipped_at TIMESTAMPTZ,
                        delivered_at TIMESTAMPTZ,
                        notes TEXT,
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_order ON sales_shipping (order_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_picking ON sales_shipping (picking_list_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_status ON sales_shipping (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_created ON sales_shipping (created_at)"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sales_shipping_items (
                        id VARCHAR(100) PRIMARY KEY,
                        shipping_id VARCHAR(100) NOT NULL,
                        picking_item_id VARCHAR(100),
                        product_id VARCHAR(100) NOT NULL,
                        product_code VARCHAR(100),
                        product_name VARCHAR(255) NOT NULL,
                        packed_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        shipped_quantity NUMERIC(18,2) NOT NULL DEFAULT 0,
                        unit VARCHAR(50) NOT NULL DEFAULT 'pcs'
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_items_shipping ON sales_shipping_items (shipping_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_shipping_items_product ON sales_shipping_items (product_id)"))

                # ربط الفواتير بإشعارات التسليم - Invoice Deliveries
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS invoice_deliveries (
                        id VARCHAR(100) PRIMARY KEY,
                        invoice_id VARCHAR(100) NOT NULL,
                        delivery_id VARCHAR(100) NOT NULL,
                        order_id VARCHAR(100),
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system'
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_invoice_deliveries_invoice ON invoice_deliveries (invoice_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_invoice_deliveries_delivery ON invoice_deliveries (delivery_id)"))

                # ✅ حفظ التغييرات - بدون commit تُرجع PostgreSQL كل DDL عند إغلاق الاتصال
                conn.execute(text("SET session_replication_role = 'origin';"))
                conn.commit()

        except Exception as e:
            logger.error(f"Error creating sales cycle tables: {e}", exc_info=True)
    
    def _ensure_pos_tables(self) -> None:
        """إنشاء جداول نقطة البيع (POS) - idempotent"""
        from sqlalchemy import text
        try:
            with self._session_factory.engine.connect() as conn:
                conn.execute(text("SET session_replication_role = 'replica';"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS pos_terminals (
                        id VARCHAR(100) PRIMARY KEY,
                        device_id VARCHAR(100) NOT NULL UNIQUE,
                        terminal_name VARCHAR(200) NOT NULL,
                        default_warehouse_id VARCHAR(100),
                        branch_id VARCHAR(100),
                        status VARCHAR(20) NOT NULL DEFAULT 'active',
                        last_seen_at TIMESTAMPTZ,
                        company_id VARCHAR(36) NOT NULL DEFAULT 'default',
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_terminals_branch ON pos_terminals (branch_id)"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS pos_sessions (
                        id VARCHAR(100) PRIMARY KEY,
                        session_number VARCHAR(50) NOT NULL,
                        terminal_id VARCHAR(100),
                        user_id VARCHAR(100) NOT NULL,
                        branch_id VARCHAR(100),
                        warehouse_id VARCHAR(100),
                        opening_cash NUMERIC(18,2) NOT NULL DEFAULT 0,
                        expected_cash NUMERIC(18,2) NOT NULL DEFAULT 0,
                        declared_cash NUMERIC(18,2) NOT NULL DEFAULT 0,
                        closing_cash NUMERIC(18,2) NOT NULL DEFAULT 0,
                        cash_shortage NUMERIC(18,2) NOT NULL DEFAULT 0,
                        tolerance NUMERIC(18,2) NOT NULL DEFAULT 0,
                        status VARCHAR(20) NOT NULL DEFAULT 'open',
                        notes TEXT,
                        company_id VARCHAR(36) NOT NULL DEFAULT 'default',
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        opened_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        closed_at TIMESTAMPTZ,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_sessions_status ON pos_sessions (status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_sessions_terminal ON pos_sessions (terminal_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_sessions_user ON pos_sessions (user_id)"))
                conn.execute(text("ALTER TABLE pos_sessions ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()"))
                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS pos_receipts (
                        id VARCHAR(100) PRIMARY KEY,
                        receipt_number VARCHAR(50) NOT NULL,
                        session_id VARCHAR(100),
                        terminal_id VARCHAR(100),
                        device_id VARCHAR(100),
                        customer_id VARCHAR(100),
                        customer_name VARCHAR(255),
                        invoice_id VARCHAR(100),
                        journal_entry_id VARCHAR(100),
                        fund_id VARCHAR(100),
                        tender_type VARCHAR(20) NOT NULL,
                        currency VARCHAR(3) NOT NULL DEFAULT 'USD',
                        subtotal NUMERIC(18,2) NOT NULL DEFAULT 0,
                        discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        tax_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        total_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        line_items JSONB NOT NULL DEFAULT '[]',
                        tenders JSONB NOT NULL DEFAULT '{}',
                        totals JSONB NOT NULL DEFAULT '{}',
                        status VARCHAR(20) NOT NULL DEFAULT 'draft',
                        idempotency_key VARCHAR(200),
                        client_reference VARCHAR(200),
                        synced_at TIMESTAMPTZ,
                        notes TEXT,
                        company_id VARCHAR(36) NOT NULL DEFAULT 'default',
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE UNIQUE INDEX IF NOT EXISTS idx_pos_receipts_idem ON pos_receipts (idempotency_key) WHERE idempotency_key IS NOT NULL"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_receipts_session ON pos_receipts (session_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_receipts_customer ON pos_receipts (customer_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_receipts_invoice ON pos_receipts (invoice_id)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_receipts_status ON pos_receipts (status)"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS pos_returns (
                        id VARCHAR(100) PRIMARY KEY,
                        return_number VARCHAR(50) NOT NULL,
                        receipt_id VARCHAR(100) NOT NULL,
                        customer_id VARCHAR(100),
                        return_lines JSONB NOT NULL DEFAULT '[]',
                        reason TEXT,
                        refund_tender VARCHAR(20) NOT NULL DEFAULT 'cash',
                        refund_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
                        refund_currency VARCHAR(3) NOT NULL DEFAULT 'USD',
                        reversal_journal_entry_id VARCHAR(100),
                        status VARCHAR(20) NOT NULL DEFAULT 'draft',
                        company_id VARCHAR(36) NOT NULL DEFAULT 'default',
                        created_by VARCHAR(100) NOT NULL DEFAULT 'system',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_pos_returns_receipt ON pos_returns (receipt_id)"))

                conn.execute(text("""
                    CREATE TABLE IF NOT EXISTS sync_operations (
                        id VARCHAR(100) PRIMARY KEY,
                        device_id VARCHAR(100) NOT NULL,
                        entity VARCHAR(50) NOT NULL,
                        entity_id VARCHAR(100),
                        operation VARCHAR(50) NOT NULL,
                        payload JSONB NOT NULL DEFAULT '{}',
                        status VARCHAR(20) NOT NULL DEFAULT 'pending',
                        conflict_code VARCHAR(50),
                        retry_count INT NOT NULL DEFAULT 0,
                        last_error TEXT,
                        client_reference VARCHAR(200),
                        idempotency_key VARCHAR(200),
                        company_id VARCHAR(36) NOT NULL DEFAULT 'default',
                        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                        server_processed_at TIMESTAMPTZ
                    )
                """))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sync_ops_device_status ON sync_operations (device_id, status)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sync_ops_status ON sync_operations (status)"))
                conn.execute(text("CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_ops_idem ON sync_operations (idempotency_key) WHERE idempotency_key IS NOT NULL"))

                # ⚠️ ترقية قاعدة قديمة: جداول نُشئت بإصدار أقدم من التهيئة تفتقد
                # عمود company_id. يجب أن تأتي هذه الخطوة **بعد** إنشاء جميع
                # الجداول أعلاه، وإلا فشل ALTER على قاعدة جديدة تماماً بخطأ
                # UndefinedTable (الجداول لم تُنشأ بعد) وأُسقط الإقلاع.
                for _tbl in ("pos_terminals", "pos_sessions", "pos_receipts",
                             "pos_returns", "sync_operations"):
                    conn.execute(text(
                        f"ALTER TABLE {_tbl} ADD COLUMN IF NOT EXISTS "
                        "company_id VARCHAR(36) NOT NULL DEFAULT 'default'"
                    ))

                conn.execute(text("SET session_replication_role = 'origin';"))
                conn.commit()

        except Exception as e:
            logger.error(f"Error creating POS tables: {e}", exc_info=True)
    
    # =========================================================================
    # تهيئة خدمة السنة المالية
    # =========================================================================
    
    def _initialize_fiscal_service(self) -> None:
        """تهيئة خدمة السنة المالية"""
        logger.info("📅 Initializing Fiscal Year Service...")
        
        # ✅ fiscal_service مسجّلة كـ Scoped في وحدة fiscal.py (جلسة لكل طلب).
        # هنا فقط نتحقق من وجود سنة مالية نشطة في نطاق مؤقت.
        try:
            with self.scope() as container:
                uow = container.resolve("uow")
                with uow:
                    fiscal_service = container.resolve("fiscal_service")
                    
                    # التحقق من وجود سنة مالية
                    current_year = fiscal_service.get_current_fiscal_year()
                    if not current_year:
                        logger.warning("   ⚠️ No active fiscal year found. Creating and opening current year...")
                        from core.domain.fiscal.entities import FiscalYear
                        from core.domain.fiscal.value_objects import FiscalPeriodType
                        from core.domain.shared.clock import get_clock
                        from datetime import date as _date
                        
                        clock = get_clock()
                        fy = clock.today().year
                        new_year = FiscalYear.create(
                            code=f"FY{fy}",
                            name=f"السنة المالية {fy}",
                            start_date=_date(fy, 1, 1),
                            end_date=_date(fy, 12, 31),
                            periods_per_year=12,
                            period_type=FiscalPeriodType.MONTH,
                            created_by="system"
                        )
                        new_year.open("system")
                        uow.fiscal_years.save(new_year)
                        uow.commit()
                        logger.info(f"   ✅ Auto-created and opened fiscal year: {new_year.code}")
                        current_year = fiscal_service.get_current_fiscal_year()
                    
                    if current_year:
                        logger.info(f"   Current fiscal year: {current_year.code}")
                        logger.info(f"   Periods: {len(current_year.periods)}")
                        logger.info(f"   Open periods: {len(current_year.open_periods)}")
                        
        except Exception as e:
            logger.error(f"   ❌ Failed to initialize Fiscal Service: {e}")
    
    # =========================================================================
    # إدارة النطاقات (Scopes) - ✅ الجديد
    # =========================================================================
    
    @contextmanager
    def scope(self):
        """
        إنشاء نطاق جديد للخدمات الـ Scoped
        
        الاستخدام:
            with bootstrap.scope() as container:
                uow = container.resolve("uow")
                with uow:
                    # استخدام uow...
        """
        with self._container.scope() as container:
            yield container
    
    @contextmanager
    def uow(self):
        """
        إنشاء نطاق مع Unit of Work جاهز
        
        الاستخدام:
            with bootstrap.uow() as uow:
                # استخدام uow...
                uow.commit()
        """
        with self.scope() as container:
            uow = container.resolve("uow")
            with uow:
                yield uow
    
    # =========================================================================
    # إدارة المستخدم
    # =========================================================================
    
    def set_user_context(self, user_context) -> None:
        """تعيين سياق المستخدم الحالي"""
        self._user_context = user_context
        logger.debug(f"👤 User context set: {getattr(user_context, 'username', 'unknown')}")
    
    def get_user_context(self):
        """الحصول على سياق المستخدم الحالي"""
        return self._user_context
    
    def authenticate_user(self, username: str, password: str, ip_address: Optional[str] = None):
        """مصادقة المستخدم"""
        if not self._config.enable_auth:
            logger.warning("⚠️ Authentication is disabled")
            return None
        
        # التحقق من محاولات الدخول
        login_tracker = self._container.resolve("login_tracker")
        if login_tracker and ip_address:
            if login_tracker.is_locked_out(ip_address):
                logger.warning(f"🔒 IP {ip_address} is locked out")
                return None
        
        # مصادقة المستخدم
        auth_service = self._container.resolve("auth_service")
        user = auth_service.authenticate(username, password)
        
        if not user:
            if login_tracker and ip_address:
                login_tracker.record_failed_attempt(ip_address)
            return None
        
        # إنشاء سياق المستخدم
        from core.application.security.authorization import UserContext
        permission_manager = self._container.resolve("permission_manager")
        user_context = permission_manager.get_user_context(
            user_id=str(user.id.value),
            username=user.username,
            roles=[role.name for role in user.roles],
            is_super_admin=user.is_super_admin
        )
        
        # تسجيل الجلسة
        session_manager = self._container.resolve("session_manager")
        if session_manager:
            session_id = session_manager.create_session({
                'user_id': str(user.id.value),
                'username': user.username,
                'ip_address': ip_address,
            })
            user_context.session_id = session_id
        
        # تحديث آخر تسجيل دخول - ✅ استخدام uow()
        with self.uow() as uow:
            user_repo = uow.users
            user.last_login = self.clock.now()
            user_repo.save(user)
            uow.commit()
        
        # مسح محاولات الدخول الفاشلة
        if login_tracker and ip_address:
            login_tracker.reset_attempts(ip_address)
        
        logger.info(f"✅ User authenticated: {username}")
        return user_context
    
    def logout_user(self, user_context) -> None:
        """تسجيل خروج المستخدم"""
        session_manager = self._container.resolve("session_manager")
        if session_manager and user_context.session_id:
            session_manager.invalidate_session(user_context.session_id)
        
        if self._user_context and self._user_context.user_id == user_context.user_id:
            self._user_context = None
        
        logger.info(f"👋 User logged out: {user_context.username}")
    
    def validate_session(self, session_id: str):
        """التحقق من صحة الجلسة"""
        session_manager = self._container.resolve("session_manager")
        if not session_manager:
            return None
        
        session_data = session_manager.get_session(session_id)
        if not session_data:
            return None
        
        user_id = session_data.get('user_id')
        if not user_id:
            return None
        
        # التحقق من الكاش
        if user_id in self._user_cache:
            return self._user_cache[user_id]
        
        # جلب من قاعدة البيانات - ✅ استخدام uow()
        with self.uow() as uow:
            user_repo = uow.users
            user = user_repo.get_by_id(user_id)
            if not user or not user.is_active:
                return None
        
        from core.application.security.authorization import UserContext
        permission_manager = self._container.resolve("permission_manager")
        user_context = permission_manager.get_user_context(
            user_id=str(user.id.value),
            username=user.username,
            roles=[role.name for role in user.roles],
            is_super_admin=user.is_super_admin
        )
        user_context.session_id = session_id
        
        self._user_cache[user_id] = user_context
        return user_context
    
    def clear_user_cache(self, user_id: Optional[str] = None) -> None:
        """مسح كاش المستخدم"""
        if user_id:
            self._permission_cache.pop(user_id, None)
            self._user_cache.pop(user_id, None)
        else:
            self._permission_cache.clear()
            self._user_cache.clear()
        
        permission_manager = self._container.resolve("permission_manager")
        if permission_manager:
            permission_manager.clear_cache(user_id)
    
    # =========================================================================
    # الوصول إلى الخدمات
    # =========================================================================
    
    @property
    def container(self) -> DependencyContainer:
        return self._container
    
    @property
    def command_bus(self) -> CommandBus:
        return self._container.resolve("command_bus")
    
    @property
    def query_bus(self) -> QueryBus:
        return self._container.resolve("query_bus")
    
    @property
    def event_bus(self) -> InMemoryEventBus:
        return self._container.resolve("event_bus")
    
    @property
    def session_factory(self) -> SessionFactory:
        return self._session_factory
    
    def get_service(self, name: str):
        return self._container.resolve(name)
    
    def register_service(self, name: str, service) -> None:
        self._container.register_instance(name, service)
    
    # =========================================================================
    # ✅ إدارة قاعدة البيانات - الجزء المُصلح
    # =========================================================================
    
    def create_tables(self, use_safe_method: bool = True) -> None:
        """
        إنشاء جداول قاعدة البيانات.
        
        Args:
            use_safe_method: إذا كان True، يستخدم الطريقة الآمنة التي تتحقق من وجود
                            الجداول والفهارس قبل إنشائها.
        """
        if not self._session_factory:
            logger.error("❌ Session factory not initialized")
            return
        
        try:
            if use_safe_method:
                # ✅ استخدام الطريقة الآمنة مع تقرير تفصيلي
                report = self._session_factory.create_tables_safe()
                
                # طباعة التقرير
                print("\n" + "=" * 60)
                print(" Database Tables Creation Report")
                print("=" * 60)
                
                print(f"\n[OK] Total tables: {report.get('total_tables', 0)}")
                print(f"   Existing tables: {report.get('existing_tables', 0)}")
                
                if report.get('tables_created'):
                    print(f"\n[CREATED] Tables created ({len(report['tables_created'])}):")
                    for table in report['tables_created'][:10]:
                        print(f"   - {table}")
                    if len(report['tables_created']) > 10:
                        print(f"   ... and {len(report['tables_created']) - 10} more")
                
                if report.get('tables_skipped'):
                    print(f"\n[SKIP] Tables skipped (already exist) ({len(report['tables_skipped'])}):")
                    for table in report['tables_skipped'][:5]:
                        print(f"   - {table}")
                    if len(report['tables_skipped']) > 5:
                        print(f"   ... and {len(report['tables_skipped']) - 5} more")
                
                if report.get('indexes_created'):
                    print(f"\n[CREATED] Indexes created ({len(report['indexes_created'])}):")
                    for idx in report['indexes_created'][:5]:
                        print(f"   - {idx}")
                    if len(report['indexes_created']) > 5:
                        print(f"   ... and {len(report['indexes_created']) - 5} more")
                
                if report.get('indexes_skipped'):
                    print(f"\n[SKIP] Indexes skipped (already exist) ({len(report['indexes_skipped'])}):")
                    for idx in report['indexes_skipped'][:5]:
                        print(f"   - {idx}")
                    if len(report['indexes_skipped']) > 5:
                        print(f"   ... and {len(report['indexes_skipped']) - 5} more")
                
                if report.get('errors'):
                    print(f"\n[ERROR] ({len(report['errors'])}):")
                    for error in report['errors'][:5]:
                        print(f"   - {error}")
                    if len(report['errors']) > 5:
                        print(f"   ... and {len(report['errors']) - 5} more")
                
                print("\n" + "=" * 60)
                
                if report.get('success', False):
                    logger.info("Database tables created successfully")
                else:
                    logger.warning("Database creation completed with errors")
                    
                # tarkiya al-makhut
                try:
                    upgrades = self._session_factory.ensure_schema_upgrades()
                    if upgrades:
                        print(f"\n[UPGRADED] Schema upgrades applied ({len(upgrades)}):")
                        for upgrade in upgrades:
                            print(f"   - {upgrade}")
                except Exception as e:
                    logger.error(f"Schema upgrades failed: {e}")

                # =========================================================================
                # 📐 M3.5 (MRP) + M3.7 (Project Accounting) — وصله في startup
                # =========================================================================
                # هذه الجداول (boms, work_orders, project_cost_entries, ... ) غير مُعرفة
                # في ORM (Base.metadata) لذا لا تُنشَأ تلقائياً في create_tables_safe().
                # لذا تُنادى هنا صراحةً في نفقته مع الإقلاع. كل استدعاء هو تكراري ويوثق.
                try:
                    from core.infrastructure.db.migrations.m35_manufacturing import (
                        ensure_manufacturing_schema,
                    )
                    from core.infrastructure.db.migrations.m35_stock_link import (
                        ensure_material_issue_enum,
                    )
                    from core.infrastructure.db.migrations.m37_project_accounting import (
                        ensure_project_accounting_schema,
                    )
                    from core.infrastructure.db.migrations.m38_hr_payroll import (
                        ensure_hr_schema,
                    )
                    from core.infrastructure.db.migrations.m310_interop import (
                        ensure_interop_schema,
                    )
                    from core.infrastructure.db.migrations.m312_crm import (
                        ensure_crm_schema,
                    )
                    from core.infrastructure.db.migrations.m2_sales_returns import (
                        ensure_sales_returns_schema,
                    )
                    from core.infrastructure.db.migrations.m401_product_units_recurring import (
                        ensure_product_units_recurring_schema,
                    )
                    from core.infrastructure.db.migrations.m500_cheques import (
                        ensure_cheques_schema,
                    )
                    from core.infrastructure.db.migrations.m501_fixed_assets_extension import (
                        ensure_fixed_assets_extension,
                    )
                    from core.infrastructure.db.migrations.m502_payroll_advances import (
                        ensure_payroll_advances_schema,
                    )
                    from core.infrastructure.db.migrations.m503_settings_table import (
                        ensure_settings_schema,
                    )
                    from core.infrastructure.db.migrations.m504_opening_balance_unique import (
                        ensure_opening_balance_unique_schema,
                    )
                    from core.infrastructure.db.migrations.m505_fund_opening_unique import (
                        ensure_fund_opening_unique_schema,
                    )
                    from core.infrastructure.db.migrations.m506_opening_stock_unique import (
                        ensure_opening_stock_unique_schema,
                    )
                    from core.infrastructure.db.migrations.m507_performance_indexes import (
                        ensure_performance_indexes_schema,
                    )
                    from core.infrastructure.db.migrations.m508_audit_append_only import (
                        ensure_audit_append_only_schema,
                    )
                    from core.infrastructure.db.migrations.m509_reconciliation_tables import (
                        ensure_reconciliation_schema,
                    )
                    from sqlalchemy import text

                    with self._session_factory.create_session() as uow_session:
                        ensure_manufacturing_schema(uow_session)
                        uow_session.commit()

                        # stock movement enum -> AUTOCOMMIT (ALTER TYPE غير مسموح بداخل معاملة)
                        engine = uow_session.get_bind()
                        added = ensure_material_issue_enum(engine)
                        if added:
                            print(
                                "\n[STOCK LINK] Added stock movement types: "
                                + ", ".join(added)
                            )

                        # M3.7 project accounting (cost feed / progress / milestones)
                        ensure_project_accounting_schema(uow_session)
                        uow_session.commit()

                        # M3.8 HR/payroll (employees, payruns, attendance, leave)
                        ensure_hr_schema(uow_session)
                        uow_session.commit()

                        # M3.10 interop (import_batches, import_errors, api_tokens)
                        ensure_interop_schema(uow_session)
                        uow_session.commit()

                        
                        # M3.12 CRM (leads, pipeline, campaigns, activities)
                        ensure_crm_schema(uow_session)
                        uow_session.commit()

                        # Phase 2 sales returns (مردودات المبيعات)
                        ensure_sales_returns_schema(uow_session)
                        uow_session.commit()

                        # M4.01 وحدات المنتج المتعددة + القيود الدورية المجدولة
                        ensure_product_units_recurring_schema(uow_session)
                        uow_session.commit()

                        # M5.00 الشيكات والأوراق التجارية
                        ensure_cheques_schema(uow_session)
                        uow_session.commit()

                        # M5.01 توسعة الأصول الثابتة للإهلاك الآلي
                        ensure_fixed_assets_extension(uow_session)
                        uow_session.commit()

                        # M5.02 الرواتب وسلف الموظفين
                        ensure_payroll_advances_schema(uow_session)
                        uow_session.commit()

                        # M5.03 جدول الإعدادات — يجب أن يوجد قبل أول قراءة.
                        # بلا هذا السطر يبقى /api/setup/status يفشل بـ
                        # UndefinedTable إلى الأبد، فلا يُبلَغ db_ready أبداً.
                        ensure_settings_schema(uow_session)
                        uow_session.commit()

                        # M5.04 فهرس فريد جزئي لقيد الأرصدة الافتتاحية (P0-3):
                        # يمنع رصيداً افتتاحياً مضاعفاً من طلبين متزامنين.
                        ensure_opening_balance_unique_schema(uow_session)
                        uow_session.commit()

                        # M5.05 فهرس فريد جزئي لقيد افتتاح الصندوق (P1-4):
                        # قيد واحد لكل صندوق ولو تسرّب طلبان متزامنان.
                        ensure_fund_opening_unique_schema(uow_session)
                        uow_session.commit()

                        # M5.06 فهرس فريد جزئي لرصيد افتتاح المخزون (P1-7):
                        # رصيد واحد لكل صنف ومخزن ولو تسرّب طلبان متزامنان.
                        ensure_opening_stock_unique_schema(uow_session)
                        uow_session.commit()

                        # M5.07 فهارس مركّبة لمسارات الاستعلام الساخنة (P1-1):
                        # إضافية فقط وآمنة، لا تُسقط أي فهرس قائم.
                        ensure_performance_indexes_schema(uow_session)
                        uow_session.commit()

                        # M5.08 سجل تدقيق ملحق فقط (P2): أعمدة مساندة + تريغر
                        # يمنع UPDATE/DELETE على audit_logs. لا يمسّ الأعمدة
                        # القائمة التي تقرؤها /api/audit وواجهة Flutter.
                        ensure_audit_append_only_schema(uow_session)
                        uow_session.commit()

                        # M5.09 جداول التسوية البنكية (P4): كانت تُنشأ بأوامر
                        # DDL داخل جسم كل طلب API، فتتزاحم الطلبات على قفل
                        # الكتالوج وتُدخل DDL في معاملة البيانات نفسها.
                        ensure_reconciliation_schema(uow_session)
                        uow_session.commit()
                    print(
                        "\n[MT] M3.5/3.7/3.8/3.10 + M5.00/5.01/5.02/5.03 raw schema "
                        "applied at startup"
                    )
                except Exception as e:
                    logger.warning(f"[MT] Startup schema applied (best-effort): {e}")

                # NOTE: ensure_permission_catalogue_upgrades() exists on the
                # session factory and is deliberately NOT called here yet.
                # It provisions permission codes the routes gate on but the
                # database lacks; wiring it into the boot path makes it
                # un-reviewable (importing the app runs it), so it stays
                # manual until the provisioning policy is signed off.
                # To enable after review:
                #   added = self._session_factory
                #                          .ensure_permission_catalogue_upgrades()
                # and report `added` the way the schema upgrades are reported
                # just above.
                    
            else:
                # الطريقة البسيطة
                self._session_factory.create_tables()
                logger.info("✅ Database tables created")
                
        except Exception as e:
            logger.error(f"❌ Failed to create database tables: {e}")
            raise
    
    def drop_tables(self) -> None:
        """حذف جداول قاعدة البيانات"""
        if self._session_factory:
            self._session_factory.drop_tables()
            logger.warning("⚠️ Database tables dropped")
    
    def recreate_tables(self) -> None:
        """
        إعادة إنشاء جميع الجداول (حذف ثم إنشاء).
        ⚠️ استخدم هذا فقط في بيئة التطوير!
        """
        logger.warning("⚠️ Recreating all database tables! This will delete all data.")
        confirm = input("Are you sure? Type 'yes' to continue: ")
        
        if confirm.lower() == 'yes':
            self.drop_tables()
            self.create_tables()
            logger.info("✅ Database tables recreated")
        else:
            logger.info("❌ Operation cancelled")
    
    def seed_default_data(self) -> None:
        """إدخال البيانات الافتراضية"""
        with self.uow() as uow:
            self._seed_data.seed_all(uow)

    def seed_auth_structure(self) -> None:
        """
        زرع الصلاحيات والأدوار بلا شرط، وبلا إسقاط الإقلاع عند الفشل.

        لا تكفي راية `seed_data` لهذه الخطوة: التثبيتات التي تجد PostgreSQL
        جاهزاً مسبقاً لا تمرّ بمسار كتابة `SEED_DATA=true` في المشغّل، فتبقى
        الراية `false` ويبقى جدول الأدوار فارغاً — فيصل المستخدم إلى شاشة
        تجهيز يرفضها الخادم برسالة «غير جاهز» دائماً.

        الفشل هنا لا يُسقط الإقلاع: قاعدة بيانات جديدة قد لا تكون جاهزة بعد،
        والخادم يجب أن يستجيب لحالة `/api/setup/status` ليعطي المستخدم
        تشخيصاً بدل تعطّل صامت.
        """
        try:
            with self.uow() as uow:
                self._seed_data.seed_auth_structure(uow)
            logger.info("✅ Auth structure (permissions/roles) ensured")
        except Exception as exc:  # noqa: BLE001
            logger.warning("Auth structure seeding skipped: %s", exc)
    
    # =========================================================================
    # دوال مساعدة
    # =========================================================================
    
    def get_current_fiscal_period(self) -> Optional[str]:
        with self.scope() as container:
            fiscal_service = container.resolve("fiscal_service")
            if fiscal_service:
                period = fiscal_service.get_current_period()
                if period:
                    return str(period.reference)
        return None
    
    def get_fiscal_year_summary(self) -> Dict[str, Any]:
        with self.scope() as container:
            fiscal_service = container.resolve("fiscal_service")
            if not fiscal_service:
                return {"error": "Fiscal year service not available"}
            
            year = fiscal_service.get_current_fiscal_year()
            if not year:
                return {"error": "No active fiscal year found"}
            
            return fiscal_service.get_fiscal_year_summary(str(year.id))
    
    def get_periods_summary(self) -> Dict[str, Any]:
        with self.scope() as container:
            fiscal_service = container.resolve("fiscal_service")
            if not fiscal_service:
                return {"error": "Fiscal year service not available"}
            
            year = fiscal_service.get_current_fiscal_year()
            if not year:
                return {"error": "No active fiscal year found"}
            
            return {
                "total_periods": len(year.periods),
                "open_periods": len(year.open_periods),
                "closed_periods": len(year.closed_periods),
                "current_period": str(year.current_period.reference) if year.current_period else None,
                "completion_percentage": year.completion_percentage,
            }
    
    def is_period_open(self, period_reference: str) -> bool:
        with self.scope() as container:
            fiscal_service = container.resolve("fiscal_service")
            if not fiscal_service:
                return True
            
            from core.domain.fiscal.value_objects import FiscalPeriodReference
            ref = FiscalPeriodReference.from_string(period_reference)
            return fiscal_service.is_period_open(ref)
    
    def get_allowed_posting_date_range(self):
        with self.scope() as container:
            fiscal_service = container.resolve("fiscal_service")
            if not fiscal_service:
                return None, None
            
            period = fiscal_service.get_current_period()
            if not period:
                return None, None
            
            return period.start_date, period.end_date


# =========================================================================
# دوال مساعدة عالمية
# =========================================================================

_bootstrap_instance: Optional[Bootstrap] = None


def init_bootstrap(
    database_url: str,
    echo_sql: bool = False,
    pool_size: int = 5,
    max_overflow: int = 10,
    secret_key: str = "change-me-in-production",
    user_context: Any = None,
    seed_data: bool = False,
    fixed_time: Optional[datetime] = None,
    **kwargs
) -> Bootstrap:
    """تهيئة Bootstrap العالمية"""
    global _bootstrap_instance
    
    logger.info("🚀 Initializing global Bootstrap...")
    
    # لا يصل رابط تالف أو نائب إلى create_engine: هنا آخر باب قبل SQLAlchemy.
    # الرسالة تسمّي .env والسبب والحل بدل ArgumentError الخام.
    database_url = validate_database_url(database_url)
    
    config = BootstrapConfig(
        database_url=database_url,
        echo_sql=echo_sql,
        pool_size=pool_size,
        max_overflow=max_overflow,
        secret_key=secret_key,
        seed_data=seed_data,
        fixed_time=fixed_time,
        **kwargs
    )
    
    _bootstrap_instance = Bootstrap(config)
    _bootstrap_instance.initialize()
    
    if user_context:
        _bootstrap_instance.set_user_context(user_context)
    
    logger.info("✅ Global Bootstrap initialized")
    return _bootstrap_instance


def get_bootstrap() -> Bootstrap:
    """الحصول على Bootstrap العالمي"""
    global _bootstrap_instance
    if _bootstrap_instance is None:
        raise RuntimeError("Bootstrap not initialized. Call init_bootstrap() first.")
    return _bootstrap_instance


def get_session_factory():
    return get_bootstrap().session_factory


def get_command_bus() -> CommandBus:
    return get_bootstrap().command_bus


def get_query_bus() -> QueryBus:
    return get_bootstrap().query_bus


def get_event_bus() -> InMemoryEventBus:
    return get_bootstrap().event_bus


def get_user_context():
    return get_bootstrap().get_user_context()


def get_clock_service():
    return get_bootstrap().clock


def get_fiscal_service():
    return get_bootstrap().get_service("fiscal_service")


def get_current_fiscal_period():
    return get_bootstrap().get_current_fiscal_period()
