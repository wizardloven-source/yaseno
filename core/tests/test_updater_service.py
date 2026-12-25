"""
اختبارات محرّك التحديث الآمن — YAseen ERP
==========================================

الغرض
-----
إثبات العقد الأمني لمحرّك التحديث دون المساس بقاعدة البيانات الحقيقية:

1. **عزل البيانات**: مسارات ``data/`` / ``backups/`` / ``attachments/`` خارج
   ملفات التطبيق، و``is_protected_path`` يحميها.
2. **النسخة الاحتياطية الإلزامية**: تُنشأ **قبل** استبدال أي ملف، وباسم
   ``pre_update_<version>_<timestamp>.db``، وإذا فشلت يُلغى التحديث كاملاً.
3. **تطبيق حزمة محلية**: استبدال ملفات التطبيق فقط، وعدم لمس البيانات
   أو النسخ الاحتياطية أو الإعدادات المحلية.
4. **التحقّق من الحزمة**: رفض المسارات الخبيثة (``..``)، وملفات قاعدة
   البيانات، وبصمة SHA256 غير المطابقة.
5. **قبول/رفض الإصدارات**: ``_compare``/``is_newer``.

يُشغَّل معزولاً:
    python -m pytest core/tests/test_updater_service.py -q
"""

from __future__ import annotations

import sys
import zipfile
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from core import paths as rt  # noqa: E402
from core.services import updater_service as uu  # noqa: E402


# =============================================================================
# حاضنة اختبار: جذر تطبيق مؤقت + منطقة بيانات مؤقتة
# =============================================================================


@pytest.fixture()
def sandbox(tmp_path, monkeypatch):
    """جذر تطبيق معزول تماماً داخل tmp_path — لا يمسّ مشروع المستخدم."""
    app_root = tmp_path / "app"
    app_root.mkdir()
    data_dir = app_root / "data"

    monkeypatch.setenv("YASEEN_APP_ROOT", str(app_root))
    monkeypatch.setenv("YASEEN_DATA_DIR", str(data_dir))
    monkeypatch.setattr(rt, "APP_ROOT", app_root, raising=False)
    monkeypatch.setattr(rt, "DATA_DIR", data_dir, raising=False)
    monkeypatch.setattr(rt, "BACKUPS_DIR", data_dir / "backups", raising=False)
    monkeypatch.setattr(rt, "ATTACHMENTS_DIR", data_dir / "attachments", raising=False)
    monkeypatch.setattr(rt, "LOGS_DIR", data_dir / "logs", raising=False)
    monkeypatch.setattr(rt, "UPDATES_DIR", data_dir / "updates", raising=False)
    monkeypatch.setattr(rt, "STAGING_DIR", data_dir / "updates" / "staging", raising=False)
    monkeypatch.setattr(rt, "ROLLBACK_DIR", data_dir / "updates" / "rollback", raising=False)
    monkeypatch.setattr(rt, "INSTALLED_VERSION_FILE", data_dir / "installed_version.json", raising=False)
    monkeypatch.setattr(rt, "LOCAL_SETTINGS_FILE", data_dir / "local_settings.json", raising=False)
    monkeypatch.setattr(rt, "PENDING_RESTART_FILE", data_dir / "updates" / "pending_restart.json", raising=False)
    monkeypatch.setattr(rt, "UPDATE_HISTORY_FILE", data_dir / "updates" / "history.json", raising=False)
    # app_root()/data_root() تقرأ متغيرات البيئة، فالمُصحِّح أعلاه يغطيها
    rt.ensure_runtime_dirs()

    return {"app_root": app_root, "data_dir": data_dir}


@pytest.fixture()
def fake_backup(monkeypatch):
    """استبدال ``pg_dump`` بنسخة وهمية لتجنّب قاعدة البيانات الحقيقية."""
    calls: list = []

    def _fake_create(target_version: str = "", **_kwargs):
        folder = rt.BACKUPS_DIR
        folder.mkdir(parents=True, exist_ok=True)
        name = uu._backup_filename(target_version or "test")
        path = folder / name
        path.write_bytes(b"PGDMP-FAKE-BACKUP")
        calls.append({"filename": name, "path": str(path)})
        return {
            "filename": name,
            "path": str(path),
            "size_bytes": path.stat().st_size,
            "size_mb": 0.0,
            "duration_seconds": 0.01,
            "created_at": "2026-12-02T00:00:00",
            "verified": True,
            "database": "erpya",
        }

    monkeypatch.setattr(uu, "create_pre_update_backup", _fake_create)
    return calls


