"""Sign-in and translation against a local stand-in server. Nothing here contacts OpenAI."""

import http.server
import json
import socketserver
import stat
import tempfile
import threading
import time
import unittest
import urllib.parse
import urllib.request
from pathlib import Path

from translator.chatgpt_auth import PLAN_SCOPE, SCOPES, ChatGPTAuth, NotSignedIn
from translator.interfaces import SetupError
from translator.translate import (ChatGPTTranslator, TranslationError, lowest_effort,
                                  pick_model)

MODELS = [
    {"slug": "gpt-6-sol", "visibility": "list"},
    {"slug": "gpt-5.6-luna", "visibility": "list"},
    {"slug": "gpt-6-luna", "visibility": "list",
     "supported_reasoning_levels": [{"effort": "medium"}, {"effort": "low"}]},
    {"slug": "gpt-7-luna", "visibility": "hide"},
]
COMPLETED = {"type": "response.completed", "response": {
    "model": "gpt-6-luna", "usage": {
        "input_tokens": 90, "input_tokens_details": {"cached_tokens": 10},
        "output_tokens": 12, "output_tokens_details": {"reasoning_tokens": 3}}}}


def delta(text):
    return {"type": "response.output_text.delta", "delta": text}


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server_address[1]}"
        self.token_forms, self.bodies, self.revoked = [], [], []
        self.token_error = None
        self.scope = SCOPES
        self.events = [delta("Hello "), delta("there."), COMPLETED]
        self.refusal = None


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, status, body, kind="application/json"):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/models":
            self._send(200, {"models": MODELS})
        else:
            self._send(200, {"revocation_endpoint": self.server.url + "/revoke"})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"])).decode()
        form = {k: v[0] for k, v in urllib.parse.parse_qs(raw).items()}
        if self.path == "/api/accounts/oauth/token":
            self.server.token_forms.append(form)
            if self.server.token_error:
                self._send(400, {"error": self.server.token_error})
                return
            n = len(self.server.token_forms)
            self._send(200, {"access_token": f"access-{n}", "refresh_token": f"refresh-{n}",
                             "id_token": "id", "expires_in": 3600, "scope": self.server.scope})
        elif self.path == "/revoke":
            self.server.revoked.append(form)
            self._send(200, {})
        else:
            self.server.bodies.append(json.loads(raw))
            if self.server.refusal:
                self._send(*self.server.refusal)
                return
            self._send(200, "".join(f"data: {json.dumps(e)}\n\n" for e in self.server.events),
                       "text/event-stream")

    def log_message(self, *_args):
        pass


class Case(unittest.TestCase):
    def setUp(self):
        self.server = Server()
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name) / "config"
        self.auth = self.new_auth()
        self.queries = []

    def new_auth(self, subject="user-1"):
        return ChatGPTAuth(self.folder, self.server.url,
                           lambda *_: {"sub": subject, "email": "owner@example.com"})

    def browser(self, **answer):
        """Stands in for the browser: approves and calls back."""
        def open_url(url):
            query = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(url).query))
            self.queries.append(query)
            reply = {"state": query["state"], "code": "the-code", "client_id": "oaiapp_1",
                     **answer}
            reply = {k: v for k, v in reply.items() if v is not None}
            target = f"{query['redirect_uri']}?{urllib.parse.urlencode(reply)}"

            def call():
                try:
                    urllib.request.urlopen(target, timeout=5).read()
                except OSError:
                    pass
            threading.Thread(target=call, daemon=True).start()
        return open_url

    def sign_in(self):
        return self.auth.sign_in(self.browser(), timeout_s=5)

    def stored(self):
        return json.loads((self.folder / "chatgpt.json").read_text())

    def expire(self):
        record = self.stored() | {"expires_at": time.time() + 10}
        (self.folder / "chatgpt.json").write_text(json.dumps(record))


