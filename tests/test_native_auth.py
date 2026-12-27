import json
from urllib.parse import urlencode

import httpx
import pytest

from hp_printer.auth import AuthError
from hp_printer.native_auth import ORIGIN, NativeLogin
from hp_printer.native_registration import EXECUTOR_URL, NativeRegistration

EXECUTOR = ORIGIN + "/api/v3/flows/executor/default-provider-authorization-explicit-consent/?query="
CONSENT = {"component": "ak-stage-consent", "token": "synthetic-consent-token",
           "permissions": [], "additional_permissions": []}


@pytest.fixture
def login():
    session = NativeLogin()
    session.client.close()
    session.executor = EXECUTOR
    session.flow_page = ORIGIN + "/if/flow/default-provider-authorization-explicit-consent/"
    session.token_endpoint = ORIGIN + "/application/o/token/"
    yield session
    session.close()


@pytest.mark.parametrize(("server_text", "expected"), [
    # Texts produced by the policies in xju-arlab/auth-login's Authentik blueprint.
    ("注册信息无效。如该邮箱已注册，请直接登录；忘记密码可使用“找回密码”。", "可能已有账号"),
    ("当前注册入口关闭。", "暂未开放注册"),
    ("邮箱格式不正确，请检查后重新填写。", "邮箱格式不正确"),
    ("some future policy text", "注册信息未通过验证"),
])
def test_registration_explains_policy_rejections(server_text, expected):
    message = NativeRegistration.error_message({"non_field_errors": [{"string": server_text, "code": "invalid"}]})
    assert expected in message
    assert "some future" not in message


@pytest.mark.parametrize("redirect_mode", ["http", "json"])
def test_consent_uses_authentik_csrf_after_cookie_rotation(login, monkeypatch, redirect_mode):
    login.challenge = dict(CONSENT)
    callback = login.callback + "?" + urlencode({"code": "synthetic-code", "state": login.state})
    exchanges = []

    def handle(request):
        if request.method == "GET":
            assert str(request.url) == EXECUTOR
            return httpx.Response(200, json=CONSENT, headers={
                "Set-Cookie": "authentik_csrf=rotated-value; Path=/; Secure",
            })
        if str(request.url) == EXECUTOR:
            # Authentik enforces this header once the session is authenticated.
            # The old X-CSRFToken header caused ak-stage-flow-error here.
            if request.headers.get("X-Authentik-CSRF") != "rotated-value":
                return httpx.Response(200, json={"component": "ak-stage-flow-error"})
            assert "X-CSRFToken" not in request.headers
            assert "authentik_csrf=rotated-value" in request.headers["Cookie"]
            assert request.headers["Origin"] == ORIGIN
            assert request.headers["Referer"] == login.flow_page
            assert json.loads(request.content) == {
                "component": "ak-stage-consent", "token": "synthetic-consent-token",
            }
            if redirect_mode == "http":
                return httpx.Response(302, headers={"Location": callback})
            return httpx.Response(200, json={"component": "xak-flow-redirect", "to": callback})
        assert str(request.url) == login.token_endpoint
        exchanges.append(request)
        return httpx.Response(200, json={"id_token": "synthetic-id", "access_token": "synthetic-access",
                                        "refresh_token": "synthetic-refresh"})

    verified = []

    class Verifier:
        def verify(self, token, **kwargs):
            verified.append((token, kwargs))
            return {"sub": "synthetic-user"}

    monkeypatch.setattr("hp_printer.native_auth.TokenVerifier", Verifier)
    login.client = httpx.Client(transport=httpx.MockTransport(handle), follow_redirects=False)
    login.client.cookies.set("authentik_csrf", "old-value", domain="auth.icthub.top")
    assert login.advance(EXECUTOR)["stage"] == "consent"
    assert login.respond({"accept": True}) == {"stage": "authenticated"}
    assert len(exchanges) == 1
    assert verified == [("synthetic-id", {"nonce": login.nonce}), ("synthetic-access", {})]


