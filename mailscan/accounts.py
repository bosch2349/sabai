#!/usr/bin/env python3
"""내 계정 지도: 메일 제목·발신자만 읽어(본문 X) 내가 가입한 서비스 목록과 정리 후보를 만든다. 읽기 전용."""
import argparse, os, re
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from email.utils import parseaddr, parsedate_to_datetime

import google_auth as ga
import mailscan as ms

SIGNALS = {   # 제목 패턴 → 신호. 위에서부터 먼저 맞는 것
    "dormant": r"휴면|장기\s*미(사용|이용)|분리\s*보관|inactive account|account.{0,20}(deactivat|dormant)",
    "privacy_notice": r"개인\s*정보.{0,10}(이용\s*내역|이용내역|처리\s*현황|통지)",
    "annual_fee": r"연회비|annual fee",
    "statement": r"명세서|청구서|이용\s*대금|결제\s*(예정|대금)|이용\s*내역\s*안내|승인\s*내역|입출금|거래\s*내역|statement",
    "signup": r"가입.{0,6}(완료|환영|축하)|환영합니다|welcome to|thanks for (signing|joining)|confirm your (email|account)|verify your (email|account)",
    "security": r"비밀번호|password|로그인|log.?in|sign.?in|인증\s*(번호|코드)|verification code|보안\s*(알림|경고)|security alert|새로운\s*기기|new device",
    "terms": r"약관|terms of (service|use)|privacy policy|개인정보\s*처리\s*방침",
}
AD = re.compile(r"\(광고\)|\[광고\]|^광고", re.I)
LABELS = {"statement": "명세서·거래", "annual_fee": "연회비", "signup": "가입", "security": "로그인·보안", "terms": "약관", "privacy_notice": "개인정보 통지", "dormant": "휴면 예정"}
STALE_DAYS = 730
FINANCE = [   # (종류, 발신자 이름·도메인에서 찾을 단서) — 번호는 절대 뽑지 않는다
    ("카드", r"카드|card"),
    ("증권", r"증권|투자증권|securities|invest"),
    ("보험", r"보험|생명|화재|손해|insurance|life"),
    ("은행", r"은행|뱅크|bank|kbstar|wooribank|hanabank|shinhan\.com|nonghyup|ibk\.co|kfcc|cu\.co\.kr|epostbank"),
    ("간편결제", r"페이|pay(pal|co)?\b|toss|kakaopay|naverpay|payco"),
]
FINANCE_ADVICE = {
    "dormant": "휴면 예정 — 잔액·포인트 확인 후 해지 검토",
    "annual_fee": "연회비 안내 받음 — 실제로 쓰는지 확인",
    "stale": "2년+ 소식 없음 — 잔액·포인트 확인 후 해지 검토",
}
OFFICIAL_LOOKUP = "금융결제원 '어카운트인포'(계좌·카드 통합 조회, 공식 서비스)에서 내 명의 계좌·카드 전체를 직접 확인할 수 있습니다."
SECOND_LEVEL = {"co", "or", "go", "ne", "ac", "com", "net", "org", "pe", "re"}


def signal(subject):
    if AD.search(subject):
        return None
    lowered = subject.lower()
    return next((name for name, pattern in SIGNALS.items() if re.search(pattern, lowered)), None)


def service_domain(address):
    host = address.rsplit("@", 1)[-1].lower().strip(">")
    parts = host.split(".")
    keep = 3 if len(parts) >= 3 and len(parts[-1]) == 2 and parts[-2] in SECOND_LEVEL else 2
    return ".".join(parts[-keep:])


def to_event(headers):
    subject = ms.decode(headers["Subject"])
    kind = signal(subject)
    if not kind:
        return None
    try:
        date = parsedate_to_datetime(headers["Date"]).astimezone(timezone.utc)
    except (TypeError, ValueError):
        return None
    name, address = parseaddr(ms.decode(headers["From"]))
    return {"domain": service_domain(address), "name": name or address, "kind": kind, "date": date}


def build_map(events, now):
    by_domain = defaultdict(list)
    for event in events:
        by_domain[event["domain"]].append(event)
    rows = [summarize(domain, group, now) for domain, group in by_domain.items()]
    return sorted(rows, key=lambda r: (r["advice"] == "유지", r["last"]))


