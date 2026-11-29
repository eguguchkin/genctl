#!/usr/bin/env python3
# Purpose: the `genctl watch` frame (SPEC §8). Panels (header · Engine +
#   Hardware · Metrics · Logs, pause p, quit q); the difference is
#   Metrics only: diffusion instead of tokens — s/image, s/step, and the
#   job's progress. An ANSI TUI (no curses dependency), a plain stream in a
#   pipe, --selfcheck for the battery.
#   Data: GET /health + /jobs (a live fact: the {"jobs": [...]} wrapper),
#   podman ps/inspect/logs, sysfs via watch_hw (the GENCTL_SYSFS_* faux
#   seam), du of the models and the cache volume.
#
#   Metrics (sources): Generation — warm s/image (the first run after the
#   server starts is torch.compile and is excluded from the average); Step —
#   s/step from the live job's progress.step deltas; Progress — the current
#   step/of/stage; Queue — status counters; Generated — the session: total +
#   i2i (resolved.mode); Resolution — the last job's resolved.
#
#   Error margin: a job's duration = "the completed time seen − started_at"
#   from polling (≤ interval); jobs completed between panel restarts — "—"
#   (honest).
#
# Side effects: read-only (HTTP/podman/files); never touches the stack.
# Limitations/assumptions: stdlib only, 3.8+; a missing field/source →
#   "—" (never "?"); an old/foreign API — degrade, do not crash; keys work
#   in a tty only (the terminal sits in cbreak mode while running).
import json
import os
import re
import select
import shutil
import signal
import socket
import subprocess
import sys
import termios
import threading
import time
import tty
import urllib.request
from collections import deque
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import watch_hw  # noqa: E402

# ── env (set by cmd_watch) ──────────────────────────────────────────────────
PORT = os.environ.get("GENCTL_WATCH_PORT", "8090")
INTERVAL = int(os.environ.get("GENCTL_WATCH_INTERVAL", "2"))
CONTAINER = os.environ.get("GENCTL_WATCH_CONTAINER", "")
PROFILE = os.environ.get("GENCTL_WATCH_PROFILE", "")
MODELS_DIR = os.environ.get("GENCTL_WATCH_MODELS_DIR", "")
CACHE_VOLUME = os.environ.get("GENCTL_WATCH_CACHE_VOLUME", "genctl-cache")

HEALTH_EVERY = 10          # /health every N ticks (every tick = noise in the access log)
BACKFILL_W = 1000          # a startup-history window (raw records per podman call)
BACKFILL_TARGET = 500      # enough clean lines to stop widening the window
BACKFILL_DEADLINE_S = 10.0 # the whole backfill budget; then the follow starts
BACKFILL_TIMEOUT_S = 5.0   # one podman call — a hung read cannot eat the budget
LABEL_W = 10               # the label column in panels: "Generation: "
BAR_W = 8                  # the RAM bar width


def http_get(path):
    # @param 1: string      # the API path ("/health")
    # @returns dict|list|None  # None = the server does not answer
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}{path}", timeout=3) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return None


def sh(args):
    # @param 1: string[]    # argv
    # @returns string         # stdout, '' on error
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""


def container_state():
    # @returns string   # running|exited|missing
    if CONTAINER and CONTAINER in sh(["podman", "ps", "--format", "{{.Names}}"]).split():
        return "running"
    if CONTAINER and sh(["podman", "container", "exists", CONTAINER]):
        return "exited"
    return "missing"


def container_uptime():
    # @returns string   # "1h 23m" | "—" (the container's StartedAt → delta)
    if not CONTAINER:
        return "—"
    started = parse_started_at(sh(["podman", "inspect", "-f", "{{.State.StartedAt}}", CONTAINER]))
    if started is None:
        return "—"
    s = int((datetime.now(started.tzinfo) - started).total_seconds())
    return f"{s // 3600}h {s % 3600 // 60}m" if s >= 3600 else f"{s // 60}m {s % 60}s"


def parse_started_at(raw):
    # @param 1: string    # podman StartedAt: «2026-11-27 12:53:34.134064493 +0300 MSK»
    #                       (a local format, NOT ISO — a live fact)
    # @returns datetime|None
    try:
        d, t, off, _name = raw.split()[:4]
        if "." in t:
            hms, frac = t.split(".", 1)
            t = f"{hms}.{frac[:6]}"
        return datetime.fromisoformat(f"{d} {t}{off}")
    except Exception:
        return None


def du_gb(path):
    # @param 1: string   # directory/file
    # @returns string    # «12.3» GiB | «—»
    out = sh(["du", "-s", path])
    if not out:
        return "—"
    try:
        return f"{int(out.split()[0]) / 1048576:.1f}"
    except (ValueError, IndexError):
        return "—"


def cache_gb():
    # @returns string   # the named volume's size via the podman mountpoint; "—"
    mp = sh(["podman", "volume", "inspect", CACHE_VOLUME, "--format", "{{.Mountpoint}}"])
    return du_gb(mp) if mp else "—"


# ── job tracker (the session) ───────────────────────────────────────────────
class Speed:
    """Counters from /jobs polling: warm s/image, s/step of the live job,
    completion counters (total / i2i)."""

    def __init__(self):
        self.seen = set()               # ids of already closed jobs
        self.warm_done = 0              # warm completions (the 1st of a session = cold)
        self.durations = deque(maxlen=20)        # warm durations, s
        self.last_duration = None       # the last duration, s
        self.completed_total = 0        # completions SINCE THE PANEL OPENED (the session)
        self.completed_i2i = 0
        self.hist_total = 0             # completions in the server's history (bootstrap)
        self.hist_i2i = 0
        self.running = {}               # id → (prev_step, poll_ts)
        self.step_deltas = deque(maxlen=32)      # s/step from deltas
        self.bootstrapped = False       # the /jobs history is already merged (a panel restart)

    def bootstrap(self, jobs):
        # @param 1: list|None  # the first successful /jobs body after the panel
        #   opens: restore Generation/Generated from the server's history
        #   (every completed job has started_at/completed_at), so a dashboard
        #   restart does not lose the average and the counters.
        #   Step is deliberately not restored: the server does not expose
        #   accumulated step timings — an honest "—" until a live job.
        if self.bootstrapped or not isinstance(jobs, list):
            return
        self.bootstrapped = True
        rows = []
        for j in jobs:
            if j.get("status") != "completed":
                continue
            try:
                t0 = datetime.fromisoformat(j["started_at"])
                t1 = datetime.fromisoformat(j["completed_at"])
                dur = (t1 - t0).total_seconds()
            except Exception:
                continue
            if dur <= 0:
                continue
            rows.append((t1, dur, (j.get("resolved") or {}).get("mode")))
        if not rows:
            return
        rows.sort()                                   # oldest to newest
        for j in jobs:
            if j.get("status") == "completed":
                self.seen.add(j.get("id"))   # update() will not recount them
        self.durations.clear()
        for _t, dur, _m in rows[-20:]:
            self.durations.append(dur)
        self.last_duration = rows[-1][1]
        self.hist_total = len(rows)
        self.hist_i2i = sum(1 for _t, _d, m in rows if m == "i2i")
        self.warm_done = 1   # history exists → the first compile run is already in the past

    def update(self, jobs):
        # @param 1: list|None  # the /jobs body (a list)
        now = time.time()
        if jobs is None:
            return
        for j in jobs:
            jid, status = j.get("id"), j.get("status")
            started = j.get("started_at")
            if status == "running":
                step = (j.get("progress") or {}).get("step")
                prev = self.running.get(jid)
                if prev and isinstance(step, int) and isinstance(prev[0], int) and step > prev[0]:
                    dt = now - prev[1]
                    if dt > 0:
                        self.step_deltas.append(dt / (step - prev[0]))
                self.running[jid] = (step, now)
            elif status == "completed" and jid not in self.seen:
                self.seen.add(jid)
                self.completed_total += 1
                if (j.get("resolved") or {}).get("mode") == "i2i":
                    self.completed_i2i += 1
                tracked = self.running.pop(jid, None)
                self.warm_done += 1
                if tracked is None:
                    continue  # completed before the panel opened — the duration is unknown
                dur = None
                if started:
                    try:
                        dur = now - datetime.fromisoformat(started).timestamp()
                    except Exception:
                        dur = None
                if dur and dur > 0:
                    self.last_duration = dur
                    if self.warm_done > 1:      # the first tracked one is compile
                        self.durations.append(dur)

    def step_stat(self):
        # @returns (float|None, float|None)  # (avg s/step, last s/step) — from the
        #   latest deltas WITHOUT fading: the last job's numbers stay until
        #   the next one (a user remark)
        if not self.step_deltas:
            return None, None
        avg = sum(self.step_deltas) / len(self.step_deltas)
        return avg, self.step_deltas[-1]

    def rows(self):
        # @returns dict  # values or None → "—" in the render
        avg = sum(self.durations) / len(self.durations) if self.durations else None
        return {"last": self.last_duration, "avg": avg,
                "total": self.completed_total, "i2i": self.completed_i2i,
                "hist": self.hist_total, "hist_i2i": self.hist_i2i}