@pytest.mark.parametrize(("challenge", "values", "field"), [
    ({"component": "ak-stage-identification", "password_fields": False},
     {"username": "student@example.test"}, "uid_field"),
    ({"component": "ak-stage-identification", "password_fields": True},
     {"username": "synthetic", "password": "synthetic-password"}, "password"),
    ({"component": "ak-stage-password"}, {"password": "synthetic-password"}, "password"),
    ({"component": "ak-stage-authenticator-validate"}, {"code": "000000"}, "code"),
    ({"component": "ak-stage-authenticator-email", "email": "st***@example.test", "email_required": False},
     {"code": "123456"}, "code"),
])
@pytest.mark.parametrize("has_cookie", [False, True])
def test_login_stage_posts_authentik_csrf(login, challenge, values, field, has_cookie):
    def handle(request):
        assert request.headers["X-Authentik-CSRF"] == ("synthetic-csrf" if has_cookie else "")
        expected = values["username"] if field == "uid_field" else values[field]
        assert json.loads(request.content)[field] == expected
        return httpx.Response(200, json=CONSENT)

    login.client = httpx.Client(transport=httpx.MockTransport(handle))
    if has_cookie:
        login.client.cookies.set("authentik_csrf", "synthetic-csrf", domain="auth.icthub.top")
    login.challenge = challenge
    assert login.respond(values)["stage"] == "consent"


def test_email_otp_validate_triggers_send_once_and_supports_resend(login, monkeypatch):
    email_device = {
        "device_class": "email",
        "device_uid": "42",
        "challenge": {"email": "st***@example.test"},
        "last_used": "2026-12-04T00:00:00Z",
    }
    email_challenge = {
        "component": "ak-stage-authenticator-validate",
        "device_challenges": [email_device],
    }
    sent_bodies = []

    def handle(request):
        body = json.loads(request.content)
        sent_bodies.append(body)
        if "selected_challenge" in body:
            return httpx.Response(200, json={
                **email_challenge,
                "response_errors": {"non_field_errors": [{"string": "Empty response"}]},
            })
        if body.get("code") == "000000":
            return httpx.Response(200, json={
                **email_challenge,
                "response_errors": {"code": [{"string": "Invalid Token"}]},
            })
        assert body == {"component": "ak-stage-authenticator-validate", "code": "654321"}
        return httpx.Response(200, json=CONSENT)

    login.client = httpx.Client(transport=httpx.MockTransport(handle))
    login.challenge = email_challenge
    first = login.public_challenge()
    assert first == {
        "stage": "email-code",
        "email": "st***@example.test",
        "can_resend": True,
        "message": "",
    }
    assert len(sent_bodies) == 1
    assert sent_bodies[0]["selected_challenge"]["device_class"] == "email"

    # Wrong code must not re-send the email automatically.
    retry = login.respond({"code": "000000"})
    assert retry["stage"] == "email-code"
    assert "验证码不正确" in retry["message"]
    assert len(sent_bodies) == 2

    # Resend respects cooldown, then dispatches selected_challenge again.
    with pytest.raises(AuthError, match="秒后重新发送"):
        login.resend()
    login.resend_after = 0.0
    resent = login.resend()
    assert resent == {"stage": "email-code", "email": "st***@example.test", "can_resend": True, "message": ""}
    assert len(sent_bodies) == 3
    assert "selected_challenge" in sent_bodies[2]

    # Valid code advances to consent.
    assert login.respond({"code": "654321"})["stage"] == "consent"


def test_email_otp_setup_stage_handles_code_and_blocks_missing_email(login):
    login.challenge = {
        "component": "ak-stage-authenticator-email",
        "email": "st***@example.test",
        "email_required": False,
    }
    assert login.public_challenge() == {
        "stage": "email-code",
        "email": "st***@example.test",
        "can_resend": False,
        "message": "",
    }

    login.challenge = {
        "component": "ak-stage-authenticator-email",
        "email": None,
        "email_required": True,
    }
    with pytest.raises(AuthError, match="尚未绑定邮箱"):
        login.public_challenge()


