"""Sign in with Google for Sabai: OAuth 2.0 for installed apps (PKCE + loopback redirect).

The refresh token lives in the macOS Keychain; nothing is written to disk; the console shows
only the signed-in address and a message count.
    python3 google_auth.py login [--scope readonly|act]
    python3 google_auth.py check <address>
    python3 google_auth.py use <address>      # switch this data folder to another signed-in account
"""
import argparse, base64, re, hashlib, json, os, secrets, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request, webbrowser
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

CLIENT_ID = "761372722716-ava4hdn3k56d38j1n7q27eogsr97c4fv.apps.googleusercontent.com"  # public by design
SECRET_SERVICE = "Sabai-Google-OAuth"   # Google calls a desktop client's secret non-confidential, but we keep it off disk anyway
TOKEN_SERVICE = "Sabai-Google-Token"
ACT_SERVICE = "Sabai-Google-Act"   # write scopes kept apart so the read token and its account lookup stay as they are
AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me/"
PROFILE_URL = GMAIL + "profile"
WORKERS = 6
REQUESTS_PER_SEC = 40   # Gmail: 15,000 units/min per user, a message read costs 5 → 50/s ceiling
RATE_REASONS = {"rateLimitExceeded", "userRateLimitExceeded"}  # Gmail sends these as 403, not 429
# gmail.metadata was dropped (2026-12-11): it blocks search (q=) and bodies, so most features failed with it,
# and Google review asks why both would be needed. Tokens saved with it are refused in access_token.
SCOPES = {"readonly": "https://www.googleapis.com/auth/gmail.readonly",
          # drafts (never sent by Sabai) + calendar events; gmail.compose cannot read mail, so replies still use readonly
          "act": "https://www.googleapis.com/auth/gmail.compose https://www.googleapis.com/auth/calendar.events.owned"}
LOGIN_TIMEOUT = 300
DATA_DIR = Path(os.environ.get("UA_DATA_DIR", Path.home() / "Library/Application Support/UniversalAssistant"))
ACCOUNT_FILE = DATA_DIR / "google_account"   # sabai_ask.swift reads it too
PLAIN = r"[A-Za-z0-9._@+][A-Za-z0-9._@+-]*"


def keychain_get(service, account):
    result = subprocess.run(["security", "find-generic-password", "-s", service, "-a", account, "-w"],
                            capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def keychain_set(service, account, value):
    # the secret goes in on stdin (security -i), hex-encoded so no quoting, never in argv where `ps` could see it
    if not all(re.fullmatch(PLAIN, x) for x in (service, account)):
        raise ValueError("keychain service/account must be plain")   # they share a command line with -X
    command = f"add-generic-password -U -s {service} -a {account} -X {value.encode().hex()}\n"
    subprocess.run(["security", "-i"], input=command, text=True, capture_output=True, check=True)
    if keychain_get(service, account) != value:   # security -i exits 0 even when a command inside it fails
        sys.exit("키체인 저장에 실패했습니다.")


def pinned_account():
    try:
        address = ACCOUNT_FILE.read_text(encoding="utf-8").strip()
    except (OSError, UnicodeDecodeError):
        return None
    return address if re.fullmatch(PLAIN, address) else None


def pin_account(address):
    if not re.fullmatch(PLAIN, address):
        sys.exit("계정 주소 형식이 아닙니다.")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    fresh = ACCOUNT_FILE.with_suffix(".tmp")
    fresh.unlink(missing_ok=True)
    with open(os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as out:
        out.write(address)
    fresh.replace(ACCOUNT_FILE)


def signed_in():
    """The one account this data folder uses. Never guessed from the Keychain: with two accounts signed in,
    a guess could show real mail in a demo, or point the mail watch at the wrong mailbox."""
    address = pinned_account()
    if not address:   # no address in the message: errors reach the model
        sys.exit("Google 로그인이 없습니다. 먼저: python3 google_auth.py login (이미 로그인했다면: python3 google_auth.py use <주소>)")
    return address


def use(address):
    if not has_token(address):
        sys.exit("이 주소로 저장된 로그인이 없습니다. 먼저: python3 google_auth.py login")
    pin_account(address)
    print(f"이제 이 계정을 씁니다: {address}")


def pkce_pair():
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return verifier, challenge


def auth_link(redirect_uri, scope, challenge, state):
    query = {"client_id": CLIENT_ID, "redirect_uri": redirect_uri, "response_type": "code", "scope": scope,
             "code_challenge": challenge, "code_challenge_method": "S256", "state": state,
             "access_type": "offline", "prompt": "consent select_account"}
    return AUTH_URL + "?" + urllib.parse.urlencode(query)


class Callback(BaseHTTPRequestHandler):
    params = {}

    def do_GET(self):
        Callback.params = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(self.path).query))
        ok = "code" in Callback.params
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(("<h2>Sabai: 로그인 완료. 이 창을 닫으세요.</h2>" if ok
                          else "<h2>Sabai: 로그인이 취소되었습니다.</h2>").encode())

    def log_message(self, *args):
        pass  # keep the code out of the console