def fmt(v, unit="", nd=1):
    # @returns string  # "8.2 s" | "—"
    if v is None:
        return "—"
    return f"{round(v, nd) if nd else int(v)}{unit}"


# ── bars ────────────────────────────────────────────────────────────────────
def ram_bar(used_frac, width=BAR_W):
    # @param 1: float|None  # used/total (0..1+)
    # @returns string       # "██░░░░░░"; no data → "—"
    if used_frac is None:
        return "—"
    f = int(min(max(used_frac, 0), 1) * width)
    return "█" * f + "░" * (width - f)


# ── color (tty only) ────────────────────────────────────────────────────────
_USE_COLOR = sys.stdout.isatty()


def c(text, code):
    # @param 1: string  # text
    # @param 2: string  # '31' red | '33' yellow
    # @returns string   # with the ANSI code in a tty, without — otherwise
    return f"\033[{code}m{text}\033[0m" if _USE_COLOR else text


def temp_col(v):
    # @returns string  # the colored "86.2°C" (>=90 red, >=80 yellow)
    s = fmt(v, "°C", 1)
    if v is None:
        return s
    return c(s, "31" if v >= 90 else "33" if v >= 80 else "")


# ── data streams ────────────────────────────────────────────────────────────
def log_noise(line):
    # @returns boolean  # True = a noise line of OUR OWN polling (the access
    #   log of GET /health and GET /jobs): the Logs panel hides them,
    #   otherwise every tick litters the frame; everything stays in the log
    #   file
    return '"GET /health' in line or '"GET /jobs' in line


_TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T(\d{2}:\d{2}:\d{2})(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\s?")


def trim_ts(line):
    # @returns string  # a podman stamp "2026-…T19:55:45.947175000+03:00 …" →
    #   "19:55:45 …"; an entry with an EMPTY body → "" (bare stamps are junk
    #   from tqdm's \r chunks, they broke the bar collapsing; a 2026-11-27
    #   remark); non-stamp lines pass as is
    m = _TS_RE.match(line)
    if not m:
        return line
    rest = line[m.end():]
    return f"{m.group(1)} {rest}" if rest.strip() else ""


_STAMP_RE = re.compile(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})) (.*)$")


def _stamp_split(line):
    # @returns (string, string)  # (the full RFC3339Nano stamp, the body);
    #   (None, the line) when it is not stamped. Stamps compare AS STRINGS:
    #   podman prints a fixed 9-digit fraction and one offset per log, so
    #   lexicographic == chronological (".5" < ".539" holds).
    m = _STAMP_RE.match(line)
    return (m.group(1), m.group(2)) if m else (None, line)


# A second source of the live rate AFTER reading the engine's code: the
# thenoise samplers draw a tqdm bar into stderr (samplers/euler.py:25 and
# others) — "sampling: 25%|…| 1/4 [00:00<00:00, 3.52it/s]", updates via \r
# (they can glue together in a podman line). The engine streams no progress
# callback over the API (thenoise has no WebSocket/SSE/metrics — only GET
# /jobs, which its web-UI also uses), so the bar from the log is the only
# sub-tick signal of "Step".
_BAR_RE = re.compile(
    r"(\w+):\s*\d+%\|[^|]*\|\s*(\d+)/(\d+)\s*\[[^\]]*,\s*([\d.?]+)\s*(it/s|s/it)\]")


def _bar_split(fragment):
    # @returns (dict|None, string)  # the bar dict and the non-bar tail. tqdm
    #   shares stderr with everything else, and conmon's buffering can glue a
    #   bar fragment with the next write (a torch UserWarning right after the
    #   bar's \r) — the bar then hid inside one long line and the fresh bar
    #   could not collapse it (live log 2026-11-29). The bar prefix parses as
    #   before; the tail goes to the log as regular text.
    m = _BAR_RE.search(fragment)
    if not m:
        return None, fragment
    try:
        its = float(m.group(4))
    except ValueError:
        its = None
    if its is not None and m.group(5) == "s/it":
        its = 1.0 / its
    bar = {"stage": m.group(1), "step": int(m.group(2)), "of": int(m.group(3)), "its": its}
    return bar, fragment[m.end():]


def parse_bar(fragment):
    # @param 1: string  # a log fragment (a chunk after \r)
    # @returns dict|None  # {'stage','step','of','its'} | None; it can be
    #   None — tqdm's first frame ("?it/s") is a recognizable bar without a rate
    return _bar_split(fragment)[0]


