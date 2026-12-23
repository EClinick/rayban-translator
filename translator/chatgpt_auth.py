"""Sign in with ChatGPT for open-source, locally run apps, as OpenAI documents it.

https://developers.openai.com/siwc/token-sharing-open-source/sign-in

First sign-in registers a client that belongs to the user, so no client ID ships with this code.
Tokens are only ever sent to auth.openai.com and api.openai.com.
"""

from __future__ import annotations

import base64
import contextlib
import fcntl
import hashlib
import html
import http.server
import json
import os
import secrets
import socketserver
import time
import urllib.parse
import uuid
import webbrowser
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

import httpx

from .interfaces import SetupError

APP_NAME = "rayban-translator"
ISSUER = "https://auth.openai.com"
RESOURCE = "https://api.openai.com/v1"
REGISTRATION_CLIENT = "dynamic_agent_client"
PLAN_SCOPE = "chatgpt.tokens.use.direct"
SCOPES = f"openid profile email offline_access resource.invoke {PLAN_SCOPE}"
CONFIG_DIR = Path.home() / ".config" / APP_NAME
CALLBACK_PATH = "/auth/callback"
REFRESH_MARGIN_S = 300
DEAD_REFRESH_CODES = {
    "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
    "refresh_token_invalidated", "refresh_token_reused",
}


class NotSignedIn(SetupError):
    pass


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _error_code(response: httpx.Response) -> str:
    try:
        error = response.json().get("error")
    except (ValueError, AttributeError):
        return ""
    return str(error.get("code") or "") if isinstance(error, dict) else str(error or "")


