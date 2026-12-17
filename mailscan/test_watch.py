import tempfile, unittest
from datetime import date, datetime
from email.message import EmailMessage
from pathlib import Path
from unittest import mock

import watch

REAL_NOTIFY = watch.notify


def mail(subject, body="", sender="Netflix <info@netflix.com>", sent="Thu, 10 Dec 2026 09:00:00 +0900"):
    m = EmailMessage()
    m["From"], m["Subject"], m["Date"] = sender, subject, sent
    m.set_content(body)
    return m.as_bytes()


class WatchTest(unittest.TestCase):
    def setUp(self):
        folder = Path(tempfile.mkdtemp())
        for target, name, value in ((watch, "STATE", folder / "watch_state.json"), (watch.ms, "DATA_DIR", folder),
                                    (watch, "MUTED", folder / "watch_muted.json"), (watch.ga, "ACCOUNT_FILE", folder / "google_account"),
                                    (watch, "notify", lambda batch: self.shown.append([a["text"] for a in batch]))):
            patcher = mock.patch.object(target, name, value)
            patcher.start(); self.addCleanup(patcher.stop)
        self.shown = []

    def test_end_date_formats(self):
        today = date(2026, 12, 10)
        self.assertEqual(watch.end_date("체험이 2026.12.20 종료", today), date(2026, 12, 20))
        self.assertEqual(watch.end_date("무료체험은 12월 14일에 끝나요", today), date(2026, 12, 14))
        self.assertEqual(watch.end_date("ends on Jan 3", today), date(2027, 1, 3))
        self.assertIsNone(watch.end_date("가입일 2026-01-02", today))   # past dates are not end dates

    def test_trial_reminded_at_d3_and_d1_only(self):
        state = watch.load()
        _, later = watch.events_from(mail("무료체험 종료 안내", "체험이 12월 14일 종료되고 17,000원이 결제됩니다"), date(2026, 12, 10))
        state["upcoming"] = later
        days = {d: watch.due_reminders(state, date(2026, 12, d)) for d in (10, 11, 12, 13, 14, 15)}
        self.assertEqual(days[10], [])
        self.assertIn("3일 뒤 종료 — 17,000원", days[11][0]["text"])
        self.assertEqual(days[11][0]["key"], days[12][0]["key"])      # same D-3 key -> sent once
        self.assertTrue(days[13][0]["key"].endswith("D-1"))
        self.assertEqual(state["upcoming"], [])                       # dropped after the day passed

    def test_duplicates_quiet_hours_and_daily_cap(self):
        state = watch.load()
        a = watch.alert("k1", "새 결제")
        self.assertEqual(watch.to_send(state, [a], [], datetime(2026, 12, 10, 23)), [])      # quiet: parked
        self.assertEqual(len(state["queue"]), 1)
        self.assertEqual(watch.to_send(state, [a], [], datetime(2026, 12, 11, 8)), [a])      # released once
        self.assertEqual(watch.to_send(state, [a], [], datetime(2026, 12, 11, 9)), [])       # already sent
        for i in range(10):
            watch.to_send(state, [watch.alert(f"x{i}", "t")], [], datetime(2026, 12, 11, 10 + i % 10))
        self.assertEqual(state["count"], watch.DAILY_CAP)
        self.assertTrue(state["queue"])                                                     # rest waits for tomorrow

    def test_batch_is_capped_reminders_first_rest_kept(self):
        state = watch.load()
        spam = [watch.alert(f"s{i}", "새 결제: spam") for i in range(30)]
        reminder = watch.alert("netflix|trial|2026-12-14|D-3", "Netflix 무료체험 3일 뒤 종료")
        batch = watch.to_send(state, spam, [reminder], datetime(2026, 12, 11, 12))
        self.assertEqual(len(batch), watch.BATCH)
        self.assertEqual(batch[0], reminder)
        self.assertEqual(len(state["queue"]), 30 - (watch.BATCH - 1))   # nothing silently dropped

    def test_parked_reminder_is_not_queued_with_stale_text(self):
        state = watch.load()
        reminder = watch.alert("n|trial|2026-12-14|D-3", "3일 뒤")
        watch.to_send(state, [], [reminder], datetime(2026, 12, 10, 23))
        self.assertEqual(state["queue"], [])   # rebuilt next run with the right day count

    def test_run_batches_new_mail_into_one_notification_and_saves_privately(self):
        raws = [mail("결제 완료 안내", "17,000원 결제"), mail("요금 인상 안내", "", sender="Wavve <a@wavve.com>")]
        with mock.patch.object(watch, "signed_in", lambda: "me@example.com"), \
             mock.patch.object(watch.ga, "access_token", lambda *_: "t"), \
             mock.patch.object(watch, "new_message_ids", lambda *_: ["1", "2"]), \
             mock.patch.object(watch, "new_mails", lambda *_: raws):
            watch.run(datetime(2026, 12, 10, 12))
            watch.run(datetime(2026, 12, 10, 12, 30))   # same mail again -> nothing new
        self.assertEqual(len(self.shown), 1)
        self.assertEqual(len(self.shown[0]), 2)
        import os, stat
        self.assertEqual(stat.S_IMODE(os.stat(watch.STATE).st_mode), 0o600)

    def test_expired_login_notifies_once_then_stops(self):
        def expired(*_):
            raise SystemExit("토큰 요청 실패: 400 invalid_grant")
        with mock.patch.object(watch, "signed_in", lambda: "me@example.com"), \
             mock.patch.object(watch.ga, "access_token", expired):
            watch.run(datetime(2026, 12, 10, 12))
            watch.run(datetime(2026, 12, 10, 12, 30))
        self.assertEqual(len(self.shown), 1)
        self.assertTrue(watch.load()["stopped"])

    def test_network_failure_does_not_stop(self):
        def down(*_):
            raise SystemExit("토큰 요청 실패: 503 ")
        with mock.patch.object(watch, "signed_in", lambda: "me@example.com"), \
             mock.patch.object(watch.ga, "access_token", down):
            watch.run(datetime(2026, 12, 10, 12))
        self.assertFalse(watch.load()["stopped"])
        self.assertEqual(self.shown, [])

    def test_history_starts_from_now_reads_only_new_and_recovers_from_gap(self):
        import urllib.error
        state = watch.load()
        with mock.patch.object(watch.ga, "profile", lambda _t: {"historyId": "100"}):
            self.assertEqual(watch.new_message_ids("t", state), [])          # first run: no backlog alerts
            self.assertEqual(state["history"], "100")
            pages = {None: {"history": [{"messagesAdded": [{"message": {"id": "a"}}]}], "nextPageToken": "p2"},
                     "p2": {"history": [{"messagesAdded": [{"message": {"id": "b"}}, {"message": {"id": "a"}}]}], "historyId": "120"}}
            with mock.patch.object(watch.ga, "gmail_json", lambda _t, _p, q: pages[q.get("pageToken")]):
                self.assertEqual(watch.new_message_ids("t", state), ["a", "b"])
            self.assertEqual(state["history"], "120")
            def gone(*_):
                raise urllib.error.HTTPError("u", 404, "gone", None, None)
            with mock.patch.object(watch.ga, "gmail_json", gone):
                self.assertEqual(watch.new_message_ids("t", state), [])
            self.assertEqual(state["history"], "100")

    def test_mail_deleted_since_it_arrived_is_skipped(self):
        import base64, urllib.error
        def fetch(_t, path, _q):
            if path.endswith("gone"):
                raise urllib.error.HTTPError("u", 404, "gone", None, None)
            return {"raw": base64.urlsafe_b64encode(b"Subject: x\n\nhi").decode()}
        with mock.patch.object(watch.ga, "gmail_json", fetch):
            self.assertEqual([bool(r) for r in watch.new_mails("t", ["gone", "ok"])], [False, True])

    def run_with(self, raws, ids, when=datetime(2026, 12, 10, 12)):
        with mock.patch.object(watch, "signed_in", lambda: "me@example.com"), \
             mock.patch.object(watch.ga, "access_token", lambda *_: "t"), \
             mock.patch.object(watch, "new_message_ids", lambda *_: ids), \
             mock.patch.object(watch, "new_mails", lambda _t, wanted: [raws.get(i, b"") for i in wanted]):
            watch.run(when)

    def test_unparseable_mail_is_skipped_not_fatal(self):
        bad = mail("결제 완료", "17,000원").replace(b"charset=\"utf-8\"", b"charset=\"x-bogus\"")
        self.run_with({"1": bad, "2": mail("결제 완료", "9,000원", sender="Wavve <a@wavve.com>")}, ["1", "2"])
        self.assertTrue(self.shown)                       # the run finished and still alerted on mail 2
        self.assertTrue(watch.STATE.exists())

    def test_over_max_new_waits_in_backlog(self):
        ids = [str(i) for i in range(watch.MAX_NEW + 50)]
        self.run_with({}, ids)
        self.assertEqual(len(watch.load()["backlog"]), 50)
        self.run_with({}, [])
        self.assertEqual(watch.load()["backlog"], [])

    def test_over_max_new_through_real_history_listing(self):
        state = watch.load(); state["history"] = "1"; watch.save(state)
        added = [{"messagesAdded": [{"message": {"id": str(i)}}]} for i in range(watch.MAX_NEW + 50)]
        with mock.patch.object(watch, "signed_in", lambda: "me@example.com"), \
             mock.patch.object(watch.ga, "access_token", lambda *_: "t"), \
             mock.patch.object(watch.ga, "gmail_json", lambda *_: {"history": added, "historyId": "500"}), \
             mock.patch.object(watch, "new_mails", lambda _t, wanted: [b"" for _ in wanted]):
            watch.run(datetime(2026, 12, 10, 12))
        self.assertEqual(len(watch.load()["backlog"]), 50)

    def test_same_key_twice_in_one_run_alerts_once(self):
        state = watch.load()
        a = watch.alert("k", "새 결제")
        self.assertEqual(watch.to_send(state, [a, a], [], datetime(2026, 12, 10, 12)), [a])

    def test_sign_in_again_resumes_watch(self):
        state = watch.load(); state["stopped"], state["history"] = True, "5"; watch.save(state)
        self.run_with({}, [])
        self.assertFalse(watch.load()["stopped"])

    def test_alert_names_the_sender_domain(self):
        alerts, _ = watch.events_from(mail("결제 완료", "17,000원", sender="Netflix <x@evil.example>"), date(2026, 12, 10))
        self.assertIn("(evil.example)", alerts[0]["text"])

    def test_demo_folder_cannot_touch_the_real_launchd_job(self):
        with mock.patch.dict(watch.os.environ, {"UA_DATA_DIR": "/tmp/demo"}), \
             mock.patch.object(watch.subprocess, "run") as launchctl, mock.patch.object(watch, "PLIST") as file:
            for change in (watch.install, watch.uninstall):
                with self.assertRaises(SystemExit):
                    change()
        launchctl.assert_not_called(); file.write_bytes.assert_not_called(); file.unlink.assert_not_called()

    def test_first_pin_keeps_alerts_saved_before_it(self):
        with mock.patch.object(watch.ga, "pinned_account", lambda: None):
            watch.save({**watch.load(), "history": "5"})
        with mock.patch.object(watch.ga, "pinned_account", lambda: "a@x.com"):
            self.assertEqual(watch.load()["history"], "5")

    def test_switching_account_starts_a_fresh_state(self):
        with mock.patch.object(watch.ga, "pinned_account", lambda: "a@x.com"):
            state = watch.load()   # no account mark yet: adopted as is
            state["history"], state["queue"] = "5", [watch.alert("k", "a의 알림")]; watch.save(state)
            self.assertEqual(watch.load()["history"], "5")
        with mock.patch.object(watch.ga, "pinned_account", lambda: None):   # signed out: keep, do not wipe
            self.assertEqual(watch.load()["history"], "5")
        with mock.patch.object(watch.ga, "pinned_account", lambda: "b@x.com"):
            self.assertEqual((watch.load()["history"], watch.load()["queue"]), (None, []))

    def test_plist_parses(self):
        import plistlib
        job = plistlib.loads(watch.plist())
        self.assertEqual(job["ProgramArguments"][-1], "run")
        self.assertEqual(job["Umask"], 0o077)

    def test_notification_text_is_passed_as_argument(self):
        calls = []
        with mock.patch.object(watch.subprocess, "run", lambda args, **k: calls.append(args)):
            REAL_NOTIFY([watch.alert("k", '"; do shell script "touch /tmp/x"')])
        self.assertEqual(calls[0][-1], '"; do shell script "touch /tmp/x"')   # last argv item, not inside -e script
        self.assertNotIn("touch", " ".join(calls[0][:-1]))

    # ---------- 3주차: 알림 끄기, 아침 브리핑 ----------

    def morning_parts(self, calendar=lambda: ["2026-12-11 09:00 ~ 2026-12-11 10:00 | 치과"], mails=lambda *_: ["a | 계약서"]):
        return mock.patch.multiple(watch.briefing, calendar_part=calendar, mail_part=mails)

    def test_domain_of_accepts_only_domains(self):
        self.assertEqual(watch.domain_of("info@mail.Netflix.com"), "netflix.com")
        self.assertEqual(watch.domain_of("https://www.wavve.com/x"), "wavve.com")
        for junk in ("", "netflix", "a b.com", "../etc", "x@", '"; rm', "co.kr", "x@gmail.com", "naver.com", "foo.github.io"):
            self.assertIsNone(watch.domain_of(junk), junk)

    def test_muted_sender_is_silent_everywhere(self):
        state = watch.load()
        state["queue"] = [watch.alert("q", "새 결제: Netflix", "netflix.com")]                  # queued before muting
        state["upcoming"] = [{"key": "u", "name": "Netflix", "day": "2026-12-11", "amount": "", "domain": "netflix.com"}]
        watch.save(state)
        watch.change_muted({"domain": "x@mail.netflix.com"}, True)
        self.run_with({"1": mail("결제 완료", "17,000원")}, ["1"])
        self.assertEqual(self.shown, [])
        self.assertEqual(watch.load()["queue"], [])
        self.assertEqual(watch.briefing.money_part(watch.load()["upcoming"], date(2026, 12, 10), watch.muted()), [])
        watch.change_muted({"domain": "netflix.com"}, False)
        self.run_with({"2": mail("결제 완료", "9,000원", sent="Fri, 11 Dec 2026 09:00:00 +0900")}, ["2"])
        self.assertEqual(len(self.shown), 1)

    def test_mute_list_is_private_and_rejects_bad_input(self):
        import os, stat
        watch.change_muted({"domain": "wavve.com"}, True)
        self.assertEqual(stat.S_IMODE(os.stat(watch.MUTED).st_mode), 0o600)
        with self.assertRaises(SystemExit):
            watch.change_muted({"domain": "not a domain"}, True)

    def test_briefing_once_a_morning_saved_privately(self):
        import os, stat
        with self.morning_parts():
            self.run_with({}, [], when=datetime(2026, 12, 11, 7, 30))   # before 8: nothing
            self.run_with({}, [], when=datetime(2026, 12, 11, 8))
            self.run_with({}, [], when=datetime(2026, 12, 11, 8, 30))
        self.assertEqual(len(self.shown), 1)
        self.assertEqual(self.shown[0], ["아침 브리핑: 일정 1개 · 돈 0건 · 중요 메일 1통 — 첫 일정 09:00 치과"])
        saved = watch.ms.DATA_DIR / "briefings" / "briefing_2026-12-11.md"
        self.assertEqual(stat.S_IMODE(os.stat(saved).st_mode), 0o600)
        self.assertIn("## 중요한 새 메일\n- a | 계약서", saved.read_text(encoding="utf-8"))

    def test_briefing_skipped_after_noon(self):
        with self.morning_parts():
            self.run_with({}, [], when=datetime(2026, 12, 11, 12))
        self.assertEqual(self.shown, [])

    def test_one_failing_part_does_not_stop_the_briefing(self):
        def no_login():
            raise SystemExit("Google 로그인이 없습니다.")
        state = watch.load()
        state["upcoming"] = [{"key": "u", "name": "Wavve", "day": "2026-12-13", "amount": "9,000원", "domain": "wavve.com"}]
        watch.save(state)
        with self.morning_parts(calendar=no_login):
            self.run_with({}, [], when=datetime(2026, 12, 11, 9))
        self.assertEqual(self.shown[0], ["아침 브리핑: 일정 확인 실패 · 돈 1건 · 중요 메일 1통"])   # then the D-3 alert itself
        text = (watch.ms.DATA_DIR / "briefings" / "briefing_2026-12-11.md").read_text(encoding="utf-8")
        self.assertIn("Wavve 무료체험 2일 뒤 종료 — 9,000원 결제 예정", text)

    def test_first_event_line(self):
        self.assertEqual(watch.briefing.first_event("2026-12-11 09:00 ~ 2026-12-11 10:00 | 치과 | 강남"), "09:00 치과")
        self.assertEqual(watch.briefing.first_event("2026-12-11 ~ 2026-12-12 | 휴가"), "종일 휴가")

    def test_items_saved_before_week3_are_muted_by_their_key(self):
        state = watch.load()
        state["upcoming"] = [{"key": "Netflix (netflix.com)|trial|2026-12-11", "name": "Netflix (netflix.com)",
                              "day": "2026-12-11", "amount": ""}]
        state["queue"] = [{"key": "Netflix (mail.netflix.com)|paid|2026-12-09|", "text": "새 결제: Netflix"}]
        watch.save(state)
        watch.change_muted({"domain": "netflix.com"}, True)
        self.run_with({}, [])
        self.assertEqual(self.shown, [])
        self.assertEqual(watch.load()["queue"], [])

    def test_muted_sender_left_out_of_important_mail(self):
        heads = {"1": {"From": "Netflix <a@mail.netflix.com>", "Subject": "광고"}, "2": {"From": "팀장 <b@corp.example>", "Subject": "회의"}}
        with mock.patch.object(watch.briefing.act, "signed_in", lambda: "me@x.com"), \
             mock.patch.object(watch.briefing.ga, "access_token", lambda *_: "t"), \
             mock.patch.object(watch.briefing.ga, "gmail_json", lambda *_: {"messages": [{"id": "1"}, {"id": "2"}]}), \
             mock.patch.object(watch.briefing.act, "headers_of", lambda _t, i, _f: heads[i]):
            self.assertEqual(watch.briefing.mail_part({"netflix.com"}), ["팀장 <b@corp.example> | 회의"])

    def test_briefing_failure_never_stops_money_alerts(self):
        def full_disk(*_):
            raise OSError("No space left")
        with self.morning_parts(), mock.patch.object(watch.briefing, "save", full_disk):
            self.run_with({"1": mail("결제 완료", "17,000원")}, ["1"], when=datetime(2026, 12, 11, 9))
            self.run_with({}, [], when=datetime(2026, 12, 11, 9, 30))
        self.assertEqual(len(self.shown), 1)                     # the payment alert; the broken briefing is not retried
        self.assertIn("새 결제", self.shown[0][0])

    def test_broken_mute_file_does_not_stop_the_watch(self):
        watch.MUTED.write_text("{not json")
        self.run_with({"1": mail("결제 완료", "17,000원")}, ["1"])
        self.assertEqual(len(self.shown), 1)

    def test_mute_waits_briefly_for_a_running_check_then_gives_up(self):
        with watch.locked(), mock.patch.object(watch.time, "sleep", lambda _s: None), \
             mock.patch.object(watch.time, "monotonic", mock.Mock(side_effect=[0, 0, 11])):
            with self.assertRaises(SystemExit) as stop:
                watch.change_muted({"domain": "netflix.com"}, True)
        self.assertIn("실행 중", str(stop.exception))
        self.assertFalse(watch.MUTED.exists())

    def test_broken_mute_file_is_not_overwritten(self):
        watch.MUTED.write_text("{not json")
        with self.assertRaises(SystemExit):
            watch.change_muted({"domain": "netflix.com"}, True)
        self.assertEqual(watch.MUTED.read_text(), "{not json")


if __name__ == "__main__":
    unittest.main()
