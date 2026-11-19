#!/usr/bin/env python3
"""Fetch the calendar subscription and print its events as JSON.

The URL is read from ~/.local/state/qshell/calendar.url and never printed.
Flags: --cache-only  skip the download and use ~/.cache/qshell/calendar.ics
"""
import json
import os
import re
import sys
import time
import urllib.request
from datetime import date, datetime, timedelta, timezone

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover
    ZoneInfo = None

URL_FILE = os.path.expanduser("~/.local/state/qshell/calendar.url")
CACHE = os.path.expanduser("~/.cache/qshell/calendar.ics")


def out(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False))
    sys.stdout.write("\n")


def read_url():
    try:
        with open(URL_FILE) as f:
            return f.read().strip()
    except OSError:
        return ""


def download(url):
    req = urllib.request.Request(url, headers={"User-Agent": "ics-fetch"})
    with urllib.request.urlopen(req, timeout=15) as r:
        body = r.read()
    if b"BEGIN:VCALENDAR" not in body[:4096]:
        raise ValueError("not a calendar")
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    tmp = CACHE + ".tmp"
    with open(tmp, "wb") as f:
        f.write(body)
    os.replace(tmp, CACHE)
    return body


def unfold(text):
    lines = []
    for ln in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if ln[:1] in (" ", "\t") and lines:
            lines[-1] += ln[1:]
        else:
            lines.append(ln)
    return lines


def unescape(s):
    return re.sub(r"\\([nN,;\\])", lambda m: "\n" if m.group(1) in "nN" else m.group(1), s)


def parse_line(ln):
    # NAME;PARAM=V;PARAM="V:x":value
    m = re.match(r'^([^:;]+)((?:;(?:[^:;"]|"[^"]*")*)*):(.*)$', ln)
    if not m:
        return None
    params = {}
    for p in re.findall(r';((?:[^;"]|"[^"]*")*)', m.group(2)):
        k, _, v = p.partition("=")
        params[k.upper()] = v.strip('"')
    return m.group(1).upper(), params, m.group(3)


def to_dt(value, params):
    """Return (datetime aware-local, all_day)."""
    value = value.strip()
    if params.get("VALUE") == "DATE" or re.fullmatch(r"\d{8}", value):
        d = datetime.strptime(value[:8], "%Y%m%d")
        return d, True
    utc = value.endswith("Z")
    d = datetime.strptime(value.rstrip("Z"), "%Y%m%dT%H%M%S")
    if utc:
        d = d.replace(tzinfo=timezone.utc)
    elif params.get("TZID") and ZoneInfo:
        try:
            d = d.replace(tzinfo=ZoneInfo(params["TZID"]))
        except Exception:
            pass
    return d, False


def epoch(d, all_day):
    if all_day or d.tzinfo is None:
        return int(d.timestamp())  # naive -> system local
    return int(d.timestamp())


def parse(text):
    events = []
    cur = None
    for ln in unfold(text):
        if ln == "BEGIN:VEVENT":
            cur = {}
        elif ln == "END:VEVENT":
            if cur is not None and "DTSTART" in cur:
                try:
                    ev = build(cur)
                    if ev:
                        events.append(ev)
                except Exception:
                    pass
            cur = None
        elif cur is not None:
            p = parse_line(ln)
            if p and p[0] not in cur:
                cur[p[0]] = (p[1], p[2])
    events.sort(key=lambda e: (e["start"], e["end"]))
    return events


def build(f):
    sp, sv = f["DTSTART"]
    sd, all_day = to_dt(sv, sp)
    if "DTEND" in f:
        ep, ev = f["DTEND"]
        ed, _ = to_dt(ev, ep)
    elif all_day:
        ed = sd + timedelta(days=1)
    else:
        ed = sd
    start = epoch(sd, all_day)
    end = epoch(ed, all_day)
    if end < start:
        end = start
    local = datetime.fromtimestamp(start)
    get = lambda k: unescape(f[k][1]).strip() if k in f else ""
    return {
        "start": start,
        "end": end,
        "allDay": all_day,
        "date": local.strftime("%Y-%m-%d"),
        "title": " ".join(get("SUMMARY").split()),
        "location": " ".join(get("LOCATION").split()),
        "description": get("DESCRIPTION"),
    }


def main():
    cache_only = "--cache-only" in sys.argv
    url = "" if cache_only else read_url()
    if not cache_only and not url:
        out({"ok": False, "error": "no-url", "events": []})
        return
    stale = False
    body = None
    fetched = time.time()
    if not cache_only:
        try:
            body = download(url)
        except Exception:
            body = None
    if body is None:
        try:
            with open(CACHE, "rb") as f:
                body = f.read()
            fetched = os.path.getmtime(CACHE)
            stale = not cache_only
        except OSError:
            out({"ok": False, "error": "offline", "events": []})
            return
    events = parse(body.decode("utf-8", "replace"))
    out({"ok": True, "stale": stale, "fetched": int(fetched), "events": events})


if __name__ == "__main__":
    main()