def test_admin_totp_validate_still_returns_authenticator_code_stage(login):
    login.challenge = {
        "component": "ak-stage-authenticator-validate",
        "device_challenges": [{"device_class": "totp", "device_uid": "7", "challenge": {}}],
    }
    assert login.public_challenge() == {"stage": "code", "message": ""}


def test_missing_cookie_does_not_submit_consent(login):
    def unexpected_request(_):
        pytest.fail("No POST should be sent without a CSRF cookie")

    login.client = httpx.Client(transport=httpx.MockTransport(unexpected_request))
    login.challenge = dict(CONSENT)
    with pytest.raises(AuthError, match="会话已过期"):
        login.respond({"accept": True})


@pytest.mark.parametrize("has_cookie", [False, True])
def test_registration_posts_same_authentik_header(has_cookie):
    registration = NativeRegistration()
    registration.client.close()

    def handle(request):
        assert str(request.url) == EXECUTOR_URL
        assert request.headers["X-Authentik-CSRF"] == ("synthetic-csrf" if has_cookie else "")
        assert "X-CSRFToken" not in request.headers
        return httpx.Response(200, json={
            "component": "ak-stage-authenticator-email",
            "email": "st***@example.test",
            "email_required": False,
        })

    registration.client = httpx.Client(transport=httpx.MockTransport(handle))
    if has_cookie:
        registration.client.cookies.set("authentik_csrf", "synthetic-csrf", domain="auth.icthub.top")
    try:
        assert registration.post({"component": "ak-stage-prompt"}) == {
            "stage": "registration-code",
            "email": "st***@example.test",
            "message": "",
        }
    finally:
        registration.close()


def test_password_and_email_otp_registration_submit_resend_and_verify():
    registration = NativeRegistration()
    registration.client.close()
    prompt_challenge = {
        "component": "ak-stage-prompt",
        "fields": [
            {"field_key": "username", "type": "username"},
            {"field_key": "email", "type": "email"},
            {"field_key": "password", "type": "password"},
            {"field_key": "password_repeat", "type": "password"},
            {"field_key": "attributes.icthub_pending_verification", "type": "hidden"},
        ],
    }
    otp_challenge = {
        "component": "ak-stage-authenticator-email",
        "email": "al***@example.test",
        "email_required": False,
    }
    posts = []

    def handle(request):
        if request.method == "GET":
            if str(request.url).endswith("/icthub-public-registration/"):
                return httpx.Response(200, text="ok")
            return httpx.Response(200, json=prompt_challenge)
        body = json.loads(request.content)
        posts.append(body)
        if body["component"] == "ak-stage-prompt":
            assert body["password"] == "LabPass2026"
            assert body["password_repeat"] == "LabPass2026"
            assert body["attributes.icthub_pending_verification"] == "true"
            return httpx.Response(200, json=otp_challenge)
        if "email" in body and "code" not in body:
            return httpx.Response(200, json=otp_challenge)
        if body.get("code") == "000000":
            return httpx.Response(200, json={**otp_challenge, "response_errors": {"code": [{"string": "bad"}]}})
        assert body == {"component": "ak-stage-authenticator-email", "code": "246810"}
        return httpx.Response(200, json={"component": "xak-flow-redirect", "to": "/"})

    registration.client = httpx.Client(transport=httpx.MockTransport(handle))
    try:
        assert registration.start() == {"stage": "registration", "message": ""}
        with pytest.raises(AuthError, match="密码至少 8 位"):
            registration.submit({
                "username": "alice2026",
                "email": "Alice@example.test",
                "password": "short",
                "password_repeat": "short",
            })
        assert registration.submit({
            "username": "alice2026",
            "email": "Alice@example.test",
            "password": "LabPass2026",
            "password_repeat": "LabPass2026",
        }) == {
            "stage": "registration-code",
            "email": "al***@example.test",
            "message": "",
        }
        with pytest.raises(AuthError, match="秒后重新发送"):
            registration.resend()
        registration.resend_after = 0.0
        assert registration.resend() == {
            "stage": "registration-code",
            "email": "al***@example.test",
            "message": "",
        }
        bad = registration.verify({"code": "000000"})
        assert bad["stage"] == "registration-code"
        assert "验证码不正确" in bad["message"]
        assert registration.verify({"code": "246810"}) == {"stage": "registration-complete"}
        assert len(posts) == 4
    finally:
        registration.close()


