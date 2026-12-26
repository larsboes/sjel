"""Read-only measurements for hardware_guard.py sample. Compatible with macOS Python 3.9."""

from __future__ import annotations

import ctypes
import ctypes.util
import json
import math
import os
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from statistics import mean
from typing import Any

import services

THERMAL = {"0": "nominal", "1": "fair", "2": "serious", "3": "critical"}
THERMAL_QUERY = 'ObjC.import("Foundation"); $.NSProcessInfo.processInfo.thermalState'
_THERMAL_OBJC: tuple[Any, Any, Any, Any, Any] | None = None
_THERMAL_OBJC_FAILED = False


def busiest() -> list[dict[str, Any]]:
    rows = services.live_process_rows(include_args=False)
    developer = Path.home() / "Developer"
    top = sorted(rows.values(), key=lambda r: -r.cpu)[:5]
    cwds = services._process_cwds([row.pid for row in top])
    result = []
    for row in top:
        cwd_str = cwds.get(row.pid, "")
        project = None
        if cwd_str:
            cwd = Path(cwd_str)
            if cwd.is_relative_to(developer):
                project = "/".join(cwd.relative_to(developer).parts[:2])
        result.append(
            {
                "pid": row.pid,
                "app": services.app_name(row.exe),
                "cpu_pct": row.cpu,
                "developer_dir": project,
            }
        )
    return result


def readings(seconds: int) -> list[dict]:
    proc = services._run(["macmon", "pipe", "-s", str(seconds)], timeout=seconds + 5)
    if proc.returncode:
        return []
    try:
        rows = [json.loads(line) for line in proc.stdout.splitlines()]
    except ValueError:
        return []
    return (
        rows if len(rows) == seconds and all(isinstance(r, dict) for r in rows) else []
    )


def summarize(rows: list[dict]) -> dict[str, Any]:
    def metric(key, section=None, scale=1):
        values = []
        for row in rows:
            source = row.get(section) if section else row
            value = source.get(key) if isinstance(source, dict) else None
            if type(value) not in (int, float) or not math.isfinite(value):
                return None
            values.append(value * scale)
        if values:
            return {"mean": round(mean(values), 1), "peak": round(max(values), 1)}
        return None

    fans = {}
    for row in rows:
        if not isinstance(row.get("fans"), list):
            continue
        for fan in row["fans"]:
            if (
                isinstance(fan, dict)
                and type(fan.get("rpm")) is int
                and fan["rpm"] >= 0
            ):
                name = str(fan.get("name", "fan"))
                fans[name] = max(fans.get(name, 0), fan["rpm"])
    return {
        "samples": len(rows),
        "cpu_c": metric("cpu_temp_avg", "temp"),
        "gpu_c": metric("gpu_temp_avg", "temp"),
        "cpu_active_pct": metric("cpu_active_ratio", scale=100),
        "gpu_active_pct": metric("gpu_active_ratio", scale=100),
        "chip_w": metric("chip_power"),
        "peak_fan_rpm": fans,
        "memory_pressure_pct": metric("pressure_percent", "memory"),
        "swap_mib": metric("swap_usage", "memory", 1 / 2**20),
    }


def _thermal_state_objc() -> str | None:
    global _THERMAL_OBJC, _THERMAL_OBJC_FAILED
    if _THERMAL_OBJC_FAILED:
        return None
    try:
        if _THERMAL_OBJC is None:
            objc_path = ctypes.util.find_library("objc")
            if not objc_path:
                _THERMAL_OBJC_FAILED = True
                return None
            objc = ctypes.cdll.LoadLibrary(objc_path)
            ctypes.cdll.LoadLibrary(
                "/System/Library/Frameworks/Foundation.framework/Foundation"
            )
            objc.objc_getClass.restype = ctypes.c_void_p
            objc.objc_getClass.argtypes = [ctypes.c_char_p]
            objc.sel_registerName.restype = ctypes.c_void_p
            objc.sel_registerName.argtypes = [ctypes.c_char_p]
            msg_id = ctypes.CFUNCTYPE(
                ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p
            )(("objc_msgSend", objc))
            msg_long = ctypes.CFUNCTYPE(
                ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p
            )(("objc_msgSend", objc))
            cls = objc.objc_getClass(b"NSProcessInfo")
            sel_info = objc.sel_registerName(b"processInfo")
            sel_state = objc.sel_registerName(b"thermalState")
            if not (cls and sel_info and sel_state):
                _THERMAL_OBJC_FAILED = True
                return None
            _THERMAL_OBJC = (cls, sel_info, sel_state, msg_id, msg_long)
        cls, sel_info, sel_state, msg_id, msg_long = _THERMAL_OBJC
        info = msg_id(cls, sel_info)
        if not info:
            return None
        return THERMAL.get(str(msg_long(info, sel_state)))
    except Exception:
        _THERMAL_OBJC_FAILED = True
        return None


