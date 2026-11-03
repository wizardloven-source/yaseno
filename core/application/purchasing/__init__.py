# Purchase Order Commands (existing)
from .commands import (
    # Purchase Order Commands
    CreatePurchaseOrderCommand,
    AddPurchaseLineCommand,
    UpdatePurchaseLineCommand,
    RemovePurchaseLineCommand,
    ClearPurchaseLinesCommand,
    PostPurchaseOrderCommand,
    DeleteDraftPurchaseOrderCommand,
    ReceivePurchaseLineCommand,
    ReceivePurchaseOrderCommand,
    # Purchase Order Queries
    GetPurchaseOrderQuery,
    ListPurchaseOrdersQuery,
    GetSupplierOrdersQuery,
    # Purchase Return Commands
    PurchaseReturnItemCommand,
    CreatePurchaseReturnCommand,
    SubmitPurchaseReturnCommand,
    ApprovePurchaseReturnCommand,
    RejectPurchaseReturnCommand,
    ShipPurchaseReturnCommand,
    ReceiveBySupplierCommand,
    CompletePurchaseReturnCommand,
    CancelPurchaseReturnCommand,
)

from .dtos import PurchaseOrderDTO, PurchaseLineDTO, CreatePurchaseOrderDTO
from .converters import (
    order_to_dto,
    line_to_dto,
    lines_to_journal_lines,
    dto_to_order
)

__all__ = [
    # Purchase Return Commands ✅ NEW
    "PurchaseReturnItemCommand",
    "CreatePurchaseReturnCommand",
    "SubmitPurchaseReturnCommand",
    "ApprovePurchaseReturnCommand",
    "RejectPurchaseReturnCommand",
    "ShipPurchaseReturnCommand",
    "ReceiveBySupplierCommand",
    "CompletePurchaseReturnCommand",
    "CancelPurchaseReturnCommand",
    
    # DTOs
    "PurchaseOrderDTO",
    "PurchaseLineDTO",
    "CreatePurchaseOrderDTO",
    
    # Converters
    "order_to_dto",
    "line_to_dto",
    "lines_to_journal_lines",
    "dto_to_order",
]
