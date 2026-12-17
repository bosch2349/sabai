#!/usr/bin/env python3
"""Read-only mailbox scan for subscriptions, trials, price changes, refunds and expiring points.

Opens mailboxes with EXAMINE and fetches with BODY.PEEK, so nothing is marked read, moved or deleted.
The password lives in the macOS Keychain; the report stays on this Mac; the console shows counts only.
"""
import argparse, email, imaplib, json, os, re, statistics, subprocess, sys, urllib.parse
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from email.header import decode_header, make_header
from email.utils import parseaddr, parsedate_to_datetime
from html import unescape
from pathlib import Path

import google_auth as ga

SERVERS = {"naver.com": "imap.naver.com", "gmail.com": "imap.gmail.com"}
KEYCHAIN_SERVICE = "app.universal-assistant.mailscan"
DATA_DIR = Path(os.environ.get("UA_DATA_DIR", Path.home() / "Library/Application Support/UniversalAssistant"))
BODY_BYTES = 60_000
LOGIN_HELP = {
    "naver.com": "확인: ① 네이버 메일 환경설정 > POP3/IMAP 설정 > IMAP/SMTP 사용 '사용함' "
                 "② 저장한 비밀번호가 일반 비밀번호가 아닌 '애플리케이션 비밀번호'인지 (다시 저장: login 명령)",
    "gmail.com": "확인: ① 2단계 인증 켜짐 ② 저장한 비밀번호가 16자리 '앱 비밀번호'인지 (다시 저장: login 명령)",
}

APPLE_HELPER = Path(__file__).with_name("fm_classify.swift")

CATEGORIES = {   # first match wins
    "trial_ending": r"(무료\s*)?체험.{0,12}(종료|만료)|trial.{0,20}(end|expir)",
    "price_change": r"(가격|요금|이용료).{0,6}(인상|변경)|price (increase|change)",
    "refund": r"환불|refund",
    "points_expiring": r"(포인트|마일리지|적립금|쿠폰).{0,12}(소멸|만료)|points?.{0,10}expir",
    "subscription": r"정기\s*결제|자동\s*결제|구독|멤버십|갱신|renew|subscription|membership",
    "receipt": r"결제\s*(완료|내역|확인|안내)|영수증|구매\s*내역|주문\s*(완료|확인)|청구서|receipt|invoice|your (order|payment)",
}
LABELS = {"subscription": "정기결제·구독", "trial_ending": "무료체험 종료", "price_change": "가격 변경",
          "refund": "환불", "points_expiring": "포인트·쿠폰 소멸", "receipt": "기타 결제"}
MANAGE = re.compile(r"해지|(구독|멤버십|자동\s*결제|정기\s*결제)\s*(관리|취소|해지|변경)|cancel|manage\s+(your\s+)?(subscription|membership|plan)", re.I)
NOT_MANAGE = re.compile(r"unsubscribe|수신\s*거부|광고", re.I)   # newsletter opt-outs are not subscription cancels
LINK = re.compile(r"""<a\s[^>]*href=["'](https://[^"'\s>]+)["'][^>]*>(.*?)</a>""", re.I | re.S)
KR_SECOND_LEVEL = {"co", "or", "ne", "go", "ac", "com", "net", "org"}
SPEND_NOTE = "메일에 적힌 금액 단순 합 — 같은 결제 메일이 2통이면 두 번 셈, 환불 미반영"
AMOUNT = re.compile(r"(?:₩|KRW)\s?([\d,]{3,})|([\d,]{3,})\s?원|(?:\$|USD\s?)(\d[\d,]*(?:\.\d{2})?)")


def decode(value):
    """Header text on one line: encoded CR/LF in a name or subject must not forge report lines."""
    try:
        text = str(make_header(decode_header(value or "")))
    except (UnicodeDecodeError, LookupError):
        text = value or ""
    return " ".join(text.split())


def classify(text):
    lowered = text.lower()
    return next((name for name, pattern in CATEGORIES.items() if re.search(pattern, lowered)), None)


def find_amount(text):
    # ponytail: first currency-looking number wins; a per-sender template parser would be more exact
    match = AMOUNT.search(text)
    if not match:
        return None
    won, won2, usd = match.groups()
    return f"${usd}" if usd else f"{(won or won2)}원"


def base_domain(host):
    parts = host.lower().rstrip(".").split(".")
    keep = 3 if len(parts) >= 3 and len(parts[-1]) == 2 and parts[-2] in KR_SECOND_LEVEL else 2
    return ".".join(parts[-keep:])


