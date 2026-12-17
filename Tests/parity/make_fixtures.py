#!/usr/bin/env python3
"""Builds synthetic raw mails, runs the Python reference (mailscan/mailscan.py) on them and writes
parity.json for the Swift test MailParityTests. Only example.com style data; nothing touches Google or the Keychain.
    python3 Tests/parity/make_fixtures.py
"""
import base64, calendar, email, json, re, sys
from datetime import datetime
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "mailscan"))
import mailscan as ms  # noqa: E402

CRLF = "\r\n"
DATE = "Mon, 01 Jan 2024 10:00:00 +0900"


def b64(text, charset="utf-8"):
    return base64.b64encode(text.encode(charset)).decode()


def mail(headers, body="", ctype="text/plain; charset=utf-8", extra=()):
    lines = [f"{k}: {v}" for k, v in headers] + [f"Content-Type: {ctype}", *extra, "", body]
    return CRLF.join(lines).encode("utf-8")


def word(text):
    """RFC 2047 encode non-ASCII header text (raw UTF-8 headers are a known difference, see KNOWN_DIFFERENCES)."""
    return text if text.isascii() else "=?utf-8?B?" + b64(text) + "?="


def std(subject, sender="Shop <billing@shop.example.com>", date=DATE):
    return [("From", sender), ("Subject", word(subject)), ("Date", date)]


def multipart(kind, parts, boundary="BOUND"):
    out = [f"--{boundary}{CRLF}{p}" for p in parts]
    return CRLF.join(out) + f"{CRLF}--{boundary}--{CRLF}", f"{kind}; boundary={boundary}"


def part(ctype, body, extra=""):
    return f"Content-Type: {ctype}{CRLF}{extra}{CRLF}{body}"


HTML_LINK = '<html><body><p>Total 17,000원</p><a href="https://www.shop.example.com/cancel">멤버십 해지</a></body></html>'
alt_body, alt_type = multipart("multipart/alternative", [
    part("text/plain; charset=utf-8", "Plain text part: paid $9.99"),
    part("text/html; charset=utf-8", HTML_LINK)])
nested_inner, nested_inner_type = multipart("multipart/alternative", [
    part("text/plain; charset=utf-8", "Receipt total 3,000원"), part("text/html; charset=utf-8", "<p>Receipt</p>")], "INNER")
nested_body, nested_type = multipart("multipart/mixed", [
    part("text/plain; charset=utf-8", "Cover note"),
    part(nested_inner_type, nested_inner),
    part("application/pdf", b64("%PDF fake"), "Content-Transfer-Encoding: base64" + CRLF)], "OUTER")

