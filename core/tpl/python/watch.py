#!/usr/bin/env python3
# Purpose: кадр `genctl watch` (SPEC §8). Блоки те же, что у сестринского
#   пульта llm-lab (шапка · «Движок»+«Железо» · «Метрики» · «Скорость» ·
#   «Логи», пауза p, выход q); отличие — только «Метрики»: диффузия вместо
#   токенов — сек/картинку, с/шаг и прогресс job'а. TUI ANSI (без
#   curses-зависимостей), plain-стрим в пайпе, --selfcheck для батареи.
#   Данные: GET /health + /jobs (факт EXP-001: обёртка {"jobs": [...]}), podman
#   ps/inspect/logs, sysfs через watch_hw (faux-seam GENCTL_SYSFS_*), du
#   моделей и кэш-волюма.
#
#   «Метрики» (sources): Генерация — тёплые сек/картинку (первый после старта
#   сервера прогон = torch.compile, в среднее не идёт); Шаг — с/шаг по дельтам
#   progress.step живого job'а; Прогресс — step/of/stage текущего; Очередь —
#   счётчики статусов; Сгенерировано — сессия: всего + i2i (resolved.mode);
#   Разрешение — resolved последнего job'а.
#
#   Погрешность: длительность job'а = «времяSeen completed − started_at» из
#   поллинга (≤ interval); завершившиеся между рестартами панели — «—» (честно).
#
# Side effects: только чтение (HTTP/podman/файлы); стек не трогает.
# Limitations/assumptions: stdlib only, 3.8+; отсутствующее поле/источник →
#   «—» (никогда не «?»); старый/чужой API — деградация, не падение; клавиши —
#   только в tty (терминал в cbreak-режиме на время работы).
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

# ── env (ставит cmd_watch) ───────────────────────────────────────────────────
PORT = os.environ.get("GENCTL_WATCH_PORT", "8090")
INTERVAL = int(os.environ.get("GENCTL_WATCH_INTERVAL", "2"))
CONTAINER = os.environ.get("GENCTL_WATCH_CONTAINER", "")
PROFILE = os.environ.get("GENCTL_WATCH_PROFILE", "")
MODELS_DIR = os.environ.get("GENCTL_WATCH_MODELS_DIR", "")
CACHE_VOLUME = os.environ.get("GENCTL_WATCH_CACHE_VOLUME", "genctl-cache")

HEALTH_EVERY = 10          # /health раз в N тиков (каждый тик = шум в access-логе)
SPARK_UTF = "▁▂▃▄▅▆▇█"
SPARK_ASCII = " .:-=+*#"
SPARK = SPARK_UTF if (sys.stdout.encoding or "").lower().startswith("utf") else SPARK_ASCII
SPARK_W = 32               # ширина шкалы «Скорости» (глифов)
SPARK_PAD = "·" if SPARK is SPARK_UTF else "."
LABEL_W = 10               # колонка меток в панелях: «Генерация: »
BAR_W = 8                  # ширина RAM-бара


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


# ── трекер job'ов (сессия) ───────────────────────────────────────────────────
def _mode_bucket(m):
    # @returns str  # корзина шкалы: t2i/i2i/video; видео-режимы движка
    #   (t2v/i2v/flf2v/ref2v) собираются в одну «video», неизвестное — t2i
    if m in ("t2v", "i2v", "flf2v", "ref2v"):
        return "video"
    return m if m in ("t2i", "i2i") else "t2i"


