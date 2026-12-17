"""Sabai watch: tell the user about money mail before it costs them (trial ends, price changes, new payments).

launchd runs `watch.py run` at :00 and :30. Each run reads only mail that arrived since the last run (Gmail history),
classifies it with mailscan's rules, and shows at most one Mac notification.
    python3 watch.py run          one check (what launchd calls)
    python3 watch.py install      register with launchd (asks nothing; run only after the user agreed)
    python3 watch.py uninstall    stop and remove the launchd job
    echo '{"domain": "netflix.com"}' | python3 watch.py mute     (or unmute) no more alerts from that sender
The first run between 8 and 12 o'clock also sends the morning briefing (briefing.py).
Nothing leaves the Mac except the Gmail API reads. State (this Mac only, mode 600): watch_state.json.
"""
import base64, email, fcntl, json, os, plistlib, re, subprocess, sys, time, urllib.error
from contextlib import contextmanager
from datetime import date, datetime, timedelta
from pathlib import Path

import briefing
import google_auth as ga
import mailscan as ms
from google_act import signed_in

STATE = ms.DATA_DIR / "watch_state.json"
MUTED = ms.DATA_DIR / "watch_muted.json"   # sender domains the user keeps or that were wrongly flagged; edited by the agent, read here
LABEL = "com.sabai.watch"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
QUIET_FROM, QUIET_UNTIL = 22, 8          # ponytail: fixed quiet hours and cap; a settings screen comes with the Mac app
DAILY_CAP = 5
MAX_NEW = 200                            # mails per run; a bigger backlog means a long sleep, the rest waits a run
REMIND_DAYS = (3, 1)
MONTHS = {m: i + 1 for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())}


# ---------- state ----------

def load():
    account = ga.pinned_account()
    state = json.loads(STATE.read_text(encoding="utf-8")) if STATE.exists() else fresh_state()
    if account and state.get("account") not in (None, account):   # `google_auth.py use`: never mix two mailboxes
        state = fresh_state()
    return {**state, "account": account or state.get("account")}


def fresh_state():
    return {"history": None, "sent": [], "upcoming": [], "queue": [], "backlog": [], "day": "", "count": 0, "stopped": False}


def save(state, path=None):
    path = path or STATE
    ms.DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)   # a leftover .tmp keeps its old mode otherwise
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        json.dump(state, out, ensure_ascii=False)
    os.replace(tmp, path)


NOT_A_SENDER = {"gmail.com", "naver.com", "daum.net", "hanmail.net", "kakao.com", "nate.com", "outlook.com", "hotmail.com",
                "yahoo.com", "icloud.com", "me.com", "github.io"}   # muting these would silence everyone who mails from them


@contextmanager
def locked(wait=None):
    """One writer at a time: the launchd run and the agent's mute/unmute (and a manual run) never interleave.
    wait=None blocks; wait=N seconds gives up with SystemExit (a run can hold the lock for minutes of network work)."""
    ms.DATA_DIR.mkdir(parents=True, exist_ok=True)
    with os.fdopen(os.open(ms.DATA_DIR / "watch.lock", os.O_WRONLY | os.O_CREAT, 0o600), "w") as lock:
        deadline = time.monotonic() + (wait or 0)
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | (fcntl.LOCK_NB if wait is not None else 0))
                break
            except BlockingIOError:
                if time.monotonic() > deadline:
                    sys.exit("메일 감시가 지금 실행 중입니다. 잠시 뒤 다시 시도하세요.")
                time.sleep(0.5)
        yield


def muted(strict=False):
    try:
        found = json.loads(MUTED.read_text(encoding="utf-8")) if MUTED.exists() else []
        return {d for d in found if isinstance(d, str)}
    except (ValueError, TypeError, OSError):   # a broken file must not stop the money watch...
        if strict:                             # ...nor be silently replaced, losing what the user muted
            sys.exit("watch_muted.json을 읽지 못해 바꾸지 않았습니다. 파일을 확인하거나 지운 뒤 다시 시도하세요.")
        print("watch_muted.json을 읽지 못해 알림 끄기 없이 진행", file=sys.stderr)
        return set()


