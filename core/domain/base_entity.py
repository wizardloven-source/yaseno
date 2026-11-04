# core/domain/base_entity.py
"""
Base entity for domains that use an identity + audit-timestamp envelope.

Fields are keyword-only so subclasses can still declare required fields and
aggregate roots can be rehydrated from persistence with ``id=...`` even though
the base declares it with a default.
"""

from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Optional


@dataclass(kw_only=True)
class BaseEntity:
    """Identity and audit timestamps shared by aggregate roots.

    Keyword-only so that concrete dataclass subclasses can add their own
    required fields without hitting the dataclass "non-default after default"
    ordering error, while still allowing reconstruction via ``id=...``.
    """

    id: Optional[str] = None
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None
    created_by: Optional[str] = None
    updated_by: Optional[str] = None

    def touch(self, user_id: Optional[str] = None) -> None:
        self.updated_at = datetime.now(timezone.utc)
        if user_id is not None:
            self.updated_by = user_id


__all__ = ["BaseEntity"]
