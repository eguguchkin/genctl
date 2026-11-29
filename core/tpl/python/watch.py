#!/usr/bin/env python3
# Purpose: the `genctl watch` frame (SPEC §8). Panels (header · Engine +
#   Hardware · Metrics · Speed · Logs, pause p, quit q); the difference is
#   Metrics only: diffusion instead of tokens — s/image, s/step, and the
#   job's progress. An ANSI TUI (no curses dependency), a plain stream in a
#   pipe, --selfcheck for the battery.
#   Data: GET /health + /jobs (EXP-001 fact: the {"jobs": [...]} wrapper),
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
SPARK_UTF = "▁▂▃▄▅▆▇█"
SPARK_ASCII = " .:-=+*#"
SPARK = SPARK_UTF if (sys.stdout.encoding or "").lower().startswith("utf") else SPARK_ASCII
SPARK_W = 32               # the Speed timeline width (glyphs)
SPARK_PAD = "·" if SPARK is SPARK_UTF else "."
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
    #                       (a local format, NOT ISO — EXP-001 fact)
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
def _mode_bucket(m):
    # @returns str  # the timeline bucket: t2i/i2i/video; the engine's video
    #   modes (t2v/i2v/flf2v/ref2v) fold into one "video", unknown → t2i
    if m in ("t2v", "i2v", "flf2v", "ref2v"):
        return "video"
    return m if m in ("t2i", "i2i") else "t2i"


class Speed:
    """Counters from /jobs polling: warm s/image (total and per mode),
    s/step of the live job, completion counters (total / i2i)."""

    def __init__(self):
        self.seen = set()               # ids of already closed jobs
        self.warm_done = 0              # warm completions (the 1st of a session = cold)
        self.durations = deque(maxlen=20)        # warm durations, s
        self.hist = {"t2i": deque(maxlen=32), "i2i": deque(maxlen=32),
                     "video": deque(maxlen=32)}  # per mode
        self.timeline = {"t2i": deque([None] * SPARK_W, maxlen=SPARK_W),
                         "i2i": deque([None] * SPARK_W, maxlen=SPARK_W),
                         "video": deque([None] * SPARK_W, maxlen=SPARK_W)}  # glyph/tick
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
        for _t, dur, m in rows:
            self.hist[_mode_bucket(m)].append(dur)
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
                mode = _mode_bucket((j.get("resolved") or {}).get("mode"))
                if mode == "i2i":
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
                        self.hist[mode].append(dur)

    def sample(self):
        # @returns void   # ONE timeline glyph per tick: the mode's value = the
        #   last known s/image (it carries over between jobs, so the tape
        #   advances every tick; a new job enters with its own glyph)
        for mode in self.timeline:
            cur = self.hist[mode][-1] if self.hist[mode] else None
            self.timeline[mode].append(cur)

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


# ── the Speed timeline / bar ────────────────────────────────────────────────
def ram_bar(used_frac, width=BAR_W):
    # @param 1: float|None  # used/total (0..1+)
    # @returns string       # "██░░░░░░"; no data → "—"
    if used_frac is None:
        return "—"
    f = int(min(max(used_frac, 0), 1) * width)
    return "█" * f + "░" * (width - f)