def domain_of(text):
    """'netflix.com', 'info@mail.netflix.com' or 'https://netflix.com/x' -> 'netflix.com'; None if it is not a domain."""
    host = re.sub(r"^[a-z]+://", "", text.strip().lower()).split("/")[0].rsplit("@", 1)[-1]
    if not re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)+", host):
        return None
    domain = ms.base_domain(host)
    labels = domain.split(".")
    public_suffix = len(labels) == 2 and len(labels[1]) == 2 and labels[0] in ms.KR_SECOND_LEVEL   # co.kr, or.kr ...
    return None if public_suffix or domain in NOT_A_SENDER else domain


def change_muted(args, add):
    domain = domain_of(str(args.get("domain", "")))
    if not domain:
        sys.exit("domain은 netflix.com 같은 보낸 회사 도메인이어야 합니다 (gmail.com·co.kr처럼 여러 곳이 함께 쓰는 도메인은 안 됨).")
    with locked(wait=10):
        now = muted(strict=True)
        save(sorted((now | {domain}) if add else (now - {domain})), MUTED)
    # only the changed domain goes back to the model, never the whole list of services the user pays for
    return f"{domain} 알림을 끕니다 (아침 브리핑 포함). 다시 켜기: alert_unmute" if add else f"{domain} 알림을 다시 켭니다."


# ---------- reading new mail ----------

def new_message_ids(token, state):
    """Ids added since the last run. First run (or a history gap) only sets the starting point."""
    if state["history"]:
        try:
            ids, page = [], None
            while True:
                found = ga.gmail_json(token, "history", {"startHistoryId": state["history"], "historyTypes": "messageAdded", "labelId": "INBOX",
                                                         **({"pageToken": page} if page else {})})
                ids += [a["message"]["id"] for h in found.get("history", []) for a in h.get("messagesAdded", [])]
                page = found.get("nextPageToken")
                if not page:
                    state["history"] = found.get("historyId", state["history"])
                    return list(dict.fromkeys(ids))   # read_new does the only MAX_NEW cut
        except urllib.error.HTTPError as err:
            if err.code != 404:   # 404: history too old to replay, start again from now
                raise
    state["history"] = ga.profile(token)["historyId"]
    return []


def new_mails(token, ids):
    """Raw bytes of each new mail, in order; b"" for one deleted or moved since it arrived (404)."""
    for message_id in ids:
        try:
            yield base64.urlsafe_b64decode(ga.gmail_json(token, f"messages/{message_id}", {"format": "raw"})["raw"])
        except urllib.error.HTTPError as err:
            if err.code != 404:
                raise
            yield b""


def end_date(text, received):
    """First date in the mail on or after the day it arrived: 2026-12-20, 2026.12.20, 2026년 12월 20일, 12월 20일, Dec 20(, 2026)."""
    # ponytail: regex dates; misses '이번 달 말' style phrasing — then the mail is announced once without a date
    found = []
    for y, m, d in re.findall(r"(20\d\d)\s*[.\-/년]\s*(\d{1,2})\s*[.\-/월]\s*(\d{1,2})", text):
        found.append((int(y), int(m), int(d)))
    for m, d in re.findall(r"(?<![\d.])(\d{1,2})월\s*(\d{1,2})일", text):
        found.append((None, int(m), int(d)))
    for name, d, y in re.findall(r"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:,\s*(20\d\d))?", text, re.I):
        found.append((int(y) if y else None, MONTHS[name.lower()], int(d)))
    for y, m, d in found:
        try:
            day = date(y or received.year, m, d)
            if y is None and day < received:
                day = date(received.year + 1, m, d)
        except ValueError:
            continue
        if received <= day <= received + timedelta(days=120):
            return day
    return None


