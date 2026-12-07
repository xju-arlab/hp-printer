import importlib
from types import SimpleNamespace

import pytest

from hp_printer import credentials
from hp_printer.auth import AuthError


@pytest.fixture
def macos(monkeypatch, tmp_path):
    # The module resolves its install paths at import time; keep them out of the real home.
    monkeypatch.setattr(credentials, "app_dir", lambda: tmp_path)
    module = importlib.import_module("hp_printer.macos")
    saved = []

    class Client:
        def __init__(self, *args, **kwargs):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *args):
            pass

        def get(self, url, headers, timeout=None):
            assert url.endswith("/v1/me")
            return SimpleNamespace(status_code=200, json=lambda: {"authorized": True})

    monkeypatch.setattr(module.httpx, "Client", Client)
    monkeypatch.setattr(module, "lan_transports", lambda: {})
    monkeypatch.setattr(module, "Routing", lambda _: SimpleNamespace(remote_only=lambda: True))
    monkeypatch.setattr(module, "app_dir", lambda: tmp_path)
    monkeypatch.setattr(module, "save_tokens", saved.append)
    monkeypatch.setattr(module, "browser_login", lambda: pytest.fail("Unexpected browser login"))
    module.saved = saved
    return module


def test_authorize_refreshes_expired_credentials_without_browser(macos, monkeypatch):
    monkeypatch.setattr(macos, "load_tokens", lambda: {"access_token": "expired", "refresh_token": "rt"})

    def verify(token):
        if token == "expired":
            raise AuthError("expired")
        return {}

    monkeypatch.setattr(macos, "TokenVerifier", lambda: SimpleNamespace(verify=verify))
    monkeypatch.setattr(macos, "refresh_tokens", lambda tokens: {**tokens, "access_token": "refreshed"})
    assert macos._authorize(allow_browser=False) == "remote"
    assert macos.saved == [{"access_token": "refreshed", "refresh_token": "rt"}]


def test_authorize_requires_login_when_refresh_is_rejected(macos, monkeypatch):
    monkeypatch.setattr(macos, "load_tokens", lambda: {"access_token": "expired", "refresh_token": "rt"})

    def reject(_):
        raise AuthError("rejected")

    monkeypatch.setattr(macos, "TokenVerifier", lambda: SimpleNamespace(verify=reject))
    monkeypatch.setattr(macos, "refresh_tokens", reject)
    with pytest.raises(AuthError):
        macos._authorize(allow_browser=False)
    assert macos.saved == []
