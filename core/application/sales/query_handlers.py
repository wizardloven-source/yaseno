# core/application/sales/query_handlers.py
"""
Sales Query Handlers - معالجات الاستعلامات لوحدة المبيعات
"""
# core/application/sales/query_handlers.py
"""
Sales Query Handlers - معالجات الاستعلامات لوحدة المبيعات

Each handler receives a repository implementing the domain interfaces and
delegates the read.  Handlers return the entity or ``None`` when missing.
"""

from core.application.sales.queries import (
    GetQuotationQuery, GetOrderQuery, GetDeliveryQuery,
    ListQuotationsQuery, ListOrdersQuery, ListDeliveriesQuery
)


class GetQuotationHandler:
    """معالج الحصول على عرض السعر"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: GetQuotationQuery):
        from core.domain.sales.value_objects import QuotationId
        return await self.repository.get_by_id(QuotationId(query.quotation_id))


class GetOrderHandler:
    """معالج الحصول على أمر البيع"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: GetOrderQuery):
        from core.domain.sales.value_objects import OrderId
        return await self.repository.get_by_id(OrderId(query.order_id))


class GetDeliveryHandler:
    """معالج الحصول على إشعار التسليم"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: GetDeliveryQuery):
        from core.domain.sales.value_objects import DeliveryId
        return await self.repository.get_by_id(DeliveryId(query.delivery_id))


class ListQuotationsHandler:
    """معالج قائمة عروض الأسعار"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: ListQuotationsQuery):
        return await self.repository.get_all(
            customer_id=query.customer_id,
            date_from=query.date_from,
            date_to=query.date_to,
            limit=query.limit,
            offset=query.offset
        )


class ListOrdersHandler:
    """معالج قائمة أوامر البيع"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: ListOrdersQuery):
        return await self.repository.get_all(
            customer_id=query.customer_id,
            date_from=query.date_from,
            date_to=query.date_to,
            limit=query.limit,
            offset=query.offset
        )


class ListDeliveriesHandler:
    """معالج قائمة إشعارات التسليم"""

    def __init__(self, repository):
        self.repository = repository

    async def handle(self, query: ListDeliveriesQuery):
        return await self.repository.get_all(
            customer_id=query.customer_id,
            order_id=query.order_id,
            date_from=query.date_from,
            date_to=query.date_to,
            limit=query.limit,
            offset=query.offset
        )