def events_from(raw, today):
    """(alerts now, reminders later) for one new mail."""
    msg = email.message_from_bytes(raw)
    item = ms.to_item(msg) if raw else None
    if not item:
        return [], []
    name, amount = f'{item["name"][:30]} ({item["sender"].rsplit("@", 1)[-1][:40]})', item["amount"]   # display names are spoofable
    domain = ms.base_domain(item["sender"].rsplit("@", 1)[-1])
    price = f" — {amount}" if amount else ""
    if item["category"] == "trial_ending":
        day = end_date(item["subject"] + " " + ms.body_text(msg)[:5000], today)
        if day:
            return [], [{"key": f"{name}|trial|{day}", "name": name, "day": day.isoformat(), "amount": amount, "domain": domain}]
        return [alert(f"{name}|trial|{item['date']:%Y-%m-%d}", f"{name} 무료체험 종료 안내 메일이 왔습니다{price}", domain)], []
    if item["category"] == "price_change":
        return [alert(f"{name}|price|{item['date']:%Y-%m-%d}", f"{name} 가격 변경 안내{price}", domain)], []
    if item["category"] in ("subscription", "receipt"):
        return [alert(f"{name}|paid|{item['date']:%Y-%m-%d}|{amount}", f"새 결제: {name}{price}", domain)], []
    return [], []


def alert(key, text, domain=None):
    return {"key": key, "text": text, "domain": domain}


# ---------- deciding what to say ----------

def due_reminders(state, today):
    """D-3 / D-1 alerts for trial ends; a reminder is dropped once its day has passed."""
    alerts, keep = [], []
    for r in state["upcoming"]:
        day = date.fromisoformat(r["day"])
        left = (day - today).days
        if left < 0:
            continue
        keep.append(r)
        stage = min((n for n in REMIND_DAYS if left <= n), default=None)   # 2 days left -> D-3, 0~1 -> D-1
        if stage is not None:
            price = f" — {r['amount']} 결제 예정" if r["amount"] else ""
            when = "오늘" if left == 0 else f"{left}일 뒤"
            alerts.append(alert(f"{r['key']}|D-{stage}", f"{r['name']} 무료체험 {when} 종료{price}", r.get("domain")))
    state["upcoming"] = keep
    return alerts


def quiet(now):
    return now.hour >= QUIET_FROM or now.hour < QUIET_UNTIL


BATCH = 5   # alerts per notification; more would be cut off on screen, the rest goes in the next one


def to_send(state, fresh, reminders, now):
    """New alerts wait in the queue (quiet hours, daily cap); reminders are rebuilt each run so their
    'N일 뒤' is never stale. Release at most BATCH per notification, reminders first."""
    if state["day"] != now.date().isoformat():
        state["day"], state["count"] = now.date().isoformat(), 0
    sent = set(state["sent"])
    queued = {a["key"] for a in state["queue"]}
    for a in fresh:   # two mails with one key in the same run alert once
        if a["key"] not in sent and a["key"] not in queued:
            state["queue"].append(a); queued.add(a["key"])
    ready = [r for r in reminders if r["key"] not in sent] + state["queue"]
    if not ready or quiet(now) or state["count"] >= DAILY_CAP:
        return []
    batch = ready[:BATCH]
    taken = {a["key"] for a in batch}
    state["queue"] = [a for a in state["queue"] if a["key"] not in taken]
    state["sent"] = (state["sent"] + list(taken))[-2000:]
    state["count"] += 1
    return batch


def notify(batch):
    text = batch[0]["text"] if len(batch) == 1 else f"알림 {len(batch)}건: " + " / ".join(a["text"][:75] for a in batch)   # 5 x 75 fits the 400 cut
    # text goes in as argv, never spliced into the script, so mail text cannot become AppleScript
    subprocess.run(["osascript", "-e", "on run argv", "-e", 'display notification (item 1 of argv) with title "Sabai"',
                    "-e", "end run", text[:400]], check=False, capture_output=True)


# ---------- one run ----------

def token_or_stop(state):
    """Expired or removed login: say so once and pause. A later successful sign-in resumes from 'now'."""
    try:
        token = ga.access_token(signed_in())
    except SystemExit as stop:
        if ("invalid_grant" in str(stop) or "로그인" in str(stop)) and not state["stopped"]:
            state["stopped"] = True
            notify([alert("login", "Google 로그인이 만료되어 메일 감시를 멈췄습니다. 다시 로그인하면 이어서 봅니다.")])
        return None   # other failures (Google down, no network): try again next run
    if state["stopped"]:
        state["stopped"], state["history"] = False, None
    return token


