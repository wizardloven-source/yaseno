# core/application/crm/crm_facade.py
"""M3.12 — CRM Facade (الدليل = صفّ في القاعدة)."""
import uuid
from sqlalchemy import text
from api_routers.shared import bootstrap


class CrmFacade:
    # ═══════════════════════════════════════════════════════════
    # Schema
    # ═══════════════════════════════════════════════════════════

    def ensure_schema(self):
        """Create M3.12 CRM tables if they don't exist."""
        from core.infrastructure.db.migrations.m312_crm import ensure_crm_schema
        with bootstrap.uow() as uow:
            ensure_crm_schema(uow.session)
            uow.commit()

    # ═══════════════════════════════════════════════════════════
    # Pipeline Seeding
    # ═══════════════════════════════════════════════════════════

    def seed_default_pipeline(self):
        """Create and return a default opportunity pipeline."""
        with bootstrap.uow() as uow:
            existing = uow.session.execute(
                text("SELECT id FROM crm_pipelines WHERE is_default = true LIMIT 1")
            ).scalar()

            if existing:
                return existing

            pipeline_id = uow.session.execute(
                text("INSERT INTO crm_pipelines (id, name, is_default, company_id, "
                     "created_at, updated_at) VALUES "
                     "(gen_random_uuid(), 'Default Pipeline', true, 'single', now(), now()) "
                     "RETURNING id")
            ).scalar()

            # Note: column is "sort_order" (NOT "display_order")
            stages = [
                ("Lead", 10.0, 1),
                ("Qualified", 25.0, 2),
                ("Proposal", 50.0, 3),
                ("Negotiation", 75.0, 4),
                ("Closed Won", 100.0, 5),
                ("Closed Lost", 0.0, 6),
            ]

            for name, prob, order in stages:
                uow.session.execute(
                    text("INSERT INTO crm_stages (id, pipeline_id, name, "
                         "sort_order, win_probability, created_at, updated_at) "
                         "VALUES (gen_random_uuid(), :p, :n, :o, :prob, now(), now())"),
                    {"p": pipeline_id, "n": name, "o": order, "prob": prob}
                )

            uow.commit()
            return pipeline_id

    # ═══════════════════════════════════════════════════════════
    # Leads
    # ═══════════════════════════════════════════════════════════

    def create_lead(self, contact_name, email, source=None, phone=""):
        """Create a new lead and return the lead ID."""
        with bootstrap.uow() as uow:
            lead_code = f"LEAD-{uuid.uuid4().hex[:8].upper()}"
            lead_id = uow.session.execute(
                text("INSERT INTO crm_leads (id, lead_code, contact_name, email, "
                     "phone, source, status, created_at, updated_at) "
                     "VALUES (gen_random_uuid(), :c, :n, :e, :ph, :s, 'new', "
                     "now(), now()) RETURNING id"),
                {"c": lead_code,
                 "n": contact_name,
                 "e": email,
                 "ph": phone or "",
                 "s": source or "unknown"}
            ).scalar()

            uow.commit()
            return lead_id

    def list_leads(self, status=None):
        """List leads, optionally filtered by status."""
        with bootstrap.uow() as uow:
            if status:
                rows = uow.session.execute(
                    text("SELECT * FROM crm_leads WHERE status = :s "
                         "ORDER BY created_at DESC"),
                    {"s": status}
                ).mappings().all()
            else:
                rows = uow.session.execute(
                    text("SELECT * FROM crm_leads ORDER BY created_at DESC")
                ).mappings().all()

            return [dict(r) for r in rows]

    def convert_lead(self, lead_id):
        """Convert a lead to a customer and opportunity."""
        with bootstrap.uow() as uow:
            lead = uow.session.execute(
                text("SELECT * FROM crm_leads WHERE id = :lid"),
                {"lid": lead_id}
            ).mappings().first()

            if not lead:
                raise ValueError(f"Lead {lead_id} not found")

            if lead.get("status") == "converted":
                raise ValueError(f"Lead {lead_id} already converted")

            # Check if customer exists by email
            existing = uow.session.execute(
                text("SELECT id FROM customers WHERE email = :e"),
                {"e": lead["email"]}
            ).scalar()

            if existing:
                customer_id = str(existing)
            else:
                customer_id = uow.session.execute(
                    text("INSERT INTO customers (id, code, name, email, "
                         "country, credit_limit, currency, status, is_deleted, created_by, updated_at, updated_by, version, is_active, created_at) VALUES "
                         "(gen_random_uuid(), :c, :n, :e, 'SA', 0, 'SAR', 'new', false, 'admin', now(), 'admin', 1, true, now()) "
                         "RETURNING id"),
                    {"c": f"CUST-{uuid.uuid4().hex[:6].upper()}",
                     "n": lead["contact_name"],
                     "e": lead["email"]}
                ).scalar()
                customer_id = str(customer_id)

            # Ensure pipeline + get first stage
            pipeline_id = uow.session.execute(
                text("SELECT id FROM crm_pipelines WHERE is_default = true LIMIT 1")
            ).scalar()

            if not pipeline_id:
                uow.commit()
                pipeline_id = self.seed_default_pipeline()
                with bootstrap.uow() as uow2:
                    return self._convert_lead_finish(
                        uow2, lead, customer_id, pipeline_id
                    )

            return self._convert_lead_finish(uow, lead, customer_id, pipeline_id)

    def _convert_lead_finish(self, uow, lead, customer_id, pipeline_id):
        """Helper: create opportunity + mark lead converted."""
        stage_row = uow.session.execute(
            text("SELECT id, win_probability FROM crm_stages WHERE pipeline_id = :p "
                 "AND name = 'Negotiation' ORDER BY sort_order LIMIT 1"),
            {"p": pipeline_id}
        ).mappings().first()
        stage_id = str(stage_row["id"])
        stage_prob = float(stage_row["win_probability"])

        opportunity_id = uow.session.execute(
            text("INSERT INTO crm_opportunities "
                 "(id, opportunity_code, company_id, customer_id, lead_id, "
                 "stage_id, expected_amount, win_probability, weighted_amount, "
                 "status, created_at, updated_at) VALUES "
                 "(gen_random_uuid(), :code, 'single', :c, :l, :s, 10000, :p, 0, "
                 "'open', now(), now()) RETURNING id"),
            {"code": f"OPP-{uuid.uuid4().hex[:6].upper()}",
             "c": customer_id,
             "l": lead["id"],
             "s": stage_id,
             "p": stage_prob}
        ).scalar()

        uow.session.execute(
            text("UPDATE crm_leads SET status = 'converted', "
                 "updated_at = now() WHERE id = :lid"),
            {"lid": lead["id"]}
        )

        uow.commit()
        return {"opportunity_id": opportunity_id, "customer_id": customer_id}

    # ═══════════════════════════════════════════════════════════
    # Opportunities
    # ═══════════════════════════════════════════════════════════

    def create_opportunity(self, opportunity_code, customer_id,
                           expected_amount=0, close_date=None,
                           pipeline_id=None, stage_id=None):
        """Create a new opportunity."""
        with bootstrap.uow() as uow:
            if not stage_id:
                if not pipeline_id:
                    pipeline_id = uow.session.execute(
                        text("SELECT id FROM crm_pipelines WHERE is_default = true LIMIT 1")
                    ).scalar()

                if not pipeline_id:
                    uow.commit()
                    pipeline_id = self.seed_default_pipeline()
                    with bootstrap.uow() as uow2:
                        stage_id = uow2.session.execute(
                            text("SELECT id FROM crm_stages WHERE pipeline_id = :p "
                                 "ORDER BY sort_order LIMIT 1"),
                            {"p": pipeline_id}
                        ).scalar()
                        return self._create_opportunity_finish(
                            uow2, opportunity_code, customer_id,
                            expected_amount, close_date, stage_id
                        )
                else:
                    stage_id = uow.session.execute(
                        text("SELECT id FROM crm_stages WHERE pipeline_id = :p "
                             "ORDER BY sort_order LIMIT 1"),
                        {"p": pipeline_id}
                    ).scalar()

            return self._create_opportunity_finish(
                uow, opportunity_code, customer_id,
                expected_amount, close_date, stage_id
            )

    def _create_opportunity_finish(self, uow, opportunity_code, customer_id,
                                   expected_amount, close_date, stage_id):
        """Helper: insert opportunity row."""
        weighted = float(expected_amount or 0) * 10.0 / 100.0

        opportunity_id = uow.session.execute(
            text("INSERT INTO crm_opportunities "
                 "(id, opportunity_code, company_id, customer_id, stage_id, "
                 "expected_amount, expected_close_date, win_probability, "
                 "weighted_amount, status, created_at, updated_at) VALUES "
                 "(gen_random_uuid(), :code, 'single', :c, :s, :a, :d, 10, :w, "
                 "'open', now(), now()) RETURNING id"),
            {"code": opportunity_code,
             "c": str(customer_id),
             "s": stage_id,
             "a": expected_amount or 0,
             "d": close_date,
             "w": weighted}
        ).scalar()

        uow.commit()
        return opportunity_id

    def move_stage(self, opportunity_id, stage_id):
        """Move opportunity to a new stage."""
        with bootstrap.uow() as uow:
            stage = uow.session.execute(
                text("SELECT id, win_probability FROM crm_stages WHERE id = :s"),
                {"s": stage_id}
            ).mappings().first()

            if not stage:
                raise ValueError(f"Stage {stage_id} not found")

            expected = uow.session.execute(
                text("SELECT expected_amount FROM crm_opportunities WHERE id = :o"),
                {"o": opportunity_id}
            ).scalar()

            weighted = float(expected or 0) * float(stage["win_probability"]) / 100.0

            uow.session.execute(
                text("UPDATE crm_opportunities SET stage_id = :s, "
                     "win_probability = :p, weighted_amount = :w, "
                     "updated_at = now() WHERE id = :o"),
                {"s": stage_id,
                 "p": stage["win_probability"],
                 "w": weighted,
                 "o": opportunity_id}
            )
            uow.commit()
            return weighted

    def stage_weighted_totals(self, pipeline_id):
        """Calculate weighted totals for each stage in a pipeline."""
        with bootstrap.uow() as uow:
            rows = uow.session.execute(
                text("SELECT s.name AS stage, "
                     "COALESCE(SUM(o.weighted_amount), 0) AS weighted "
                     "FROM crm_stages s "
                     "LEFT JOIN crm_opportunities o ON o.stage_id = s.id "
                     "WHERE s.pipeline_id = :p "
                     "GROUP BY s.id, s.name, s.sort_order "
                     "ORDER BY s.sort_order"),
                {"p": pipeline_id}
            ).mappings().all()

            return [dict(r) for r in rows]



    def win_opportunity(self, opportunity_id):
        """Mark opportunity as won and create balanced GL entries."""
        with bootstrap.uow() as uow:
            opp = uow.session.execute(
                text("SELECT * FROM crm_opportunities WHERE id = :o"),
                {"o": opportunity_id}
            ).mappings().first()

            if not opp:
                raise ValueError(f"Opportunity {opportunity_id} not found")

            if opp.get("status") == "won":
                raise ValueError(f"Opportunity {opportunity_id} already won")

            uow.session.execute(
                text("UPDATE crm_opportunities SET status = 'won', "
                     "updated_at = now() WHERE id = :o"),
                {"o": opportunity_id}
            )

            amount = float(opp.get("expected_amount", 0) or 0)
            je_id = None
            if amount > 0:
                ar_id = uow.session.execute(
                    text("SELECT id FROM accounts WHERE code = '1200'")
                ).scalar()
                gl_id = uow.session.execute(
                    text("SELECT id FROM accounts WHERE code = '4010'")
                ).scalar()
                je_id = uow.session.execute(
                    text("INSERT INTO journal_entries (id, entry_date, description, "
                         "reference, is_posted, posted_at, created_by, version, created_at) VALUES "
                         "(gen_random_uuid(), now(), :d, :r, true, now(), 'admin', 1, now()) "
                         "RETURNING id"),
                    {"d": f"CRM Opportunity Won: {opp['opportunity_code']}",
                     "r": opp["opportunity_code"]}
                ).scalar()

                uow.session.execute(
                    text("INSERT INTO journal_lines (id, journal_entry_id, account_id, line_order, "
                         "debit_amount, credit_amount) VALUES "
                         "(gen_random_uuid(), :e, :ar, 1, :a, 0), "
                         "(gen_random_uuid(), :e, :gl, 2, 0, :a)"),
                    {"e": je_id, "ar": ar_id, "gl": gl_id, "a": amount}
                )

            uow.commit()
            return {"status": "won", "amount": amount, "recognized_revenue": amount, "journal_entry_id": str(je_id)}