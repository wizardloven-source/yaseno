# tests/test_database_url_validation.py
"""
عقود التحقق من DATABASE_URL — تحرس عطل إقلاع حقيقي.

ما وقع فعلاً: المثبّت كتب في .env النائب ``DATABASE_URL=__DATABASE_URL__``
لأن كلمة مرور PostgreSQL لم تكن متاحة وقت التثبيت، ثم لم يُستبدل أبداً على
جهاز كان فيه PostgreSQL مثبَّتاً سابقاً. المشغّل رأى «قيمة غير فارغة»
فاعتبرها إعداداً مكتملاً، والخادم مرّر النائب إلى SQLAlchemy فانفجر بـ
``ArgumentError: Could not parse SQLAlchemy URL from given URL string`` —
رسالة لا تذكر .env ولا الحقل التالف.

العقود المغطاة:
  (أ) الفراغ والنائب والتالف تُرفض برسالة عربية تسمّي .env
  (ب) كلمة مرور فيها @ # / : % تُرمَّز فلا تُفسد بنية الرابط
  (ج) الرابط الصحيح يمرّ، و create_engine يقبله فعلاً
  (د) mask_url لا تُظهر كلمة المرور أبداً
"""
from __future__ import annotations

import sys
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from core.bootstrap.db_url import (  # noqa: E402
    PLACEHOLDER,
    DatabaseUrlError,
    build_database_url,
    mask_url,
    validate_database_url,
)

GOOD_URL = "postgresql://postgres:s3cret@localhost:5432/erpya"


class PlaceholderRejectionContract(unittest.TestCase):
    """النائب والفارغ لا يجوز أن يمرّا إلى SQLAlchemy أبداً."""

    def test_empty_url_is_rejected_with_arabic_message(self):
        for value in ("", "   ", "\t\n"):
            with self.assertRaises(DatabaseUrlError) as ctx:
                validate_database_url(value)
            message = str(ctx.exception)
            self.assertIn("DATABASE_URL", message)
            self.assertIn(".env", message)

    def test_installer_placeholder_is_rejected(self):
        with self.assertRaises(DatabaseUrlError) as ctx:
            validate_database_url(PLACEHOLDER)
        message = str(ctx.exception)
        self.assertIn("__DATABASE_URL__", message)
        self.assertIn(".env", message)
        # لا أثر لخطأ SQLAlchemy الخام في رسالتنا.
        self.assertNotIn("Could not parse SQLAlchemy URL", message)

    def test_quoted_placeholder_is_rejected(self):
        with self.assertRaises(DatabaseUrlError):
            validate_database_url('"__DATABASE_URL__"')

    def test_schemeless_text_is_rejected(self):
        """نصّ بلا مخطّط = ما يجعله urlsplit يعيد scheme فارغاً."""
        with self.assertRaises(DatabaseUrlError) as ctx:
            validate_database_url("not-a-url-at-all")
        self.assertIn("مخطّط", str(ctx.exception))

    def test_url_missing_host_is_rejected(self):
        """رابط بلا مضيف يُفكَّك بمخطّط صحيح لكن لا خادم فيه."""
        with self.assertRaises(DatabaseUrlError) as ctx:
            validate_database_url("postgres:postgres@localhost:5432/erpya")
        self.assertIn("مضيف", str(ctx.exception))

    def test_wrong_scheme_is_rejected(self):
        with self.assertRaises(DatabaseUrlError):
            validate_database_url("mysql://user:pw@localhost:3306/erpya")

    def test_missing_database_name_is_rejected(self):
        with self.assertRaises(DatabaseUrlError):
            validate_database_url("postgresql://postgres:s3cret@localhost:5432/")

    def test_invalid_port_is_rejected(self):
        with self.assertRaises(DatabaseUrlError):
            validate_database_url("postgresql://postgres:s3cret@localhost:abc/erpya")


class ValidUrlContract(unittest.TestCase):
    """الرابط الصحيح يمرّ سالماً — لا نُفشل إقلاعاً سليماً."""

    def test_good_url_passes_and_is_returned_stripped(self):
        self.assertEqual(
            validate_database_url("  %s  " % GOOD_URL),
            GOOD_URL,
        )

    def test_psycopg_driver_scheme_is_accepted(self):
        url = "postgresql+psycopg://postgres:s3cret@localhost:5432/erpya"
        self.assertEqual(validate_database_url(url), url)

    def test_validate_does_not_connect(self):
        """الصلاحية صيغة فقط: خادم غير موجود لا يُفشل التحقق."""
        url = "postgresql://postgres:pw@203.0.113.9:5432/erpya"
        self.assertEqual(validate_database_url(url), url)