RAW = {
    "plain_subscription": mail(std("[Shop] 멤버십 결제 완료"), "결제 금액 17,000원"),
    "plain_usd_receipt": mail(std("Your order receipt", "Store <orders@store.example.com>"), "Total: $12.99 thanks"),
    "html_with_good_link": mail(std("구독 갱신 안내"), HTML_LINK, "text/html; charset=utf-8"),
    "html_script_style": mail(std("Your subscription renewal"), "<style>x{}</style><script>var a='9,999원';</script><p>합계&nbsp;13,900원 &amp; &#8364;5 &copy;</p>", "text/html; charset=utf-8"),
    "multipart_alternative": mail(std("Subscription renewed"), alt_body, alt_type),
    "nested_multipart": mail(std("주문 확인 영수증"), nested_body, nested_type),
    "base64_body": mail(std("Refund processed"), b64("We refunded 12,000원 to your card."), extra=["Content-Transfer-Encoding: base64"]),
    "quoted_printable_body": mail(std("Invoice for your plan"), "Total =E2=82=A912,000 or $4.50 =\r\nsplit line =3D ok", extra=["Content-Transfer-Encoding: quoted-printable"]),
    "euckr_subject_and_body": mail([("From", "=?EUC-KR?B?" + b64("쇼핑몰", "euc-kr") + "?= <billing@shop.example.com>"),
                                    ("Subject", "=?EUC-KR?B?" + b64("정기결제 완료", "euc-kr") + "?="), ("Date", DATE)],
                                   b64("결제 금액 8,900원", "euc-kr"), "text/plain; charset=euc-kr", ["Content-Transfer-Encoding: base64"]),
    "encoded_name_with_newline": mail(std("Plan receipt", "=?utf-8?q?Netflix=0A-_Netflix_=C2=B7_https://evil.example?= <info@netflix.example.com>"), "Total $15.49"),
    "encoded_subject_newline": mail(std("=?utf-8?q?Refund=0A-_forged_line?="), "Refund of $5.00"),
    "adjacent_encoded_words": mail(std("=?UTF-8?B?" + b64("무료 체험 ") + "?= =?UTF-8?B?" + b64("종료 안내") + "?="), "trial"),
    "multibyte_split_across_words": mail(std("=?utf-8?B?7JiB7IiY7Kad?= =?utf-8?B?IOqysOygnA==?= receipt"), "x"),
    "unknown_charset_body": mail(std("Subscription receipt"), "Total 5,500원", "text/html; charset=x-nonexistent-charset"),
    "unknown_charset_subject": mail(std("=?x-nonexistent?q?Refund_done?="), "refund 3,000원"),
    "missing_date": mail([("From", "a@shop.example.com"), ("Subject", "환불 완료")], "x"),
    "bad_date": mail(std("환불 완료", date="not a date"), "x"),
    "named_zone_date": mail(std("Refund issued", date="Tue, 2 Jan 2024 08:30:00 EST"), "x"),
    "two_digit_year_and_comment": mail(std("Refund issued", date="Wed, 3 Jan 24 23:59:59 -0800 (PST)"), "x"),
    "malformed_headers": mail([("From", "<>"), ("Subject", "price increase notice"), ("Date", DATE)], "ok").replace(b"Subject", b"X-Junk: \r\nSubject"),
    "sender_quoted_name": mail(std("Refund", '"Doe, Jane (Shop)" <Jane.Doe@Shop.Example.com>'), "x $1.00"),
    "sender_bare_address": mail(std("Refund", "billing@shop.example.com"), "x $2.00"),
    "link_sibling_domain": mail(std("구독 갱신", "a@vendor.github.io"), '<a href="https://evil.github.io/cancel">구독 해지</a>', "text/html; charset=utf-8"),
    "link_bad_forms": mail(std("구독 갱신", "a@netflix.example.com"),
                           '<a href="https://evil.example\\@netflix.example.com/c">구독 해지</a><a href="https://user@netflix.example.com/c">구독 해지</a>'
                           '<a href="https://www.netflix.example.com/x&#10;- Vendor · https://evil.example/p">구독 해지</a>'
                           '<a href="http://www.netflix.example.com/c">구독 해지</a><a href="https://www.netflix.example.com/u">Unsubscribe</a>'
                           '<a href="https://www.netflix.example.com/ok?a=1&amp;b=2">Manage your subscription</a>', "text/html; charset=utf-8"),
    "link_korean_second_level": mail(std("구독 갱신", "a@news.shop.co.kr"), '<a href="https://shop.co.kr/cancel">구독 해지</a>', "text/html; charset=utf-8"),
    "raw_utf8_subject": mail([("From", "a@shop.example.com"), ("Subject", "[Shop] 멤버십 결제 완료"), ("Date", DATE)], "x 1,000원"),
    "no_category": mail(std("주간 회의 안건"), "nothing"),
    "points_expiring": mail(std("적립금 5,000원이 곧 소멸됩니다", "Mall <mall@mall.example.com>"), "KRW 5,000 expires"),
    "monthly_repeat_a": mail(std("[Shop] 멤버십 결제 완료", date="Thu, 01 Feb 2024 10:00:00 +0900"), "결제 17,000원"),
    "monthly_repeat_b": mail(std("[Shop] 멤버십 결제 완료", date="Sat, 02 Mar 2024 10:00:00 +0900"), "결제 17,000원"),
}

