# core/tests/integration/test_lead_conversion.py
"""M3.12 — Lead Conversion integration tests (الدليل = صفّ في القاعدة).

Covers: schema, pipeline seed, lead create/list, and lead → customer+opportunity
conversion.  Idempotent via per-run TOKEN; safe against the live database.
"""
import uuid

import pytest
from sqlalchemy import text

from api_routers.shared import bootstrap
from core.application.crm.crm_facade import CrmFacade

TOKEN = uuid.uuid4().hex[:6].upper()


def _email(label):
    return f"{TOKEN.lower()}-{label}@example.com"


@pytest.fixture(scope="module")
def facade():
    f = CrmFacade()
    f.ensure_schema()
    f.seed_default_pipeline()
    return f


@pytest.fixture(scope="module")
def lead(facade):
    lid = facade.create_lead("Lead Conversion Test", _email("main"),
                             phone="0555000111", source="web", score=55)
    return str(lid)


@pytest.fixture(scope="module")
def converted(facade, lead):
    return facade.convert_lead(lead)


# ---- schema & pipeline ----

def test_schema_crm_leads_exists(facade):
    with bootstrap.uow() as uow:
        exists = uow.session.execute(text(
            "SELECT to_regclass('crm_leads')")).scalar()
    assert exists is not None


def test_schema_crm_opportunities_exists(facade):
    with bootstrap.uow() as uow:
        exists = uow.session.execute(text(
            "SELECT to_regclass('crm_opportunities')")).scalar()
    assert exists is not None


def test_pipeline_seeded(facade):
    pid = facade.seed_default_pipeline()
    assert pid is not None


def test_pipeline_has_six_stages(facade):
    pid = facade.seed_default_pipeline()
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_stages "
            "WHERE pipeline_id = CAST(:p AS uuid)"), {"p": pid}).scalar()
    assert cnt == 6


def test_stage_probabilities_cover_full_range(facade):
    pid = facade.seed_default_pipeline()
    with bootstrap.uow() as uow:
        probs = uow.session.execute(text(
            "SELECT win_probability FROM crm_stages "
            "WHERE pipeline_id = CAST(:p AS uuid) ORDER BY sort_order"),
            {"p": pid}).scalars().all()
    assert sorted(float(p) for p in probs) == [0.0, 10.0, 25.0, 50.0, 75.0, 100.0]


# ---- lead creation ----

def test_lead_row_written(lead):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT lead_code, contact_name, email, source, score, status "
            "FROM crm_leads WHERE id = CAST(:i AS uuid)"), {"i": lead}
        ).mappings().first()
    assert row is not None
    assert row["contact_name"] == "Lead Conversion Test"
    assert row["email"] == _email("main")


def test_lead_code_prefix(lead):
    with bootstrap.uow() as uow:
        code = uow.session.execute(text(
            "SELECT lead_code FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert code.startswith("LEAD-")


def test_lead_default_status_new(lead):
    with bootstrap.uow() as uow:
        status = uow.session.execute(text(
            "SELECT status FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert status == "new"


# ---- conversion ----

def test_convert_returns_codes(converted):
    assert converted["lead_code"].startswith("LEAD-")
    assert converted["opportunity_code"].startswith("OPP-")


def test_convert_marks_lead_converted(lead):
    with bootstrap.uow() as uow:
        status = uow.session.execute(text(
            "SELECT status FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert status == "converted"


def test_convert_creates_customer(converted):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT id, name, email FROM customers "
            "WHERE id = CAST(:c AS uuid)"), {"c": converted["customer_id"]}
        ).mappings().first()
    assert row is not None
    assert row["email"] == _email("main")


def test_convert_customer_name_matches_lead(converted):
    with bootstrap.uow() as uow:
        name = uow.session.execute(text(
            "SELECT name FROM customers WHERE id = CAST(:c AS uuid)"),
            {"c": converted["customer_id"]}).scalar()
    assert name == "Lead Conversion Test"


def test_convert_creates_opportunity_row(converted):
    with bootstrap.uow() as uow:
        row = uow.session.execute(text(
            "SELECT opportunity_code, status, lead_id, customer_id "
            "FROM crm_opportunities WHERE id = CAST(:o AS uuid)"
        ), {"o": converted["opportunity_id"]}).mappings().first()
    assert row is not None
    assert row["opportunity_code"].startswith("OPP-")


def test_opportunity_links_lead(converted, lead):
    with bootstrap.uow() as uow:
        lid = uow.session.execute(text(
            "SELECT lead_id FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": converted["opportunity_id"]}
        ).scalar()
    assert str(lid) == lead


def test_opportunity_status_open(converted):
    with bootstrap.uow() as uow:
        status = uow.session.execute(text(
            "SELECT status FROM crm_opportunities "
            "WHERE id = CAST(:o AS uuid)"), {"o": converted["opportunity_id"]}
        ).scalar()
    assert status == "open"


def test_opportunity_default_stage_is_lead(facade, converted):
    with bootstrap.uow() as uow:
        stage = uow.session.execute(text(
            "SELECT s.name FROM crm_opportunities o "
            "JOIN crm_stages s ON s.id = o.stage_id "
            "WHERE o.id = CAST(:o AS uuid)"), {"o": converted["opportunity_id"]}
        ).scalar()
    assert stage == "Lead"


def test_opportunities_table_has_at_least_one_row(converted):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_opportunities")).scalar()
    assert cnt >= 1


def test_second_lead_second_opportunity(facade):
    lid2 = facade.create_lead("Second Conversion", _email("second"), source="web")
    conv2 = facade.convert_lead(str(lid2))
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text(
            "SELECT COUNT(*) FROM crm_opportunities")).scalar()
    assert cnt >= 2
    assert conv2["opportunity_code"].startswith("OPP-")


def test_convert_twice_fails(facade, lead):
    with pytest.raises(Exception):
        facade.convert_lead(lead)


def test_lead_score_recorded(lead):
    with bootstrap.uow() as uow:
        score = uow.session.execute(text(
            "SELECT score FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert int(score) == 55


def test_lead_phone_recorded(lead):
    with bootstrap.uow() as uow:
        phone = uow.session.execute(text(
            "SELECT phone FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert phone == "0555000111"


def test_lead_source_recorded(lead):
    with bootstrap.uow() as uow:
        source = uow.session.execute(text(
            "SELECT source FROM crm_leads WHERE id = CAST(:i AS uuid)"),
            {"i": lead}).scalar()
    assert source == "web"


def test_list_leads_contains_created(facade, lead):
    listed = facade.list_leads()
    assert any(l["id"] == lead for l in listed)


def test_list_leads_status_filter(facade):
    listed = facade.list_leads(status="new")
    assert all(l["status"] == "new" for l in listed)


def test_leads_table_has_at_least_one_row(facade):
    with bootstrap.uow() as uow:
        cnt = uow.session.execute(text("SELECT COUNT(*) FROM crm_leads")).scalar()
    assert cnt >= 1