class Speed:
    """Счётчики по поллингу /jobs: тёплые сек/картинку (всего и по режимам),
    с/шаг живого job'а, счётчики завершений (всего / i2i)."""

    def __init__(self):
        self.seen = set()               # id уже закрытых job'ов
        self.warm_done = 0              # тёплых завершений (1-й в сессии = холодный)
        self.durations = deque(maxlen=20)        # тёплые длительности, с
        self.hist = {"t2i": deque(maxlen=32), "i2i": deque(maxlen=32),
                     "video": deque(maxlen=32)}  # по режимам
        self.timeline = {"t2i": deque([None] * SPARK_W, maxlen=SPARK_W),
                         "i2i": deque([None] * SPARK_W, maxlen=SPARK_W),
                         "video": deque([None] * SPARK_W, maxlen=SPARK_W)}  # глиф/тик
        self.last_duration = None       # последняя длительность, с
        self.completed_total = 0        # завершений ЗА ОТКРЫТУЮ ПАНЕЛЬ (сессия)
        self.completed_i2i = 0
        self.hist_total = 0             # завершений в истории сервера (bootstrap)
        self.hist_i2i = 0
        self.running = {}               # id → (prev_step, poll_ts)
        self.step_deltas = deque(maxlen=32)      # с/шаг по дельтам
        self.bootstrapped = False       # история /jobs уже влита (перезапуск панели)

    def bootstrap(self, jobs):
        # @param 1: list|None  # первое успешное тело /jobs после старта панели:
        #   восстановить «Генерацию»/«Сгенерировано» из истории сервера
        #   (started_at/completed_at есть у каждого завершённого job'а),
        #   чтобы после перезапуска дашборда не терять среднее и счётчики.
        #   «Шаг» не восстанавливается принципиально: сервер не отдаёт
        #   накопленные тайминги шагов — честное «—» до живого job'а.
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
        rows.sort()                                   # от старых к свежим
        for j in jobs:
            if j.get("status") == "completed":
                self.seen.add(j.get("id"))   # update() не пересчитает их повторно
        self.durations.clear()
        for _t, dur, _m in rows[-20:]:
            self.durations.append(dur)
        for _t, dur, m in rows:
            self.hist[_mode_bucket(m)].append(dur)
        self.last_duration = rows[-1][1]
        self.hist_total = len(rows)
        self.hist_i2i = sum(1 for _t, _d, m in rows if m == "i2i")
        self.warm_done = 1   # история есть → первый compile-прогон уже в прошлом

    def update(self, jobs):
        # @param 1: list|None  # тело /jobs (список)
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
                    continue  # завершился до старта панели — длительность неизвестна
                dur = None
                if started:
                    try:
                        dur = now - datetime.fromisoformat(started).timestamp()
                    except Exception:
                        dur = None
                if dur and dur > 0:
                    self.last_duration = dur
                    if self.warm_done > 1:      # первый отслеженный — compile
                        self.durations.append(dur)
                        self.hist[mode].append(dur)

    def sample(self):
        # @returns void   # ОДИН глиф шкалы на каждый тик: значение режима =
        #   последний известный с/картинку (несётся между задачами, поэтому
        #   лента бежит каждый тик; новая задача входит своим глифом)
        for mode in self.timeline:
            cur = self.hist[mode][-1] if self.hist[mode] else None
            self.timeline[mode].append(cur)

    def step_stat(self):
        # @returns (float|None, float|None)  # (средн с/шаг, посл с/шаг) —
        #   по последним дельтам БЕЗ гашения: числа последней задачи остаются
        #   до следующей (замечание пользователя)
        if not self.step_deltas:
            return None, None
        avg = sum(self.step_deltas) / len(self.step_deltas)
        return avg, self.step_deltas[-1]

    def rows(self):
        # @returns dict  # значения или None → «—» в рендере
        avg = sum(self.durations) / len(self.durations) if self.durations else None
        return {"last": self.last_duration, "avg": avg,
                "total": self.completed_total, "i2i": self.completed_i2i,
                "hist": self.hist_total, "hist_i2i": self.hist_i2i}


def fmt(v, unit="", nd=1):
    # @returns string  # «8.2 с» | «—»
    if v is None:
        return "—"
    return f"{round(v, nd) if nd else int(v)}{unit}"


# ── шкала «Скорости» / бар ───────────────────────────────────────────────────
def ram_bar(used_frac, width=BAR_W):
    # @param 1: float|None  # used/total (0..1+)
    # @returns string       # «██░░░░░░»; нет данных → «—»
    if used_frac is None:
        return "—"
    f = int(min(max(used_frac, 0), 1) * width)
    return "█" * f + "░" * (width - f)


def _tl_glyphs(vals):
    # @param 1: (float|None)[]  # окно тиков (None = задач этого режима не было)
    # @returns string          # глиф на тик; None → «·»; нормировка min–max
    #   по окну (к максимуму все близкие значения насыщались в сплошной блок —
    #   замечание пользователя)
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
    # @returns list[(plain, colored)]  # тиковый таймлайн сек/картинку:
    #   сдвиг на глиф КАЖДЫЙ тик, задача входит своим глифом (замечание
    #   пользователя 2026-11-27: «должен на каждый тик смещаться»)
    out = []
    for mode, label in (("t2i", "gen"), ("i2i", "edit"), ("video", "видео")):
        last = fmt(speed.hist[mode][-1], " с") if speed.hist[mode] else "—"
        out.append(_kv(label, f"{_tl_glyphs(speed.timeline[mode])} {last}"))
    return out


# ── цвет (только tty) ────────────────────────────────────────────────────────
_USE_COLOR = sys.stdout.isatty()


def c(text, code):
    # @param 1: string  # текст
    # @param 2: string  # '31' red | '33' yellow
    # @returns string   # с ANSI-кодом в tty, без — иначе
    return f"\033[{code}m{text}\033[0m" if _USE_COLOR else text


def temp_col(v):
    # @returns string  # окрашенное «86.2°C» (≥90 red, ≥80 yellow)
    s = fmt(v, "°C", 1)
    if v is None:
        return s
    return c(s, "31" if v >= 90 else "33" if v >= 80 else "")


# ── потоки данных ────────────────────────────────────────────────────────────
def log_noise(line):
    # @returns boolean  # True = строка-шум СВОЕГО поллинга (access-лог GET
    #   /health и GET /jobs): панель «Логи» их не показывает, иначе каждый
    #   тик замусоривает кадр; в файле логов всё остаётся
    return '"GET /health' in line or '"GET /jobs' in line


_TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T(\d{2}:\d{2}:\d{2})(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})\s?")


def trim_ts(line):
    # @returns string  # podman-штамп «2026-…T19:55:45.947175000+03:00 …» →
    #   «19:55:45 …»; запись с ПУСТЫМ телом → «» (голые штампы — мусор от
    #   \r-чанков tqdm, они ломали схлопывание бара; замечание 2026-11-27);
    #   не-штамповые строки проходят как есть
    m = _TS_RE.match(line)
    if not m:
        return line
    rest = line[m.end():]
    return f"{m.group(1)} {rest}" if rest.strip() else ""