def thermal_state() -> str:
    state = _thermal_state_objc()
    if state is not None:
        return state
    proc = services._run(
        ["osascript", "-l", "JavaScript", "-e", THERMAL_QUERY], timeout=3
    )
    return THERMAL.get(proc.stdout.strip(), "unknown")


def collect(seconds: int) -> dict[str, Any]:
    windows = []
    for _ in range(2):
        samples = readings(seconds)
        window = summarize(samples)
        window["thermal"] = thermal_state()
        window["busiest"] = busiest()
        windows.append(window)
        if not samples:
            break
    return {
        "logical_cpus": os.cpu_count(),
        "load_avg": [round(n, 2) for n in os.getloadavg()],
        "windows": windows,
    }


def render(report: dict) -> str:
    lines = []
    for i, window in enumerate(report["windows"], 1):
        lines.append(
            f"{i}. macOS thermal: {window['thermal']} · {window['samples']} sensor samples"
        )
        if not window["samples"]:
            lines.append("No sensor readings. Check macmon pipe -s 1 on PATH.")
        else:
            fields = []
            for key, label, unit in [
                ("cpu_c", "CPU", "°C"),
                ("gpu_c", "GPU", "°C"),
                ("cpu_active_pct", "CPU active", "%"),
                ("gpu_active_pct", "GPU active", "%"),
                ("chip_w", "chip", " W"),
                ("memory_pressure_pct", "memory pressure", "%"),
                ("swap_mib", "swap", " MiB"),
            ]:
                value = window[key]
                pair = f"{value['mean']}/{value['peak']}{unit}" if value else "n/a"
                fields.append(f"{label} {pair}")
            lines.append("  Mean/peak: " + " · ".join(fields[:5]))
            fans = ", ".join(f"{k} {v} rpm" for k, v in window["peak_fan_rpm"].items())
            lines.append(
                "  " + " · ".join(fields[5:]) + " · peak fans: " + (fans or "n/a")
            )
        lines.append("  CPU snapshot (100% = one core):")
        for row in window["busiest"]:
            where = f" · {row['developer_dir']}" if row["developer_dir"] else ""
            lines.append(
                f"  {row['cpu_pct']:6.1f}%  {row['pid']:6}  {row['app']}{where}"
            )
    lines.append(
        f"Load 1/5/15 min: {report['load_avg']} · {report['logical_cpus']} logical CPUs"
    )
    return "\n".join(lines)


def public_sample() -> dict:
    # Never call collect() here: process names and working directories stay on the Mac.
    window = summarize(readings(2))
    result = {
        "generated": int(time.time()),
        "thermal": thermal_state(),
        "load1": round(os.getloadavg()[0], 2),
        "logical_cpus": os.cpu_count(),
        "fan_rpm": list(window["peak_fan_rpm"].values()),
    }
    for key in (
        "cpu_c",
        "gpu_c",
        "cpu_active_pct",
        "gpu_active_pct",
        "chip_w",
        "memory_pressure_pct",
        "swap_mib",
    ):
        result[key] = window[key]["mean"] if window[key] else None
    return result


class MacHealth(BaseHTTPRequestHandler):
    """One loopback route for Tailscale Serve. Serialize reads and reuse recent samples."""

    timeout = 5
    server_version = "Sjel"
    sys_version = ""
    cached = b""
    expires = 0.0

    def do_GET(self) -> None:
        if self.path != "/mac.json":
            self.send_error(404)
            return
        if time.monotonic() >= MacHealth.expires:
            MacHealth.cached = json.dumps(public_sample(), allow_nan=False).encode()
            MacHealth.expires = time.monotonic() + 10
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(MacHealth.cached)))
        self.end_headers()
        self.wfile.write(MacHealth.cached)

    def log_message(self, *args) -> None:
        pass


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 19842), MacHealth) as server:
        server.serve_forever()