class PercentEncodingContract(unittest.TestCase):
    """كلمة مرور فيها محارف بنيوية تُرمَّز فتبقى بنية الرابط صحيحة."""

    TRICKY_PASSWORDS = (
        "p@ssword",
        "pa:ss",
        "p/ssword",
        "p#ssword",
        "p?ssword",
        "p%ssword",
        "a@b:c/d#e?f%g",
    )

    def test_tricky_passwords_survive_round_trip(self):
        from urllib.parse import unquote, urlsplit

        for password in self.TRICKY_PASSWORDS:
            url = build_database_url("postgres", password, "localhost", 5432, "erpya")
            parts = urlsplit(url)
            self.assertEqual(parts.hostname, "localhost", password)
            self.assertEqual(parts.username, "postgres", password)
            self.assertEqual(unquote(parts.password or ""), password, password)
            self.assertEqual(parts.path, "/erpya", password)
            self.assertEqual(parts.port, 5432, password)

    def test_tricky_password_url_still_validates(self):
        for password in self.TRICKY_PASSWORDS:
            url = build_database_url("postgres", password, "localhost", 5432, "erpya")
            self.assertEqual(validate_database_url(url), url)

    def test_engine_accepts_built_url_without_connecting(self):
        """SQLAlchemy نفسه يجب أن يقبل الرابط — التحقق ليس تجميلاً."""
        from sqlalchemy import create_engine

        for password in self.TRICKY_PASSWORDS:
            url = build_database_url("postgres", password, "localhost", 5432, "erpya")
            engine = create_engine(url)
            try:
                self.assertEqual(unquote_password(engine.url.password), password)
            finally:
                engine.dispose()


def unquote_password(value: str | None) -> str:
    from urllib.parse import unquote
    return unquote(value or "")


class MaskContract(unittest.TestCase):
    """كلمة المرور لا تظهر في أي سجل أو رسالة إقلاع."""

    def test_mask_hides_password_keeps_structure(self):
        masked = mask_url("postgresql://postgres:s3cret@localhost:5432/erpya")
        self.assertNotIn("s3cret", masked)
        self.assertIn("postgresql://postgres:***@localhost:5432/erpya", masked)

    def test_mask_handles_empty_and_garbage(self):
        self.assertEqual(mask_url(""), "(فارغ)")
        self.assertEqual(mask_url("   "), "(فارغ)")
        self.assertNotIn("s3cret", mask_url("s3cret"))
        self.assertNotIn("s3cret", mask_url("__DATABASE_URL__s3cret"))

    def test_mask_without_password_stays_readable(self):
        masked = mask_url("postgresql://postgres@localhost:5432/erpya")
        self.assertIn("localhost:5432/erpya", masked)


class LauncherContract(unittest.TestCase):
    """المشغّل (stdlib فقط) يحمل الفحص نفسه فلا يمرّر نائباً للخادم."""

    @classmethod
    def setUpClass(cls):
        cls.src = (ROOT / "launcher.py").read_text(encoding="utf-8")

    def test_launcher_has_url_usability_gate(self):
        self.assertIn("def database_url_usable(", self.src)
        self.assertIn("def repair_database_url(", self.src)
        self.assertIn("PG_URL_PLACEHOLDERS", self.src)

    def test_launcher_quotes_password_when_building_url(self):
        """الرابط في _persist_fresh_credentials كان يُبنى بلا ترقيم."""
        body = self.src.split("def _persist_fresh_credentials")[1].split(
            "\ndef "
        )[0]
        self.assertIn('quote(user, safe="")', body)
        self.assertIn('quote(password, safe="")', body)

    def test_repair_runs_before_server_start(self):
        main_body = self.src.split("def main()")[1]
        self.assertLess(
            main_body.index("repair_database_url()"),
            main_body.index("server = start_server("),
        )

    def test_resident_placeholder_is_documented(self):
        """لا يُكتب رابط نائب آخر بلا فحص: النائب مذكور صراحةً في القائمة."""
        self.assertIn('"__DATABASE_URL__"', self.src)


if __name__ == "__main__":
    unittest.main(verbosity=2)