def _tl_glyphs(vals):
    # @param 1: (float|None)[]  # a window of ticks (None = no jobs of this mode)
    # @returns string          # a glyph per tick; None → "·"; min–max
    #   normalization over the window (against the max, close values all
    #   saturated into a solid block — a user remark)
    nums = [v for v in vals if v is not None]
    if not nums:
        return SPARK_PAD * len(vals)
    mn, mx = min(nums), max(nums)
    out = []
    for v in vals:
        if v is None:
            out.append(SPARK_PAD)
        elif mx <= mn:
            out.append(SPARK[len(SPARK) // 2])
        else:
            out.append(SPARK[min(int((v - mn) / (mx - mn) * (len(SPARK) - 1)), len(SPARK) - 1)])
    return "".join(out)


def speed_panel(speed):
    # @returns list[(plain, colored)]  # a per-tick s/image timeline:
    #   shifted by one glyph EVERY tick, a job enters with its own glyph (a
    #   user remark 2026-11-27: "it must shift on every tick")
    out = []
    for mode, label in (("t2i", "gen"), ("i2i", "edit"), ("video", "video")):
        last = fmt(speed.hist[mode][-1], " s") if speed.hist[mode] else "—"
        out.append(_kv(label, f"{_tl_glyphs(speed.timeline[mode])} {last}"))
    return out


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
    thread)."""

    def __init__(self, container, cap=500):
        self.lines = deque(maxlen=cap)
        self.live = {}                  # {'stage','step','of','its','ts'} from the tqdm bar
        self.step_secs = deque(maxlen=32)  # s/step from bars: the source of "Step (avg)"
        self._last_bar = False          # the previous line was a bar (for collapsing)
        self.proc = None
        if container:
            try:
                # stderr=STDOUT is mandatory: podman mirrors the container's stderr into
                # its own stderr, and that is where thenoise's kitchen (INFO)
                # and the sampler's tqdm bar live (a 2026-11-27 fact: without
                # the merge the panel saw only stdout access lines). We read
                # the log IN FULL: the "tail" comes AFTER filtering (a deque
                # cap, the last 500 clean lines) — a raw-record cap left the
                # panel empty: with the server idle the tail was all polling
                # noise and the kitchen sank deeper
                self.proc = subprocess.Popen(
                    ["podman", "logs", "--timestamps", "-f", container],
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                threading.Thread(target=self._pump, daemon=True).start()
            except Exception:
                self.proc = None

    def _pump(self):
        for line in self.proc.stdout:
            self.ingest(line)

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
    vram = g("vram_used")
    return [
        _kv("CPU temp", fmt(hw["cpu_temp"], "°C", 1), temp_col(hw["cpu_temp"])),
        _kv("GPU temp", fmt(g("temp_c"), "°C", 1), temp_col(g("temp_c"))),
        _kv("GPU freq", fmt(g("sclk_mhz"), " MHz", 0)),
        _kv("GPU load", fmt(g("busy_pct"), "%", 0)),
        _kv("GPU power", fmt(g("power_w"), " W", 0)),
        _kv("VRAM", fmt(vram and vram / 1073741824, " GiB", 1)),
        _kv("GTT", fmt(g("gtt_used") and g("gtt_used") / 1073741824, " GiB", 1)),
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
    #   Speed + Logs; fits H lines (logs take the rest, min 3). The full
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
    met, spd = metrics_panel(d, speed, d.get("live"), d.get("bar_steps")), speed_panel(speed)
    w1 = min(max(int(W * 0.52), 30), max(W - 32, 30))
    w2 = W - w1 - 1
    n_top = max(len(eng), len(hwp))
    t_l = _panel("Engine", eng + [("", "")] * (n_top - len(eng)), w1)
    t_r = _panel("Hardware", hwp + [("", "")] * (n_top - len(hwp)), w2)

    lines = [header] + [l + " " + r for l, r in zip(t_l, t_r)]
    lines += _panel("Metrics", met, W)
    lines += _panel("Speed", spd, W)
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
             " | ".join(p for p, _c in speed_panel(speed)),
             (d.get("log_tail") or ["—"])[-1]]
    return " | ".join(parts)


def render_tui(d, speed, hw, logs, paused):
    # @returns string  # an ANSI frame: the FIRST frame 2J+H (a bare 2J
    #   without H leaves the cursor where it was — the frame printed from the
    #   shell's line and the screen drifted, a user remark); every frame
    #   starts with H+J — erase the old frame BEFORE drawing. The erase is
    #   NOT at the tail: without a trailing \n the cursor rests ON the last
    #   cell of the frame (the border corner), and a tail \033[J erases from
    #   the cursor INCLUSIVELY — it wiped exactly the corner every tick
    #   (user remark 2026-11-29: the bottom corner missing while the rest of
    #   the border drew fine).
    term = shutil.get_terminal_size((100, 30))
    clear = "\033[2J\033[H\033[J" if not getattr(render_tui, "_drawn", False) else "\033[H\033[J"
    render_tui._drawn = True
    frame = build_frame(d, speed, hw, logs, paused)
    return f"{clear}\033[?25l{frame}"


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
        speed.sample()  # a Speed-timeline tick: one glyph shift per tick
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


def main_loop():
    speed = Speed()
    logs = LogStream(CONTAINER)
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
    assert len(sp.hist["i2i"]) == 1, "per-mode history"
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
    # the per-tick timeline: one glyph shift per tick
    assert _tl_glyphs(sp.timeline["t2i"]) == "·" * SPARK_W, "empty timeline — all dots"
    sp.sample()
    sp.sample()
    assert sp.timeline["t2i"][0] is None and len(sp.timeline["t2i"]) == SPARK_W, \
        "timeline: fixed-width window, sliding"
    sp.hist["t2i"].append(8.0)
    sp.sample()
    assert _tl_glyphs(sp.timeline["t2i"])[-1] == SPARK[len(SPARK) // 2], \
        "single value — mid glyph (no saturation)"
    assert _tl_glyphs([0.0, None, 10.0]) == "▁·█", "min–max normalization over the window"
    assert _tl_glyphs([2.0] * 6) == SPARK[4] * 6, "constant values — no white block"

    # sysfs: fake trees via the GENCTL_* seam (an analogue of prod reads)
    tmp = tempfile.mkdtemp()
    drm = os.path.join(tmp, "drm", "card0", "device")
    hwm = os.path.join(drm, "hwmon", "hwmon0")
    os.makedirs(hwm)
    open(os.path.join(drm, "vendor"), "w").write("0x1002")
    open(os.path.join(drm, "gpu_busy_percent"), "w").write("87")
    for name, val in (("temp1_input", "87000"), ("freq1_input", "2750000000"),
                      ("power1_input", "120000000"), ("mem_info_vram_used", "9878424781"),
                      ("mem_info_gtt_used", "4400000000")):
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
        assert abs(gpu["vram_used"] / 2**30 - 9.2) < 0.1, "vram_used bytes"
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
    for token in ("genctl watch", "●", "Engine", "Hardware", "Metrics", "Speed", "Logs",
                  "Uptime", "Model", "anima", "Edit", "yes", "Weights disk", "Compile cache",
                  "CPU temp", "GPU temp", "GPU freq", "GPU load", "GPU power",
                  "VRAM", "GTT", "RAM",
                  "Generation", "Step", "Progress", "6/15 ████░░░░░░ (sampling)", "Queue",
                  "queued", "Generated", "session 2", "Resolution",
                  "1024×768", "gen:", "edit:", "interval 2 s", "q — quit"):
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
    assert len(sp2.hist["t2i"]) == 1 and len(sp2.hist["i2i"]) == 1, "bootstrap: modes"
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

    # (4) the timeline: full width on every tick
    sp2.update([{"id": "z", "status": "running", "started_at": iso}])
    sp2.update([{"id": "z", "status": "completed", "started_at": iso,
                 "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=5)).isoformat(),
                 "resolved": {"width": 1024, "height": 768, "mode": "t2i"}}])
    sp2.sample()
    rows_spd = speed_panel(sp2)
    gen_plain = rows_spd[0][0]
    scale = gen_plain.split(":", 1)[1].strip().rsplit(" ", 2)[0]
    assert len(scale) == SPARK_W, "timeline full width on every tick"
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

    # (3) a frame without a trailing \n, erase at the HEAD — a tail J would
    #     wipe the corner cell the cursor rests on
    frame_tui = render_tui(d, sp, hw, logs, paused=False)
    assert frame_tui.endswith("┘") and not frame_tui.endswith("\n"), "no frame scroll"
    assert "\033[J" not in frame_tui[-20:], "the tail erase must not sit on the corner cell"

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

    # podman StartedAt — a local format with a timezone name (EXP-001 fact)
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
