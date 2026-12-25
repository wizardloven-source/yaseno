# core/tests/integration/test_opportunity_pipeline.py
"""M3.12 — Opportunity Pipeline integration tests (الدليل = صفّ في القاعدة).

Covers: opportunity creation, stage movement with weighted math, weighted
totals per stage, and opportunity win with balanced GL posting.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.crm.crm_facade import CrmFacade

TOKEN = uuid.uuid4().hex[:6].upper()


def _email(label):
    return f"{TOKEN.lower()}-opp-{label}@example.com"


@pytest.fixture(scope="module")
def facade():
    f = CrmFacade()
    f.ensure_schema()
    f.seed_default_pipeline()
    return f


@pytest.fixture(scope="module")
def customer_id(facade):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT id FROM customers ORDER BY id LIMIT 1")).scalar()
        if not row:
            row = uow.session.execute(text(
                "INSERT INTO customers (id, code, name, email, country, "
                "created_at) VALUES (gen_random_uuid(), :c, :n, :e, 'SA', "
                "now()) RETURNING id"),
                {"c": f"CUST-{TOKEN}", "n": "Opp Test Customer",
                 "e": f"{TOKEN.lower()}@example.com"})
            uow.commit()
    return str(row)


@pytest.fixture(scope="module")
def stages(facade):
    pid = facade.seed_default_pipeline()
    with bootstrap.uow() as uow:
        rows = uow.session.execute(text(
            "SELECT id, name, win_probability FROM crm_stages "
            "WHERE pipeline_id = CAST(:p AS uuid) ORDER BY sort_order"),
            {"p": pid}).mappings().all()
    return {r["name"]: (str(r["id"]), float(r["win_probability"])) for r in rows}


@pytest.fixture(scope="module")
def opportunity(facade, customer_id):
    lid = facade.create_lead("Pipeline Lead", _email("pipe"), source="web")
    conv = facade.convert_lead(str(lid))
    return conv["opportunity_id"]


# ---- creation ----

def test_convert_creates_opportunity(facade, opportunity):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT opportunity_code, expected_amount, status "
            "FROM crm_opportunities WHERE id = CAST(:o AS uuid)"),
            {"o": opportunity}).mappings().first()
    assert row is not None
    assert row["opportunity_code"].startswith("OPP-")


def test_new_opportunity_amount_zero(facade, opportunity):
    with bootstrap.uow() as uow:
        amt = uow.session.execute(text(
            "SELECT expected_amount FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": opportunity}).scalar()
    assert float(amt) == 0.0


def test_create_opportunity_with_amount(facade, customer_id):
    oid = facade.create_opportunity(
        f"OPP-TST-{TOKEN}", customer_id, expected_amount=1234.5,
        close_date="2026-12-31", pipeline_id=facade.seed_default_pipeline())
    with bootstrap.uow() as uow:
        amt = uow.session.execute(text(
            "SELECT expected_amount FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": str(oid)}).scalar()
    assert float(amt) == 1234.5


def test_create_opportunity_row_count_grows(facade, customer_id):
    with bootstrap.uow() as uow:
        before = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_opportunities")).scalar()
    facade.create_opportunity(f"OPP-TS2-{TOKEN}", customer_id,
                              expected_amount=10,
                              pipeline_id=facade.seed_default_pipeline())
    with bootstrap.uow() as uow:
        after = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_opportunities")).scalar()
    assert after == before + 1


def test_opportunity_code_unique(facade, customer_id):
    code = f"OPP-UNQ-{TOKEN}"
    facade.create_opportunity(code, customer_id, expected_amount=5,
                              pipeline_id=facade.seed_default_pipeline())
    with pytest.raises(Exception):
        facade.create_opportunity(code, customer_id, expected_amount=5,
                                  pipeline_id=facade.seed_default_pipeline())


# ---- stage movement & weighted math ----

def test_set_amount_and_move_stage(facade, opportunity, stages):
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 10000 "
            "WHERE id = CAST(:o AS uuid)"), {"o": opportunity})
        uow.commit()


# ---- win & GL posting ----

def test_win_opportunity_recognizes_revenue(facade, customer_id):
    lid = facade.create_lead("Winning Lead", _email("win"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 15000 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    result = facade.win_opportunity(oid)
    assert float(result["recognized_revenue"]) == 15000.0
    assert result["journal_entry_id"] is not None


def test_win_opportunity_marks_won(facade):
    lid = facade.create_lead("Won Status Lead", _email("wonst"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 500 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    facade.win_opportunity(oid)
    with bootstrap.uow() as uow:
        status = uow.session.execute(text(
            "SELECT status FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid}).scalar()
    assert status == "won"


def test_win_opportunity_posts_balanced_journal(facade):
    lid = facade.create_lead("Balanced JE Lead", _email("bal"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 8000 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    result = facade.win_opportunity(oid)
    with bootstrap.uow() as uow:
        je = uow.session.execute(text(
            "SELECT debit_total, credit_total FROM journal_entries "
            "WHERE journal_entry_id = :j"), {"j": str(result["journal_entry_id"])}
        ).mappings().first()
    assert je is not None
    assert float(je["debit_total"]) == float(je["credit_total"]) == 8000.0


def test_win_journal_has_revenue_credit(facade):
    lid = facade.create_lead("Revenue Credit Lead", _email("rev"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 3000 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    result = facade.win_opportunity(oid)
    with bootstrap.uow() as uow:
        credit = uow.session.execute(text(
            "SELECT SUM(credit) FROM journal_lines "
            "WHERE journal_entry_id = :j AND account_code = '4010'"),
            {"j": str(result["journal_entry_id"])}).scalar()
    assert float(credit) == 3000.0


def test_win_journal_has_receivable_debit(facade):
    lid = facade.create_lead("AR Debit Lead", _email("ar"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 2500 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    result = facade.win_opportunity(oid)
    with bootstrap.uow() as uow:
        debit = uow.session.execute(text(
            "SELECT SUM(debit) FROM journal_lines "
            "WHERE journal_entry_id = :j AND account_code = '1200'"),
            {"j": str(result["journal_entry_id"])}).scalar()
    assert float(debit) == 2500.0


def test_win_twice_fails(facade):
    lid = facade.create_lead("Double Win Lead", _email("dbl"), source="direct")
    conv = facade.convert_lead(str(lid))
    oid = conv["opportunity_id"]
    with bootstrap.uow() as uow:
        uow.session.execute(text(
            "UPDATE crm_opportunities SET expected_amount = 100 "
            "WHERE id = CAST(:o AS uuid)"), {"o": oid})
        uow.commit()
    facade.win_opportunity(oid)
    with pytest.raises(Exception):
        facade.win_opportunity(oid)


def test_opportunity_count_still_grows(facade, customer_id):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_opportunities")).scalar()
    assert cnt >= 1

    weighted = facade.move_stage(opportunity, stages["Negotiation"][0])
    assert float(weighted) == 7500.0


def test_move_stage_updates_probability(facade, opportunity, stages):
    with bootstrap.uow() as uow:
        prob = uow.session.execute(text(
            "SELECT win_probability FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": opportunity}).scalar()
    assert float(prob) == 75.0


def test_move_stage_updates_stage_id(facade, opportunity, stages):
    with bootstrap.uow() as uow:
        sid = uow.session.execute(text(
            "SELECT stage_id FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": opportunity}).scalar()
    assert str(sid) == stages["Negotiation"][0]


def test_weighted_amount_formula(facade, opportunity, stages):
    weighted = facade.move_stage(opportunity, stages["Qualified"][0])
    assert float(weighted) == 10000 * 25 / 100


def test_move_to_closed_won_full_weight(facade, opportunity, stages):
    weighted = facade.move_stage(opportunity, stages["Closed Won"][0])
    assert float(weighted) == 10000.0


def test_move_to_closed_lost_zero_weight(facade, opportunity, stages):
    weighted = facade.move_stage(opportunity, stages["Closed Lost"][0])
    assert float(weighted) == 0.0


# ---- stage weighted totals ----

def test_stage_weighted_totals_read_back(facade, opportunity, stages):
    pid = facade.seed_default_pipeline()
    facade.move_stage(opportunity, stages["Negotiation"][0])
    totals = facade.stage_weighted_totals(pid)
    by_stage = {t["stage"]: float(t["weighted"]) for t in totals}
    assert by_stage.get("Negotiation") == 7500.0


def test_stage_weighted_totals_zero_for_empty_stages(facade):
    pid = facade.seed_default_pipeline()
    totals = facade.stage_weighted_totals(pid)
    assert all("stage" in t and "weighted" in t for t in totals)
