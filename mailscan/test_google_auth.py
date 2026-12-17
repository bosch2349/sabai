import base64, hashlib, json, tempfile, threading, unittest, urllib.parse, urllib.request
from unittest import mock
from http.server import HTTPServer
from pathlib import Path

import google_auth as ga


class AccountPinTest(unittest.TestCase):
    def setUp(self):
        folder = Path(tempfile.mkdtemp()) / "new"
        self.keychain = {}
        for name, value in (("DATA_DIR", folder), ("ACCOUNT_FILE", folder / "google_account"),
                            ("keychain_get", lambda service, account: self.keychain.get((service, account))),
                            ("keychain_set", lambda service, account, value: self.keychain.update({(service, account): value}))):
            patcher = mock.patch.object(ga, name, value)
            patcher.start(); self.addCleanup(patcher.stop)

    def sign_in(self, address, scope="readonly"):
        with mock.patch.object(ga, "HTTPServer"), mock.patch.object(ga.webbrowser, "open"), mock.patch("builtins.print"), \
             mock.patch.object(ga, "wait_for_code", return_value="c"), \
             mock.patch.object(ga, "post_token", return_value={"refresh_token": "r", "access_token": "a"}), \
             mock.patch.object(ga, "profile", return_value={"emailAddress": address, "messagesTotal": 1}):
            ga.login(scope)

    def test_unpinned_folder_never_borrows_another_login(self):
        self.keychain[(ga.TOKEN_SERVICE, "real@x.com")] = "{}"
        with self.assertRaises(SystemExit) as stop:
            ga.signed_in()
        self.assertNotIn("real@x.com", str(stop.exception))

    def test_first_login_pins_and_second_does_not_switch(self):
        self.sign_in("real@x.com"); self.sign_in("demo@x.com"); self.sign_in("demo@x.com", "act")
        self.assertEqual(ga.signed_in(), "real@x.com")
        self.assertEqual(ga.ACCOUNT_FILE.stat().st_mode & 0o777, 0o600)
        with mock.patch("builtins.print"):
            ga.use("demo@x.com")
        self.assertEqual(ga.signed_in(), "demo@x.com")

    def test_use_needs_a_saved_login(self):
        with self.assertRaises(SystemExit):
            ga.use("nobody@x.com")
        self.assertIsNone(ga.pinned_account())

    def test_damaged_pin_is_not_used(self):
        ga.pin_account("real@x.com")
        for damaged in (b"-a x\nevil", b"\xff\xfe"):
            ga.ACCOUNT_FILE.write_bytes(damaged)
            with self.assertRaises(SystemExit):
                ga.signed_in()
            self.sign_in("demo@x.com")   # must not slip in as a "first login"
            self.assertIsNone(ga.pinned_account())


class GoogleAuthTest(unittest.TestCase):
    def test_pkce_challenge_is_s256_of_verifier(self):
        verifier, challenge = ga.pkce_pair()
        expected = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
        self.assertEqual(challenge, expected)
        self.assertTrue(43 <= len(verifier) <= 128)

    def test_auth_link_asks_for_one_scope_offline(self):
        query = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(
            ga.auth_link("http://127.0.0.1:5555", ga.SCOPES["readonly"], "c", "s")).query))
        self.assertEqual(query["scope"], ga.SCOPES["readonly"])
        self.assertEqual(query["code_challenge_method"], "S256")
        self.assertEqual(query["access_type"], "offline")

    def test_keychain_secret_stays_out_of_argv(self):
        with mock.patch.object(ga.subprocess, "run") as run, mock.patch.object(ga, "keychain_get", return_value="s3cret"):
            ga.keychain_set("svc", "me@example.com", "s3cret")
        argv, kwargs = run.call_args.args[0], run.call_args.kwargs
        self.assertNotIn("s3cret", " ".join(argv))
        self.assertIn(b"s3cret".hex(), kwargs["input"])

    def test_keychain_refuses_option_injection(self):
        for account in ("me@example.com\t-A", "me@example.com\r-A", "-A", "a'b", "a b"):
            with mock.patch.object(ga.subprocess, "run") as run, self.assertRaises(ValueError):
                ga.keychain_set("svc", account, "v")
            run.assert_not_called()

    def callback(self, query):
        server = HTTPServer(("127.0.0.1", 0), ga.Callback)
        url = f"http://127.0.0.1:{server.server_port}/?{query}"
        threading.Thread(target=lambda: urllib.request.urlopen(url, timeout=5).read(), daemon=True).start()
        try:
            return ga.wait_for_code(server, "good")
        finally:
            server.server_close()

    def test_loopback_returns_code(self):
        self.assertEqual(self.callback("code=abc&state=good"), "abc")

    def test_loopback_rejects_wrong_state(self):
        with self.assertRaises(SystemExit):
            self.callback("code=abc&state=evil")

    def test_loopback_reports_denial(self):
        with self.assertRaises(SystemExit):
            self.callback("error=access_denied&state=good")