def _make_package(path: Path, files: dict, root_prefix: str = "") -> Path:
    """بناء حزمة ZIP اختبارية."""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, content in files.items():
            archive.writestr(f"{root_prefix}{name}", content)
    return path


# =============================================================================
# 1) عزل البيانات
# =============================================================================


def test_runtime_dirs_are_created_outside_app_files(sandbox):
    for folder in ("backups", "attachments", "logs", "updates"):
        assert (sandbox["data_dir"] / folder).is_dir(), f"مجلد {folder} لم يُنشأ"
    assert rt.data_root() == sandbox["data_dir"]
    assert not str(rt.data_root()).endswith("api_routers")


def test_protected_paths_block_data_and_secrets(sandbox):
    data = sandbox["data_dir"]
    assert rt.is_protected_path(data / "backups" / "x.db") is True
    assert rt.is_protected_path(data / "attachments" / "a.pdf") is True
    assert rt.is_protected_path(data / "local_settings.json") is True
    assert rt.is_protected_path(sandbox["app_root"] / ".env") is True
    assert rt.is_protected_path(sandbox["app_root"] / ".jwt_secret") is True
    assert rt.is_protected_path(sandbox["app_root"] / "core" / "reporting.db") is True
    # ملفات التطبيق العادية قابلة للتحديث
    assert rt.is_protected_path(sandbox["app_root"] / "api.py") is False
    assert rt.is_protected_path(sandbox["app_root"] / "core" / "paths.py") is False


# =============================================================================
# 2) مقارنة الإصدارات
# =============================================================================


@pytest.mark.parametrize(
    "candidate,base,expected",
    [
        ("1.2.0", "1.1.0", True),
        ("1.1.0", "1.1.0", False),
        ("1.0.9", "1.1.0", False),
        ("v2.0", "1.9.9", True),
        ("1.10.0", "1.9.0", True),
    ],
)
def test_version_comparison(candidate, base, expected):
    assert uu.is_newer(candidate, base) is expected


def test_current_version_reads_installed_record(sandbox):
    rt.write_json(rt.INSTALLED_VERSION_FILE, {"version": "9.9.9"})
    assert uu.current_version() == "9.9.9"
    info = uu.version_info()
    assert info["app_version"] == "9.9.9"
    assert info["app_root"] == str(sandbox["app_root"])
    assert info["data_dir"] == str(sandbox["data_dir"])


# =============================================================================
# 3) التحقّق من الحزمة
# =============================================================================


def test_verify_package_blocks_path_traversal(sandbox):
    pkg = _make_package(
        sandbox["app_root"] / "evil.zip",
        {
            "core/paths.py": "print('ok')",
            "../outside.py": "print('bad')",
            "data/backups/steal.db": "bad",
            ".env": "SECRET=1",
        },
    )
    verified = uu.verify_package(pkg)
    assert "core/paths.py" in verified["entries"]
    assert "../outside.py" not in verified["entries"]
    assert "data/backups/steal.db" not in verified["entries"]
    assert ".env" not in verified["entries"]
    assert verified["blocked_entries"], "يجب تسجيل الملفات المرفوضة"


def test_verify_package_checksum_mismatch_is_rejected(sandbox):
    pkg = _make_package(sandbox["app_root"] / "u.zip", {"a.py": "x"})
    with pytest.raises(uu.UpdateError) as err:
        uu.verify_package(pkg, expected_sha256="0" * 64)
    assert err.value.code == "checksum_mismatch"

    good = uu.sha256_of(pkg)
    assert uu.verify_package(pkg, expected_sha256=good)["checksum_verified"] is True


def test_verify_package_rejects_non_zip(sandbox):
    bogus = sandbox["app_root"] / "u.zip"
    bogus.write_text("not a zip", encoding="utf-8")
    with pytest.raises(uu.UpdateError) as err:
        uu.verify_package(bogus)
    assert err.value.code == "package_corrupt"