class SignIn(Case):
    def test_first_sign_in_registers_a_client(self):
        self.assertFalse(self.auth.signed_in)
        self.assertEqual(self.sign_in(), "owner@example.com")
        query = self.queries[0]
        self.assertEqual(query["client_id"], "dynamic_agent_client")
        self.assertEqual(query["agent_name_hint"], "rayban-translator")
        self.assertTrue(query["ext_agent_host_id"].startswith("urn:uuid:"))
        self.assertTrue(query["redirect_uri"].startswith("http://127.0.0.1:"))
        self.assertEqual(self.server.token_forms[0]["client_id"], "oaiapp_1")
        self.assertEqual(self.auth.access_token(), "access-1")
        mode = stat.S_IMODE((self.folder / "chatgpt.json").stat().st_mode)
        self.assertEqual(mode, 0o600)

    def test_later_sign_in_reuses_the_client(self):
        self.sign_in()
        self.sign_in()
        self.assertEqual(self.queries[1]["client_id"], "oaiapp_1")
        self.assertEqual(self.queries[1]["ext_agent_host_id"],
                         self.queries[0]["ext_agent_host_id"])
        self.assertNotIn("agent_name_hint", self.queries[1])

    def test_another_account_needs_forget(self):
        self.sign_in()
        self.auth = self.new_auth("user-2")
        with self.assertRaisesRegex(SetupError, "--forget"):
            self.sign_in()
        self.assertTrue(self.auth.sign_out(forget=True))
        self.sign_in()
        self.assertEqual(self.queries[-1]["client_id"], "dynamic_agent_client")

    def test_declined_plan_scope(self):
        self.server.scope = SCOPES.replace(PLAN_SCOPE, "")
        with self.assertRaisesRegex(SetupError, "not granted"):
            self.sign_in()
        self.assertFalse(self.auth.signed_in)

    def test_cancelled(self):
        with self.assertRaisesRegex(SetupError, "access_denied"):
            self.auth.sign_in(self.browser(code=None, error="access_denied"), timeout_s=5)

    def test_wrong_state_is_ignored(self):
        with self.assertRaisesRegex(SetupError, "Timed out"):
            self.auth.sign_in(self.browser(state="forged"), timeout_s=1)
        self.assertEqual(self.server.token_forms, [])


class Tokens(Case):
    def test_refresh_rotates_once_across_instances(self):
        self.sign_in()
        self.expire()
        others = [self.new_auth() for _ in range(4)]
        results = []
        threads = [threading.Thread(target=lambda a=a: results.append(a.access_token()))
                   for a in others]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(results, ["access-2"] * 4)
        self.assertEqual(self.server.token_forms[1]["refresh_token"], "refresh-1")
        self.assertEqual(self.stored()["refresh_token"], "refresh-2")
        self.assertEqual(len(self.server.token_forms), 2)

    def test_revoked_refresh_token(self):
        self.sign_in()
        self.expire()
        self.server.token_error = "invalid_grant"
        with self.assertRaises(NotSignedIn):
            self.new_auth().access_token()
        self.assertFalse(self.auth.signed_in)
        self.assertEqual(self.stored()["client_id"], "oaiapp_1")

    def test_sign_out_revokes(self):
        self.sign_in()
        self.assertTrue(self.auth.sign_out())
        self.assertEqual(self.server.revoked[0]["token"], "refresh-1")
        self.assertNotIn("access_token", self.stored())
        with self.assertRaises(NotSignedIn):
            self.auth.access_token()


class Translate(Case):
    def setUp(self):
        super().setUp()
        self.sign_in()
        self.translator = ChatGPTTranslator(self.auth, base_url=self.server.url)

    def translate(self):
        return "".join(self.translator.translate("สวัสดี", "th", "en"))

    def test_stream_and_usage(self):
        self.assertEqual(self.translate(), "Hello there.")
        body = self.server.bodies[0]
        self.assertEqual((body["model"], body["store"], body["stream"]),
                         ("gpt-6-luna", False, True))
        self.assertEqual(body["reasoning"], {"effort": "low"})
        self.assertEqual(set(body),
                         {"model", "instructions", "input", "store", "stream", "reasoning"})
        usage = self.translator.last_usage()
        self.assertEqual((usage.input_tokens, usage.cached_tokens, usage.output_tokens,
                          usage.reasoning_tokens), (90, 10, 12, 3))

    def test_truncated_and_failed_streams(self):
        for events in ([delta("Hel")], [delta("Hel"), {"type": "response.failed", "response": {
                "error": {"code": "server_error"}}}]):
            self.server.events = events
            with self.assertRaises(TranslationError):
                self.translate()
            self.assertIsNone(self.translator.last_usage())

    def test_plan_limit(self):
        self.server.refusal = (429, {"error": {
            "code": "subscription_sharing_usage_limit_exceeded"}})
        with self.assertRaisesRegex(TranslationError, "usage limit"):
            self.translate()


class ModelChoice(unittest.TestCase):
    def test_pick(self):
        listed = [m for m in MODELS if m["visibility"] == "list"]
        self.assertEqual(pick_model(listed), "gpt-6-luna")
        self.assertEqual(pick_model([{"slug": "gpt-6-sol"}]), "gpt-6-sol")
        self.assertIsNone(lowest_effort(listed, "gpt-6-sol"))
        with self.assertRaises(SetupError):
            pick_model([])


if __name__ == "__main__":
    unittest.main()