def manage_link(msg, sender):
    """Subscription management/cancel link in the mail, only https on the sender's own domain (no phishing or trackers)."""
    html = next((p for p in msg.walk() if p.get_content_type() == "text/html"), None)
    if html is None or "@" not in sender:
        return None
    payload = html.get_payload(decode=True) or b""
    try:
        raw = payload.decode(html.get_content_charset() or "utf-8", errors="replace")
    except LookupError:   # unknown charset in one mail must not stop the scan
        raw = payload.decode("utf-8", errors="replace")
    origin = sender.rsplit("@", 1)[-1].lower().rstrip(".>")
    for url, label in LINK.findall(raw):
        url, text = unescape(url), unescape(re.sub(r"<[^>]+>", " ", label))
        # Plain host only: no whitespace/controls (forged report lines), no backslash or userinfo,
        # which browsers and urllib read differently (https://evil.example\@netflix.com goes to evil.example).
        plain = re.match(r"https://([a-z0-9.-]+)(?:[/?#]|$)", url, re.I)
        if not plain or re.search(r"[\s\x00-\x1f\x7f\\]", url):
            continue
        host = plain.group(1).lower()
        if MANAGE.search(text) and not NOT_MANAGE.search(text) and same_site(host, origin):
            return url
    return None


def same_site(host, origin):
    """Sender's own host, its parents down to the base domain, or its subdomains — never siblings (not even www.),
    so mail from vendor.github.io cannot vouch for evil.github.io or www.github.io."""
    labels = origin.split(".")
    parents = {".".join(labels[i:]) for i in range(len(labels) - len(base_domain(origin).split(".")) + 1)}
    return host in parents or host.endswith("." + origin)


def money(amount):
    """'12,000원' -> ('원', 12000); '$12.99' -> ('$', Decimal('12.99')); None when absent."""
    if not amount:
        return None
    try:
        if amount.startswith("$"):
            return "$", Decimal(amount[1:].replace(",", ""))
        return "원", int(amount[:-1].replace(",", ""))
    except (ValueError, ArithmeticError):   # e.g. "KRW ,,," matches the loose amount pattern
        return None


def spending(items, key):
    totals = defaultdict(lambda: defaultdict(int))
    for item in items:
        paid = item["category"] in ("subscription", "receipt") and money(item["amount"])
        if paid:
            totals[key(item)][paid[0]] += paid[1]
    return totals


def spend_cells(total):
    won = f"{total['원']:,}원" if "원" in total else "-"
    usd = f"${total['$']:,.2f}" if "$" in total else "-"
    return f"{won} | {usd}"


def manage_links(items):
    links = {}
    for item in sorted(items, key=lambda i: i["date"]):   # latest mail wins
        if item.get("link"):
            links[item["sender"]] = (item["sender"].rsplit("@", 1)[-1], item["link"])   # domain, not the spoofable display name
    return sorted(links.values())


def body_text(msg):
    parts = [p for p in msg.walk() if p.get_content_maintype() == "text"]
    part = next((p for p in parts if p.get_content_subtype() == "plain"), parts[0] if parts else None)
    if part is None:
        return ""
    raw = part.get_payload(decode=True) or b""
    try:
        text = raw.decode(part.get_content_charset() or "utf-8", errors="replace")
    except LookupError:   # unknown charset name in one mail
        text = raw.decode("utf-8", errors="replace")
    if part.get_content_subtype() == "html":
        text = unescape(re.sub(r"<[^>]+>", " ", re.sub(r"(?is)<(script|style).*?</\1>", " ", text)))
    return re.sub(r"\s+", " ", text)


def cadence(dates):
    if len(dates) < 2:
        return None
    gaps = [(b - a).days for a, b in zip(sorted(dates), sorted(dates)[1:])]
    gap = statistics.median(gaps)
    for name, low, high in (("주간", 6, 8), ("월간", 25, 35), ("연간", 350, 380)):
        if low <= gap <= high:
            return name
    return None


def keychain_password(account):
    result = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", account, "-w"],
                            capture_output=True, text=True)
    if result.returncode:
        sys.exit(f"키체인에 {account} 비밀번호가 없습니다. 먼저 실행: python3 mailscan.py login {account}")
    return result.stdout.strip()


def login(account):
    # -w as the last option makes `security` prompt, so the password never appears in argv or shell history
    subprocess.run(["security", "add-generic-password", "-U", "-s", KEYCHAIN_SERVICE, "-a", account, "-w"], check=True)
    print(f"저장됨: {account} (키체인 서비스 {KEYCHAIN_SERVICE})")


