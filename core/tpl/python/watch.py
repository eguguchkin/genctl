#!/usr/bin/env python3
# Purpose: панель `genctl watch` (SPEC §8). TUI в терминале (ANSI, без
#   curses-зависимостей), plain-стрим в пайпе, --selfcheck для батареи.
#   Данные: GET /health + GET /jobs (urllib, stdlib), podman ps/inspect
#   (состояние/uptime контейнера), /proc/meminfo (единый пул Halo),
#   du по каталогу моделей и кэш-волюму.
#
#   Метрики скорости (SPEC §8): сек/картинка (последняя + средняя ТЁПЛАЯ —
#   первый после старта сервера прогон = torch.compile, в среднее не идёт),
#   steps/sec (живой, по дельтам прогресса running-job), сек/мегапиксель
#   (нормировка на разрешение resolved-запроса).
#
#   Погрешность: длительность job'а = «времяSeen completed − started_at» из
#   поллинга (≤ interval оверхед); для job'ов, завершившихся между
#   рестартами панели, длительность неизвестна → «—» (честно).
#
# Side effects: только чтение (HTTP/podman/файлы); стек не трогает.
# Limitations/assumptions: stdlib only, 3.8+; отсутствующее поле → «—»;
#   старый/чужой API — деградация, не падение.
import json
import os
import subprocess
import sys
import time
import urllib.request
from collections import deque
from datetime import datetime

# ── env (ставит cmd_watch) ───────────────────────────────────────────────────
PORT = os.environ.get("GENCTL_WATCH_PORT", "8090")
INTERVAL = int(os.environ.get("GENCTL_WATCH_INTERVAL", "2"))
CONTAINER = os.environ.get("GENCTL_WATCH_CONTAINER", "")
PROFILE = os.environ.get("GENCTL_WATCH_PROFILE", "")
MODELS_DIR = os.environ.get("GENCTL_WATCH_MODELS_DIR", "")
CACHE_VOLUME = os.environ.get("GENCTL_WATCH_CACHE_VOLUME", "genctl-cache")


def http_get(path):
    # @param 1: string      # путь API ("/health")
    # @returns dict|list|None  # None = сервер не отвечает
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}{path}", timeout=3) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return None


def sh(args):
    # @param 1: string[]    # argv
    # @returns string         # stdout, '' при ошибке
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
    # @returns string   # «1ч 23м» | «—» (StartedAt контейнера → дельта)
    if not CONTAINER:
        return "—"
    started = parse_started_at(sh(["podman", "inspect", "-f", "{{.State.StartedAt}}", CONTAINER]))
    if started is None:
        return "—"
    s = int((datetime.now(started.tzinfo) - started).total_seconds())
    return f"{s // 3600}ч {s % 3600 // 60}м" if s >= 3600 else f"{s // 60}м {s % 60}с"


def parse_started_at(raw):
    # @param 1: string    # podman StartedAt: «2026-11-27 12:53:34.134064493 +0300 MSK»
    #                       (локальный формат, НЕ ISO — факт EXP-001)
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
    # @param 1: string   # каталог/файл
    # @returns string    # «12.3» GiB | «—»
    out = sh(["du", "-s", path])
    if not out:
        return "—"
    try:
        return f"{int(out.split()[0]) / 1048576:.1f}"
    except (ValueError, IndexError):
        return "—"


def cache_gb():
    # @returns string   # размер named volume через podman mountpoint; «—»
    mp = sh(["podman", "volume", "inspect", CACHE_VOLUME, "--format", "{{.Mountpoint}}"])
    return du_gb(mp) if mp else "—"


def ram_gib():
    # @returns string   # «свободно/всего» из MemAvailable/MemTotal
    try:
        vals = {}
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":", 1)
                if k in ("MemAvailable", "MemTotal"):
                    vals[k] = int(v.split()[0]) / 1048576
        return f"{vals['MemAvailable']:.0f}/{vals['MemTotal']:.0f} GiB"
    except Exception:
        return "—"


