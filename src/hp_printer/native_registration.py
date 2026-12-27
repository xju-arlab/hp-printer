"""Native client for the password + email-OTP Authentik enrollment flow."""

import re
import time

import httpx

from . import __version__
from .auth import AuthError
from .native_auth import CSRF_HEADER, ORIGIN

REGISTRATION_URL = ORIGIN + "/if/flow/icthub-public-registration/"
EXECUTOR_URL = ORIGIN + "/api/v3/flows/executor/icthub-public-registration/?query="
PENDING_FIELD = "attributes.icthub_pending_verification"
FIELDS = {"username": "username", "email": "email", "password": "password", "password_repeat": "password"}


class NativeRegistration:
    def __init__(self):
        self.client = httpx.Client(
            timeout=30, trust_env=False, follow_redirects=False,
            headers={"User-Agent": f"ICTHubPrinter/{__version__}", "Accept": "application/json"},
        )
        self.deadline = time.monotonic() + 1800
        self.component = ""
        self.has_pending_field = False
        self.email = ""
        self.masked_email = ""
        self.resend_after = 0.0

    def close(self):
        self.client.cookies.clear()
        self.client.close()
        self.component = ""
        self.email = ""
        self.masked_email = ""

    def check_deadline(self):
        if time.monotonic() > self.deadline:
            raise AuthError("注册已超时，请返回后重新开始。")

    def start(self):
        self.check_deadline()
        # Establish Authentik's session/CSRF cookie without an OAuth request.
        response = self.client.get(REGISTRATION_URL)
        response.raise_for_status()
        return self.read(self.client.get(EXECUTOR_URL))

    def read(self, response, *, resent=False):
        if response.status_code == 429:
            raise AuthError("操作太频繁，请稍后重试。")
        if response.is_redirect:
            location = response.headers.get("location", "")
            if location.startswith("/api/v3/flows/executor/"):
                return self.read(self.client.get(ORIGIN + location))
            return {"stage": "registration-complete"}
        if response.status_code not in (200, 400):
            response.raise_for_status()
        challenge = response.json()
        component = challenge.get("component")
        if component == "ak-stage-access-denied":
            raise AuthError("注册服务暂时不可用，请稍后重试。")
        if component == "ak-stage-prompt":
            fields = challenge.get("fields") or []
            names = {field.get("field_key") for field in fields}
            if not set(FIELDS).issubset(names) or names - set(FIELDS) - {PENDING_FIELD}:
                raise AuthError("注册表单已调整，请更新安装器后重试。")
            if any(field.get("type") != FIELDS.get(field.get("field_key"), "hidden") for field in fields):
                raise AuthError("注册表单已调整，请更新安装器后重试。")
            self.component = component
            self.has_pending_field = PENDING_FIELD in names
            # Never echo server field values or arbitrary validation messages.
            errors = challenge.get("response_errors") or {}
            return {"stage": "registration", "message": self.error_message(errors)}
        if component == "ak-stage-authenticator-email":
            if challenge.get("email_required"):
                raise AuthError("注册流程已改变，请返回后重试。")
            first_code = self.component != component
            self.component = component
            if first_code:
                self.resend_after = time.monotonic() + 60
            self.masked_email = str(challenge.get("email") or self.masked_email)
            errors = challenge.get("response_errors") or {}
            message = "" if resent else ("邮箱验证码不正确或已过期，请检查后重试。" if errors else "")
            return {"stage": "registration-code", "email": self.masked_email, "message": message}
        if component == "xak-flow-redirect":
            self.component = ""
            return {"stage": "registration-complete"}
        raise AuthError("注册流程已改变，请返回后重试。")

    @staticmethod
    def error_message(errors):
        if not errors:
            return ""
        if "non_field_errors" in errors:
            # Every stage policy reports here, so recognise the known texts. The server never
            # confirms that an address exists; keep that wording instead of asserting it.
            text = str(errors["non_field_errors"])
            if "邮箱已注册" in text:
                return "这个邮箱无法注册，可能已有账号。请返回直接登录；忘记密码可使用“找回密码”。"
            if "入口关闭" in text:
                return "当前暂未开放注册，请联系管理员。"
            if "邮箱格式" in text:
                return "邮箱格式不正确，请检查后重新填写。"
        if "username" in errors:
            return "请检查用户名格式，或换一个用户名。"
        if "email" in errors:
            return "请检查邮箱信息；已有账号可直接登录。"
        if "password_repeat" in errors:
            return "两次密码不一致，请重新确认。"
        if "password" in errors:
            return "密码未通过验证，请使用至少 8 位、包含字母和数字的密码。"
        return "注册信息未通过验证，请检查后重试；已有账号可直接登录。"

    def post(self, body, *, resent=False):
        csrf = next((cookie.value for cookie in self.client.cookies.jar if cookie.name == "authentik_csrf"), "")
        # Public enrollment starts anonymously, before Authentik issues a CSRF
        # cookie. Include the current token whenever the server has set one.
        return self.read(self.client.post(EXECUTOR_URL, json=body, headers={
            "Origin": ORIGIN, "Referer": REGISTRATION_URL, CSRF_HEADER: csrf,
        }), resent=resent)

    def submit(self, values):
        self.check_deadline()
        username = str(values.get("username", "")).strip()
        email = str(values.get("email", "")).strip()
        password = str(values.get("password", ""))
        repeat = str(values.get("password_repeat", ""))
        if (not 3 <= len(username) <= 32 or not username[0].isalnum()
                or not all(character.isalnum() or character in "._-" for character in username)):
            raise AuthError("用户名需为 3–32 位，以字母或数字开头，可包含点、下划线和短横线。")
        if len(email) > 254 or not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", email):
            raise AuthError("请输入有效的邮箱。")
        if (not 8 <= len(password) <= 4096 or not any(character.isalpha() for character in password)
                or not any(character.isdigit() for character in password)):
            raise AuthError("密码至少 8 位，需包含字母和数字。")
        if repeat != password:
            raise AuthError("两次密码不一致，请重新确认。")
        self.email = email.casefold()
        # Recover from a lost POST response before creating anything again.
        current = self.read(self.client.get(EXECUTOR_URL))
        if current["stage"] in ("registration-code", "registration-complete"):
            return current
        body = {
            "component": "ak-stage-prompt",
            "username": username,
            "email": email,
            "password": password,
            "password_repeat": repeat,
        }
        if self.has_pending_field:
            body[PENDING_FIELD] = "true"
        return self.post(body)

    def verify(self, values):
        self.check_deadline()
        if self.component != "ak-stage-authenticator-email":
            raise AuthError("请先提交注册信息。")
        code = str(values.get("code", "")).strip()[:32]
        if not code:
            raise AuthError("请输入邮箱验证码。")
        return self.post({"component": "ak-stage-authenticator-email", "code": code})

    def resend(self):
        self.check_deadline()
        if self.component != "ak-stage-authenticator-email" or not self.email:
            raise AuthError("请先提交注册信息。")
        remaining = int(max(0, self.resend_after - time.monotonic()) + 0.999)
        if remaining:
            raise AuthError(f"请在 {remaining} 秒后重新发送。")
        # Apply cooldown even if delivery/response fails; never retry automatically.
        self.resend_after = time.monotonic() + 60
        return self.post({"component": "ak-stage-authenticator-email", "email": self.email}, resent=True)
