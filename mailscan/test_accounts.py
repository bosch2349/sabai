import unittest
from email.header import Header
from datetime import datetime, timezone

import accounts as acc
from test_mailscan import FakeIMAP


def mail(sender, subject, date):
    encoded = Header(subject, "utf-8").encode()   # 실제 메일처럼 RFC 2047 인코딩
    return f"From: {sender}\r\nSubject: {encoded}\r\nDate: {date}\r\n\r\n".encode()


class AccountMapTests(unittest.TestCase):
    def test_signals_and_ads(self):
        self.assertEqual(acc.signal("회원가입을 환영합니다"), "signup")
        self.assertEqual(acc.signal("Welcome to Notion"), "signup")
        self.assertEqual(acc.signal("새로운 기기에서 로그인되었습니다"), "security")
        self.assertEqual(acc.signal("개인정보 이용내역 안내"), "privacy_notice")
        self.assertEqual(acc.signal("장기 미사용으로 휴면 계정 전환 예정"), "dormant")
        self.assertIsNone(acc.signal("(광고) 신규 가입 시 3개월 무료"))
        self.assertIsNone(acc.signal("이번 주 뉴스레터"))

    def test_service_domain(self):
        self.assertEqual(acc.service_domain("no-reply@mail.naver.com"), "naver.com")
        self.assertEqual(acc.service_domain("help@mail.coupang.co.kr"), "coupang.co.kr")
        self.assertEqual(acc.service_domain("a@accounts.google.com"), "google.com")

    def test_map_from_mailbox(self):
        conn = FakeIMAP([
            mail("Old Shop <hi@oldshop.co.kr>", "회원가입을 환영합니다", "Mon, 05 Mar 2018 10:00:00 +0900"),
            mail("Notion <team@mail.notion.so>", "Welcome to Notion", "Mon, 05 Jan 2026 10:00:00 +0000"),
            mail("Notion <team@mail.notion.so>", "New login to Notion", "Mon, 01 Dec 2026 10:00:00 +0000"),
            mail("Game <x@game.com>", "휴면 계정 전환 예정 안내", "Mon, 01 Dec 2026 10:00:00 +0000"),
            mail("Shop <ad@shop.com>", "(광고) 가입하면 쿠폰", "Mon, 01 Dec 2026 10:00:00 +0000"),
        ])
        total, events = acc.scan_accounts(conn, 120)
        rows = acc.build_map(events, datetime(2026, 12, 8, tzinfo=timezone.utc))
        advice = {r["domain"]: r["advice"] for r in rows}
        self.assertEqual(total, 5)
        self.assertEqual(advice, {"oldshop.co.kr": "탈퇴 검토 (2년+ 소식 없음)", "game.com": "탈퇴 검토 (휴면 예정)",
                                  "notion.so": "유지"})
        self.assertEqual(rows[-1]["domain"], "notion.so")   # 정리 후보가 먼저
        self.assertTrue(all("HEADER.FIELDS" in s for s in conn.specs))   # 본문은 읽지 않음
        self.assertIn("| 탈퇴 검토 (휴면 예정) | Game | game.com |", acc.report("me@naver.com", total, rows))

    def test_finance_without_numbers(self):
        conn = FakeIMAP([
            mail("신한카드 <card@shinhancard.com>", "12월 이용대금 명세서 (카드번호 1234-****-****-5678)", "Mon, 01 Dec 2026 10:00:00 +0000"),
            mail("OO카드 <x@oocard.co.kr>", "연회비 청구 안내", "Mon, 01 Nov 2026 10:00:00 +0000"),
            mail("XX은행 <bank@xxbank.co.kr>", "입출금 거래내역 안내 (계좌 110-123-456789)", "Mon, 05 Mar 2018 10:00:00 +0900"),
        ])
        total, events = acc.scan_accounts(conn, 120)
        rows = acc.build_map(events, datetime(2026, 12, 8, tzinfo=timezone.utc))
        found = {r["domain"]: (r["finance"], r["advice"]) for r in rows}
        self.assertEqual(found["shinhancard.com"], ("카드", "유지"))
        self.assertEqual(found["oocard.co.kr"][0], "카드")
        self.assertIn("연회비", found["oocard.co.kr"][1])
        self.assertEqual(found["xxbank.co.kr"][0], "은행")
        self.assertIn("2년+", found["xxbank.co.kr"][1])
        text = acc.report("me@naver.com", total, rows)
        for number in ("5678", "1234", "456789", "110-123"):
            self.assertNotIn(number, text)   # 카드·계좌 번호가 결과에 남지 않음
        self.assertIn("## 금융", text)


if __name__ == "__main__":
    unittest.main()