# Второй источник живого темпа ПОСЛЕ разбора кода движка: сэмплеры thenoise
# рисуют tqdm-бар в stderr (samplers/euler.py:25 и др.) — «sampling: 25%|…|
# 1/4 [00:00<00:00, 3.52it/s]», обновления через \r (в podman-строке могут
# склеиваться). Прогресс-колбэка движок в API не стримит (WebSocket/SSE/
# metrics в thenoise нет — только GET /jobs, которым пользуется и его web-UI),
# поэтому бар из лога — единственный подтикаовый сигнал «Шага».
_BAR_RE = re.compile(
    r"(\w+):\s*\d+%\|[^|]*\|\s*(\d+)/(\d+)\s*\[[^\]]*,\s*([\d.?]+)\s*(it/s|s/it)\]")


def parse_bar(fragment):
    # @param 1: string  # фрагмент лога (кусок после \r)
    # @returns dict|None  # {'stage','step','of','its'} | None; его может быть
    #   None — первый кадр tqdm («?it/s») это узнаваемый бар без темпа
    m = _BAR_RE.search(fragment)
    if not m:
        return None
    try:
        its = float(m.group(4))
    except ValueError:
        its = None
    if its is not None and m.group(5) == "s/it":
        its = 1.0 / its
    return {"stage": m.group(1), "step": int(m.group(2)), "of": int(m.group(3)), "its": its}


class LogStream:
    """Хвост `podman logs -f --timestamps` в кольцевой буфер (фоновая нить)."""

    def __init__(self, container, cap=500):
        self.lines = deque(maxlen=cap)
        self.live = {}                  # {'stage','step','of','its','ts'} из бара tqdm
        self.step_secs = deque(maxlen=32)  # с/шаг из баров: источник «Шаг (средн)»
        self._last_bar = False          # предыдущая строка — бар (для схлопывания)
        self.proc = None
        if container:
            try:
                # stderr=STDOUT обязателен: podman зеркалит stderr контейнера
                # в свой stderr, а «кухня» thenoise (INFO) и tqdm-бар сэмплера
                # живут именно там (факт 2026-11-27: без мерджа панель видела
                # только access-строки stdout). Читаем лог ЦЕЛИКОМ: «хвост» —
                # ПОСЛЕ фильтрации (deque cap, последние 500 чистых строк),
                # лимит по сырым записям оставлял панель пустой — при простое
                # сервера хвост сплошь шум поллингов, кухня уходит глубже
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
        # @param 1: string  # сырая строка podman-лога; трим штампа, фильтр
        #   шума, разбор \r-фрагментов (бар схлопывается в свежую позицию)
        line = trim_ts(line.rstrip("\n")[:500])
        if log_noise(line) or not line.strip():
            return  # пустые записи (штамп без тела) сбрасывали «бар-флаг» →
            # бар двоился; пропускаем их целиком
        # пустые \r-фрагменты (хвостовой \r после последнего бара) тоже
        # выбрасываем: они добавляли пустую строку и сбрасывали бар-флаг,
        # из-за чего 100% не заменял 0% (факт живого лога 2026-11-27)
        frags = [f for f in line.split("\r") if f.strip()]
        bars = [parse_bar(f) for f in frags]
        if not any(bars):
            self.lines.append(line)
            self._last_bar = False
            return
        for f, b in zip(frags, bars):
            if b:
                b["ts"] = time.time()
                self.live = b  # ре-бинд: читатель видит старое или новое целиком
                if b.get("its"):
                    self.step_secs.append(1.0 / b["its"])  # среднее «Шага» — из тех же баров
        last = max(i for i, b in enumerate(bars) if b)
        # бар не размножается: свежая позиция заменяет предыдущую
        if self._last_bar and self.lines:
            self.lines[-1] = frags[last]
        else:
            self.lines.append(frags[last])
        self._last_bar = True
        rest = [f for i, f in enumerate(frags) if i > last and not bars[i]]
        if rest:
            self.lines.append(" ".join(rest))
            self._last_bar = False

    def tail(self, n):
        # @returns string[]
        return list(self.lines)[-n:]


def log_col(line):
    # @returns string  # строка с цветом: WARN→yellow, ERROR/Traceback→red
    if "ERROR" in line or "Traceback" in line:
        return c(line, "31")
    if "WARN" in line or "WARNING" in line:
        return c(line, "33")
    return line


def gather():
    # @returns dict    # срез данных всех панелей за один тик. /health — раз
    #   в HEALTH_EVERY тиков (и сразу при пропаже /jobs): каждый тик он
    #   замусоривает access-лог сервера и панель «Логи»; модель/edit между
    #   опросами живут в кэше — это статика живого сервера.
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
    # @returns dict  # срез «Железа» за тик (sysfs может мигать полем → None)
    mem = watch_hw.read_mem()
    gpu = watch_hw.read_gpu()
    total, avail = (mem or {}).get("total_gib"), (mem or {}).get("available_gib")
    used = round(total - avail, 1) if total is not None and avail is not None else None
    return {"cpu_temp": watch_hw.read_cpu_temp(), "gpu": gpu,
            "ram_used": used, "ram_total": total}