class LogStream:
    """A tail of `podman logs -f --timestamps` into a ring buffer (a background
    thread). The startup history is read by WINDOWS anchored to the log's own
    nanosecond stamps (windows go backward via `--until`, then ONE `--since`
    follow for the panel's lifetime): a naive full replay re-read the whole
    container log on every panel start (linear in uptime), a naive `--tail N`
    starved to an empty panel when the window was all our own polling noise
    (the design talk of 2026-11-29)."""

    def __init__(self, container, cap=500):
        self.lines = deque(maxlen=cap)
        self.live = {}                  # {'stage','step','of','its','ts'} from the tqdm bar
        self.step_secs = deque(maxlen=32)  # s/step from bars: the source of "Step (avg)"
        self._last_bar = False          # the previous line was a bar (for collapsing)
        self.proc = None
        self.container = container
        self._guard = None              # (stamp, bodies) — the follow boundary
        if container:
            threading.Thread(target=self._stream, daemon=True).start()

    def _fetch(self, args):
        # @returns list[string]|None  # raw stamped lines of ONE window; None
        #   = podman failed or hung (the call timeout) — the backfill stops
        try:
            r = subprocess.run(["podman", "logs"] + args + [self.container],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, timeout=BACKFILL_TIMEOUT_S)
        except (OSError, subprocess.SubprocessError):
            return None
        return r.stdout.splitlines() if r.returncode == 0 else None

    @staticmethod
    def _boundary(line, anchor, anchor_bodies):
        # @returns boolean  # a window line passes the backward boundary:
        #   `--until` is INCLUSIVE (verified live, podman 5.7), so a stamp
        #   equal to the anchor may hold entries we already took — a
        #   byte-EQUAL body drops, an unseen same-stamp line is kept (two
        #   entries in one nanosecond is near-impossible, but a wrong drop
        #   is unfixable while a near-dup is visible); a newer stamp is a
        #   defensive drop (should not happen from `--until`)
        s, b = _stamp_split(line)
        if s is None:
            return True
        if s > anchor:
            return False
        if s == anchor:
            return b not in anchor_bodies
        return True

    @staticmethod
    def _anchor_of(raw):
        # @returns (string, set)  # the oldest stamp of a window and the
        #   bodies sharing it — the boundary of the next (older) window
        pairs = [p for p in map(_stamp_split, raw) if p[0] is not None]
        if not pairs:
            return None, None
        oldest = min(s for s, _b in pairs)
        return oldest, {b for s, b in pairs if s == oldest}

    def _backfill(self, fetch, w=BACKFILL_W, target=BACKFILL_TARGET,
                  budget=BACKFILL_DEADLINE_S):
        # @param 1: callable   # fetch(args) → raw lines (the selfcheck seam)
        # @returns list[string]  # extra args for the follow: ("--since", T1);
        #   [] = nothing to anchor (an empty log, a failure) → a plain follow
        # Windows go backward from the tail. New log lines appending BETWEEN
        # the calls shift count-based windows (a dup or a gap), so the anchor
        # is TIME: the oldest stamp of the previous window. Exits: the clean
        # target / the time budget / a SHORT window — fewer raw lines came
        # back than asked, i.e. the log's beginning is behind us (counted
        # BEFORE the guards: the guards may legitimately drop boundary dups).
        deadline = time.monotonic() + budget
        hist = []                       # kept raw lines, oldest → newest
        anchor = anchor_bodies = None
        clean = 0
        while clean < target and time.monotonic() < deadline:
            args = ["--timestamps", "--tail", str(w)]
            if anchor:
                args += ["--until", anchor]
            raw = fetch(args)
            if not raw:                 # None (podman failed) or empty (exhausted)
                break
            short = len(raw) < w        # the log's beginning — counted pre-guard
            if anchor:
                raw = [r for r in raw if self._boundary(r, anchor, anchor_bodies)]
            if not raw:
                break                   # only boundary dups came back — exhausted
            hist = raw + hist           # older windows prepend
            clean += sum(1 for r in raw if not log_noise(trim_ts(r[:500])))
            if short:
                break
            anchor, anchor_bodies = self._anchor_of(raw)
        if not hist:
            return []
        g_ts, _g_body = _stamp_split(hist[-1])
        if g_ts is None:                # unstampable output — no anchor, no fill
            return []
        self._guard = (g_ts, {b for s, b in map(_stamp_split, hist) if s == g_ts})
        for line in hist:               # in log order: the bar collapsing needs it
            self.ingest(line)
        return ["--since", g_ts]

    def _skip_guard(self, line):
        # @returns boolean  # the follow starts --since T1 (INCLUSIVE): drop
        #   what the backfill already took — a stamp < T1, or == T1 with a
        #   byte-equal body (a same-stamp NEW body passes); the first newer
        #   stamp disarms the guard (log stamps are monotonic)
        if not self._guard:
            return False
        s, b = _stamp_split(line)
        if s is None:
            return False
        g_ts, g_bodies = self._guard
        if s < g_ts:
            return True
        if s == g_ts:
            return b in g_bodies
        self._guard = None
        return False

    def _stream(self):
        # the startup backfill first (bounded windows), then ONE follow for
        # the panel's lifetime. stderr=STDOUT is mandatory: podman mirrors
        # the container's stderr into its own stderr, and that is where
        # thenoise's kitchen (INFO) and the sampler's tqdm bar live (a
        # 2026-11-27 fact: without the merge the panel saw only stdout
        # access lines).
        try:
            follow = self._backfill(self._fetch)
        except Exception:
            # a failed backfill → today's behavior (a plain replay): drop
            # the partial fill so the follow does not duplicate it
            follow = []
            self.lines.clear()
            self.live.clear()
            self.step_secs.clear()
            self._last_bar = False
        try:
            self.proc = subprocess.Popen(
                ["podman", "logs", "--timestamps", "-f"] + follow + [self.container],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        except Exception:
            self.proc = None
            return
        for line in self.proc.stdout:
            if self._skip_guard(line):
                continue
            self.ingest(line)

    def close(self):
        # @returns void  # stop the follow child. Without this podman learns
        #   about the panel's death only on its NEXT write — on an idle
        #   server it lingers as an orphan (the 2026-11-29 review). No
        #   wait(): the panel exits right after, init reaps the child.
        if self.proc is None:
            return
        try:
            self.proc.terminate()
        except OSError:
            pass
        self.proc = None

    def ingest(self, line):
        # @param 1: string  # a raw podman-log line; stamp trim, noise filter,
        #   \r-fragment parsing (the bar collapses into the fresh position;
        #   text glued to a bar lands as its own line)
        line = trim_ts(line.rstrip("\n")[:500])
        if log_noise(line) or not line.strip():
            return  # empty entries (a stamp without a body) used to reset the bar flag →
            # the bar doubled; skip them entirely
        # empty \r-fragments (a trailing \r after the last bar) are dropped too:
        # they added an empty line and reset the bar flag, so 100% did not
        # replace 0% (a live-log fact of 2026-11-27)
        frags = [f for f in line.split("\r") if f.strip()]
        split = [_bar_split(f) for f in frags]
        if not any(b for b, _tail in split):
            self.lines.append(line)
            self._last_bar = False
            return
        last = max(i for i, (b, _t) in enumerate(split) if b)
        for i, (b, tail) in enumerate(split):
            tail = tail.strip()
            if b:
                b["ts"] = time.time()
                self.live = b  # a re-bind: a reader sees the old or the new dict whole
                if b.get("its"):
                    self.step_secs.append(1.0 / b["its"])  # the Step average — from the same bars
                if tail:
                    # text glued after the bar: the bar stays transient (live
                    # only), the text lands as a regular line, so a fresh bar
                    # will not collapse into it
                    self.lines.append(tail)
                    self._last_bar = False
                elif i == last:
                    # the bar does not multiply: a fresh position replaces the
                    # previous one; bars before the last one are transient only
                    if self._last_bar and self.lines:
                        self.lines[-1] = frags[i]
                    else:
                        self.lines.append(frags[i])
                    self._last_bar = True
            elif i > last and tail:
                # fragments after the last bar are regular text; junk BEFORE it
                # (e.g. a half-stripped stamp) stays dropped — the old rule
                self.lines.append(tail)
                self._last_bar = False

    def tail(self, n):
        # @returns string[]
        return list(self.lines)[-n:]


def log_col(line):
    # @returns string  # a colored line: WARN→yellow, ERROR/Traceback→red
    if "ERROR" in line or "Traceback" in line:
        return c(line, "31")
    if "WARN" in line or "WARNING" in line:
        return c(line, "33")
    return line


def gather():
    # @returns dict    # a snapshot of all panels' data for one tick. /health
    #   runs every HEALTH_EVERY ticks (and immediately when /jobs vanishes):
    #   polling it every tick litters the server's access log and the Logs
    #   panel; between polls model/edit live in the cache — static facts of
    #   a live server.
    global _health, _tick_n
    _tick_n += 1
    jobs_raw = http_get("/jobs")
    jobs = jobs_raw.get("jobs") if isinstance(jobs_raw, dict) else jobs_raw
    if _tick_n % HEALTH_EVERY == 1 or _health is None or jobs is None:
        _health = http_get("/health") or None
    health = _health or {}
    models = health.get("models")
    model = models[0] if isinstance(models, list) and models else health.get("model", "—")
    caps = health.get("capabilities") or {}
    image_caps = caps.get("image") or {}
    return {"state": container_state(), "uptime": container_uptime(),
            "model": model, "editing": image_caps.get("i2i"),
            "engine_ok": bool(health) or jobs is not None, "jobs": jobs,
            "models_du": du_gb(MODELS_DIR) if MODELS_DIR else "—",
            "cache_du": cache_gb()}


_health = None
_tick_n = 0


def hw_snapshot():
    # @returns dict  # a per-tick Hardware snapshot (sysfs can blink a field → None)
    mem = watch_hw.read_mem()
    gpu = watch_hw.read_gpu()
    total, avail = (mem or {}).get("total_gib"), (mem or {}).get("available_gib")
    used = round(total - avail, 1) if total is not None and avail is not None else None
    return {"cpu_temp": watch_hw.read_cpu_temp(), "gpu": gpu,
            "ram_used": used, "ram_total": total}


# ── panel contents: list[(plain, colored)] ──────────────────────────────────
def _kv(label, value_plain, value_col=None):
    # @returns (string, string)  # a "Metric: value" line; plain — for width
    #   math, colored — for output (escapes do not change width)
    plain = f"{label + ':':<{LABEL_W}} {value_plain}"
    col = f"{label + ':':<{LABEL_W}} {value_col if value_col is not None else value_plain}"
    return plain, col


def engine_panel(d):
    # @returns list[(plain, colored)]  # the Engine panel (flat lines)
    if not d["engine_ok"]:
        return [("unreachable", c("unreachable", "31"))]
    edit = {True: "yes", False: "no", None: "—"}.get(
        d["editing"] if isinstance(d["editing"], bool) else None, "—")
    return [
        _kv("Uptime", d["uptime"]),
        _kv("State", d["state"]),
        _kv("Model", str(d["model"])),
        _kv("Edit", edit),
        _kv("Weights disk", f"{d['models_du']} GiB"),
        _kv("Compile cache", f"{d['cache_du']} GiB"),
    ]


def hw_panel(hw):
    # @returns list[(plain, colored)]
    gpu = hw["gpu"] or {}
    g = lambda k: gpu.get(k)  # noqa: E731  # None → "—" by the render
    used, total = hw["ram_used"], hw["ram_total"]
    frac = used / total if used is not None and total else None
    ram_plain = f"{ram_bar(frac)} {fmt(used)}/{fmt(total, ' GiB')}" if used is not None else "—"
    ram_col = ram_plain if frac is None else (
        f"{c(ram_bar(frac), '31' if frac >= 0.9 else '33' if frac >= 0.8 else '')}"
        f" {fmt(used)}/{fmt(total, ' GiB')}")
    return [
        _kv("CPU temp", fmt(hw["cpu_temp"], "°C", 1), temp_col(hw["cpu_temp"])),
        _kv("GPU temp", fmt(g("temp_c"), "°C", 1), temp_col(g("temp_c"))),
        _kv("GPU freq", fmt(g("sclk_mhz"), " MHz", 0)),
        _kv("GPU load", fmt(g("busy_pct"), "%", 0)),
        _kv("GPU power", fmt(g("power_w"), " W", 0)),
        _kv("RAM", ram_plain, ram_col),
    ]


def metrics_panel(d, speed, live=None, bar_steps=None):
    # @returns list[(plain, colored)]  # the ONLY panel with its own specifics:
    #   diffusion instead of tokens
    jobs = d["jobs"] if isinstance(d["jobs"], list) else []
    st = [j.get("status", "?") for j in jobs]
    q = st.count("queued")
    sp = speed.rows()
    s_avg, s_last = speed.step_stat()
    if s_last is None and live and live.get("its"):
        s_last = 1.0 / live["its"]   # from the log's tqdm bar; NO time-based fading —
        # the last known value lives until the next job (a user remark: the
        # metric does not vanish on its own)
    if s_avg is None and bar_steps:
        s_avg = sum(bar_steps) / len(bar_steps)  # the average over the same bars
    progress = "—"
    for j in jobs:
        if j.get("status") == "running":
            p = j.get("progress") or {}
            step, of = p.get("step"), p.get("of")
            bar = ram_bar(step / of, 10) if (
                isinstance(step, int) and isinstance(of, int) and of) else None
            # a live bar from /jobs (the podman log delivers the tqdm bar in one
            # chunk at the end — conmon buffering; a user remark 2026-11-27)
            progress = f"{step}/{of} {bar} ({p.get('stage', '—')})" if bar else (
                f"{step}/{of} ({p.get('stage', '—')})")
            break
    gen = "—" if sp["total"] == 0 and not sp["hist"] else (
        f"session {sp['total']} · history {sp['hist']} (i2i {sp['hist_i2i']})")
    res = "—"
    if jobs:
        r = jobs[-1].get("resolved") or {}
        w, h = r.get("width"), r.get("height")
        if isinstance(w, int) and isinstance(h, int):
            res = f"{w}×{h}"
    return [
        _kv("Generation", f"{fmt(sp['avg'], ' s')} (avg) · {fmt(sp['last'], ' s')} (last)"),
        _kv("Step", f"{fmt(s_avg, ' s', 2)} (avg) · {fmt(s_last, ' s', 2)} (last)"),
        _kv("Progress", progress),
        _kv("Queue", f"{q} queued · {len(jobs)} total"),
        _kv("Generated", gen),
        _kv("Resolution", res),
    ]


# ── frame rendering ─────────────────────────────────────────────────────────
def _prow(row, inner):
    # @returns string  # a panel row's body: clip by the PLAIN length (escapes
    #   do not change width); the colored variant may break on clipping — a
    #   rare case, fine
    plain, col = row
    if len(plain) > inner:
        return plain[:inner]
    return col + " " * (inner - len(plain))


def _panel(title, rows, width):
    # @returns string[]  # the "┌─ title ─…┐" border; height = len(rows) + 2
    inner = width - 4
    out = ["┌─ " + title + " " + "─" * max(width - 5 - len(title), 1) + "┐"]
    for i in range(max(len(rows), 1)):
        out.append("│ " + _prow(rows[i] if i < len(rows) else ("", ""), inner) + " │")
    return out + ["└" + "─" * (width - 2) + "┘"]


def build_frame(d, speed, hw, logs, paused, W=None, H=None):
    # @returns string  # the frame: header + Engine|Hardware + Metrics +
    #   Logs; fits H lines (logs take the rest, min 3). The full
    #   width W — main_loop disables wrapping (\033[?7l), so a line exactly
    #   as wide as the terminal does not wrap and the border corner lives in
    #   the last column (no empty column).
    term = shutil.get_terminal_size((100, 30))
    W, H = W or term.columns, H or term.lines

    # header: an indent + the engine-state bullet (green/red) + the title
    bullet = c("●", "32" if d.get("engine_ok") else "31")
    left = f" {bullet} genctl watch | {socket.gethostname()} · 127.0.0.1:{PORT} · {PROFILE or '—'}"
    left_vis = f" ● genctl watch | {socket.gethostname()} · 127.0.0.1:{PORT} · {PROFILE or '—'}"
    right = ("PAUSED · p — resume" if paused else "logs: live, pause: p") + " | q — quit"
    mid = f"interval {INTERVAL} s"
    pad = max(W - len(left_vis) - len(right) - len(mid) - 4, 1)
    header = (left_vis + " " * pad + mid + "  " + right)[:W]
    # the colored bullet is substituted after the pad math (escapes do not change width)
    if _USE_COLOR:
        header = header.replace(" ● ", f" {bullet} ", 1)

    eng, hwp = engine_panel(d), hw_panel(hw)
    met = metrics_panel(d, speed, d.get("live"), d.get("bar_steps"))
    w1 = min(max(int(W * 0.52), 30), max(W - 32, 30))
    w2 = W - w1 - 1
    n_top = max(len(eng), len(hwp))
    t_l = _panel("Engine", eng + [("", "")] * (n_top - len(eng)), w1)
    t_r = _panel("Hardware", hwp + [("", "")] * (n_top - len(hwp)), w2)

    lines = [header] + [l + " " + r for l, r in zip(t_l, t_r)]
    lines += _panel("Metrics", met, W)
    h_logs = max(3, H - len(lines))
    inner = W - 4
    log_rows = [(ln[:inner], log_col(ln[:inner])) for ln in logs.tail(h_logs - 2)]
    log_rows += [("", "")] * (h_logs - 2 - len(log_rows))
    if not d.get("engine_ok", True) and all(not p for p, _c in log_rows):
        hint = "engine is down — genctl start <profile>"
        log_rows[0] = (hint, c(hint, "33"))
    lines += _panel("Logs", log_rows, W)
    return "\n".join(lines[:H])


def render_plain(d, speed):
    # @returns string  # a segment per panel, " | " — in a pipe
    parts = [" | ".join(p for p, _c in engine_panel(d)),
             " | ".join(p for p, _c in hw_panel(d["hw"])),
             " | ".join(p for p, _c in metrics_panel(d, speed, d.get("live"), d.get("bar_steps"))),
             (d.get("log_tail") or ["—"])[-1]]
    return " | ".join(parts)


def render_tui(d, speed, hw, logs, paused):
    # @returns string  # an ANSI frame. FIRST frame (and after a resize or a
    #   failed tick): 2J+H+J — a bare 2J without H leaves the cursor where
    #   it was — the frame printed from the shell's line and the screen
    #   drifted (a user remark). A STEADY tick: just ESC[H and an in-place
    #   overwrite of the whole W×H rectangle — the frame always fills the
    #   screen exactly, so every cell is rewritten and the screen never
    #   goes blank. The per-tick head erase (ESC[H ESC[J) was the flicker:
    #   the terminal paints the blank between parsing J and the arriving
    #   lines, one flash per tick (a curses-based TUI on the same terminal is
    #   flicker-free — curses draws a diff, no erase in the loop). The
    #   erase is also never at the TAIL: without a trailing \n the cursor
    #   rests ON the last cell of the frame (the border corner), and a
    #   tail \033[J erases from the cursor INCLUSIVELY — it wiped exactly
    #   that corner every tick (user remark 2026-11-29).
    term = shutil.get_terminal_size((100, 30))
    size = (term.columns, term.lines)
    full = (not getattr(render_tui, "_drawn", False)
            or getattr(render_tui, "_size", None) != size)
    render_tui._drawn = True
    render_tui._size = size
    head = "\033[2J\033[H\033[J" if full else "\033[H"
    frame = build_frame(d, speed, hw, logs, paused)
    return f"{head}\033[?25l{frame}"


def _tick(speed, logs, is_tty):
    # @param 1: Speed         # the session tracker
    # @param 2: LogStream     # the log stream
    # @param 3: boolean       # tty mode (a TUI frame) or a pipe (plain)
    # @returns void           # one update tick; ANY tick failure — a "tick
    #   failed: …" line and the panel lives on (never a traceback)
    try:
        d = gather()
        d["hw"] = hw_snapshot()
        d["log_tail"] = logs.tail(1)
        d["live"] = logs.live           # the live rate from the log's tqdm bar
        d["bar_steps"] = logs.step_secs  # the Step average from the same bars
        speed.bootstrap(d["jobs"])
        speed.update(d["jobs"] if isinstance(d["jobs"], list) else None)
        if is_tty:
            sys.stdout.write(render_tui(d, speed, d["hw"], logs, False))
            sys.stdout.flush()
        else:
            print(render_plain(d, speed), flush=True)
        return d
    except BrokenPipeError:
        raise
    except Exception as e:  # noqa: BLE001  a glitch of a source is no reason to kill the panel
        render_tui._drawn = False  # the next successful frame does a full redraw
        print(f"tick failed: {type(e).__name__}: {e}", flush=True)


def _catch_exit_signals():
    # @returns void  # SIGTERM/SIGHUP (an ssh window closed, a kill) raise
    #   SystemExit so main_loop's finally runs — without this the follow
    #   child outlives the panel (SIGKILL stays unhandleable, honestly)
    def _raise(*_a):
        raise SystemExit(1)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _raise)