def read_new(token, state, today):
    """Alerts from new mail. Over MAX_NEW, the rest waits in state['backlog'] for the next run.
    A mail that cannot be parsed is skipped (id only in the log), never retried forever."""
    ids = state.get("backlog", []) + new_message_ids(token, state)
    ids, state["backlog"] = ids[:MAX_NEW], ids[MAX_NEW:]
    alerts = []
    for message_id, raw in zip(ids, new_mails(token, ids)):
        try:
            now_alerts, later = events_from(raw, today)
        except Exception as err:   # noqa: BLE001 — one hostile mail must not stop the watch
            print(f"건너뜀 {message_id}: {type(err).__name__}", file=sys.stderr)
            continue
        alerts += now_alerts
        state["upcoming"] += [r for r in later if r["key"] not in {u["key"] for u in state["upcoming"]}]
    return alerts


def morning(state, now, off):
    """The day's briefing text, once, on the first run in the morning window; None otherwise."""
    if not briefing.due(state, now):
        return None
    state["briefed"] = now.date().isoformat()   # set first: a failing briefing is not retried every run until noon
    try:
        summary, full = briefing.build(state, now.date(), off)
        briefing.save(now.date(), full)
        return summary
    except Exception as err:   # noqa: BLE001 — the briefing must never stop the money alerts
        print(f"브리핑 실패: {type(err).__name__}", file=sys.stderr)
        return None


def run(now=None):
    with locked():
        batch, brief = check(now or datetime.now())
    if brief:
        notify([alert("briefing", brief)])
    if batch:
        notify(batch)


def check(now):
    state, off = load(), muted()
    token = token_or_stop(state)
    fresh = read_new(token, state, now.date()) if token else []
    keep = lambda alerts: [a for a in alerts if briefing.domain_key(a) not in off]
    state["queue"] = keep(state["queue"])   # muted after it was queued
    batch = to_send(state, keep(fresh), keep(due_reminders(state, now.date())), now)
    brief = morning(state, now, off)
    save(state)   # before notifying: a crash after this repeats nothing
    return batch, brief


# ---------- launchd ----------

def default_folder_only():
    if "UA_DATA_DIR" in os.environ:   # one launchd label: a demo folder would replace (or remove) the real watch
        sys.exit("별도 데이터 폴더(UA_DATA_DIR)에서는 감시 등록을 바꾸지 않습니다. 한 번만 확인하려면: python3 watch.py run")


def plist():
    here = Path(__file__).resolve()
    job = {"Label": LABEL, "ProgramArguments": [sys.executable, str(here), "run"], "WorkingDirectory": str(here.parent),
           "StartCalendarInterval": [{"Minute": 0}, {"Minute": 30}], "StandardErrorPath": str(ms.DATA_DIR / "watch.log"),
           "Umask": 0o077}   # the log (message ids on skip) and anything the job creates stay readable only by the user
    return plistlib.dumps(job)


def install():
    default_folder_only()
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    PLIST.write_bytes(plist())
    subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"], check=False, capture_output=True)   # re-install
    subprocess.run(["launchctl", "bootstrap", f"gui/{os.getuid()}", str(PLIST)], check=True)
    print(f"등록했습니다: 매시 0분·30분에 새 메일을 확인합니다. 끄기: python3 watch.py uninstall")


def uninstall():
    default_folder_only()
    subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"], check=False)
    PLIST.unlink(missing_ok=True)
    print("감시를 멈추고 등록을 지웠습니다.")


def agent_command(add):
    """For the agent: JSON on stdin, answer on stdout, exit 1 with the reason on failure (like google_act.py)."""
    try:
        args = json.loads(sys.stdin.read())
        print(change_muted(args if isinstance(args, dict) else {}, add))
    except (SystemExit, json.JSONDecodeError) as stop:
        print(stop.code if isinstance(stop, SystemExit) and isinstance(stop.code, str) else "인자는 JSON 객체여야 합니다.")
        sys.exit(1)


if __name__ == "__main__":
    commands = {"run": run, "install": install, "uninstall": uninstall,
                "mute": lambda: agent_command(True), "unmute": lambda: agent_command(False)}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]]()