# ── содержимое панелей: list[(plain, colored)] ───────────────────────────────
def _kv(label, value_plain, value_col=None):
    # @returns (string, string)  # строка «Метрика: значение»; plain — для
    #   расчёта ширины, colored — для вывода (escapes не меняют ширину)
    plain = f"{label + ':':<{LABEL_W}} {value_plain}"
    col = f"{label + ':':<{LABEL_W}} {value_col if value_col is not None else value_plain}"
    return plain, col


def engine_panel(d):
    # @returns list[(plain, colored)]  # блок «Движок» (плоские строки)
    if not d["engine_ok"]:
        return [("недоступен", c("недоступен", "31"))]
    edit = {True: "да", False: "нет", None: "—"}.get(
        d["editing"] if isinstance(d["editing"], bool) else None, "—")
    return [
        _kv("Аптайм", d["uptime"]),
        _kv("Состояние", d["state"]),
        _kv("Модель", str(d["model"])),
        _kv("Edit", edit),
        _kv("Веса диск", f"{d['models_du']} GiB"),
        _kv("Кэш компиляции", f"{d['cache_du']} GiB"),
    ]


def hw_panel(hw):
    # @returns list[(plain, colored)]
    gpu = hw["gpu"] or {}
    g = lambda k: gpu.get(k)  # noqa: E731  # None → «—» рендером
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
    # @returns list[(plain, colored)]  # ЕДИНСТВЕННЫЙ блок, отличный от
    #   сестринского пульта: диффузия вместо токенов
    jobs = d["jobs"] if isinstance(d["jobs"], list) else []
    st = [j.get("status", "?") for j in jobs]
    q = st.count("queued")
    sp = speed.rows()
    s_avg, s_last = speed.step_stat()
    if s_last is None and live and live.get("its"):
        s_last = 1.0 / live["its"]   # из tqdm-бара лога; БЕЗ гашения по времени —
        # последнее известное значение живёт до следующей задачи (замечание
        # пользователя: метрика не пропадает сама собой)
    if s_avg is None and bar_steps:
        s_avg = sum(bar_steps) / len(bar_steps)  # среднее из тех же баров
    progress = "—"
    for j in jobs:
        if j.get("status") == "running":
            p = j.get("progress") or {}
            step, of = p.get("step"), p.get("of")
            bar = ram_bar(step / of, 10) if (
                isinstance(step, int) and isinstance(of, int) and of) else None
            # бар живой из /jobs (podman-лог отдаёт tqdm-бар одним куском в
            # конце — буферизация conmon; замечание пользователя 2026-11-27)
            progress = f"{step}/{of} {bar} ({p.get('stage', '—')})" if bar else (
                f"{step}/{of} ({p.get('stage', '—')})")
            break
    gen = "—" if sp["total"] == 0 and not sp["hist"] else (
        f"сессия {sp['total']} · история {sp['hist']} (i2i {sp['hist_i2i']})")
    res = "—"
    if jobs:
        r = jobs[-1].get("resolved") or {}
        w, h = r.get("width"), r.get("height")
        if isinstance(w, int) and isinstance(h, int):
            res = f"{w}×{h}"
    return [
        _kv("Генерация", f"{fmt(sp['avg'], ' с')} (средн) · {fmt(sp['last'], ' с')} (посл)"),
        _kv("Шаг", f"{fmt(s_avg, ' с', 2)} (средн) · {fmt(s_last, ' с', 2)} (посл)"),
        _kv("Прогресс", progress),
        _kv("Очередь", f"{q} в очереди · {len(jobs)} всего"),
        _kv("Сгенерировано", gen),
        _kv("Разрешение", res),
    ]


# ── рендер кадра ─────────────────────────────────────────────────────────────
def _prow(row, inner):
    # @returns string  # тело строки панели: клип по ЧИСТОЙ длине (escapes не
    #   меняют ширину), цветной вариант падает при клипе — редкий случай, ок
    plain, col = row
    if len(plain) > inner:
        return plain[:inner]
    return col + " " * (inner - len(plain))


def _panel(title, rows, width):
    # @returns string[]  # рамка «┌─ title ─…┐»; высота = len(rows) + 2
    inner = width - 4
    out = ["┌─ " + title + " " + "─" * max(width - 5 - len(title), 1) + "┐"]
    for i in range(max(len(rows), 1)):
        out.append("│ " + _prow(rows[i] if i < len(rows) else ("", ""), inner) + " │")
    return out + ["└" + "─" * (width - 2) + "┘"]


