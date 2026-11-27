#!/usr/bin/env python3
# Purpose: источники блока «Железо» кадра `genctl watch` (та же gfx1151-машина,
#   что и у сестринского пульта: /sys/class/drm amdgpu, k10temp, /proc/meminfo).
#   Только чтение файлов — без сети/подпроцессов; отсутствующий сенсор → None
#   в СВОЁМ поле (рендер печатает «—» — деградация без падения). GPU-температура
#   — MAX temp1_input по hwmon-каталогам ТОЛЬКО этой карты (не первый найденный
#   temp*: на целевых машинах это CPU k10temp).
#
# Side effects: нет (чистые sysfs/proc-чтения).
# Limitations/assumptions: stdlib only; первая карта с vendor 0x1002; пути из
#   env ЧИТАЮТСЯ В ВЫЗОВЕ (seam батареи/selfcheck: GENCTL_SYSFS_DRM /
#   GENCTL_SYSFS_HWMON / GENCTL_PROC_MEMINFO; прод их не ставит).
import glob
import os

_KIB_IN_GIB = 1048576.0  # /proc/meminfo в KiB


def _read(path):
    # @returns string|None  # содержимое (stripped); нет файла/прав → None
    try:
        with open(path, "r") as f:
            return f.read().strip()
    except OSError:
        return None


def _num(s):
    # @returns float|None
    if s is None:
        return None
    try:
        return float(s)
    except ValueError:
        return None


# (ключ, файл в card*/device/hwmon/hwmon*/, делитель) — шкалы проверены живьём
# на gfx1151. gpu_busy_percent НЕ в hwmon — card*/device/, отдельно в read_gpu.
_GPU_SPEC = (
    ("sclk_mhz", "freq1_input", 1e6),
    ("power_w", "power1_input", 1e6),
    ("vram_used", "mem_info_vram_used", 1.0),
    ("gtt_used", "mem_info_gtt_used", 1.0),
)


def read_gpu(base=None):
    # @param 1: string  # каталог с card* (None → env GENCTL_SYSFS_DRM или
    #   /sys/class/drm; selfcheck сажает фейковое дерево явно)
    # @returns dict|None  # первая карта vendor 0x1002: temp_c (°C, MAX
    #   temp1_input/1000 по всем hwmon ЭТОЙ карты), sclk_mhz, power_w (Вт),
    #   busy_pct, vram_used/gtt_used (БАЙТЫ — переводит рендер). Нет поля →
    #   None в своём ключе; нет AMD-карты → None
    if base is None:
        base = os.environ.get("GENCTL_SYSFS_DRM", "/sys/class/drm")
    for card in sorted(glob.glob(base + "/card[0-9]*")):
        if _read(card + "/device/vendor") != "0x1002":
            continue
        gpu = {k: None for k, _f, _s in _GPU_SPEC}
        gpu["temp_c"] = None
        gpu["busy_pct"] = _num(_read(card + "/device/gpu_busy_percent"))
        temps = []
        for hw in sorted(glob.glob(card + "/device/hwmon/hwmon*/")):
            t = _num(_read(hw + "temp1_input"))
            if t is not None:
                temps.append(t)
            for key, fname, scale in _GPU_SPEC:
                if gpu[key] is None:
                    v = _num(_read(hw + fname))
                    if v is not None:
                        gpu[key] = v / scale
        if temps:
            gpu["temp_c"] = max(temps) / 1000.0
        return gpu
    return None


def read_cpu_temp(base=None):
    # @returns float|None  # Tctl °C: первый hwmon с name==k10temp,
    #   temp1_input/1000, 1 знак
    if base is None:
        base = os.environ.get("GENCTL_SYSFS_HWMON", "/sys/class/hwmon")
    for hw in sorted(glob.glob(base + "/hwmon*")):
        if _read(hw + "/name") == "k10temp":
            v = _num(_read(hw + "/temp1_input"))
            if v is not None:
                return round(v / 1000.0, 1)
    return None


def read_mem(path=None):
    # @returns dict  # {'available_gib','total_gib'} GiB (round 1); нет
    #   поля/файла → None в своём ключе
    if path is None:
        path = os.environ.get("GENCTL_PROC_MEMINFO", "/proc/meminfo")
    kib = {}
    try:
        with open(path, "r") as f:
            for line in f:
                key, _, rest = line.partition(":")
                parts = rest.split()
                if parts:
                    try:
                        kib[key.strip()] = int(parts[0])
                    except ValueError:
                        pass
    except OSError:
        pass

    def g(key):
        v = kib.get(key)
        return None if v is None else round(v / _KIB_IN_GIB, 1)

    return {"available_gib": g("MemAvailable"), "total_gib": g("MemTotal")}