# =============================================================================
# 4) التطبيق الآمن — قلب العقد
# =============================================================================


def test_apply_package_backs_up_first_and_never_touches_data(sandbox, fake_backup):
    app_root = sandbox["app_root"]
    data = sandbox["data_dir"]

    # ملفات التطبيق القديمة
    (app_root / "core").mkdir(exist_ok=True)
    (app_root / "core" / "paths.py").write_text("OLD=1", encoding="utf-8")
    (app_root / "api.py").write_text("OLD_ENTRY=1", encoding="utf-8")
    # بيانات العميل — يجب أن تبقى كما هي حرفياً
    rt.write_json(data / "local_settings.json", {"theme": "dark", "keep": True})
    db_marker = data / "backups" / "customer_db.db"
    db_marker.write_bytes(b"CUSTOMER-DATA-DO-NOT-TOUCH")
    (data / "attachments" / "invoice.pdf").write_bytes(b"PDF")
    env_file = app_root / ".env"
    env_file.write_text("DATABASE_URL=secret", encoding="utf-8")

    pkg = _make_package(
        app_root / "update.zip",
        {
            "version.json": '{"version": "2.0.0"}',
            "core/paths.py": "NEW=2",
            "api.py": "NEW_ENTRY=2",
            "data/local_settings.json": "{\"hacked\": true}",
            "data/backups/customer_db.db": "OVERWRITTEN",
            ".env": "DATABASE_URL=hacked",
        },
    )

    result = uu.apply_package(pkg, source="local", target_version="2.0.0")

    # (أ) النسخة الاحتياطية أُخذت مرة واحدة وبنفس الاسم المطلوب
    assert len(fake_backup) == 1
    assert fake_backup[0]["filename"].startswith("pre_update_2.0.0_")
    assert fake_backup[0]["filename"].endswith(".db")
    assert result["backup"]["filename"] == fake_backup[0]["filename"]

    # (ب) ملفات التطبيق استُبدلت (version.json + core/paths.py + api.py)
    assert (app_root / "core" / "paths.py").read_text(encoding="utf-8") == "NEW=2"
    assert (app_root / "api.py").read_text(encoding="utf-8") == "NEW_ENTRY=2"
    assert result["files_replaced"] == 3
    assert result["package"]["entries_count"] == 3

    # (ج) بيانات العميل لم تُلمس إطلاقاً
    assert db_marker.read_bytes() == b"CUSTOMER-DATA-DO-NOT-TOUCH"
    assert (data / "attachments" / "invoice.pdf").read_bytes() == b"PDF"
    assert rt.read_json(data / "local_settings.json") == {"theme": "dark", "keep": True}
    assert env_file.read_text(encoding="utf-8") == "DATABASE_URL=secret"

    # (د) الإصدار سُجّل + إعادة التشغيل مطلوبة
    assert result["to_version"] == "2.0.0"
    assert result["restart_required"] is True
    assert uu.current_version() == "2.0.0"
    assert uu._pending_restart().get("restart_required") is True

    # (هـ) لقطة الرجوع تحتوي النسخة القديمة
    rollback = Path(result["rollback_dir"]) / "core" / "paths.py"
    assert rollback.read_text(encoding="utf-8") == "OLD=1"

    # (و) منطقة الفك المؤقتة نُظّفت
    assert not any(rt.STAGING_DIR.glob("stage_*"))


def test_apply_package_aborts_when_backup_fails(sandbox, monkeypatch):
    """فشل النسخة الاحتياطية ⇒ لا يُستبدل ملف واحد (حماية 100%)."""
    app_root = sandbox["app_root"]
    (app_root / "core").mkdir(exist_ok=True)
    (app_root / "core" / "paths.py").write_text("OLD=1", encoding="utf-8")

    def _boom(*_args, **_kwargs):
        raise uu.UpdateError("فشل النسخ", code="backup_failed")

    monkeypatch.setattr(uu, "create_pre_update_backup", _boom)
    pkg = _make_package(app_root / "u.zip", {"core/paths.py": "NEW=2"})

    with pytest.raises(uu.UpdateError) as err:
        uu.apply_package(pkg, target_version="2.0.0")
    assert err.value.code == "backup_failed"
    assert (app_root / "core" / "paths.py").read_text(encoding="utf-8") == "OLD=1"
    assert uu.current_version() == uu.APP_VERSION