def pick_mailbox(conn):
    """Gmail keeps archived mail out of INBOX; its \\All folder holds everything."""
    _, folders = conn.list()
    for line in folders or []:
        decoded = line.decode(errors="replace")
        if "\\All" in decoded:
            return decoded.split(' "/" ', 1)[-1]
    return "INBOX"


def connect(account):
    domain = account.rsplit("@", 1)[-1].lower()
    if domain not in SERVERS:
        sys.exit(f"지원하지 않는 메일 도메인: {domain} (지원: {', '.join(SERVERS)})")
    conn = imaplib.IMAP4_SSL(SERVERS[domain], timeout=60)
    user = account.split("@")[0] if domain == "naver.com" else account   # Naver IMAP expects the bare ID
    try:
        conn.login(user, keychain_password(account))
    except imaplib.IMAP4.error as error:
        sys.exit(f"로그인 실패: {error}\n{LOGIN_HELP[domain]}")
    mailbox = pick_mailbox(conn)
    status, _ = conn.select(mailbox, readonly=True)   # EXAMINE: read-only
    if status != "OK":
        sys.exit(f"메일함을 열 수 없습니다: {mailbox}")
    return conn


def fetch(conn, spec, ids):
    for start in range(0, len(ids), 200):
        _, resp = conn.fetch(b",".join(ids[start:start + 200]), spec)
        for part in resp:
            if isinstance(part, tuple):
                yield part[0].split()[0], email.message_from_bytes(part[1])


def scan(conn, months):
    since = (datetime.now() - timedelta(days=30 * months)).strftime("%d-%b-%Y")
    _, data = conn.search(None, "SINCE", since)
    ids = data[0].split()
    headers = fetch(conn, "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])", ids)
    candidates = [num for num, h in headers if classify(decode(h["Subject"]))]
    items = [to_item(m) for _, m in fetch(conn, f"(BODY.PEEK[]<0.{BODY_BYTES}>)", candidates)]
    return len(ids), [i for i in items if i]


def scan_gmail(account, months):
    since_ms = int((datetime.now(timezone.utc) - timedelta(days=30 * months)).timestamp() * 1000)
    total, candidates = 0, []
    for page in ga.message_headers(account, since_ms, ["Subject"]):
        total += len(page)
        candidates += [h["id"] for h in page if classify(decode(h["Subject"]))]
        print(f"\r확인 중… {total}통 (후보 {len(candidates)})", end="", flush=True)
    print()
    items = [to_item(email.message_from_bytes(raw)) for raw in ga.raw_messages(account, candidates)]
    return total, [i for i in items if i]


def collect(account, months):
    scope = ga.token_scope(account)
    if scope == "readonly":
        return scan_gmail(account, months), "Google 로그인(Gmail API)"
    if scope:
        sys.exit("예전 “제목만”(gmail.metadata) 권한 로그인입니다. 이 권한은 더 쓰지 않습니다. 다시 로그인하세요:\n  python3 google_auth.py login")
    conn = connect(account)
    try:
        return scan(conn, months), "IMAP"
    finally:
        conn.logout()


def to_item(msg):
    subject = decode(msg["Subject"])
    category = classify(subject)
    if not category:
        return None
    try:
        date = parsedate_to_datetime(msg["Date"]).astimezone(timezone.utc)
    except (TypeError, ValueError):
        return None
    sender = parseaddr(decode(msg["From"]))
    body = body_text(msg)[:5000]
    amount = find_amount(subject) or find_amount(body)
    return {"category": category, "date": date, "sender": sender[1].lower(), "name": sender[0] or sender[1],
            "subject": subject, "amount": amount, "snippet": " ".join(body.split())[:300],
            "link": manage_link(msg, sender[1].lower())}


def refine_with_apple(items):
    """맥 내장 모델로 규칙 후보를 다시 분류한다. 광고 등(none)은 뺀다. 모델을 못 쓰면 규칙 결과 그대로."""
    if not items:
        return items, "규칙"
    lines = "\n".join(json.dumps({k: i[k] for k in ("subject", "sender", "snippet")}, ensure_ascii=False) for i in items)
    try:
        done = subprocess.run(["swift", str(APPLE_HELPER)], input=lines + "\n", capture_output=True, text=True, timeout=1800)
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(f"내장 모델 사용 불가({exc}) — 규칙 결과만 사용", file=sys.stderr)
        return items, "규칙"
    labels = done.stdout.split()
    if done.returncode != 0 or len(labels) != len(items):
        print(f"내장 모델 사용 불가({done.stderr.strip()[:200]}) — 규칙 결과만 사용", file=sys.stderr)
        return items, "규칙"
    for item, label in zip(items, labels):
        item["category"] = label if label in LABELS or label == "none" else item["category"]
    return [i for i in items if i["category"] != "none"], "규칙 + 맥 내장 모델"


