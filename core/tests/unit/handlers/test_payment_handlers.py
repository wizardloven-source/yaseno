# tests/unit/handlers/test_payment_handlers.py
"""اختبارات معالجات الدفعات"""

import pytest
from decimal import Decimal
from unittest.mock import Mock, MagicMock

from core.domain.payments.entities import Payment
from core.domain.payments.value_objects import PaymentType, PaymentMethod, Money, PaymentStatus
from core.application.payments.commands import CreatePaymentCommand, CompletePaymentCommand
from core.application.handlers.payments import CreatePaymentHandler, CompletePaymentHandler
from core.application.security.authorization import UserContext


class TestCreatePaymentHandler:
    """اختبارات معالج إنشاء دفعة"""
    
    def test_create_payment_success(self):
        """اختبار إنشاء دفعة بنجاح"""
        # Arrange
        mock_uow = MagicMock()
        mock_repo = MagicMock()
        mock_uow.payments = mock_repo
        
        handler = CreatePaymentHandler(mock_uow)
        
        command = CreatePaymentCommand(
            payment_type="receive",
            amount=Decimal("1000.00"),
            currency="USD",
            payment_method="cash",
            customer_name="عميل تجريبي",
            created_by="test_user"
        )
        
        user_context = UserContext(
            user_id="test_user",
            username="Test User",
            roles=["admin"]
        )
        
        # Act
        result = handler.handle(command, user_context)
        
        # Assert
        assert result is not None
        assert result.code is not None
        assert result.amount == Decimal("1000.00")
        assert result.payment_type == PaymentType.RECEIVE
        assert result.customer_name == "عميل تجريبي"
        
        mock_repo.save.assert_called_once()


class TestCompletePaymentHandler:
    """اختبارات معالج إكمال دفعة"""
    
    def test_complete_payment_success(self):
        """اختبار إكمال دفعة بنجاح"""
        # Arrange
        mock_uow = MagicMock()
        mock_repo = MagicMock()
        mock_uow.payments = mock_repo
        
        # إنشاء دفعة وهمية
        payment = Payment.create(
            payment_type=PaymentType.RECEIVE,
            amount=Money(Decimal("1000.00"), "USD"),
            payment_method=PaymentMethod.CASH,
            customer_name="عميل تجريبي",
            fund_id="fund-001"
        )
        payment.status = PaymentStatus.APPROVED
        
        mock_repo.get_by_id.return_value = payment

        mock_orchestrator = Mock()
        mock_orch_res = Mock()
        mock_orch_res.success = True
        mock_orch_res.journal_entry_id = "je-123"
        mock_orchestrator.create_journal_entry.return_value = mock_orch_res

        mock_fund = Mock()
        mock_fund.id = "fund-001"
        mock_fund.balance = Decimal("5000.00")
        mock_fund.version = 1
        mock_fund.currency = "USD"
        mock_fund.account_code = "1010"
        mock_uow.session.execute.return_value.scalar_one_or_none.return_value = mock_fund

        handler = CompletePaymentHandler(mock_uow, mock_orchestrator)
        
        command = CompletePaymentCommand(
            payment_id=str(payment.id),
            completed_by="test_user"
        )
        
        user_context = UserContext(
            user_id="test_user",
            username="Test User",
            roles=["admin"]
        )
        
        # Act
        result = handler.handle(command, user_context)
        
        # Assert
        assert result is not None
        assert result.status == PaymentStatus.COMPLETED
        
        mock_repo.save.assert_called_once()