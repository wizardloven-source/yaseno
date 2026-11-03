# core/domain/base_entity.py
"""
Base entity for domains that use an identity + audit-timestamp envelope.

Fields are declared with defaults so that subclasses can add their own
required fields without hitting the dataclass "non-default after default"
ordering error.
"""

from datetime import datetime, timezone
from typing import Optional


class BaseEntity:
    """Identity and audit timestamps shared by aggregate roots.

    Deliberately NOT a dataclass: subclasses are dataclasses with required
    fields of their own, and inheriting dataclass fields would place defaults
    ahead of those required fields and break the generated __init__.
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