def test_apply_package_handles_wrapped_root_folder(sandbox, fake_backup):
    """الحزم المضغوطة داخل مجلد واحد (yaseen-erp/) تُجرَّد بشكل صحيح."""
    app_root = sandbox["app_root"]
    pkg = _make_package(
        app_root / "wrapped.zip",
        {"core/new_module.py": "MODULE=1", "version.json": '{"version": "3.1.0"}'},
        root_prefix="yaseen-erp/",
    )
    result = uu.apply_package(pkg, target_version="3.1.0")
    assert result["stripped_root"] == "yaseen-erp"
    assert (app_root / "core" / "new_module.py").read_text(encoding="utf-8") == "MODULE=1"


def test_apply_package_rejects_checksum_before_any_write(sandbox, fake_backup):
    app_root = sandbox["app_root"]
    (app_root / "core").mkdir(exist_ok=True)
    (app_root / "core" / "paths.py").write_text("OLD=1", encoding="utf-8")
    pkg = _make_package(app_root / "u.zip", {"core/paths.py": "NEW=2"})

    with pytest.raises(uu.UpdateError) as err:
        uu.apply_package(pkg, expected_sha256="f" * 64, target_version="2.0.0")
    assert err.value.code == "checksum_mismatch"
    assert (app_root / "core" / "paths.py").read_text(encoding="utf-8") == "OLD=1"
    assert fake_backup == [], "لا نسخة احتياطية عند رفض الحزمة (لم نلمس شيئاً)"


# =============================================================================
# 5) فحص التحديث عبر الإنترنت — لا انفجار عند غياب الشبكة
# =============================================================================


def test_check_for_update_without_url_is_quiet(sandbox):
    result = uu.check_for_update("")
    assert result["configured"] is False
    assert result["online"] is False
    assert result["update_available"] is False
    assert "ملف التحديثات" in result["message"]


def test_check_for_update_offline_is_quiet(sandbox, monkeypatch):
    def _offline(_url):
        raise uu.UpdateError("لا يوجد اتصال", code="offline")

    monkeypatch.setattr(uu, "_fetch_manifest", _offline)
    result = uu.check_for_update("https://updates.example.com/version.json")
    assert result["online"] is False
    assert result["update_available"] is False
    assert "اتصال" in result["message"] or "محلي" in result["message"]


def test_check_for_update_detects_newer_version(sandbox, monkeypatch):
    monkeypatch.setattr(
        uu,
        "_fetch_manifest",
        lambda _url: {
            "latest_version": "9.0.0",
            "release_notes_ar": "تحسينات",
            "download_url": "yaseen_9.zip",
            "sha256": "ABC123",
            "mandatory": False,
        },
    )
    result = uu.check_for_update("https://updates.example.com/version.json")
    assert result["ok"] is True
    assert result["online"] is True
    assert result["update_available"] is True
    assert result["latest_version"] == "9.0.0"
    assert result["sha256"] == "abc123"
    assert result["download_url"].startswith("https://updates.example.com/")


def test_check_for_update_same_version_reports_up_to_date(sandbox, monkeypatch):
    monkeypatch.setattr(uu, "_fetch_manifest", lambda _url: {"latest_version": uu.current_version()})
    result = uu.check_for_update("https://updates.example.com/version.json")
    assert result["ok"] is True
    assert result["update_available"] is False
    assert "محدَّث" in result["message"]


# =============================================================================
# 6) السجل
# =============================================================================


def test_update_history_records_applied_updates(sandbox, fake_backup):
    app_root = sandbox["app_root"]
    pkg = _make_package(app_root / "u.zip", {"core/x.py": "X=1"})
    uu.apply_package(pkg, target_version="2.5.0")
    history = uu.update_history(limit=5)
    assert len(history) == 1
    assert history[0]["to_version"] == "2.5.0"
    assert history[0]["applied"] is True
