# core/bootstrap/__init__.py
"""
Bootstrap Module - تهيئة وتجميع مكونات النظام
"""

# كان هذا الملف يستورد كل الوحدات بشكل eager:
#
#     from .container import ...
#     from .startup import ...
#     from .seed import ...
#
# وهو ما يجعل `from core.bootstrap.config import BootstrapConfig` -- وهو
# استيراد dataclass فارغ بلا أي اعتماد -- يسحب container وstartup
# وseed، ومعها fastapi وsqlalchemy. قِسنا 9 ثوانٍ لاستيراد config وحده.
#
# الاستيراد الكسول (PEP 562) يبقي الواجهة العامة كما هي تماماً:
# `from core.bootstrap import Bootstrap` ما زال يعمل، وكذلك `*`
# بفضل __all__، لكن لا يُحمَّل شيء حتى يُطلب فعلاً.

from importlib import import_module
from typing import TYPE_CHECKING

_EXPORTS = {
    "DependencyContainer": ".container",
    "ServiceLifetime": ".container",
    "Bootstrap": ".startup",
    "init_bootstrap": ".startup",
    "get_bootstrap": ".startup",
    "SeedData": ".seed",
    "BootstrapConfig": ".config",
}

__all__ = list(_EXPORTS)

if TYPE_CHECKING:  # للتصفّح و type-checkers فقط، لا يعمل وقت التشغيل
    from .container import DependencyContainer, ServiceLifetime
    from .startup import Bootstrap, get_bootstrap, init_bootstrap
    from .seed import SeedData
    from .config import BootstrapConfig


def __getattr__(name: str):
    try:
        module = _EXPORTS[name]
    except KeyError:
        raise AttributeError(
            f"module {__name__!r} has no attribute {name!r}"
        ) from None
    value = getattr(import_module(module, __name__), name)
    globals()[name] = value  # يُخزَّن مؤقتاً بعد أول طلب
    return value


def __dir__():
    return sorted(set(globals()) | set(_EXPORTS))