def build_frame(d, speed, hw, logs, paused, W=None, H=None):
    # @returns string  # кадр: шапка + «Движок|Железо» + «Метрики» +
    #   «Скорость» + «Логи»; влезает в H строк (логи — остаток, min 3).
    #   Полная ширина W — автоперенос отключает main_loop (\033[?7l), поэтому
    #   строка ровно в ширину не заворачивается и уголок рамки живёт в
    #   последней колонке (как у сестринского пульта, без пустой колонки).
    term = shutil.get_terminal_size((100, 30))
    W, H = W or term.columns, H or term.lines

    # шапка: отступ + буллет состояния движка (зелёный/красный) + заголовок
    bullet = c("●", "32" if d.get("engine_ok") else "31")
    left = f" {bullet} genctl watch | {socket.gethostname()} · 127.0.0.1:{PORT} · {PROFILE or '—'}"
    left_vis = f" ● genctl watch | {socket.gethostname()} · 127.0.0.1:{PORT} · {PROFILE or '—'}"
    right = ("ПАУЗА · p — продолжить" if paused else "логи: live, пауза: p") + " | q — выход"
    mid = f"интервал {INTERVAL} с"
    pad = max(W - len(left_vis) - len(right) - len(mid) - 4, 1)
    header = (left_vis + " " * pad + mid + "  " + right)[:W]
    # цветной буллет подставляется после расчёта pad (escapes не меняют ширину)
    if _USE_COLOR:
        header = header.replace(" ● ", f" {bullet} ", 1)

    eng, hwp = engine_panel(d), hw_panel(hw)
    met, spd = metrics_panel(d, speed, d.get("live"), d.get("bar_steps")), speed_panel(speed)
    w1 = min(max(int(W * 0.52), 30), max(W - 32, 30))
    w2 = W - w1 - 1
    n_top = max(len(eng), len(hwp))
    t_l = _panel("Движок", eng + [("", "")] * (n_top - len(eng)), w1)
    t_r = _panel("Железо", hwp + [("", "")] * (n_top - len(hwp)), w2)

    lines = [header] + [l + " " + r for l, r in zip(t_l, t_r)]
    lines += _panel("Метрики", met, W)
    lines += _panel("Скорость", spd, W)
    h_logs = max(3, H - len(lines))
    inner = W - 4
    log_rows = [(ln[:inner], log_col(ln[:inner])) for ln in logs.tail(h_logs - 2)]
    log_rows += [("", "")] * (h_logs - 2 - len(log_rows))
    if not d.get("engine_ok", True) and all(not p for p, _c in log_rows):
        hint = "движок не запущен — genctl start <профиль>"
        log_rows[0] = (hint, c(hint, "33"))
    lines += _panel("Логи", log_rows, W)
    return "\n".join(lines[:H])


def render_plain(d, speed):
    # @returns string  # сегмент на блок, « | » — в пайп
    parts = [" | ".join(p for p, _c in engine_panel(d)),
             " | ".join(p for p, _c in hw_panel(d["hw"])),
             " | ".join(p for p, _c in metrics_panel(d, speed, d.get("live"), d.get("bar_steps"))),
             " | ".join(p for p, _c in speed_panel(speed)),
             (d.get("log_tail") or ["—"])[-1]]
    return " | ".join(parts)


def render_tui(d, speed, hw, logs, paused):
    # @returns string  # ANSI-кадр: ПЕРВЫЙ кадр 2J+H (один 2J без H оставляет
    #   курсор где стоял — кадр печатали со строки shell'а, экран съезжал,
    #   замечание пользователя), дальше H; хвост \033[J и БЕЗ хвостового \n
    clear = "\033[2J\033[H" if not getattr(render_tui, "_drawn", False) else "\033[H"
    render_tui._drawn = True
    return f"{clear}\033[?25l{build_frame(d, speed, hw, logs, paused)}\033[J"


def _tick(speed, logs, is_tty):
    # @param 1: Speed         # трекер сессии
    # @param 2: LogStream     # поток логов
    # @param 3: boolean       # tty-режим (TUI-кадр) или пайп (plain)
    # @returns void           # один тик обновления; ЛЮБОЙ сбой тика — строка
    #   «сбой тика: …» и панель живёт дальше (никогда не traceback)
    try:
        d = gather()
        d["hw"] = hw_snapshot()
        d["log_tail"] = logs.tail(1)
        d["live"] = logs.live           # живой темп из tqdm-бара лога
        d["bar_steps"] = logs.step_secs  # среднее «Шага» из тех же баров
        speed.bootstrap(d["jobs"])
        speed.update(d["jobs"] if isinstance(d["jobs"], list) else None)
        speed.sample()  # тик шкалы «Скорости»: сдвиг на глиф каждый тик
        if is_tty:
            sys.stdout.write(render_tui(d, speed, d["hw"], logs, False))
            sys.stdout.flush()
        else:
            print(render_plain(d, speed), flush=True)
        return d
    except BrokenPipeError:
        raise
    except Exception as e:  # noqa: BLE001  # глюк источника — не повод хоронить панель
        render_tui._drawn = False  # следующий удачный кадр — с полной перерисовкой
        print(f"сбой тика: {type(e).__name__}: {e}", flush=True)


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
        # автоперенос выключен: строка ровно в ширину терминала не заворачивается —
        # рамка рисует уголок в последней колонке, экран не скроллится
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
                    render_tui._drawn = False  # после паузы — полный кадр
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