def summarize(domain, group, now):
    names = defaultdict(int)
    for event in group:
        names[event["name"]] += 1
    kinds = {e["kind"] for e in group}
    last = max(e["date"] for e in group)
    service = max(names, key=names.get)
    finance = finance_type(service, domain)
    stale = now - last > timedelta(days=STALE_DAYS)
    advice = finance_advice(kinds, stale) if finance else (
        "탈퇴 검토 (휴면 예정)" if "dormant" in kinds else "탈퇴 검토 (2년+ 소식 없음)" if stale else "유지")
    return {"service": service, "domain": domain, "first": min(e["date"] for e in group), "finance": finance,
            "last": last, "kinds": kinds, "count": len(group), "advice": advice}


def finance_type(name, domain):
    text = f"{name} {domain}".lower()
    return next((kind for kind, pattern in FINANCE if re.search(pattern, text)), None)


def finance_advice(kinds, stale):
    key = "dormant" if "dormant" in kinds else "annual_fee" if "annual_fee" in kinds else "stale" if stale else None
    return FINANCE_ADVICE.get(key, "유지")


def scan_accounts(conn, months):
    since = (datetime.now() - timedelta(days=30 * months)).strftime("%d-%b-%Y")
    _, data = conn.search(None, "SINCE", since)
    ids = data[0].split()
    headers = ms.fetch(conn, "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])", ids)
    return len(ids), [e for e in (to_event(h) for _, h in headers) if e]


def scan_gmail(account, months):
    since = datetime.now(timezone.utc) - timedelta(days=30 * months)
    headers = []
    for page in ga.message_headers(account, int(since.timestamp() * 1000), ["From", "Subject", "Date"]):
        headers += page
        print(f"\r확인 중… {len(headers)}통", end="", flush=True)
    print()
    return len(headers), [e for e in map(to_event, headers) if e]


def collect(account, months):
    if ga.has_token(account):
        return scan_gmail(account, months), "Google 로그인(Gmail API)"
    conn = ms.connect(account)
    try:
        return scan_accounts(conn, months), "IMAP"
    finally:
        conn.logout()


def table(rows, first_col):
    head = [f"| {first_col} | 추천 | 서비스 | 도메인 | 처음 | 마지막 | 신호 | 메일 수 |", "|---|---|---|---|---|---|---|---|"]
    return head + [f"| {r['finance'] or '-'} | {r['advice']} | {r['service']} | {r['domain']} | {r['first']:%Y-%m} | "
                   f"{r['last']:%Y-%m} | {', '.join(LABELS[k] for k in sorted(r['kinds']))} | {r['count']} |" for r in rows]


def report(account, total, rows):
    review = [r for r in rows if r["advice"] != "유지"]
    money = [r for r in rows if r["finance"]]
    lines = [f"# 내 계정 지도 — {account}", f"생성: {datetime.now():%Y-%m-%d %H:%M}, 확인한 메일 {total}통(제목·발신자만), "
             f"서비스 {len(rows)}곳(금융 {len(money)}곳), 정리 후보 {len(review)}곳", "",
             f"## 금융 — 은행·카드·증권·보험·간편결제 ({len(money)})", "계좌번호·카드번호는 읽거나 저장하지 않습니다. " + OFFICIAL_LOOKUP, ""]
    lines += table(money, "종류")
    lines += ["", f"## 일반 서비스 ({len(rows) - len(money)})", ""] + table([r for r in rows if not r["finance"]], "-")
    lines += ["", "> 메일로 추정한 목록입니다. 메일을 받지 않는 계정은 빠질 수 있고, 같은 회사의 여러 서비스는 하나로 묶일 수 있습니다."]
    return "\n".join(lines) + "\n"


def run(account, months):
    (total, events), via = collect(account, months)
    rows = build_map(events, datetime.now(timezone.utc))
    path = ms.save(account, report(account, total, rows)).rename(
        ms.DATA_DIR / "mailscan" / f"accounts_{account.replace('@', '_at_')}_{datetime.now():%Y-%m-%d_%H%M%S}.md")
    review = sum(r["advice"] != "유지" for r in rows)
    money = sum(bool(r["finance"]) for r in rows)
    print(f"[{via}] 확인한 메일 {total}통 · 서비스 {len(rows)}곳(금융 {money}곳) · 정리 후보 {review}곳")
    print(f"결과 파일(이 맥에만 저장): {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="내 계정 지도 (메일 제목·발신자만, 읽기 전용)")
    parser.add_argument("account")
    parser.add_argument("--months", type=int, default=120, help="몇 달 전까지 볼지 (기본 120 = 10년)")
    args = parser.parse_args()
    run(args.account, args.months)
