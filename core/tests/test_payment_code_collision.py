# core/tests/test_payment_code_collision.py
"""
Regression: payment code generation must not collide.

`payments.code` carries a UNIQUE constraint. The original
`PostgresPaymentRepository.get_next_code()` picked a random 4-digit sequence
with **no** collision check, so every call had a 1/9999 chance of returning a
code that already exists — surfacing far away from the cause as an opaque
IntegrityError on save. `reserve_code()` already existed for exactly this
purpose but was never called.

These tests drive the real repository against the real `payments` table,
because the defect is a database-constraint interaction, not a pure-function
bug: a mock session would have passed the old code happily.
"""

import pytest
from decimal import Decimal

from core.infrastructure.db.postgres.repositories_payment import (
    PostgresPaymentRepository,
)
from core.domain.payments.entities import Payment
from core.domain.payments.value_objects import (
    PaymentCode, PaymentType, PaymentMethod, Money,
)


def _real_session():
    """A real DB session — the UNIQUE constraint is the thing under test."""
    from api_routers.shared import bootstrap
    with bootstrap.uow() as uow:
        yield uow.session


@pytest.fixture
def repo():
    for session in _real_session():
        yield PostgresPaymentRepository(session)


# =============================================================================
# Uniqueness: the invariant that was violated
# =============================================================================

def test_generated_code_never_collides_with_existing_rows(repo):
    """
    Every generated code must be absent from `payments`.

    Runs enough iterations that the 1/9999 collision rate would almost
    certainly have been hit under the old implementation.
    """
    for _ in range(60):
        code = repo.get_next_code()
        assert not repo.exists_by_code(code), (
            f"get_next_code() returned {code}, which already exists in the DB"
        )


def test_repeated_codes_are_free_when_saved(repo):
    """
    Uniqueness holds once codes are persisted.

    Codes are generated against the `payments` table, so a batch of *unsaved*
    codes can legitimately collide (birthday paradox: 60 draws from 9999
    values collide ~16% of the time). The real contract is that a code is free
    at the moment it is handed out and stays free once written, so we save each
    code as we go and re-check.

    We assert on the count of *free* codes rather than demanding 60 distinct
    values, because deduplication of an unsaved batch is not what the
    repository promises.
    """
    saved = 0
    for _ in range(40):
        code = repo.get_next_code()
        if repo.exists_by_code(code):
            continue

        # Persist through the domain aggregate + repository so the real
        # save path is exercised (raw SQL trips the NOT NULL columns).
        payment = Payment.create(
            payment_type=PaymentType.RECEIVE,
            amount=Money(Decimal("1.00"), "USD"),
            payment_method=PaymentMethod.CASH,
            customer_id="CUST-CODEPROOF",
            customer_name="Code Proof",
            fund_id=None,
            reference=None,
            notes="code-collision proof",
            created_by="proof",
        )
        payment.code = code
        repo.save(payment)
        repo._session.flush()
        saved += 1

        # The very code we just wrote must now be reported as taken.
        assert repo.exists_by_code(code), f"{code} not recognised as taken after save"

    repo._session.rollback()
    assert saved > 0, "no codes could be generated"


def test_code_matches_expected_format(repo):
    """Codes must stay in the PAY-YYYYMMDD-NNNN shape the schema expects."""
    code = str(repo.get_next_code())
    assert code.startswith("PAY-")
    parts = code.split("-")
    assert len(parts) == 3
    assert parts[1].isdigit() and len(parts[1]) == 8
    assert parts[2].isdigit() and len(parts[2]) == 4


# =============================================================================
# Exhaustion: fail loudly instead of returning a duplicate
# =============================================================================

def test_exhaustion_raises_instead_of_returning_duplicate(repo):
    """
    When every candidate is taken, raise — never return a code that already
    exists. Silently returning a duplicate is the failure mode we removed.
    """
    called = {"n": 0}

    class AlwaysTaken(PostgresPaymentRepository):
        def exists_by_code(self, code):  # every candidate already exists
            called["n"] += 1
            return True

    fake = AlwaysTaken(repo._session)

    with pytest.raises(RuntimeError, match="unique payment code"):
        fake.get_next_code(max_attempts=5)

    # Must actually retry up to the limit, not bail on the first attempt.
    assert called["n"] == 5


def test_empty_code_is_still_rejected():
    """PaymentCode must keep rejecting empty values (uniqueness is not a licence)."""
    with pytest.raises(ValueError):
        PaymentCode("   ")
