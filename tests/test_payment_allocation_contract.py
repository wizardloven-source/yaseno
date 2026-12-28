"""اختبارات عقد تخصيص الدفعات (بدون قاعدة بيانات).

تحرس هذه الاختبارات خصائص الكيان المشتقة التي كانت تُحسب محلياً في أكثر من
مكان وتُخطئ عند نسيانها:

1. ``Payment.allocated_amount`` = مجموع أسطر الدفعة (أو صفر بلا أسطر).
2. ``Payment.unallocated_amount`` = المبلغ الرئيسي ناقص المخصَّص.
3. منع تقليص مبلغ الدفعة إلى أقل من المخصَّص فعلياً.
4. حذف سطر يعيد الرصيد غير المخصَّص.
"""

from __future__ import annotations

import unittest
from decimal import Decimal

from core.domain.payments.entities import Payment
from core.domain.payments.value_objects import (
    Money,
    PaymentMethod,
    PaymentType,
)


def _money(amount: str) -> Money:
    return Money(Decimal(amount), "USD")


def _payment(amount: str = "100.00") -> Payment:
    return Payment.create(
        payment_type=PaymentType.RECEIVE,
        amount=_money(amount),
        payment_method=PaymentMethod.CASH,
        fund_id="fund-1",
        created_by="tester",
    )


class PaymentAllocationContractTest(unittest.TestCase):
    """حساب المخصَّص وغير المخصَّص ومشتقاته."""

    def test_no_lines_means_zero_allocated(self) -> None:
        payment = _payment("100.00")
        self.assertEqual(payment.allocated_amount.amount, Decimal("0"))
        self.assertEqual(payment.unallocated_amount, _money("100.00"))

    def test_allocated_amount_sums_lines(self) -> None:
        payment = _payment("100.00")
        payment.add_line("invoice", "INV-1", _money("30.00"))
        payment.add_line("invoice", "INV-2", _money("20.00"))

        self.assertEqual(payment.allocated_amount.amount, Decimal("50.00"))
        # add_line يعيد ضبط المبلغ الرئيسي على مجموع الأسطر
        self.assertEqual(payment.amount.amount, Decimal("50.00"))

    def test_unallocated_amount_after_partial_allocation(self) -> None:
        payment = _payment("100.00")
        payment.add_line("invoice", "INV-1", _money("30.00"))
        payment.amount = _money("100.00")

        self.assertEqual(payment.allocated_amount.amount, Decimal("30.00"))
        self.assertEqual(payment.unallocated_amount.amount, Decimal("70.00"))

    def test_full_allocation_leaves_zero_unallocated(self) -> None:
        payment = _payment("100.00")
        payment.add_line("invoice", "INV-1", _money("100.00"))

        self.assertEqual(payment.unallocated_amount.amount, Decimal("0"))
        self.assertTrue(payment.unallocated_amount.is_zero())

    def test_removing_line_restores_unallocated(self) -> None:
        payment = _payment("100.00")
        payment.add_line("invoice", "INV-1", _money("40.00"))
        payment.amount = _money("100.00")
        line_id = payment.lines[0].line_id

        removed = payment.remove_line(line_id)

        self.assertTrue(removed)
        self.assertEqual(payment.allocated_amount.amount, Decimal("0"))
        self.assertEqual(payment.unallocated_amount.amount, Decimal("100.00"))

    def test_cannot_shrink_amount_below_allocated(self) -> None:
        payment = _payment("100.00")
        payment.add_line("invoice", "INV-1", _money("100.00"))

        with self.assertRaises(ValueError) as ctx:
            payment.update(amount=_money("50.00"))

        message = str(ctx.exception)
        self.assertIn("is already allocated across 1 line(s)", message)

    def test_allocated_and_unallocated_share_currency(self) -> None:
        payment = _payment("100.00")
        self.assertEqual(payment.allocated_amount.currency, "USD")
        self.assertEqual(payment.unallocated_amount.currency, "USD")


if __name__ == "__main__":
    unittest.main()