def main_loop():
    speed = Speed()
    logs = LogStream(CONTAINER)
    _catch_exit_signals()
    is_tty = sys.stdout.isatty()
    paused = False
    last_d = last_hw = None
    fd = None
    old_attrs = None
    if is_tty:
        fd = sys.stdin.fileno()
        old_attrs = termios.tcgetattr(fd)
        tty.setcbreak(fd)
        # wrapping is off: a line exactly as wide as the terminal does not wrap —
        # the border draws its corner in the last column, the screen does not scroll
        sys.stdout.write("\033[?7l")
        sys.stdout.flush()
    try:
        while True:
            if not paused:
                out = _tick(speed, logs, is_tty)
                if out:
                    last_d, last_hw = out, out["hw"]
            if not is_tty:
                time.sleep(INTERVAL)
                continue
            r, _w, _x = select.select([sys.stdin], [], [], INTERVAL)
            if r:
                key = os.read(fd, 1).lower()
                if key == b"q":
                    break
                if key == b"p":
                    paused = not paused
                    render_tui._drawn = False  # after a pause — a full frame
                    if last_d:
                        sys.stdout.write(render_tui(last_d, speed, last_hw, logs, paused))
                        sys.stdout.flush()
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except Exception:
            pass
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stderr.fileno())
    except KeyboardInterrupt:
        pass
    finally:
        logs.close()  # the follow child must not outlive the panel
        if is_tty:
            termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
            sys.stdout.write("\033[?7h\033[?25h\033[0m")
            sys.stdout.flush()