# ── selfcheck (батарея: rc 0 = панель жива) ──────────────────────────────────
def selfcheck():
    # @returns never   # assert-цепочка; печатает «SELFCHECK: OK», rc 0
    import tempfile
    from datetime import timedelta, timezone

    sp = Speed()
    base = (datetime.now(timezone.utc) - timedelta(seconds=10)).isoformat()

    # трекер: незнакомый completed → длительность неизвестна (—)
    sp.update([{"id": "a", "status": "completed", "started_at": base,
                "resolved": {"width": 1024, "height": 1024, "mode": "t2i"}}])
    assert sp.warm_done == 1 and sp.last_duration is None, "unseen-completed: «—»"
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "running", "started_at": base}])
    time.sleep(1.05)
    sp.update([{"id": "b", "status": "completed", "started_at": base,
                "resolved": {"width": 768, "height": 1024, "mode": "i2i"}}])
    assert sp.warm_done == 2 and len(sp.durations) == 1, "отслеженный job: тёплая длительность"
    assert sp.completed_total == 2 and sp.completed_i2i == 1, "счётчики по resolved.mode"
    assert len(sp.hist["i2i"]) == 1, "история по режимам"
    sp.update([{"id": "c", "status": "running", "started_at": base,
                "progress": {"stage": "sampling", "step": 2, "of": 8}}])
    sp.update([{"id": "c", "status": "running", "started_at": base,
                "progress": {"stage": "sampling", "step": 6, "of": 8}}])
    s_avg, s_last = sp.step_stat()
    assert s_avg and s_last and s_last > 0, "с/шаг по дельтам progress.step"
    time.sleep(1.05)
    assert sp.step_stat() == (s_avg, s_last), "«Шаг» не гаснет после задачи"

    # бар RAM
    assert ram_bar(0.5) == "████░░░░" and ram_bar(None) == "—", "RAM-бар"
    # тиковый таймлайн: сдвиг на глиф каждый тик
    assert _tl_glyphs(sp.timeline["t2i"]) == "·" * SPARK_W, "пустая шкала — все «·»"
    sp.sample()
    sp.sample()
    assert sp.timeline["t2i"][0] is None and len(sp.timeline["t2i"]) == SPARK_W, \
        "таймлайн: окно фиксированной ширины, скольжение"
    sp.hist["t2i"].append(8.0)
    sp.sample()
    assert _tl_glyphs(sp.timeline["t2i"])[-1] == SPARK[len(SPARK) // 2], \
        "одиночное значение — средний глиф (без насыщения)"
    assert _tl_glyphs([0.0, None, 10.0]) == "▁·█", "нормировка min–max по окну"
    assert _tl_glyphs([2.0] * 6) == SPARK[4] * 6, "константные значения — без белого блока"

    # sysfs: фейковые деревья через GENCTL_*-seam (аналог прод-чтения)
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
        assert gpu["sclk_mhz"] == 2750.0 and gpu["power_w"] == 120.0, "шкалы freq/power"
        assert abs(gpu["vram_used"] / 2**30 - 9.2) < 0.1, "vram_used байты"
        assert watch_hw.read_cpu_temp() == 86.2, "k10temp"
        mem = watch_hw.read_mem()
        assert mem == {"available_gib": 44.1, "total_gib": 122.7}, "meminfo"
        hw = hw_snapshot()
        assert hw["ram_used"] == 78.6 and hw["gpu"]["temp_c"] == 87.0, "срез «Железа»"
    finally:
        for k in ("GENCTL_SYSFS_DRM", "GENCTL_SYSFS_HWMON", "GENCTL_PROC_MEMINFO"):
            os.environ.pop(k, None)
    # деградация: пустое дерево → None в своих полях, панели печатают «—»
    os.environ["GENCTL_SYSFS_DRM"] = os.path.join(tmp, "empty")
    os.environ["GENCTL_SYSFS_HWMON"] = os.path.join(tmp, "empty")
    os.environ["GENCTL_PROC_MEMINFO"] = os.path.join(tmp, "nope")
    try:
        assert watch_hw.read_gpu() is None and watch_hw.read_cpu_temp() is None, "нет карты → None"
        hw_empty = hw_snapshot()
        hw_rows = hw_panel(hw_empty)
        assert all("—" in p for p, _c in hw_rows), "«Железо» деградирует «—»"
    finally:
        for k in ("GENCTL_SYSFS_DRM", "GENCTL_SYSFS_HWMON", "GENCTL_PROC_MEMINFO"):
            os.environ.pop(k, None)

    # кадр: все блоки на месте, влезает в высоту
    d = {"state": "running", "uptime": "1ч 0м", "model": "anima", "editing": True,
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
    assert len(frame.splitlines()) == 30, "кадр заполняет экран ровно (без пустых строк снизу)"
    assert all(len(l) <= 100 for l in frame.splitlines()), "строки в полной ширине (?7l)"
    assert "┘" in frame.splitlines()[-1][-3:], "уголок в последней колонке"
    for token in ("genctl watch", "●", "Движок", "Железо", "Метрики", "Скорость", "Логи",
                  "Аптайм", "Модель", "anima", "Edit", "да", "Веса диск", "Кэш компиляции",
                  "CPU temp", "GPU temp", "GPU freq", "GPU load", "GPU power",
                  "VRAM", "GTT", "RAM",
                  "Генерация", "Шаг", "Прогресс", "6/15 ████░░░░░░ (sampling)", "Очередь",
                  "в очереди", "Сгенерировано", "сессия 2", "Разрешение",
                  "1024×768", "gen:", "edit:", "интервал 2 с", "q — выход"):
        assert token in frame, f"нет «{token}» в кадре"
    # пауза меняет шапку
    assert "ПАУЗА" in build_frame(d, sp, hw, logs, paused=True, W=100, H=30), "шапка паузы"

    # (1) шум своего поллинга в «Логи» не попадает
    assert log_noise('2026-11-27T10:00:00 INFO:     "GET /health HTTP/1.1" 200 OK'), "шум /health"
    assert log_noise('INFO: "GET /jobs HTTP/1.1" 200 OK'), "шум /jobs"
    assert not log_noise("2026-11-27 SMOKE: OK"), "не-шум остаётся"

    # (2) перезапуск панели: среднее/последняя/счётчики восстанавливаются
    #     из истории /jobs; «Шаг» честно остаётся «—»
    iso = (datetime.now(timezone.utc) - timedelta(seconds=30)).isoformat()
    hist_jobs = [
        {"id": "h1", "status": "completed", "started_at": iso,
         "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=16)).isoformat(),
         "resolved": {"width": 1024, "height": 768, "mode": "t2i"}},
        {"id": "h2", "status": "completed", "started_at": iso,
         "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=10)).isoformat(),
         "resolved": {"width": 1024, "height": 768, "mode": "i2i"}},
        {"id": "h3", "status": "completed", "started_at": "мусор",
         "completed_at": "мусор", "resolved": {}},
    ]
    sp2 = Speed()
    sp2.bootstrap(hist_jobs)
    assert sp2.bootstrapped and len(sp2.durations) == 2, "bootstrap: 2 валидных длительности"
    assert sp2.completed_total == 0, "bootstrap НЕ пишет в сессию (она — только своё)"
    assert sp2.hist_total == 2 and sp2.hist_i2i == 1, "bootstrap: счётчики истории"
    assert abs(sp2.last_duration - 20.0) < 0.05, "bootstrap: последняя ≈ 20 с"
    assert len(sp2.hist["t2i"]) == 1 and len(sp2.hist["i2i"]) == 1, "bootstrap: режимы"
    assert sp2.step_stat() == (None, None), "«Шаг» после рестарта честно «—»"
    r2 = sp2.rows()
    assert abs(r2["avg"] - 17.0) < 0.05, "bootstrap: средн ≈ 17"
    sp2.bootstrap(hist_jobs)  # повторный вызов — no-op
    assert sp2.hist_total == 2, "bootstrap однократен"
    sp2.update(hist_jobs)     # те же job'ы — update не пересчитывает (seen)
    assert sp2.completed_total == 0, "bootstrap+update без двойного счёта"
    # (6) счётчик сессии считает ровно НОВЫЕ завершения после старта панели
    sp2.update([{"id": "q1", "status": "running", "started_at": iso}])
    sp2.update([{"id": "q1", "status": "completed", "started_at": iso,
                 "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=8)).isoformat(),
                 "resolved": {"width": 512, "height": 512, "mode": "t2i"}}])
    assert sp2.completed_total == 1 and sp2.hist_total == 2, "сессия/история раздельно"
    m_rows = metrics_panel({"jobs": hist_jobs, "engine_ok": True}, sp2)
    assert "сессия 1 · история 2 (i2i 1)" in m_rows[4][0], "формат «Сгенерировано»"

    # (4) шкала-таймлайн: полная ширина на каждом тике
    sp2.update([{"id": "z", "status": "running", "started_at": iso}])
    sp2.update([{"id": "z", "status": "completed", "started_at": iso,
                 "completed_at": (datetime.now(timezone.utc) - timedelta(seconds=5)).isoformat(),
                 "resolved": {"width": 1024, "height": 768, "mode": "t2i"}}])
    sp2.sample()
    rows_spd = speed_panel(sp2)
    gen_plain = rows_spd[0][0]
    scale = gen_plain.split(":", 1)[1].strip().rsplit(" ", 2)[0]
    assert len(scale) == SPARK_W, "шкала полной ширины на каждом тике"
    # (5) штамп времени без даты и наносекунд
    assert trim_ts('2026-11-27T19:55:45.947175000+03:00 INFO:     1.2.3.4 - "GET /x"') == \
        '19:55:45 INFO:     1.2.3.4 - "GET /x"', "штамп без даты/наносекунд"
    assert trim_ts("SMOKE: OK") == "SMOKE: OK", "не-штамп проходит как есть"

    # (7) живой «Шаг» из tqdm-бара сэмплера (podman-лог), включая s/it-форму
    bar = parse_bar("sampling:  25%|██▌       | 1/4 [00:00<00:00,  3.52it/s]")
    assert bar == {"stage": "sampling", "step": 1, "of": 4, "its": 3.52}, "парсер tqdm-бара"
    slow = parse_bar("sampling:  10%|█         | 1/10 [00:02<00:23,  2.34s/it]")
    assert slow and abs(slow["its"] - 1 / 2.34) < 0.01, "s/it → it/s"
    q = parse_bar("sampling:   0%|          | 0/4 [00:00<?, ?it/s]")
    assert q and q["its"] is None and q["step"] == 0 and q["of"] == 4, \
        "первый кадр «?it/s» — узнаваемый бар без темпа"
    assert parse_bar("SMOKE: OK") is None and parse_bar("") is None, "не-бар → None"
    m_live = metrics_panel({"jobs": [], "engine_ok": True}, sp2,
                           {"stage": "sampling", "step": 1, "of": 4, "its": 3.52,
                            "ts": time.time()})
    assert "0.28" in m_live[1][0], "«Шаг» живёт из лога для подтикаовых задач"
    m_avg = metrics_panel({"jobs": [], "engine_ok": True}, sp2, None,
                          [0.30, 0.28, 0.28])
    assert "0.29" in m_avg[1][0], "«Шаг (средн)» из баров при пустых дельтах"

    # (8) бар не размножается: порции tqdm → одна строка (свежая позиция);
    #     голый штамп (пустое тело) не сбрасывает бар-флаг и не виден
    ls = LogStream("")
    for i in range(1, 4):
        ls.ingest("sampling: %d%%|██     | %d/4 [00:00<00:00,  3.50it/s]" % (i * 25, i))
    assert len(ls.lines) == 1 and "3/4" in ls.lines[0], "бар схлопнут в одну строку"
    assert ls.live["step"] == 3, "live темп из последней порции"
    ls.ingest("2026-11-27T22:47:52.000000000+03:00 ")  # голый штамп между порциями
    ls.ingest("2026-11-27T22:47:52.000000000+03:00 sampling: 100%|██████████| 4/4 [...,  3.51it/s]")
    assert len(ls.lines) == 1 and "4/4" in ls.lines[0], \
        "голый штамп исчез, бар заменён без двоения"
    assert trim_ts("2026-11-27T22:47:51.123+03:00 ") == "", "пустое тело → «»"
    ls.ingest("20:35:44 INFO:thenoise.jobs:image job completed")
    assert len(ls.lines) == 2 and "INFO" in ls.lines[-1], "после бара обычная строка добавляется"
    # хвостовой \r после бара + следующий бар отдельной записью без штампа —
    # ровно то, как podman отдаёт их живьём: должна остаться ОДНА строка 100%
    ls2 = LogStream("")
    ls2.ingest("2026-11-27T22:35:16.1+03:00 \rsampling:   0%|          | 0/4 [00:00<?, ?it/s]\r")
    ls2.ingest("sampling: 100%|██████████| 4/4 [00:01<00:00,  3.50it/s]")
    assert len(ls2.lines) == 1 and "4/4" in ls2.lines[0], \
        "0% заменён 100% несмотря на хвостовой \\r (двоения нет)"
    # «Шаг» из лога живёт без гашения: старый ts не портит значение
    m_old = metrics_panel({"jobs": [], "engine_ok": True}, sp2,
                          {"stage": "sampling", "its": 3.52, "ts": 0})
    assert "0.28" in m_old[1][0], "«Шаг» не пропадает после задачи"

    # (3) кадр без хвостового \n и со стиранием хвоста — прокрутка не рвёт рамку
    frame_tui = render_tui(d, sp, hw, logs, paused=False)
    assert frame_tui.endswith("\033[J") and not frame_tui.endswith("\n"), "нет скролла кадра"

    # движок лежит: кадр осмысленный — «недоступен» + подсказка старта в «Логах»
    d_down = dict(d, engine_ok=False)
    empty_logs = _FakeLogs.__new__(_FakeLogs)
    empty_logs.tail = lambda n: []
    f_down = build_frame(d_down, sp, hw, empty_logs, paused=False, W=100, H=30)
    assert "недоступен" in f_down and "genctl start" in f_down, "подсказка при лежащем движке"
    assert "●" in f_down, "буллет состояния в шапке есть и при лежащем движке"

    # сбой тика не хоронит панель: строка «сбой тика», без traceback
    import io
    real_gather = globals()["gather"]

    def _boom():
        raise RuntimeError("http glitch")
    globals()["gather"] = _boom  # _tick берёт глобальное имя
    buf = io.StringIO()
    _stdout, sys.stdout = sys.stdout, buf
    try:
        _tick(sp, empty_logs, False)
    finally:
        sys.stdout = _stdout
        globals()["gather"] = real_gather
    assert "RuntimeError" in buf.getvalue() and "Traceback" not in buf.getvalue(), \
        "сбой тика → строка, панель живёт"

    plain = render_plain({"state": "missing", "uptime": "—", "model": "—", "editing": None,
                          "engine_ok": False, "jobs": None, "models_du": "—",
                          "cache_du": "—", "hw": {"cpu_temp": None, "gpu": None,
                                                  "ram_used": None, "ram_total": None},
                          "log_tail": ["—"]}, sp)
    assert "|" in plain and "—" in plain, "plain-стрим деградирует, не падает"

    # podman StartedAt — локальный формат с именем тайзоны (факт EXP-001)
    st = parse_started_at("2026-11-27 12:53:34.134064493 +0300 MSK")
    assert st is not None and st.tzinfo is not None, "podman StartedAt парсится"
    assert parse_started_at("garbage") is None, "мусор → None, не падение"
    # регресс: локальная переменная не должна перекрывать модуль tty (setcbreak)
    import inspect
    import re
    assert not re.search(r"^\s*tty\s*=", inspect.getsource(main_loop), re.M), \
        "shadow модуля tty"
    print("SELFCHECK: OK")
    raise SystemExit(0)


if __name__ == "__main__":
    if "--selfcheck" in sys.argv:
        selfcheck()
    main_loop()
