import logging

import pytest

from app.config import Settings
from app.routers import health
from app.services import supabase_service


FAKE_SECRET_KEY = "sb_secret_not_a_real_vitaloop_key"
FAKE_PUBLISHABLE_KEY = "sb_publishable_not_a_real_vitaloop_key"
FAKE_LEGACY_JWT = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.fake-signature"


def _lowercase_headers(headers):
    return {str(name).lower(): value for name, value in headers.items()}


@pytest.mark.parametrize("opaque_key", [FAKE_SECRET_KEY, FAKE_PUBLISHABLE_KEY])
def test_opaque_supabase_keys_use_apikey_without_bearer(monkeypatch, opaque_key):
    monkeypatch.setattr(supabase_service.settings, "supabase_service_key", opaque_key)
    monkeypatch.setattr(supabase_service.settings, "supabase_service_role_key", "")

    headers = supabase_service._rest_headers()

    assert headers == {"apikey": opaque_key}
    assert "Authorization" not in headers


def test_legacy_jwt_keeps_apikey_and_bearer_compatibility(monkeypatch):
    monkeypatch.setattr(supabase_service.settings, "supabase_service_key", "")
    monkeypatch.setattr(supabase_service.settings, "supabase_service_role_key", FAKE_LEGACY_JWT)

    headers = supabase_service._rest_headers()

    assert headers == {
        "apikey": FAKE_LEGACY_JWT,
        "Authorization": f"Bearer {FAKE_LEGACY_JWT}",
    }


@pytest.mark.parametrize("opaque_key", [FAKE_SECRET_KEY, FAKE_PUBLISHABLE_KEY])
def test_sdk_client_uses_only_apikey_for_opaque_keys(opaque_key):
    client = supabase_service._build_supabase_client("https://project.invalid", opaque_key)
    options_headers = _lowercase_headers(client.options.headers)
    auth_headers = _lowercase_headers(client.auth._headers)
    rest_headers = _lowercase_headers(client.postgrest.session.headers)

    assert options_headers["apikey"] == opaque_key
    assert rest_headers["apikey"] == opaque_key
    assert "authorization" not in options_headers
    assert "authorization" not in auth_headers
    assert "authorization" not in rest_headers


def test_sdk_client_keeps_bearer_for_legacy_jwt():
    client = supabase_service._build_supabase_client("https://project.invalid", FAKE_LEGACY_JWT)
    headers = _lowercase_headers(client.options.headers)

    assert headers["apikey"] == FAKE_LEGACY_JWT
    assert headers["authorization"] == f"Bearer {FAKE_LEGACY_JWT}"


def test_modern_service_key_has_priority_over_legacy_service_role_key(monkeypatch):
    monkeypatch.setenv("SUPABASE_SERVICE_KEY", FAKE_SECRET_KEY)
    monkeypatch.setenv("SUPABASE_SERVICE_ROLE_KEY", FAKE_LEGACY_JWT)
    configured = Settings()

    assert configured.active_supabase_service_key == FAKE_SECRET_KEY


def test_missing_key_message_names_both_supported_environment_variables():
    message = supabase_service._missing_key_error_message()

    assert "SUPABASE_SERVICE_KEY" in message
    assert "SUPABASE_SERVICE_ROLE_KEY" in message


@pytest.mark.asyncio
async def test_readiness_accepts_modern_service_key_without_legacy_key(monkeypatch):
    async def ready_probe():
        return {"ok": True, "attempt": 1}

    monkeypatch.setattr(health, "_probe_supabase_readiness", ready_probe)
    monkeypatch.setattr(health.settings, "supabase_url", "https://project.invalid")
    monkeypatch.setattr(health.settings, "supabase_service_key", FAKE_SECRET_KEY)
    monkeypatch.setattr(health.settings, "supabase_service_role_key", "")

    payload = await health.readiness_check()

    assert payload["ready"] is True
    assert payload["checks"]["supabase_service_key"] == "ok"


def test_sdk_initialization_does_not_log_opaque_key(monkeypatch, caplog):
    monkeypatch.setattr(supabase_service.settings, "supabase_url", "https://project.invalid")
    monkeypatch.setattr(supabase_service.settings, "supabase_service_key", FAKE_SECRET_KEY)
    monkeypatch.setattr(supabase_service.settings, "supabase_service_role_key", "")

    def failing_client(_url: str, key: str):
        raise RuntimeError(f"Invalid API key: {key}")

    monkeypatch.setattr(supabase_service, "_build_supabase_client", failing_client)
    caplog.set_level(logging.ERROR, logger=supabase_service.__name__)

    with pytest.raises(RuntimeError, match="SUPABASE_SDK_INVALID_API_KEY"):
        supabase_service._init_supabase_client()

    assert FAKE_SECRET_KEY not in caplog.text