# ── selfcheck (the battery: rc 0 = the panel is alive) ──────────────────────
def selfcheck():
    # @returns never   # an assert chain; prints "SELFCHECK: OK", rc 0
    import tempfile
    from datetime import timedelta, timezone

    sp = Speed()
    base = (datetime.now(timezone.utc) - timedelta(seconds=10)).isoformat()

    # tracker: an unknown completed → the duration is unknown (—)
    sp.update([{"id": "a", "status": "completed", "started_at": base,
                "resolved": {"width": 1024, "height": 1024, "mode": "t2i"}}])
    assert sp.warm_done == 1 and sp.last_duration is None, "unseen-completed: «—»"
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "running", "started_at": base}])
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "completed", "started_at": base,
                "resolved": {"width": 768, "height": 1024, "mode": "i2i"}}])
    assert sp.warm_done == 2 and len(sp.durations) == 1, "tracked job: warm duration"
    assert sp.completed_total == 2 and sp.completed_i2i == 1, "counters by resolved.mode"
    sp.update([{"id": "c", "status": "running", "started_at": base,
                "progress": {"stage": "sampling", "step": 2, "of": 8}}])
    sp.update([{"id": "c", "status": "running", "started_at": base,
                "progress": {"stage": "sampling", "step": 6, "of": 8}}])
    s_avg, s_last = sp.step_stat()
    assert s_avg and s_last and s_last > 0, "s/step from progress.step deltas"
    time.sleep(1.05)
    assert sp.step_stat() == (s_avg, s_last), "Step does not fade after the job"

    # the RAM bar
    assert ram_bar(0.5) == "████░░░░" and ram_bar(None) == "—", "RAM bar"

    # sysfs: fake trees via the GENCTL_* seam (an analogue of prod reads)
    tmp = tempfile.mkdtemp()
    drm = os.path.join(tmp, "drm", "card0", "device")
    hwm = os.path.join(drm, "hwmon", "hwmon0")
    os.makedirs(hwm)
    open(os.path.join(drm, "vendor"), "w").write("0x1002")
    open(os.path.join(drm, "gpu_busy_percent"), "w").write("87")
    for name, val in (("temp1_input", "87000"), ("freq1_input", "2750000000"),
                      ("power1_input", "120000000")):
        open(os.path.join(hwm, name), "w").write(val)
    k10 = os.path.join(tmp, "hwmon", "hwmon1")
    os.makedirs(k10)
    open(os.path.join(k10, "name"), "w").write("k10temp")
    open(os.path.join(k10, "temp1_input"), "w").write("86200")
    memf = os.path.join(tmp, "meminfo")
    open(memf, "w").write("MemTotal:       128708924 kB\nMemAvailable:    46208924 kB\n")
    os.environ["GENCTL_SYSFS_DRM"] = os.path.join(tmp, "drm")
    os.environ["GENCTL_SYSFS_HWMON"] = os.path.join(tmp, "hwmon")
    os.environ["GENCTL_PROC_MEMINFO"] = memf
    try:
        gpu = watch_hw.read_gpu()
        assert gpu and gpu["temp_c"] == 87.0 and gpu["busy_pct"] == 87.0, "gpu sysfs"
        assert gpu["sclk_mhz"] == 2750.0 and gpu["power_w"] == 120.0, "freq/power scales"
        assert watch_hw.read_cpu_temp() == 86.2, "k10temp"
        mem = watch_hw.read_mem()
        assert mem == {"available_gib": 44.1, "total_gib": 122.7}, "meminfo"
        hw = hw_snapshot()
        assert hw["ram_used"] == 78.6 and hw["gpu"]["temp_c"] == 87.0, "hardware slice"
    finally:
        for k in ("GENCTL_SYSFS_DRM", "GENCTL_SYSFS_HWMON", "GENCTL_PROC_MEMINFO"):
            os.environ.pop(k, None)
    # degradation: an empty tree → None in its own fields, panels print "—"
    os.environ["GENCTL_SYSFS_DRM"] = os.path.join(tmp, "empty")
    os.environ["GENCTL_SYSFS_HWMON"] = os.path.join(tmp, "empty")
    os.environ["GENCTL_PROC_MEMINFO"] = os.path.join(tmp, "nope")
    try:
        assert watch_hw.read_gpu() is None and watch_hw.read_cpu_temp() is None, "no card → None"
        hw_empty = hw_snapshot()
        hw_rows = hw_panel(hw_empty)
        assert all("—" in p for p, _c in hw_rows), "hardware degrades to em-dash"
    finally:
        for k in ("GENCTL_SYSFS_DRM", "GENCTL_SYSFS_HWMON", "GENCTL_PROC_MEMINFO"):
            os.environ.pop(k, None)

    # frame: all panels present, fits the height
    d = {"state": "running", "uptime": "1h 0m", "model": "anima", "editing": True,
         "engine_ok": True, "models_du": "16.1", "cache_du": "3.0",
         "jobs": [{"id": "x", "status": "running",
                   "progress": {"stage": "sampling", "step": 6, "of": 15}},
                  {"id": "y", "status": "queued"},
                  {"id": "b", "status": "completed",
                   "resolved": {"width": 1024, "height": 768, "mode": "i2i"}}],
         "hw": hw, "log_tail": ["…"]}
    logs_src = [f"{time.strftime('%H:%M:%S')} line {i}" + (" WARNING x" if i % 5 == 0 else "")
                for i in range(40)]

    class _FakeLogs:
        def tail(self, n):
            return logs_src[-n:]
    logs = _FakeLogs()
    frame = build_frame(d, sp, hw, logs, paused=False, W=100, H=30)
    assert len(frame.splitlines()) == 30, "frame fills the screen exactly (no empty lines below)"
    assert all(len(l) <= 100 for l in frame.splitlines()), "lines within full width (?7l)"
    assert "┘" in frame.splitlines()[-1][-3:], "corner in the last column"
    for token in ("genctl watch", "●", "Engine", "Hardware", "Metrics", "Logs",
                  "Uptime", "Model", "anima", "Edit", "yes", "Weights disk", "Compile cache",
                  "CPU temp", "GPU temp", "GPU freq", "GPU load", "GPU power", "RAM",
                  "Generation", "Step", "Progress", "6/15 ████░░░░░░ (sampling)", "Queue",
                  "queued", "Generated", "session 2", "Resolution",
                  "1024×768", "interval 2 s", "q — quit"):
        assert token in frame, f"{token!r} missing from frame"
    # pause changes the header
    assert "PAUSED" in build_frame(d, sp, hw, logs, paused=True, W=100, H=30), "paused header"

    # (1) our own polling noise does not reach Logs
    assert log_noise('2026-11-27T10:00:00 INFO:     "GET /health HTTP/1.1" 200 OK'), "/health noise"
    assert log_noise('INFO: "GET /jobs HTTP/1.1" 200 OK'), "/jobs noise"
    assert not log_noise("2026-11-27 SMOKE: OK"), "non-noise stays"

    # (2) a panel restart: avg/last/counters are restored from the /jobs
    #     history; Step honestly stays "—"
    iso = (datetime.now(timezone.utc) - timedelta(seconds=30)).isoformat()
    hist_jobs = [
        {"id": "h1", "status": "completed", "started_at": iso,
         "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=16)).isoformat(),
         "resolved": {"width": 1024, "height": 768, "mode": "t2i"}},
        {"id": "h2", "status": "completed", "started_at": iso,
         "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=10)).isoformat(),
         "resolved": {"width": 1024, "height": 768, "mode": "i2i"}},
        {"id": "h3", "status": "completed", "started_at": "garbage",
         "completed_at": "garbage", "resolved": {}},
    ]
    sp2 = Speed()
    sp2.bootstrap(hist_jobs)
    assert sp2.bootstrapped and len(sp2.durations) == 2, "bootstrap: 2 valid durations"
    assert sp2.completed_total == 0, "bootstrap does NOT touch the session (own jobs only)"
    assert sp2.hist_total == 2 and sp2.hist_i2i == 1, "bootstrap: history counters"
    assert abs(sp2.last_duration - 20.0) < 0.05, "bootstrap: last ≈ 20 s"
    assert sp2.step_stat() == (None, None), "Step is em-dash after restart"
    r2 = sp2.rows()
    assert abs(r2["avg"] - 17.0) < 0.05, "bootstrap: avg ≈ 17"
    sp2.bootstrap(hist_jobs)  # a second call is a no-op
    assert sp2.hist_total == 2, "bootstrap happens once"
    sp2.update(hist_jobs)     # the same jobs — update does not recount (seen)
    assert sp2.completed_total == 0, "bootstrap+update without double counting"
    # (6) the session counter counts exactly the NEW completions after the panel opens
    sp2.update([{"id": "q1", "status": "running", "started_at": iso}])
    sp2.update([{"id": "q1", "status": "completed", "started_at": iso,
                 "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=8)).isoformat(),
                 "resolved": {"width": 512, "height": 512, "mode": "t2i"}}])
    assert sp2.completed_total == 1 and sp2.hist_total == 2, "session/history tracked separately"
    m_rows = metrics_panel({"jobs": hist_jobs, "engine_ok": True}, sp2)
    assert "session 1 · history 2 (i2i 1)" in m_rows[4][0], "Generated row format"

    # (5) a timestamp without date and nanoseconds
    assert trim_ts('2026-11-27T19:55:45.947175000+03:00 INFO:     1.2.3.4 - "GET /x"') == \
        '19:55:45 INFO:     1.2.3.4 - "GET /x"', "timestamp without date/nanoseconds"
    assert trim_ts("SMOKE: OK") == "SMOKE: OK", "non-timestamp passes as is"

    # (7) the live Step from the sampler's tqdm bar (the podman log), including the s/it form
    bar = parse_bar("sampling:  25%|██▌       | 1/4 [00:00<00:00,  3.52it/s]")
    assert bar == {"stage": "sampling", "step": 1, "of": 4, "its": 3.52}, "tqdm bar parser"
    slow = parse_bar("sampling:  10%|█         | 1/10 [00:02<00:23,  2.34s/it]")
    assert slow and abs(slow["its"] - 1 / 2.34) < 0.01, "s/it → it/s"
    q = parse_bar("sampling:   0%|          | 0/4 [00:00<?, ?it/s]")
    assert q and q["its"] is None and q["step"] == 0 and q["of"] == 4, \
        "first frame ?it/s — recognizable bar without a rate"
    assert parse_bar("SMOKE: OK") is None and parse_bar("") is None, "non-bar → None"
    m_live = metrics_panel({"jobs": [], "engine_ok": True}, sp2,
                           {"stage": "sampling", "step": 1, "of": 4, "its": 3.52,
                            "ts": time.time()})
    assert "0.28" in m_live[1][0], "Step lives from the log for sub-tick jobs"
    m_avg = metrics_panel({"jobs": [], "engine_ok": True}, sp2, None,
                          [0.30, 0.28, 0.28])
    assert "0.29" in m_avg[1][0], "Step (avg) from bars when deltas are empty"

    # (8) the bar does not multiply: tqdm chunks → one line (a fresh
    #     position); a bare stamp (an empty body) neither resets the bar flag nor shows
    ls = LogStream("")
    for i in range(1, 4):
        ls.ingest("sampling: %d%%|██     | %d/4 [00:00<00:00,  3.50it/s]" % (i * 25, i))
    assert len(ls.lines) == 1 and "3/4" in ls.lines[0], "bar collapsed into one line"
    assert ls.live["step"] == 3, "live rate from the last chunk"
    ls.ingest("2026-11-27T22:47:52.000000000+03:00 ")  # a bare stamp between chunks
    ls.ingest("2026-11-27T22:47:52.000000000+03:00 sampling: 100%|██████████| 4/4 [...,  3.51it/s]")
    assert len(ls.lines) == 1 and "4/4" in ls.lines[0], \
        "bare timestamp gone, bar replaced without duplication"
    assert trim_ts("2026-11-27T22:47:51.123+03:00 ") == "", "empty body → empty string"
    ls.ingest("20:35:44 INFO:thenoise.jobs:image job completed")
    assert len(ls.lines) == 2 and "INFO" in ls.lines[-1], "regular line appended after the bar"
    # a trailing \r after a bar + the next bar as a separate entry without a
    # stamp — exactly how podman delivers them live: exactly ONE 100% line must remain
    ls2 = LogStream("")
    ls2.ingest("2026-11-27T22:35:16.1+03:00 \rsampling:   0%|          | 0/4 [00:00<?, ?it/s]\r")
    ls2.ingest("sampling: 100%|██████████| 4/4 [00:01<00:00,  3.50it/s]")
    assert len(ls2.lines) == 1 and "4/4" in ls2.lines[0], \
        "0% replaced by 100% despite the trailing \\r (no duplication)"
    # (9) text glued to a bar fragment (a torch UserWarning right after the
    #     bar's \r): the bar stays transient (live only), the text lands as
    #     its own line, and a fresh bar does not collapse into it
    ls3 = LogStream("")
    ls3.ingest("2026-11-29T10:00:00+03:00 \rsampling:   0%|          | 0/15 [00:00<?, ?it/s]"
               "/opt/thenoise/site-packages/torch/autograd_cache.py:707: UserWarning: QuantizedTensor")
    assert ls3.live["step"] == 0, "glued chunk: the bar prefix still updates live"
    assert len(ls3.lines) == 1 and "UserWarning" in ls3.lines[0] \
        and "sampling" not in ls3.lines[0], "glued tail lands as its own line, bar text stripped"
    ls3.ingest("sampling: 100%|██████████| 15/15 [00:06<00:00,  2.41it/s]")
    assert len(ls3.lines) == 2 and ls3.lines[-1].startswith("sampling: 100%"), \
        "a fresh bar does not collapse into the glued tail"
    # the Step from the log lives without fading: an old ts does not spoil the value
    m_old = metrics_panel({"jobs": [], "engine_ok": True}, sp2,
                          {"stage": "sampling", "its": 3.52, "ts": 0})
    assert "0.28" in m_old[1][0], "Step does not vanish after the job"

    # (10) the startup backfill: windows backward by ns anchors, byte-compare
    #     boundary guards — no duplicates, no gaps; the follow gets --since
    def make_log(n):                    # every 50th record is "kitchen", the rest is noise
        rows = []
        for i in range(n):
            body = (f"INFO:thenoise.jobs:image job completed {i}" if i % 50 == 7
                    else 'INFO:     1.2.3.4 - "GET /jobs HTTP/1.1" 200 OK')
            rows.append(f"2026-11-29T12:{i // 60:02d}:{i % 60:02d}.{i:09d}+03:00 {body}")
        return rows

    fake_log = make_log(300)
    calls = []

    def fake_fetch(args):
        calls.append(list(args))
        until = None
        for a, b in zip(args, args[1:]):
            if a == "--until":
                until = b
        pool = fake_log if until is None else \
            [r for r in fake_log if r.split(" ", 1)[0] <= until]
        return pool[-6:]

    ls4 = LogStream("")
    follow = ls4._backfill(fake_fetch, w=6, target=5, budget=60)
    assert calls[0] == ["--timestamps", "--tail", "6"], "the first window reads the tail"
    assert calls[1][0:2] == ["--timestamps", "--tail"] and "--until" in calls[1], \
        "the next window anchors via --until"
    assert follow == ["--since", fake_log[-1].split(" ", 1)[0]], \
        "the follow is anchored at the first window's newest stamp"
    assert len(ls4.lines) == 5 and "GET /jobs" not in "".join(ls4.lines), \
        "the target counts CLEAN lines; the noise never reaches the ring"
    assert ls4.lines[0].endswith("job completed 57") \
        and ls4.lines[-1].endswith("job completed 257"), \
        "the backfill fills oldest → newest (the bar collapsing needs log order)"
    assert ls4._guard[0] == fake_log[-1].split(" ", 1)[0], "the follow guard sits on T1"

    # boundary guards: a byte-equal body drops, a same-stamp NEW body passes
    sib = "2026-11-29T12:05:00.000000000+03:00"
    assert LogStream._boundary(f"{sib} body-A", sib, {"body-A"}) is False, "dup drops"
    assert LogStream._boundary(f"{sib} body-B", sib, {"body-A"}) is True, \
        "a same-stamp unseen sibling is kept"
    assert LogStream._boundary(f"{sib} x", "2026-11-29T12:05:00.000000001+03:00", set()) is True
    assert LogStream._boundary(f"{sib} x", "2026-11-29T12:04:59.999999999+03:00", set()) is False, \
        "newer than the anchor — a defensive drop"
    assert LogStream._boundary("no stamp here", sib, set()) is True, "unstamped passes"

    ls5 = LogStream("")
    ls5._guard = (sib, {"body-A"})
    assert ls5._skip_guard(f"{sib} body-A") is True, "the follow re-delivers the boundary line"
    assert ls5._skip_guard(f"{sib} body-C") is False, "a same-stamp new body passes"
    assert ls5._skip_guard("2026-11-29T12:04:59.000000000+03:00 x") is True, "older drops"
    assert ls5._skip_guard("2026-11-29T12:05:00.000000001+03:00 x") is False \
        and ls5._guard is None, "the first newer stamp disarms the guard"

    # the deadline: no window when the budget is already spent, a plain follow
    ls6 = LogStream("")
    assert ls6._backfill(fake_fetch, w=6, target=5, budget=0) == []
    assert not ls6.lines and ls6._guard is None, "a spent budget → no fill, no guard"

    # a short window = the log's beginning: one call, then stop (pre-guard count)
    small = make_log(4)
    seen = []

    def fetch_small(args):
        seen.append(1)
        return small[-6:]
    ls7 = LogStream("")
    f7 = ls7._backfill(fetch_small, w=6, target=100, budget=60)
    assert len(seen) == 1 and f7 == ["--since", small[-1].split(" ", 1)[0]] \
        and not ls7.lines, "a short window stops the loop, all-noise → empty ring"

    # (11) close(): the follow child is terminated explicitly — no orphans
    ls8 = LogStream("")
    ls8.close()  # proc None → a no-op

    class _FakeProc:
        def __init__(self):
            self.terminated = False
        def terminate(self):
            self.terminated = True
    fp = _FakeProc()
    ls8.proc = fp
    ls8.close()
    assert fp.terminated and ls8.proc is None, "close terminates the follow"

    _catch_exit_signals()
    assert signal.getsignal(signal.SIGTERM).__name__ == "_raise" \
        and signal.getsignal(signal.SIGHUP).__name__ == "_raise", \
        "SIGTERM/SIGHUP route into the finally (the close included)"

    # (3) a frame without a trailing \n, erase at the HEAD — a tail J would
    #     wipe the corner cell the cursor rests on
    frame_tui = render_tui(d, sp, hw, logs, paused=False)
    assert frame_tui.startswith("\033[2J\033[H\033[J"), "first frame: full clear"
    frame_tui2 = render_tui(d, sp, hw, logs, paused=False)
    assert frame_tui2.startswith("\033[H") and "\033[J" not in frame_tui2, \
        "steady tick: home + in-place overwrite, no erase anywhere (the flicker fix)"
    assert frame_tui2.endswith("┘") and not frame_tui2.endswith("\n"), "no frame scroll"
    assert "\033[J" not in frame_tui2[-20:], "the tail erase must not sit on the corner cell"

    # engine down: the frame is meaningful — "unreachable" + the start hint in Logs
    d_down = dict(d, engine_ok=False)
    empty_logs = _FakeLogs.__new__(_FakeLogs)
    empty_logs.tail = lambda n: []
    f_down = build_frame(d_down, sp, hw, empty_logs, paused=False, W=100, H=30)
    assert "unreachable" in f_down and "genctl start" in f_down, "hint when the engine is down"
    assert "●" in f_down, "state bullet in the header even when the engine is down"

    # a tick failure does not kill the panel: a "tick failed" line, no traceback
    import io
    real_gather = globals()["gather"]

    def _boom():
        raise RuntimeError("http glitch")
    globals()["gather"] = _boom  # _tick takes the global name
    buf = io.StringIO()
    _stdout, sys.stdout = sys.stdout, buf
    try:
        _tick(sp, empty_logs, False)
    finally:
        sys.stdout = _stdout
        globals()["gather"] = real_gather
    assert "RuntimeError" in buf.getvalue() and "Traceback" not in buf.getvalue(), \
        "tick failure → one line, panel survives"

    plain = render_plain({"state": "missing", "uptime": "—", "model": "—", "editing": None,
                          "engine_ok": False, "jobs": None, "models_du": "—",
                          "cache_du": "—", "hw": {"cpu_temp": None, "gpu": None,
                                                  "ram_used": None, "ram_total": None},
                          "log_tail": ["—"]}, sp)
    assert "|" in plain and "—" in plain, "plain stream degrades, does not crash"

    # podman StartedAt — a local format with a timezone name (a live fact)
    st = parse_started_at("2026-11-27 12:53:34.134064493 +0300 MSK")
    assert st is not None and st.tzinfo is not None, "podman StartedAt parses"
    assert parse_started_at("garbage") is None, "garbage → None, no crash"
    # regression: a local variable must not shadow the tty module (setcbreak)
    import inspect
    import re
    assert not re.search(r"^\s*tty\s*=", inspect.getsource(main_loop), re.M), \
        "module tty shadow"
    print("SELFCHECK: OK")
    raise SystemExit(0)


if __name__ == "__main__":
    if "--selfcheck" in sys.argv:
        selfcheck()
    main_loop()