class GmailHeadersTest(unittest.TestCase):
    FIELDS = ["From", "Subject", "Date"]

    def msg(self, mid, ms_time, subject):
        return {"id": mid, "internalDate": str(ms_time),
                "payload": {"headers": [{"name": "subject", "value": subject}, {"name": "From", "value": "a@b.com"}]}}

    def test_header_map_ignores_case_and_fills_missing(self):
        got = ga.header_map(self.msg("1", 0, "hi"), self.FIELDS)
        self.assertEqual(got, {"From": "a@b.com", "Subject": "hi", "Date": ""})

    def test_stops_at_first_page_older_than_cutoff(self):
        store = {"1": self.msg("1", 300, "new"), "2": self.msg("2", 50, "old"), "3": self.msg("3", 10, "older")}
        pages = {None: (["1", "2"], "p2"), "p2": (["3"], "p3"), "p3": (["never"], None)}
        calls = []

        def fake(token, path, params):
            calls.append(path)
            if path == "messages":
                ids, nxt = pages[params.get("pageToken")]
                return {"messages": [{"id": i} for i in ids], "nextPageToken": nxt}
            return store[path.split("/")[1]]

        with mock.patch.object(ga, "access_token", return_value="t"), mock.patch.object(ga, "gmail_json", fake):
            got = [h["Subject"] for page in ga.message_headers("x@gmail.com", 100, self.FIELDS) for h in page]
        self.assertEqual(got, ["new"])
        self.assertNotIn("messages/never", calls)

    def test_account_map_reads_gmail_headers(self):
        import accounts
        from email.header import Header
        headers = {"From": "Shop <no-reply@shop.co.kr>", "Subject": Header("휴면 계정 전환 안내", "utf-8").encode(),
                   "Date": "Mon, 01 Jan 2024 10:00:00 +0900"}
        with mock.patch.object(ga, "message_headers", return_value=iter([[headers]])):
            total, events = accounts.scan_gmail("x@gmail.com", 12)
        self.assertEqual((total, events[0]["domain"], events[0]["kind"]), (1, "shop.co.kr", "dormant"))


class MoneyScanGmailTest(unittest.TestCase):
    RAW = ("From: Netflix <info@netflix.com>\r\nSubject: Refund processed\r\n"
           "Date: Mon, 01 Jan 2024 10:00:00 +0900\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
           "We refunded 12,000원 to your card.").encode()

    def test_only_candidates_are_fetched_in_full(self):
        import mailscan
        page = [{"Subject": "Refund processed", "id": "a"}, {"Subject": "Weekly news", "id": "b"}]
        fetched = []

        def fake_raw(address, ids):
            fetched.extend(ids)
            return iter([self.RAW])

        with mock.patch.object(ga, "message_headers", return_value=iter([page])), \
             mock.patch.object(ga, "raw_messages", fake_raw):
            total, items = mailscan.scan_gmail("x@gmail.com", 12)
        self.assertEqual((total, fetched), (2, ["a"]))
        self.assertEqual((items[0]["category"], items[0]["sender"]), ("refund", "info@netflix.com"))
        self.assertIsNotNone(items[0]["amount"])

    def test_metadata_token_is_refused_with_relogin_hint(self):
        import mailscan
        with mock.patch.object(ga, "token_scope", return_value="metadata"), self.assertRaises(SystemExit) as stop:
            mailscan.collect("x@gmail.com", 12)
        self.assertIn("다시 로그인", str(stop.exception))

    def test_old_metadata_token_is_refused_everywhere(self):
        saved = json.dumps({"refresh": "r", "scope": "metadata"})
        with mock.patch.object(ga, "keychain_get", return_value=saved), mock.patch.object(ga, "post_token") as post, \
             self.assertRaises(SystemExit) as stop:
            ga.access_token("x@gmail.com")
        post.assert_not_called()
        self.assertIn("로그인", str(stop.exception))   # watch.py reads this word as "signed out": tells the user once, pauses

    def test_metadata_scope_is_no_longer_offered(self):
        self.assertEqual(set(ga.SCOPES), {"readonly", "act"})
        self.assertNotIn("gmail.metadata", " ".join(ga.SCOPES.values()))

    def test_raw_messages_decodes_base64url(self):
        raw = base64.urlsafe_b64encode(self.RAW).decode()
        with mock.patch.object(ga, "access_token", return_value="t"), \
             mock.patch.object(ga, "gmail_json", return_value={"raw": raw}):
            self.assertEqual(list(ga.raw_messages("x@gmail.com", ["a"])), [self.RAW])


class RetryTest(unittest.TestCase):
    def err(self, code, reason):
        import io, json, urllib.error
        body = io.BytesIO(json.dumps({"error": {"errors": [{"reason": reason}]}}).encode())
        return urllib.error.HTTPError("u", code, "x", {}, body)

    def test_rate_limit_403_is_retried_but_permission_403_is_not(self):
        self.assertTrue(ga.retryable(self.err(403, "rateLimitExceeded")))
        self.assertFalse(ga.retryable(self.err(403, "insufficientPermissions")))
        self.assertTrue(ga.retryable(self.err(429, "")))


if __name__ == "__main__":
    unittest.main()
