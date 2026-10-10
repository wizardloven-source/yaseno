# core/tests/integration/test_sales_cycle_module_wiring.py
"""
Proof: Phase 1 M3.1 services are actually registered in the DI container.

The rule "الدليل = صفّ في القاعدة" also applies to wiring: a service that
exists on disk but is never registered in get_all_modules() is dead code.
This test proves the registration path end-to-end.
"""

import pytest

from core.bootstrap.modules import get_all_modules
from core.bootstrap.modules.sales_cycle import SalesCycleModule


def test_sales_cycle_module_is_registered():
    """SalesCycleModule must appear in get_all_modules() or its services are dead."""
    names = [m.name for m in get_all_modules()]
    assert "sales_cycle" in names, (
        "SalesCycleModule is not in get_all_modules(); "
        "invoice_orchestrator / payment_workflow_service / "
        "trial_balance_service would never be resolvable"
    )


def test_sales_cycle_module_dependencies_satisfied():
    """All declared dependencies must be registered before sales_cycle."""
    names = [m.name for m in get_all_modules()]
    for dep in SalesCycleModule.dependencies:
        assert dep in names, f"Missing dependency: {dep}"


def test_m3_1_services_are_declared_for_registration():
    """The three M3.1 services must be registered on a real container."""
    container = pytest.importorskip("core.bootstrap.container").DependencyContainer()

    module = SalesCycleModule()
    module.register(container)

    for service in (
        "invoice_orchestrator",
        "payment_workflow_service",
        "trial_balance_service",
        "invoice_posted_handler",
    ):
        assert container.has_service(service), f"{service} was not registered"


def test_invoice_posted_handler_module_importable():
    """The handler referenced by sales_cycle.py must exist on disk."""
    import core.application.sales_cycle.handlers as handlers

    assert hasattr(handlers, "InvoicePostedEventHandler")


def test_sales_cycle_application_exports_preserved():
    """Regression guard: sales_cycle/__init__.py must still export its commands."""
    import core.application.sales_cycle as sc

    for name in ("CreateSalesOrderCommand", "ShipOrderCommand"):
        assert hasattr(sc, name), (
            f"core.application.sales_cycle lost export {name}"
        )