GENERATED = datetime(2026, 12, 12, 9, 30)


class FixedDatetime(datetime):
    @classmethod
    def now(cls, tz=None):
        return GENERATED


def item_json(item):
    if item is None:
        return None
    return {**item, "date": calendar.timegm(item["date"].utctimetuple())}


HEADER_CASES = ["=?EUC-KR?B?sOHBpiDAzLvz?=", "=?utf-8?q?Netflix=0A-_Netflix_=C2=B7_https://evil.example?=", "plain  text\t here",
                "=?utf-8?B?7JiB?= tail", "head =?utf-8?B?7JiB?=", "=?x-bad?q?a?= b", "=?utf-8?q?a_b?==?utf-8?q?c?="]
ADDRESS_CASES = ['Jane <jane@example.com>', '"Doe, Jane" <j@example.com>', "j@example.com", "j@example.com (Jane Doe)", "<j@example.com>",
                 "Jane (Shop, Inc) <j@example.com>", 'Jane Q. Public <j@example.com>', '"a\\"b" <j@example.com>', "Jane <j@example.com> (comment)",
                 '"Jane <j@example.com>" <real@example.com>', "Jane <@route:j@example.com>", "Group: a@example.com, b@example.com;",
                 "Undisclosed: ;", "Jane <j@example.com>, Bob <b@example.com>", "a@example.com, c@example.com",
                 '"Netflix <billing@netflix.com>" <x@evil.com>', "Netflix <billing@netflix.com> <x@evil.com>"]
DATE_CASES = [DATE, "Tue, 2 Jan 2024 08:30:00 EST", "1 Jan 2024 10:00 +0100", "Mon, 32 Jan 2024 10:00:00 +0900", "garbage", "Mon, 01 Jan 2024 10:00:00 GMT"]


def date_epoch(text):
    try:
        return calendar.timegm(ms.parsedate_to_datetime(text).astimezone(ms.timezone.utc).utctimetuple())
    except (TypeError, ValueError):
        return None


# The Swift app is English only: one explicit table maps the fixed Korean report text to the English text.
FIXED = {
    "# 메일 점검 결과 — ": "# Mail scan result — ",
    "## 정기결제 추정 (같은 발신자 반복 결제)": "## Likely recurring payments (same sender, repeated)",
    "| 이름 | 발신 | 주기 | 횟수 | 최근 금액 | 최근 날짜 |": "| Name | Sender | Cadence | Count | Last amount | Last date |",
    "| 월 | 원 | 달러 |": "| Month | KRW | USD |",
    "| 이름 | 원 | 달러 |": "| Name | KRW | USD |",
    "## 해지·관리 링크 (메일 속 링크 중 보낸 회사 도메인의 https만)": "## Cancel/manage links (only https links on the sender's own domain)",
}
SPEND_NOTE_EN = "Simple sum of the amounts written in the mails; two mails for one payment count twice; refunds not deducted"
LABELS_EN = {"정기결제·구독": "Subscriptions", "무료체험 종료": "Trials ending", "가격 변경": "Price changes", "환불": "Refunds",
             "포인트·쿠폰 소멸": "Points and coupons expiring", "기타 결제": "Other payments"}
CADENCE_EN = {"주간": "Weekly", "월간": "Monthly", "연간": "Yearly"}


BIDI = {0x200E, 0x200F, *range(0x202A, 0x202F), *range(0x2066, 0x206A)}


def safe(text):
    """Same rules as MoneyReport.safe in Swift: drop control and bidi characters, escape Markdown syntax, break bare URLs."""
    kept = [c for c in text if ord(c) >= 0x20 and not 0x7F <= ord(c) <= 0x9F and ord(c) not in BIDI]
    return "".join("\\" + c if c in "\\|[]<>*_`" else c for c in kept).replace("://", ": //")


def safe_url(url):
    return "".join(f"%{ord(c):02X}" if c in "\\|[]<>*`()" else c for c in url)