def wait_for_code(server, state):
    server.timeout = LOGIN_TIMEOUT
    Callback.params = {}
    while not Callback.params:
        server.handle_request()
        if not Callback.params:
            sys.exit("시간 초과: 로그인 창에서 응답이 없었습니다.")
    if Callback.params.get("state") != state:
        sys.exit("보안 확인 실패(state 불일치). 다시 시도하세요.")
    if "code" not in Callback.params:
        sys.exit(f"로그인 거부됨: {Callback.params.get('error', 'unknown')}")
    return Callback.params["code"]


def post_token(fields):
    secret = keychain_get(SECRET_SERVICE, CLIENT_ID)
    if not secret:
        sys.exit(f"키체인에 OAuth 클라이언트 보안 비밀번호가 없습니다 ({SECRET_SERVICE}).")
    body = urllib.parse.urlencode({"client_id": CLIENT_ID, "client_secret": secret, **fields}).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(TOKEN_URL, data=body), timeout=30) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        sys.exit(f"토큰 요청 실패: {err.code} {json.load(err).get('error', '')}")


def profile(access_token):
    req = urllib.request.Request(PROFILE_URL, headers={"Authorization": f"Bearer {access_token}"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


NOTICE = {   # shown before every sign-in (Google requires an in-product privacy notice)
    "readonly": "메일을 읽어 결제·체험 종료·가격 변경을 찾고, 새 메일을 30분마다 확인해 알리며, 아침 브리핑과 요청한 요약을 만듭니다. 메일을 바꾸거나 지우지 않습니다.",
    "act": "요청하고 승인한 답장 초안만 Gmail 임시보관함에 저장하고(보내지 않음), 내 캘린더에 일정을 보고 추가합니다. 되돌릴 수 있습니다.",
}
PRIVACY_NOTICE = ("모든 처리는 이 Mac 안에서 합니다. 메일·일정과 로그인 정보는 개발자 서버로 가지 않고, 토큰은 키체인에 저장합니다. "
                  "외부 AI를 연결했다면 Google 데이터를 보내기 전에 매번 묻습니다. 자세히: https://sabainow.com/privacy")


def login(scope_name):
    print(f"[Sabai] {NOTICE[scope_name]}\n{PRIVACY_NOTICE}\n")
    verifier, challenge = pkce_pair()
    state = secrets.token_urlsafe(16)
    server = HTTPServer(("127.0.0.1", 0), Callback)
    redirect_uri = f"http://127.0.0.1:{server.server_port}"
    link = auth_link(redirect_uri, SCOPES[scope_name], challenge, state)
    print("브라우저에서 Google 로그인 창을 엽니다. 안 열리면 이 주소를 여세요:\n" + link)
    webbrowser.open(link)
    code = wait_for_code(server, state)
    server.server_close()
    tokens = post_token({"code": code, "code_verifier": verifier, "grant_type": "authorization_code",
                         "redirect_uri": redirect_uri})
    if "refresh_token" not in tokens:
        sys.exit("refresh token을 받지 못했습니다. 다시 로그인하세요.")
    me = profile(tokens["access_token"])
    service = ACT_SERVICE if scope_name == "act" else TOKEN_SERVICE
    keychain_set(service, me["emailAddress"], json.dumps({"refresh": tokens["refresh_token"], "scope": scope_name}))
    print(f"로그인 완료: {me['emailAddress']} (권한: {scope_name}, 메일 {me['messagesTotal']:,}통)")
    if not ACCOUNT_FILE.exists():   # a damaged pin is not "first login": say so below instead of switching silently
        pin_account(me["emailAddress"])
    elif pinned_account() != me["emailAddress"]:
        current = pinned_account() or "(고정 파일 손상 — 계정 없음)"
        print(f"주의: Sabai는 계속 {current} 계정을 씁니다. 바꾸려면: python3 google_auth.py use {me['emailAddress']}")


def access_token(address, service=TOKEN_SERVICE):
    saved = keychain_get(service, address)
    if not saved:
        scope = " --scope act" if service == ACT_SERVICE else ""
        sys.exit(f"로그인 정보가 없습니다. 먼저 실행: python3 google_auth.py login{scope}")   # no address: errors reach the model
    saved = json.loads(saved)
    if saved.get("scope") == "metadata":
        sys.exit("예전 “제목만”(gmail.metadata) 권한 로그인입니다. 이 권한은 더 쓰지 않습니다. 다시 로그인하세요:\n  python3 google_auth.py login")
    return post_token({"refresh_token": saved["refresh"], "grant_type": "refresh_token"})["access_token"]


def has_token(address):
    return keychain_get(TOKEN_SERVICE, address) is not None


def token_scope(address):
    saved = keychain_get(TOKEN_SERVICE, address)
    return json.loads(saved)["scope"] if saved else None


class Throttle:
    def __init__(self, per_sec):
        self.gap, self.next, self.lock = 1 / per_sec, 0.0, threading.Lock()

    def wait(self):
        with self.lock:
            now = time.monotonic()
            self.next = max(self.next, now) + self.gap
            delay = self.next - self.gap - now
        if delay > 0:
            time.sleep(delay)


THROTTLE = Throttle(REQUESTS_PER_SEC)


def retryable(err):
    if err.code in (429, 500, 503):
        return True
    try:
        reasons = {e.get("reason") for e in json.load(err)["error"].get("errors", [])}
    except (ValueError, KeyError):
        return False
    return err.code == 403 and bool(reasons & RATE_REASONS)


def gmail_json(token, path, params, tries=7):
    url = GMAIL + path + "?" + urllib.parse.urlencode(params, doseq=True)
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    for attempt in range(tries):
        THROTTLE.wait()
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.load(resp)
        except urllib.error.HTTPError as err:
            if attempt == tries - 1 or not retryable(err):
                raise
            time.sleep(min(2 ** attempt, 30))


def header_map(message, fields):
    found = {h["name"].lower(): h["value"] for h in message.get("payload", {}).get("headers", [])}
    return {field: found.get(field.lower(), "") for field in fields}


def message_headers(address, since_ms, fields):
    """Yield header dicts page by page, newest first, until a page holds nothing newer than since_ms.
    No q= date filter: kept from the gmail.metadata days; the newest-first page walk stops at since_ms anyway."""
    # ponytail: one access token per scan (valid ~1h); refresh mid-scan if huge mailboxes time out
    token, page = access_token(address), None
    params = {"format": "metadata", "metadataHeaders": fields}
    with ThreadPoolExecutor(WORKERS) as pool:
        while True:
            listing = gmail_json(token, "messages", {"maxResults": 500, **({"pageToken": page} if page else {})})
            ids = [m["id"] for m in listing.get("messages", [])]
            messages = pool.map(lambda i: gmail_json(token, f"messages/{i}", params), ids)
            recent = [m for m in messages if int(m.get("internalDate", 0)) >= since_ms]
            yield [{**header_map(m, fields), "id": m["id"]} for m in recent]
            page = listing.get("nextPageToken")
            if not page or not recent:
                return


def raw_messages(address, ids):
    """Yield full RFC 822 bytes for each id (readonly scope)."""
    # ponytail: whole message incl. attachments; add a size cap if mailboxes with huge mails slow this down
    token = access_token(address)
    with ThreadPoolExecutor(WORKERS) as pool:
        for message in pool.map(lambda i: gmail_json(token, f"messages/{i}", {"format": "raw"}), ids):
            yield base64.urlsafe_b64decode(message["raw"])


def main():
    parser = argparse.ArgumentParser(description="Sabai: Google 로그인")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("login").add_argument("--scope", choices=SCOPES, default="readonly")
    sub.add_parser("check").add_argument("address")
    sub.add_parser("use").add_argument("address")
    args = parser.parse_args()
    if args.command == "login":
        login(args.scope)
    elif args.command == "use":
        use(args.address)
    else:
        me = profile(access_token(args.address))
        print(f"연결 정상: {me['emailAddress']} (메일 {me['messagesTotal']:,}통)")


if __name__ == "__main__":
    main()
