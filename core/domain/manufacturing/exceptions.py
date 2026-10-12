# core/domain/manufacturing/exceptions.py
"""M3.5 manufacturing domain exceptions."""


class ManufacturingError(Exception):
    """Base class for manufacturing domain failures."""


class BomCycleError(ManufacturingError):
    """Raised when a BOM references itself transitively (DFS cycle detected).

    The blueprint requires cycle detection with a DFS stack of visited BOM
    ids so a self-referential BOM cannot recurse forever.
    """

    def __init__(self, cycle_path):
        self.cycle_path = list(cycle_path)
        path = " -> ".join(str(p) for p in self.cycle_path)
        super().__init__(f"BOM cycle detected: {path}")
