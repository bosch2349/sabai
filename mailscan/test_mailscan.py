import os
from unittest import mock
import subprocess
import unittest
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
import mailscan as ms


def mail(subject, sender, date, body="", html=False):
    m = EmailMessage()
    m["Subject"], m["From"], m["Date"] = subject, sender, date.strftime("%a, %d %b %Y %H:%M:%S +0900")
    m.set_content(body, subtype="html" if html else "plain")
    return m.as_bytes()


class FakeIMAP:
    """Mimics imaplib: search returns ids, fetch returns (b'N (…', bytes) tuples plus b')' separators."""
    def __init__(self, messages):
        self.messages = messages
        self.specs = []

    def search(self, *_):
        return "OK", [b" ".join(str(i + 1).encode() for i in range(len(self.messages)))]

    def fetch(self, ids, spec):
        self.specs.append(spec)
        out = []
        for num in ids.split(b","):
            out += [(num + b" (BODY[] {1}", self.messages[int(num) - 1]), b")"]
        return "OK", out


class MailScanTests(unittest.TestCase):
    def test_classify_korean_and_english(self):
        self.assertEqual(ms.classify("[넷플릭스] 멤버십 결제 완료"), "subscription")
        self.assertEqual(ms.classify("무료 체험 기간이 3일 후 종료됩니다"), "trial_ending")
        self.assertEqual(ms.classify("Your free trial ends soon"), "trial_ending")
        self.assertEqual(ms.classify("이용 요금 인상 안내"), "price_change")
        self.assertEqual(ms.classify("환불이 완료되었습니다"), "refund")
        self.assertEqual(ms.classify("적립금 5,000원이 곧 소멸됩니다"), "points_expiring")
        self.assertEqual(ms.classify("주문 확인 영수증"), "receipt")
        self.assertIsNone(ms.classify("주간 회의 안건"))

    def test_decode_euc_kr_header(self):
        self.assertEqual(ms.decode("=?EUC-KR?B?sOHBpiDAzLvz?="), "결제 이상")

    def test_amounts(self):
        self.assertEqual(ms.find_amount("결제 금액 17,000원"), "17,000원")
        self.assertEqual(ms.find_amount("Total: $9.99"), "$9.99")
        self.assertIsNone(ms.find_amount("금액 없음"))

    def test_html_body_is_stripped(self):
        raw = mail("영수증", "a@b.com", datetime.now(), "<style>x{}</style><p>합계&nbsp;13,900원</p>", html=True)
        self.assertIn("합계 13,900원", ms.body_text(ms.email.message_from_bytes(raw)))

    def test_cadence(self):
        start = datetime(2026, 1, 5, tzinfo=timezone.utc)
        self.assertEqual(ms.cadence([start + timedelta(days=30 * k) for k in range(4)]), "월간")
        self.assertEqual(ms.cadence([start, start + timedelta(days=365)]), "연간")
        self.assertIsNone(ms.cadence([start, start + timedelta(days=11)]))

    def test_scan_is_read_only_and_finds_monthly_subscription(self):
        now = datetime.now()
        msgs = [mail("[넷플릭스] 멤버십 결제 완료", "Netflix <info@netflix.com>", now - timedelta(days=30 * k), "결제 금액 17,000원")
                for k in range(3)]
        msgs += [mail("주간 회의 안건", "boss@corp.com", now), mail("무료 체험 종료 예정", "x@app.io", now)]
        conn = FakeIMAP(msgs)
        total, items = ms.scan(conn, months=12)
        self.assertEqual(total, 5)
        self.assertEqual(len(items), 4)
        self.assertTrue(all("PEEK" in spec for spec in conn.specs))   # never sets \\Seen
        rows = ms.recurring(items)
        self.assertEqual((rows[0][1], rows[0][2], rows[0][4]), ("info@netflix.com", "월간", "17,000원"))
        text = ms.report("me@naver.com", total, items)
        self.assertIn("| 월간 | 3 | 17,000원 |", text)
        self.assertIn("## 무료체험 종료 (1)", text)

    def test_unknown_domain_rejected(self):
        with self.assertRaises(SystemExit):
            ms.connect("me@example.org")



class AppleRefineTest(unittest.TestCase):
    def item(self, subject, category):
        return {"category": category, "subject": subject, "sender": "x@example.com", "snippet": ""}

    def fake_run(self, stdout, code=0):
        return lambda *a, **k: subprocess.CompletedProcess(a, code, stdout=stdout, stderr="no model")

    def test_relabels_and_drops_ads(self):
        items = [self.item("[광고] 3개월 무료 구독", "subscription"), self.item("요금 변경 안내", "subscription")]
        with mock.patch.object(ms.subprocess, "run", self.fake_run("none\nprice_change\n")):
            kept, method = ms.refine_with_apple(items)
        self.assertEqual([i["category"] for i in kept], ["price_change"])
        self.assertIn("내장 모델", method)

    def test_falls_back_to_rules_when_model_missing(self):
        items = [self.item("정기결제 완료", "subscription")]
        with mock.patch.object(ms.subprocess, "run", self.fake_run("", code=2)):
            kept, method = ms.refine_with_apple(items)
        self.assertEqual(kept, items)
        self.assertEqual(method, "규칙")

    @unittest.skipUnless(os.environ.get("UA_REAL_MODEL"), "UA_REAL_MODEL=1 일 때만 실제 내장 모델 실행")
    def test_real_apple_model(self):
        items = [self.item("[광고] 신규 가입 시 3개월 무료!", "subscription"),
                 self.item("Your refund of $12.99 has been processed", "refund")]
        kept, method = ms.refine_with_apple(items)
        self.assertEqual([i["category"] for i in kept], ["refund"])