def for_report(item):
    return {**item, "name": safe(item["name"]), "sender": safe(item["sender"]), "subject": safe(item["subject"]),
            "link": safe_url(item["link"]) if item["link"] else None}


def won(text):
    return re.sub(r"([\d,]+)원", r"₩\1", text)


def english_report(text):
    out, section = [], ""
    for line in text.split("\n"):
        if line.startswith("##"):
            section = line
        if line in FIXED or any(line.startswith(k) for k in FIXED if k.endswith("— ")):
            line = next(en + line[len(k):] for k, en in FIXED.items() if line.startswith(k))
        elif line.startswith("생성: "):
            m = re.fullmatch(r"생성: (.*), 확인한 메일 (\d+)통, 후보 (\d+)통, 분류: (.*)", line)
            method = {"규칙": "rules", "규칙 + 맥 내장 모델": "rules + on-device Apple model"}[m[4]]
            line = f"Generated: {m[1]}, {m[2]} messages checked, {m[3]} candidates, classification: {method}"
        elif line.startswith("## 월별 결제 합계"):
            line = f"## Monthly payment totals ({SPEND_NOTE_EN})"
        elif line.startswith("## 서비스별 결제 합계"):
            line = f"## Payment totals by service ({SPEND_NOTE_EN})"
        elif line.startswith("## "):
            label, count = re.fullmatch(r"## (.*) (\(\d+\))", line).groups()
            line = f"## {LABELS_EN[label]} {count}"
        elif section.startswith("## 정기결제 추정") and line.startswith("| ") and "---" not in line and "이름" not in line:
            cells = line.split(" | ")
            cells[2] = CADENCE_EN.get(cells[2], cells[2])
            cells[4] = won(cells[4])
            line = " | ".join(cells)
        elif (section.startswith("## 월별") or section.startswith("## 서비스별")) and line.startswith("| ") and "---" not in line and "원" in line:
            head, *cells = line.rsplit(" | ", 2)
            line = " | ".join([head, won(cells[0]), cells[1]])
        elif line.startswith("- ") and " · " in line and section.startswith("## ") and not section.startswith("## 해지"):
            head, amount = line.rsplit(" · ", 1)
            line = head + " · " + ("no amount" if amount == "금액 없음" else won(amount))
        out.append(line)
    return "\n".join(out)


# Where Swift legitimately differs: Python turns each byte of a raw UTF-8 header into U+FFFD (mojibake), Swift reads it
# as UTF-8 (RFC 6532). Python's address parser also reads "Name: x" as group syntax. The Swift test checks these
# against the stated Swift value instead of the Python one.
KNOWN_DIFFERENCES = {"raw_utf8_subject": "swift reads raw UTF-8 headers correctly", "encoded_name_with_newline": "python parseaddr group-syntax quirk"}


def main():
    cases, items = [], []
    for name, raw in RAW.items():
        item = ms.to_item(email.message_from_bytes(raw))
        cases.append({"name": name, "raw_b64": base64.b64encode(raw).decode(), "item": item_json(item),
                      "known_difference": KNOWN_DIFFERENCES.get(name)})
        if item and name not in KNOWN_DIFFERENCES:
            items.append(item)
    with mock.patch.object(ms, "datetime", FixedDatetime):
        report = ms.report("user@example.com", len(RAW), [for_report(i) for i in items], "규칙")
    fixture = {
        "generated_at": "2026-12-12 09:30", "account": "user@example.com", "total": len(RAW),
        "cases": cases, "report": english_report(report),
        "headers": [{"input": h, "decoded": ms.decode(h)} for h in HEADER_CASES],
        "addresses": [{"input": a, "name": ms.parseaddr(a)[0], "address": ms.parseaddr(a)[1]} for a in ADDRESS_CASES],
        "dates": [{"input": d, "epoch": date_epoch(d)} for d in DATE_CASES],
    }
    out = Path(__file__).with_name("parity.json")
    out.write_text(json.dumps(fixture, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"{len(cases)} mails, {len(items)} items -> {out}")


if __name__ == "__main__":
    main()
