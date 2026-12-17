"""Sabai morning briefing: today's calendar, money coming due, and up to 3 important new mails.

watch.py calls `due()` / `build()` once a day on its first run between 8 and 12 o'clock, so no extra launchd job.
Each part is fetched on its own: one failing (calendar down, no write login) never stops the others.
The full briefing is saved on this Mac (mode 600) as briefings/briefing_<date>.md; the notification carries a summary.
"""
import os, re
from datetime import date
from email.utils import parseaddr

import google_act as act
import google_auth as ga
import mailscan as ms

FROM_HOUR, UNTIL_HOUR = 8, 12   # ponytail: fixed window; a briefing first seen after noon is skipped, not sent late
MONEY_DAYS = 7
IMPORTANT = "is:important in:inbox newer_than:1d"
TOP_MAILS = 3


def due(state, now):
    return state.get("briefed") != now.date().isoformat() and FROM_HOUR <= now.hour < UNTIL_HOUR


def calendar_part():
    text = act.events({})   # today, this Mac's time zone
    return [] if text.startswith("그 기간에 일정이 없습니다") else text.splitlines()


def first_event(line):
    """'2026-12-11 09:00 ~ ... | 치과 | 장소' -> '09:00 치과'; an all-day event ('2026-12-11 ~ ...') -> '종일 ...'."""
    when, _, rest = line.partition(" ~ ")
    title = rest.split(" | ")[1] if " | " in rest else ""
    return f"{when[11:16] or '종일'} {title[:30]}".strip()


def money_part(upcoming, today, muted):
    rows = []
    for r in sorted(upcoming, key=lambda r: r["day"]):
        left = (date.fromisoformat(r["day"]) - today).days
        if 0 <= left <= MONEY_DAYS and domain_key(r) not in muted:
            when = "오늘" if left == 0 else f"{left}일 뒤"
            rows.append(f"{r['name']} 무료체험 {when} 종료" + (f" — {r['amount']} 결제 예정" if r.get("amount") else ""))
    return rows


def domain_key(item):
    """Sender base domain of an alert or reminder; items saved before week 3 carry it only in 'Name (domain)|...' keys."""
    if item.get("domain"):
        return item["domain"]
    found = re.search(r"\(([a-z0-9.-]+)\)\|", item.get("key", "") + "|")
    return ms.base_domain(found.group(1)) if found else None


def mail_part(muted=frozenset()):
    token = ga.access_token(act.signed_in())
    found = ga.gmail_json(token, "messages", {"q": IMPORTANT, "maxResults": TOP_MAILS * 3}).get("messages", [])
    rows = []
    for m in found:
        h = act.headers_of(token, m["id"], ["From", "Subject"])
        if ms.base_domain(parseaddr(ms.decode(h["From"]))[1].lower().rsplit("@", 1)[-1]) not in muted:
            rows.append(f"{ms.decode(h['From'])[:40]} | {ms.decode(h['Subject'])[:80]}")
        if len(rows) == TOP_MAILS:
            break
    return rows


def part(title, fetch):
    """(heading, lines, failed) — a failure is shown, never raised."""
    try:
        return title, fetch(), False
    except BaseException as err:   # noqa: BLE001 — SystemExit from a missing login counts as a failure too
        if isinstance(err, KeyboardInterrupt):
            raise
        return title, [f"불러오지 못했습니다 ({type(err).__name__})"], True


def build(state, today, muted=frozenset()):
    """(notification text, full markdown)."""
    parts = [part("오늘 일정", calendar_part),
             part(f"돈 ({MONEY_DAYS}일 안)", lambda: money_part(state.get("upcoming", []), today, muted)),
             part("중요한 새 메일", lambda: mail_part(muted))]
    counts = []
    for (_, lines, failed), (name, unit) in zip(parts, (("일정", "개"), ("돈", "건"), ("중요 메일", "통"))):
        counts.append(f"{name} 확인 실패" if failed else f"{name} {len(lines)}{unit}")
    events, calendar_failed = parts[0][1], parts[0][2]
    summary = "아침 브리핑: " + " · ".join(counts) + (f" — 첫 일정 {first_event(events[0])}" if events and not calendar_failed else "")
    body = [f"# 아침 브리핑 {today.isoformat()}"]
    for title, lines, _ in parts:
        body += ["", f"## {title}"] + ([f"- {l}" for l in lines] or ["- 없음"])
    return summary, "\n".join(body) + "\n"


def save(today, text):
    folder = ms.DATA_DIR / "briefings"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"briefing_{today.isoformat()}.md"
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        out.write(text)
    return path