def test_native_login_reuses_authenticated_cookies_without_extra_hops(monkeypatch):
    source_cookies = httpx.Cookies()
    source_cookies.set("authentik_session", "live-session", domain="auth.icthub.top", path="/")
    source_cookies.set("other_site", "ignored", domain="evil.example", path="/")
    session = NativeLogin(cookies=source_cookies)
    assert session.client.cookies.get("authentik_session", domain="auth.icthub.top") == "live-session"
    assert session.client.cookies.get("other_site", domain="evil.example") is None
    session.client.close()

    callback = session.callback + "?" + urlencode({"code": "direct-code", "state": session.state})

    def handle(request):
        if str(request.url).endswith(".well-known/openid-configuration"):
            return httpx.Response(200, json={
                "issuer": "https://auth.icthub.top/application/o/hp-printer/",
                "authorization_endpoint": ORIGIN + "/application/o/authorize/",
                "token_endpoint": ORIGIN + "/application/o/token/",
            })
        if "/application/o/authorize/" in str(request.url):
            assert "authentik_session=live-session" in request.headers.get("Cookie", "")
            return httpx.Response(302, headers={"Location": callback})
        return httpx.Response(200, json={
            "id_token": "direct-id",
            "access_token": "direct-access",
            "refresh_token": "direct-refresh",
        })

    class Verifier:
        def verify(self, token, **kwargs):
            return {"sub": "registered-user"}

    monkeypatch.setattr("hp_printer.native_auth.TokenVerifier", Verifier)
    session.client = httpx.Client(transport=httpx.MockTransport(handle), follow_redirects=False)
    session.client.cookies.set("authentik_session", "live-session", domain="auth.icthub.top", path="/")
    try:
        assert session.start() == {"stage": "authenticated"}
    finally:
        session.close()


def test_consent_descriptions_are_localized_and_unknown_permissions_remain_visible(login):
    login.challenge = {**CONSENT, "permissions": [
        {"id": "openid", "name": ""}, {"id": "profile", "name": "Internal profile description"},
        {"id": "email", "name": "Internal email description"},
        {"id": "groups", "name": "Internal print description"},
        {"id": "offline_access", "name": "Internal refresh description"},
    ], "additional_permissions": [{"id": "new-scope", "name": "New permission"}]}
    permissions = login.public_challenge()["permissions"]
    assert len(permissions) == 6
    assert "读取邮箱及验证状态" in permissions
    assert "New permission" in permissions
    assert not any("Internal" in text for text in permissions)


@pytest.mark.parametrize("request_id", ["a" * 32, "not-safe?token=secret"])
def test_server_error_does_not_echo_server_payload(login, request_id):
    login.challenge = {"component": "ak-stage-flow-error", "request_id": request_id,
                       "error": "sensitive-server-data", "traceback": "sensitive-traceback"}
    with pytest.raises(AuthError) as caught:
        login.public_challenge()
    message = str(caught.value)
    assert "登录服务未能完成授权" in message
    assert "sensitive" not in message and "secret" not in message
    assert ("记录编号" in message) == (request_id == "a" * 32)


def test_consent_validation_error_requests_confirmation_again(login):
    login.challenge = {**CONSENT, "response_errors": {"token": [{"string": "arbitrary text"}]}}
    assert login.public_challenge()["message"] == "授权确认已更新，请再次点击允许。"
