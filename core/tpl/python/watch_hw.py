#!/usr/bin/env python3
# Purpose: sources of the Hardware panel of the `genctl watch` frame (a gfx1151 machine:
#   /sys/class/drm amdgpu, k10temp, /proc/meminfo).
#   File reads only — no network/subprocesses; a missing sensor → None in
#   ITS OWN field (the render prints "—" — degrade without crashing). The
#   GPU temperature is the MAX temp1_input across the hwmon dirs of THAT
#   card only (not the first temp* found: on target machines that is the
#   CPU k10temp).
#
# Side effects: none (pure sysfs/proc reads).
# Limitations/assumptions: stdlib only; the first card with vendor 0x1002;
#   env paths ARE READ AT CALL TIME (the battery/selfcheck seam:
#   GENCTL_SYSFS_DRM / GENCTL_SYSFS_HWMON / GENCTL_PROC_MEMINFO; prod never
#   sets them).
import glob
import os

_KIB_IN_GIB = 1048576.0  # /proc/meminfo is in KiB


def _read(path):
    # @returns string|None  # the contents (stripped); no file/permission → None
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


# (key, file under card*/device/hwmon/hwmon*/, divisor) — the scales were
# verified live on gfx1151. gpu_busy_percent is NOT in hwmon — it is under
# card*/device/, handled separately in read_gpu.
_GPU_SPEC = (
    ("sclk_mhz", "freq1_input", 1e6),
    ("power_w", "power1_input", 1e6),
    ("vram_used", "mem_info_vram_used", 1.0),
    ("gtt_used", "mem_info_gtt_used", 1.0),
)


def read_gpu(base=None):
    # @param 1: string  # a directory with card* (None → env GENCTL_SYSFS_DRM
    #   or /sys/class/drm; the selfcheck plants a fake tree explicitly)
    # @returns dict|None  # the first card with vendor 0x1002: temp_c (°C,
    #   MAX temp1_input/1000 across the hwmons of THAT card), sclk_mhz,
    #   power_w (W), busy_pct, vram_used/gtt_used (BYTES — the render
    #   converts). A missing field → None under its own key; no AMD card → None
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
    # @returns float|None  # Tctl °C: the first hwmon with name==k10temp,
    #   temp1_input/1000, 1 decimal
    if base is None:
        base = os.environ.get("GENCTL_SYSFS_HWMON", "/sys/class/hwmon")
    for hw in sorted(glob.glob(base + "/hwmon*")):
        if _read(hw + "/name") == "k10temp":
            v = _num(_read(hw + "/temp1_input"))
            if v is not None:
                return round(v / 1000.0, 1)
    return None


def read_mem(path=None):
    # @returns dict  # {'available_gib','total_gib'} in GiB (round 1); a
    #   missing field/file → None under its own key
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
