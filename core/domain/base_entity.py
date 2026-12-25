"""
Base entity for all domain entities.

Provides common functionality for all entities in the system.
"""
from abc import ABC
from datetime import datetime, timezone
from typing import Any, Dict
from uuid import uuid4
class BaseEntity(ABC):
    """
    Base class for all domain entities.
    
    Entities are defined by their identity (id) and are compared by identity,
    not by value.
    """
    
    def __init__(self, **kwargs):
        """Initialize entity with keyword arguments."""
        self.id = kwargs.get('id', str(uuid4()))
        self._occurred_at = datetime.now(timezone.utc)
        for key, value in kwargs.items():
            if key != 'id':
                setattr(self, key, value)
    
    @property
    def occurred_at(self) -> datetime:
        """Get the time when this entity was created/occurred."""
        return self._occurred_at
    
    def get_entity_name(self) -> str:
        """Get the name of this entity class."""
        return self.__class__.__name__
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert entity to dictionary representation."""
        result = {}
        for key, value in self.__dict__.items():
            if not key.startswith('_'):
                result[key] = value
        result['entity_name'] = self.get_entity_name()
        result['occurred_at'] = self.occurred_at.isoformat()
        return result
    
    def __eq__(self, other) -> bool:
        """Two entities are equal if they have the same id."""
        if not isinstance(other, BaseEntity):
            return False
        return self.id == other.id
    
    def __hash__(self) -> int:
        """Hash based on id for use in sets/dicts."""
        return hash(self.id)
    
    def __repr__(self) -> str:
        """String representation of entity."""
        return f"{self.__class__.__name__}(id={self.id})"
    
    def __str__(self) -> str:
        """String representation of entity."""
        return self.__repr__()