def recurring(items):
    by_sender = defaultdict(list)
    for item in items:
        if item["category"] in ("subscription", "receipt"):
            by_sender[item["sender"]].append(item)
    rows = []
    for sender, group in by_sender.items():
        period = cadence([i["date"] for i in group])
        if period:
            last = max(group, key=lambda i: i["date"])
            rows.append((last["name"], sender, period, len(group), last["amount"] or "-", last["date"]))
    return sorted(rows, key=lambda r: r[5], reverse=True)


def report(account, total, items, method="규칙"):
    lines = [f"# 메일 점검 결과 — {account}", f"생성: {datetime.now():%Y-%m-%d %H:%M}, 확인한 메일 {total}통, 후보 {len(items)}통, 분류: {method}", "",
             "## 정기결제 추정 (같은 발신자 반복 결제)", "| 이름 | 발신 | 주기 | 횟수 | 최근 금액 | 최근 날짜 |", "|---|---|---|---|---|---|"]
    lines += [f"| {n} | {s} | {p} | {c} | {a} | {d:%Y-%m-%d} |" for n, s, p, c, a, d in recurring(items)]
    by_month = spending(items, lambda i: f"{i['date']:%Y-%m}")
    lines += ["", f"## 월별 결제 합계 ({SPEND_NOTE})", "| 월 | 원 | 달러 |", "|---|---|---|"]
    lines += [f"| {m} | {spend_cells(t)} |" for m, t in sorted(by_month.items(), reverse=True)]
    by_name = spending(items, lambda i: i["name"])
    lines += ["", f"## 서비스별 결제 합계 ({SPEND_NOTE})", "| 이름 | 원 | 달러 |", "|---|---|---|"]
    lines += [f"| {n} | {spend_cells(t)} |" for n, t in sorted(by_name.items(), key=lambda kv: (-kv[1].get("원", 0), -kv[1].get("$", 0)))]
    lines += ["", "## 해지·관리 링크 (메일 속 링크 중 보낸 회사 도메인의 https만)"]
    lines += [f"- {name} · {url}" for name, url in manage_links(items)]
    for category, label in LABELS.items():
        group = sorted((i for i in items if i["category"] == category), key=lambda i: i["date"], reverse=True)
        lines += ["", f"## {label} ({len(group)})"]
        lines += [f"- {i['date']:%Y-%m-%d} · {i['name']} · {i['subject']} · {i['amount'] or '금액 없음'}" for i in group]
    return "\n".join(lines) + "\n"


def save(account, text):
    out_dir = DATA_DIR / "mailscan"
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"report_{account.replace('@', '_at_')}_{datetime.now():%Y-%m-%d_%H%M%S}.md"
    path.write_text(text, encoding="utf-8")
    os.chmod(path, 0o600)
    return path


def run_scan(account, months, llm):
    (total, items), via = collect(account, months)
    method = "규칙"
    if llm == "apple":
        items, method = refine_with_apple(items)
    path = save(account, report(account, total, items, method))
    counts = defaultdict(int)
    for item in items:
        counts[LABELS[item["category"]]] += 1
    print(f"[{via}] 확인한 메일 {total}통 · 정기결제 추정 {len(recurring(items))}곳 · " +
          ", ".join(f"{k} {v}" for k, v in counts.items()))
    print(f"결과 파일(이 맥에만 저장): {path}")


def main():
    parser = argparse.ArgumentParser(description="메일 읽기 전용 점검: 구독·체험 종료·가격 변경·환불·포인트 소멸")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("login", help="앱 비밀번호를 키체인에 저장").add_argument("account")
    scan_cmd = sub.add_parser("scan", help="메일함 점검")
    scan_cmd.add_argument("account")
    scan_cmd.add_argument("--months", type=int, default=12)
    scan_cmd.add_argument("--llm", choices=["apple", "none"], default="apple", help="apple: 맥 내장 모델로 재분류(기본), none: 규칙만")
    args = parser.parse_args()
    login(args.account) if args.command == "login" else run_scan(args.account, args.months, args.llm)


if __name__ == "__main__":
    main()