class ChatGPTAuth:
    def __init__(self, folder: Path = CONFIG_DIR, issuer: str = ISSUER,
                 verify_id_token: Callable[[str, str, str], dict[str, Any]] | None = None):
        self._folder = folder
        self._file = folder / "chatgpt.json"
        self._issuer = issuer
        self._verify = verify_id_token or self._verify_id_token
        self._cached: dict[str, Any] | None = None

    # Storage

    def _load(self) -> dict[str, Any]:
        try:
            return json.loads(self._file.read_text())
        except FileNotFoundError:
            return {}

    def _save(self, record: dict[str, Any]) -> None:
        self._folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        temporary = self._file.with_suffix(f".{os.getpid()}.tmp")
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(descriptor, "w") as out:
            json.dump(record, out, indent=2)
        temporary.replace(self._file)
        self._cached = record

    @contextlib.contextmanager
    def _locked(self) -> Iterator[None]:
        """Refresh tokens rotate, so two processes must not refresh at once."""
        self._folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        with open(self._folder / "lock", "w") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            yield

    @property
    def signed_in(self) -> bool:
        return bool(self._load().get("refresh_token"))

    # Sign-in

    def sign_in(self, open_browser: Callable[[str], Any] = webbrowser.open,
                timeout_s: float = 300) -> str:
        """Run the browser flow. Returns the account's email."""
        saved = self._load()
        host_id = saved.get("ext_agent_host_id") or f"urn:uuid:{uuid.uuid4()}"
        if not saved.get("ext_agent_host_id"):
            saved["ext_agent_host_id"] = host_id
            self._save(saved)
        known_client = saved.get("client_id")
        state, nonce, verifier = (secrets.token_urlsafe(32) for _ in range(3))

        with _CallbackServer(state) as server:
            redirect = f"http://127.0.0.1:{server.server_address[1]}{CALLBACK_PATH}"
            query = {
                "client_id": known_client or REGISTRATION_CLIENT,
                "ext_agent_host_id": host_id,
                "response_type": "code",
                "redirect_uri": redirect,
                "scope": SCOPES,
                "resource": RESOURCE,
                "state": state,
                "nonce": nonce,
                "code_challenge_method": "S256",
                "code_challenge": _b64url(hashlib.sha256(verifier.encode()).digest()),
            }
            if not known_client:
                query["agent_name_hint"] = APP_NAME
            elif saved.get("id_token"):
                query["id_token_hint"] = saved["id_token"]
            open_browser(f"{self._issuer}/api/accounts/authorize?{urllib.parse.urlencode(query)}")
            answer = server.wait(timeout_s)

        returned_client = answer.get("client_id")
        if known_client and returned_client and returned_client != known_client:
            raise SetupError("ChatGPT returned a different client than this Mac registered. "
                             "Nothing was changed; try signing in again.")
        client_id = known_client or returned_client
        if not client_id or client_id == REGISTRATION_CLIENT:
            raise SetupError("ChatGPT did not return a client ID, so registration is incomplete.")
        tokens = self._token_request({
            "grant_type": "authorization_code",
            "client_id": client_id,
            "code": answer["code"],
            "code_verifier": verifier,
            "redirect_uri": redirect,
            "resource": RESOURCE,
        })
        claims = self._verify(tokens.get("id_token", ""), client_id, nonce)
        if saved.get("subject") and saved["subject"] != claims["sub"]:
            raise SetupError("That is a different ChatGPT account. Run "
                             "scripts/chatgpt_login.py --forget to switch accounts.")
        if PLAN_SCOPE not in tokens.get("scope", "").split():
            raise SetupError("Signed in, but permission to use the ChatGPT plan was not granted. "
                             "Sign in again and allow it.")
        self._save({
            "email": claims.get("email", ""), "issuer": self._issuer, "subject": claims["sub"],
            "client_id": client_id, "ext_agent_host_id": host_id, **self._token_fields(tokens),
        })
        return claims.get("email", "")

    def _verify_id_token(self, token: str, client_id: str, nonce: str) -> dict[str, Any]:
        import jwt

        try:
            keys = jwt.PyJWKClient(f"{self._issuer}/.well-known/jwks.json",
                                   ssl_context=httpx.create_ssl_context())
            claims = jwt.decode(
                token, keys.get_signing_key_from_jwt(token).key, algorithms=["RS256"],
                audience=client_id, issuer=self._issuer,
                options={"require": ["exp", "nonce", "sub"]})
        except jwt.PyJWTError as error:
            raise SetupError(f"ChatGPT returned an ID token that failed validation: {error}") \
                from error
        if claims["nonce"] != nonce:
            raise SetupError("ChatGPT's ID token does not belong to this sign-in attempt.")
        return claims

    # Tokens

    def _token_request(self, form: dict[str, str]) -> dict[str, Any]:
        response = httpx.post(f"{self._issuer}/api/accounts/oauth/token", data=form, timeout=30)
        if response.is_success:
            return response.json()
        code = _error_code(response)
        if form["grant_type"] == "refresh_token" and code in DEAD_REFRESH_CODES:
            raise NotSignedIn("The ChatGPT sign-in has expired or was revoked. "
                              "Run scripts/chatgpt_login.py again.")
        raise SetupError(f"ChatGPT sign-in failed: HTTP {response.status_code} {code}".rstrip())

    @staticmethod
    def _token_fields(tokens: dict[str, Any]) -> dict[str, Any]:
        fields = {
            "access_token": tokens["access_token"],
            "refresh_token": tokens["refresh_token"],
            "expires_at": time.time() + tokens.get("expires_in", 3600),
        }
        if tokens.get("id_token"):
            fields["id_token"] = tokens["id_token"]
        if tokens.get("scope"):
            fields["scopes"] = tokens["scope"].split()
        return fields

    @staticmethod
    def _fresh(record: dict[str, Any]) -> bool:
        return bool(record.get("access_token")) and \
            record.get("expires_at", 0) - time.time() > REFRESH_MARGIN_S

    def access_token(self) -> str:
        """A usable access token, refreshed when it is close to expiring."""
        if self._cached and self._fresh(self._cached):
            return self._cached["access_token"]
        with self._locked():
            record = self._load()
            if not record.get("refresh_token"):
                raise NotSignedIn("Not signed in with ChatGPT. Run scripts/chatgpt_login.py.")
            if not self._fresh(record):
                try:
                    tokens = self._token_request({
                        "grant_type": "refresh_token",
                        "client_id": record["client_id"],
                        "refresh_token": record["refresh_token"],
                        "resource": RESOURCE,
                    })
                except NotSignedIn:
                    for key in ("access_token", "refresh_token"):
                        record.pop(key, None)
                    self._save(record)
                    raise
                record.update(self._token_fields(tokens))
                self._save(record)
            self._cached = record
            return record["access_token"]

    def sign_out(self, forget: bool = False) -> bool:
        """Revoke and delete the tokens. Returns whether OpenAI confirmed the revocation."""
        record = self._load()
        confirmed = True
        if record.get("refresh_token"):
            try:
                metadata = httpx.get(f"{self._issuer}/.well-known/openid-configuration",
                                     timeout=15).raise_for_status().json()
                httpx.post(metadata["revocation_endpoint"], timeout=15, data={
                    "token": record["refresh_token"],
                    "token_type_hint": "refresh_token",
                    "client_id": record["client_id"],
                }).raise_for_status()
            except (httpx.HTTPError, KeyError, ValueError):
                confirmed = False
        keep = ("ext_agent_host_id",) if forget else ("ext_agent_host_id", "client_id", "subject")
        self._save({k: record[k] for k in keep if k in record})
        return confirmed


class _CallbackServer(socketserver.TCPServer):
    def __init__(self, state: str):
        super().__init__(("127.0.0.1", 0), _CallbackHandler)
        self.state = state
        self.answer: dict[str, str] | None = None

    def wait(self, timeout_s: float) -> dict[str, str]:
        deadline = time.monotonic() + timeout_s
        while self.answer is None:
            self.timeout = deadline - time.monotonic()
            if self.timeout <= 0:
                raise SetupError("Timed out waiting for the browser sign-in.")
            self.handle_request()
        if "error" in self.answer:
            raise SetupError(f"ChatGPT sign-in was not completed: {self.answer['error']}")
        return self.answer


class _CallbackHandler(http.server.BaseHTTPRequestHandler):
    server: _CallbackServer
    timeout = 10

    def do_GET(self) -> None:
        url = urllib.parse.urlsplit(self.path)
        params = {k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()}
        genuine = secrets.compare_digest(params.get("state", "").encode(),
                                         self.server.state.encode())
        if url.path != CALLBACK_PATH or not genuine or not ({"code", "error"} & params.keys()):
            self._reply(400, "This is not the sign-in this app is waiting for.")
            return
        self.server.answer = params
        self._reply(200, "Sign-in was not completed." if "error" in params
                    else "Signed in. You can close this tab and return to the terminal.")

    def _reply(self, status: int, message: str) -> None:
        body = f"<!doctype html><meta charset=utf-8><p>{html.escape(message)}</p>".encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args: object) -> None:
        """The request line holds the authorization code, so it is never logged."""