# ── скорость: session-local трекер job'ов ────────────────────────────────────
class Speed:
    """Счётчик сек/картинка (тёплая), steps/sec, сек/MP по поллингу /jobs."""

    def __init__(self):
        self.seen = set()          # id уже закрытых job'ов
        self.warm_done = 0         # тёплых завершений (1-й в сессии = холодный)
        self.durations = deque(maxlen=20)   # тёплые длительности, с
        self.last_duration = None  # последняя длительность, с
        self.last_mp = None        # MP последней завершённой
        self.running = {}          # id → (started_at, step, poll_ts)
        self.steps_sec = None      # живой steps/sec
        self.steps_ts = 0

    def _mp(self, job):
        r = job.get("resolved") or {}
        w, h = r.get("width"), r.get("height")
        return (w * h) / 1e6 if isinstance(w, int) and isinstance(h, int) and w * h else None

    def update(self, jobs):
        # @param 1: list|None  # тело /jobs
        now = time.time()
        if jobs is None:
            return
        for j in jobs:
            jid, status = j.get("id"), j.get("status")
            started = j.get("started_at")
            if status == "running" and started:
                step = (j.get("progress") or {}).get("step")
                prev = self.running.get(jid)
                if prev and isinstance(step, int) and isinstance(prev[1], int) and step > prev[1]:
                    dt = now - prev[2]
                    if dt > 0:
                        self.steps_sec = (step - prev[1]) / dt
                        self.steps_ts = now
                self.running[jid] = (started, step, now)
            elif status == "completed" and jid not in self.seen:
                self.seen.add(jid)
                tracked = self.running.pop(jid, None)
                self.warm_done += 1
                if tracked is None:
                    continue  # завершился до старта панели — длительность неизвестна, «—»
                if started:
                    try:
                        dur = now - datetime.fromisoformat(started).timestamp()
                    except Exception:
                        dur = None
                    if dur and dur > 0:
                        self.last_duration = dur
                        self.last_mp = self._mp(j)
                        if self.warm_done > 1:      # первый отслеженный — compile
                            self.durations.append(dur)

    def rows(self):
        # @returns dict  # значения или None → «—» в рендере
        avg = sum(self.durations) / len(self.durations) if self.durations else None
        steps = self.steps_sec if time.time() - self.steps_ts < max(3 * INTERVAL, 10) else None
        smp = self.last_duration / self.last_mp if self.last_duration and self.last_mp else None
        return {"last": self.last_duration, "avg": avg, "steps": steps, "smp": smp,
                "warm": max(self.warm_done - 1, 0)}


def fmt(v, unit="", nd=1):
    # @returns string  # «8.2 с» | «—»
    if v is None:
        return "—"
    return f"{round(v, nd) if nd else int(v)}{unit}"


def gather():
    # @returns dict    # срез данных всех панелей за один тик
    health = http_get("/health") or {}
    models = health.get("models")
    model = models[0] if isinstance(models, list) and models else health.get("model", "—")
    caps = health.get("capabilities") or {}
    image_caps = caps.get("image") or {}
    jobs_raw = http_get("/jobs")
    # факт EXP-001: /jobs отдаёт обёртку {"jobs": [...]}
    jobs = jobs_raw.get("jobs") if isinstance(jobs_raw, dict) else jobs_raw
    return {"state": container_state(), "uptime": container_uptime(),
            "model": model, "editing": image_caps.get("i2i"),
            "jobs": jobs, "ram": ram_gib(),
            "models_du": du_gb(MODELS_DIR) if MODELS_DIR else "—", "cache_du": cache_gb()}


# ── рендер ───────────────────────────────────────────────────────────────────
def frame_rows(d, speed):
    # @returns string[]  # строки панели (общие для TUI/plain — самопроверяемо)
    q = r = c = 0
    last_line = "—"
    if isinstance(d["jobs"], list):
        st = [j.get("status", "?") for j in d["jobs"]]
        q, r, c = st.count("queued"), st.count("running"), st.count("completed")
        if d["jobs"]:
            j = d["jobs"][-1]
            p = j.get("progress") or {}
            last_line = f"{j.get('id', '?')[:12]} {j.get('status', '?')} {p.get('stage', '—')} {p.get('step', '—')}/{p.get('of', '—')}"
    sp = speed.rows()
    edit = {True: "да", False: "нет", None: "—"}.get(d["editing"] if isinstance(d["editing"], bool) else None, "—")
    return [
        f"│ Сервер   профиль {PROFILE or '—'}  модель {d['model']}  edit {edit}",
        f"│          контейнер {CONTAINER or '—'} ({d['state']})  uptime {d['uptime']}  порт {PORT}",
        f"│ Очередь  queued {q}  running {r}  completed {c}",
        f"│          последний: {last_line}",
        f"│ Железо   RAM {d['ram']}   модели {d['models_du']} GiB   кэш {d['cache_du']} GiB",
        f"│ Скорость сек/карт {fmt(sp['last'], ' с')}  ср.тёплая {fmt(sp['avg'], ' с')} (тёплых {sp['warm']})",
        f"│          steps/sec {fmt(sp['steps'], '')}   сек/MP {fmt(sp['smp'], '')}",
    ]