class BriefTest(unittest.TestCase):
    def test_keeps_counts_drops_table_head_and_caps_items(self):
        import brief
        text = "\n".join(["# 결과", "생성: 메일 9통", "## 빈 섹션 (0)", "## 환불 (8)"] + [f"- 항목{i}" for i in range(8)] +
                         ["## 표", "| 이름 | 추천 |", "|---|---|", "| 넷 | 정리 |"])
        got = brief.brief(text, per_section=6)
        self.assertIn("생성: 메일 9통", got)
        self.assertNotIn("빈 섹션", got)
        self.assertIn("- 항목5", got)
        self.assertNotIn("항목6", got)
        self.assertIn("외 2건", got)
        self.assertIn("- 넷 · 정리", got)
        self.assertNotIn("이름", got)


if __name__ == "__main__":
    unittest.main()


class SpendAndLinksTest(unittest.TestCase):
    def html_mail(self, sender, anchors):
        m = EmailMessage()
        m["From"] = sender
        m.set_content("".join(f'<a href="{u}">{t}</a>' for u, t in anchors), subtype="html")
        return m

    def test_manage_link_only_from_sender_domain_over_https(self):
        msg = self.html_mail("Netflix <info@mailer.netflix.com>", [
            ("https://evil.example/cancel", "멤버십 해지"),
            ("http://www.netflix.com/cancel", "멤버십 해지"),
            ("https://www.netflix.com/unsub", "Unsubscribe"),
            ("https://www.netflix.com/cancelplan", "멤버십 해지"),   # sibling of mailer.netflix.com: refused
            ("https://netflix.com/cancelplan", "멤버십 해지")])
        self.assertEqual(ms.manage_link(msg, "info@mailer.netflix.com"), "https://netflix.com/cancelplan")
        msg = self.html_mail("a@vendor.github.io", [("https://www.github.io/cancel", "구독 해지")])
        self.assertIsNone(ms.manage_link(msg, "a@vendor.github.io"))

    def test_manage_link_rejects_sibling_tenants_encoded_newlines_and_broken_urls(self):
        msg = self.html_mail("a@vendor.github.io", [("https://evil.github.io/cancel", "구독 해지")])
        self.assertIsNone(ms.manage_link(msg, "a@vendor.github.io"))
        msg = self.html_mail("a@netflix.com", [
            ("https://[broken/cancel", "구독 해지"),
            ("https://www.netflix.com/x&#10;- Vendor · https://evil.example/phish", "구독 해지")])
        self.assertIsNone(ms.manage_link(msg, "a@netflix.com"))
        msg = self.html_mail("a@netflix.com", [("https://evil.example\\@netflix.com/cancel", "구독 해지"),
                                               ("https://user@netflix.com/cancel", "구독 해지")])
        self.assertIsNone(ms.manage_link(msg, "a@netflix.com"))

    def test_link_list_names_the_domain_not_the_display_name(self):
        from datetime import datetime, timezone
        item = {"sender": "info@netflix.com", "name": "Netflix · https://evil.example/phish",
                "link": "https://netflix.com/cancelplan", "date": datetime(2026, 12, 1, tzinfo=timezone.utc)}
        self.assertEqual(ms.manage_links([item]), [("netflix.com", "https://netflix.com/cancelplan")])
        msg = self.html_mail("a@netflix.com", [("https://netflix.com/cancel", "구독 해지")])
        msg.set_param("charset", "x-nonexistent-charset")
        ms.manage_link(msg, "a@netflix.com")   # must not raise

    def test_header_newlines_flattened_and_bad_amounts_ignored(self):
        self.assertEqual(ms.decode("=?utf-8?q?Netflix=0A-_Netflix_=C2=B7_https://evil.example?="),
                         "Netflix - Netflix · https://evil.example")
        self.assertIsNone(ms.money("$,,,"))

    def test_korean_second_level_domain(self):
        self.assertEqual(ms.base_domain("mail.shop.co.kr"), "shop.co.kr")
        msg = self.html_mail("a@news.shop.co.kr", [("https://other.co.kr/x", "구독 해지")])
        self.assertIsNone(ms.manage_link(msg, "a@news.shop.co.kr"))

    def test_spending_sums_per_currency_and_skips_refunds(self):
        day = datetime(2026, 11, 3, tzinfo=timezone.utc)
        items = [{"category": "subscription", "amount": "17,000원", "date": day, "name": "N"},
                 {"category": "receipt", "amount": "$12.99", "date": day, "name": "N"},
                 {"category": "receipt", "amount": "3,000원", "date": day, "name": "N"},
                 {"category": "refund", "amount": "17,000원", "date": day, "name": "N"},
                 {"category": "receipt", "amount": None, "date": day, "name": "N"}]
        total = ms.spending(items, lambda i: f"{i['date']:%Y-%m}")["2026-11"]
        self.assertEqual(ms.spend_cells(total), "20,000원 | $12.99")


class BriefLinkTest(unittest.TestCase):
    def test_urls_are_not_cut_but_replaced(self):
        import brief
        text = "## 해지·관리 링크\n- Netflix · https://www.netflix.com/very/long/path/that/would/be/cut/in/the/middle\n"
        self.assertIn("Netflix · (링크 있음)", brief.brief(text))
        self.assertNotIn("HTTPS", brief.brief(text.replace("https", "HTTPS")))
