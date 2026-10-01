# Chart of accounts -- single source of truth.
#
# Moved here from docs/ so the startup migration can import it. The
# 18 original accounts are kept byte-identical (existing=True); the 26 added
# ones back the modules later in MODULE_ROADMAP.md.

CHART = [
    # code, name_ar, account_type, parent_code, existing
    ("1000", "الأصول",                    "asset",     None,     True),
    ("1100", "الصندوق",                    "asset",     "1000",  True),
    ("1200", "البنوك",                     "asset",     "1000",  True),
    ("1300", "الذمم المدينة",              "asset",     "1000",  True),
    ("1310", "ذمم مدينة - تجاري",         "asset",     "1300",  False),
    ("1320", "ذمم مدينة - أجل",            "asset",     "1300",  False),
    ("1400", "المخزون",                    "asset",     "1000",  True),
    ("1410", "مخزون بضاعة تامة",           "asset",     "1400",  False),
    ("1420", "مخزون قيد التطوير",          "asset",     "1400",  False),
    ("1500", "الأصول الثابتة",             "asset",     "1000",  True),
    ("1510", "مجمع إهلاك الأصول",           "asset",     "1500",  False),
    ("1610", "مصروفات مدفوعة مقدما",       "asset",     "1000",  False),
    ("1650", "مسبقات لموردين",             "asset",     "1000",  False),

    ("2000", "الخصوم",                    "liability", None,    True),
    ("2100", "الذمم الدائنة",              "liability", "2000", True),
    ("2110", "ذمم دائنة - مورد تجاري",     "liability", "2100", False),
    ("2120", "ذمم دائنة - مورد غير تجاري", "liability", "2100", False),
    ("2200", "الضرائب المستحقة",           "liability", "2000", True),
    ("2210", "ضريبة مخرجات مستحقة",        "liability", "2200", False),
    ("2220", "ضريبة مدخلات قابلة للخصم",   "liability", "2200", False),
    ("2230", "ضريبة القيمة المضافة مستحقة الدفع", "liability", "2200", False),
    ("2300", "القروض",                     "liability", "2000", True),

    ("3000", "حقوق الملكية",               "equity",    None,    True),
    ("3100", "رأس المال",                  "equity",    "3000",  True),
    ("3200", "الأرباح المحتجزة",           "equity",    "3000",  True),
    ("3300", "أرباح مبقاة من السنة السابقة", "equity",  "3000",  False),

    ("4000", "الإيرادات",                  "revenue",   None,    True),
    ("4100", "إيرادات المبيعات",            "revenue",   "4000",  True),
    ("4110", "مردودات المبيعات",           "revenue",   "4000",  False),
    ("4200", "إيرادات خدمات",               "revenue",   "4000",  False),
    ("4300", "إيرادات أخرى",                "revenue",   "4000",  False),

    ("5000", "تكلفة البضاعة المباعة",       "expense",   None,    True),
    ("5100", "المصاريف التشغيلية",          "expense",   None,    True),
    ("5110", "رواتب وأجور",                 "expense",   "5100",  False),
    ("5120", "بدلات ومكافآت",               "expense",   "5100",  False),
    ("5130", "حصة صاحب العمل التأمينية",    "expense",   "5100",  False),
    ("5140", "إهلاك الأصول الثابتة",        "expense",   "5100",  False),
    ("5200", "مصاريف إدارية وعمومية",      "expense",   None,    True),
    ("5210", "إيجارات",                     "expense",   "5200",  False),
    ("5220", "كهرباء ومياه واتصالات",       "expense",   "5200",  False),
    ("5230", "صيانة وإصلاحات",             "expense",   "5200",  False),
    ("5240", "دعاية وتسويق",                "expense",   "5200",  False),
    ("5250", "مصاريف بنكية",                "expense",   "5200",  False),
    ("5260", "مصاريف سفر وانتقالات",       "expense",   "5200",  False),
]


def verify():
    """Raise on any structural problem. Returns a short report."""
    codes = [c[0] for c in CHART]
    problems = []
    if len(codes) != len(set(codes)):
        problems.append("duplicate codes")
    known = set(codes)
    for code, name, _typ, parent, _ in CHART:
        if parent and parent not in known:
            problems.append(f"{code}: parent {parent} not in chart")
    for typ in {c[2] for c in CHART}:
        heads = [c[0] for c in CHART if c[2] == typ and not c[3]]
        if not heads:
            problems.append(f"type {typ} has no head")
    # cycles
    for code, _n, _t, parent, _ in CHART:
        seen, cur = set(), parent
        while cur:
            if cur in seen:
                problems.append(f"{code}: cycle via {cur}")
                break
            seen.add(cur)
            cur = next((c[3] for c in CHART if c[0] == cur), None)
    if problems:
        raise SystemExit("CHART INVALID:\n  " + "\n  ".join(problems))
    return len(CHART), sum(1 for c in CHART if not c[4])


if __name__ == "__main__":
    total, added = verify()
    print(f"valid: {total} accounts ({total - added} existing + {added} new)")
    for code, name, typ, parent, existing in CHART:
        tag = "  " if existing else "+ "
        print(f"{tag}{code}  {name:<38} {typ:<10} <- {parent or 'HEAD'}")