def render_plain(d, speed):
    # @returns string  # одна строка в пайп
    return " | ".join(l.split("│", 1)[1].strip() for l in frame_rows(d, speed))


def render_tui(d, speed):
    # @returns string  # ANSI-кадр (clear + рамка)
    head = f"genctl watch — {time.strftime('%H:%M:%S')}  (Ctrl-C выход)"
    body = "\n".join(frame_rows(d, speed))
    return f"\033[2J\033[H{head}\n┌──────────────────────────────────────────────\n{body}\n└──────────────────────────────────────────────"


def main_loop():
    speed = Speed()
    tty = sys.stdout.isatty()
    try:
        while True:
            d = gather()
            speed.update(d["jobs"] if isinstance(d["jobs"], list) else None)
            print(render_tui(d, speed) if tty else render_plain(d, speed), flush=True)
            time.sleep(INTERVAL)
    except BrokenPipeError:
        # пайп закрылся (head/kill) — тихий выход без «Exception ignored»
        try:
            sys.stdout.close()
        except Exception:
            pass
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stderr.fileno())
        sys.exit(0)


# ── selfcheck (батарея: rc 0 = панель жива) ──────────────────────────────────
def selfcheck():
    # @returns never   # assert-цепочка; печатает «SELFCHECK: OK», rc 0
    from datetime import timedelta, timezone
    sp = Speed()
    base = (datetime.now(timezone.utc) - timedelta(seconds=10)).isoformat()
    jobs = [{"id": "a", "status": "completed", "started_at": base,
             "resolved": {"width": 1024, "height": 1024}}]
    sp.update(jobs)
    assert sp.warm_done == 1 and sp.last_duration is None, "unseen-completed: длительность неизвестна (—)"
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "running", "started_at": base}])
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "completed", "started_at": base,
                "resolved": {"width": 768, "height": 1024}}])
    assert sp.warm_done == 2 and len(sp.durations) == 1, "отслеженный job: тёплая длительность"
    assert sp.last_mp and abs(sp.last_mp - 0.79) < 0.05, "MP по resolved"
    sp.update([{"id": "c", "status": "running", "started_at": base, "progress": {"stage": "sampling", "step": 2, "of": 8}}])
    sp.update([{"id": "c", "status": "running", "started_at": base, "progress": {"stage": "sampling", "step": 6, "of": 8}}])
    assert sp.steps_sec and sp.steps_sec > 0, "steps/sec по дельте"
    real_health = {"status": "ok", "models": ["anima"], "medium": "image",
                   "capabilities": {"image": {"t2i": True, "i2i": False}}}
    rows = frame_rows({"state": "running", "uptime": "1ч 0м", "model": "anima",
                       "editing": True, "jobs": [], "ram": "40/60 GiB",
                       "models_du": "16.1", "cache_du": "3.0"}, sp)
    joined = "\n".join(rows)
    for token in ("Сервер", "Очередь", "Железо", "Скорость", "anima", "edit да",
                  "queued 0", "40/60 GiB", "steps/sec"):
        assert token in joined, f"нет «{token}» в кадре"
    plain = render_plain({"state": "running", "uptime": "—", "model": "—", "editing": None,
                          "jobs": None, "ram": "—", "models_du": "—", "cache_du": "—"}, sp)
    assert "|" in plain and "—" in plain, "plain-стрим деградирует, не падает"
    # podman StartedAt — локальный формат с именем тайзоны (факт EXP-001)
    st = parse_started_at("2026-11-27 12:53:34.134064493 +0300 MSK")
    assert st is not None and st.tzinfo is not None, "podman StartedAt парсится"
    assert parse_started_at("garbage") is None, "мусор → None, не падение"
    print("SELFCHECK: OK")
    raise SystemExit(0)


if __name__ == "__main__":
    if "--selfcheck" in sys.argv:
        selfcheck()
    main_loop()
