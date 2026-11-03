# core/domain/accounting/journal_entry.py
"""
Journal Entry compatibility module.

The canonical definitions of `JournalEntry` and `JournalLine` live in
`core.domain.accounting.entities`. This module exists as a stable import
location for handlers and repositories that reference the historical path
`core.domain.accounting.journal_entry`.
"""

from core.domain.accounting.entities import JournalEntry, JournalLine

__all__ = ["JournalEntry", "JournalLine"]
