#!/usr/bin/env python3
"""Pulse 自建探针 agent：纯标准库，GET /metrics 返回 JSON。

环境变量：PULSE_TOKEN 可选鉴权（Bearer 或 X-API-Key），PULSE_PORT 默认 9100，
PULSE_DISK_PATH 统计磁盘的路径（默认 /）。
指标：cpu/memory/disk/swap 百分比、load1/5/15、net_in/net_out 速率(B/s)、
traffic_in/traffic_out 累计字节、process_count、uptime、os、hostname、cpu_cores。
读不到的指标返回 null，不让整个请求崩掉。
"""
import hmac
import json
import os
import platform
import socket
import subprocess
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except Exception:
        return ""


def cpu_percent(sleep=time.sleep):
    def snap():
        lines = read("/proc/stat").splitlines()
        if not lines:
            return None
        parts = lines[0].split()[1:]
        values = [int(x) for x in parts]
        if len(values) < 5:
            return None
        return sum(values), values[3] + values[4]  # total, idle+iowait

    a = snap()
    if a is None:
        return None
    sleep(0.2)
    b = snap()
    if b is None or b[0] <= a[0]:
        return None
    return round((1 - (b[1] - a[1]) / (b[0] - a[0])) * 100, 1)


def meminfo():
    info = {}
    for line in read("/proc/meminfo").splitlines():
        if ":" not in line:
            continue
        key, rest = line.split(":", 1)
        fields = rest.split()
        if fields and fields[0].isdigit():
            info[key.strip()] = int(fields[0]) * 1024  # kB -> bytes
    return info


def percent(used, total):
    if not total:
        return None
    return round(used / total * 100, 1)


def disk_stats(path=None):
    path = path or os.environ.get("PULSE_DISK_PATH", "/")
    try:
        s = os.statvfs(path)
    except Exception:
        return None, None, None
    total = s.f_blocks * s.f_frsize
    used = (s.f_blocks - s.f_bavail) * s.f_frsize
    return percent(used, total), used, total


def net_totals():
    rx = tx = 0
    seen = False
    for line in read("/proc/net/dev").splitlines()[2:]:
        if ":" not in line:
            continue
        name, rest = line.split(":", 1)
        if name.strip() == "lo":
            continue
        fields = rest.split()
        if len(fields) < 9:
            continue
        try:
            rx += int(fields[0])
            tx += int(fields[8])
            seen = True
        except ValueError:
            continue
    return (rx, tx) if seen else (None, None)


def cpu_model():
    for line in read("/proc/cpuinfo").splitlines():
        if line.lower().startswith("model name") and ":" in line:
            return line.split(":", 1)[1].strip()
    return platform.processor() or ""


def virtualization():
    for path, name in [("/sys/hypervisor/type", None), ("/proc/sys/kernel/osrelease", None)]:
        text = read(path).strip().lower()
        for key in ("kvm", "xen", "vmware", "hyper-v", "virtualbox", "qemu"):
            if key in text:
                return key
    if os.path.exists("/.dockerenv"):
        return "docker"
    return ""


def connection_count():
    total = 0
    seen = False
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        lines = read(path).splitlines()[1:]
        if lines:
            seen = True
            total += len(lines)
    return total if seen else None


def process_count():
    try:
        return sum(1 for name in os.listdir("/proc") if name.isdigit())
    except Exception:
        return None


def uptime_seconds():
    fields = read("/proc/uptime").split()
    try:
        return float(fields[0]) if fields else None
    except ValueError:
        return None


def gpu_info():
    try:
        out = subprocess.run(["nvidia-smi","--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu",
                              "--format=csv,noheader,nounits"], capture_output=True, text=True, timeout=3)
        if out.returncode == 0 and out.stdout.strip():
            parts=[x.strip() for x in out.stdout.strip().splitlines()[0].split(",")]
            return parts[0], float(parts[1]) if len(parts)>1 else None
    except Exception:
        pass
    for line in read("/proc/driver/nvidia/version").splitlines():
        if line.strip(): return line.strip(), None
    return "", None

def cpu_temp():
    import glob
    for path in glob.glob("/sys/class/thermal/thermal_zone*/temp"):
        try:
            v=float(read(path).strip())
            return round(v/1000 if v>1000 else v,1)
        except Exception: continue
    return None

def docker_containers():
    try:
        out=subprocess.run(["docker","ps","-q"],capture_output=True,text=True,timeout=3)
        if out.returncode==0: return len([x for x in out.stdout.splitlines() if x.strip()])
    except Exception: pass
    return None

def top_processes(limit=5):
    rows=[]
    import os as _os
    for name in _os.listdir("/proc"):
        if not name.isdigit(): continue
        stat=read(f"/proc/{name}/stat").split()
        cmd=read(f"/proc/{name}/comm").strip()
        if len(stat)>23 and cmd:
            try: rows.append({"pid":int(name),"name":cmd,"rss":int(stat[23])*4096})
            except Exception: pass
    return sorted(rows,key=lambda r:-r["rss"])[:limit]

_last_net = None  # (timestamp, rx, tx)


def collect_metrics(now=None):
    global _last_net
    now = time.time() if now is None else now
    rx, tx = net_totals()
    net_in = net_out = None
    if rx is not None and _last_net is not None:
        dt = max(now - _last_net[0], 0.001)
        # 计数器回绕/网卡重置时差值为负，钳到 0
        net_in = max(int((rx - _last_net[1]) / dt), 0)
        net_out = max(int((tx - _last_net[2]) / dt), 0)
    if rx is not None:
        _last_net = (now, rx, tx)

    mem = meminfo()
    mem_total = mem.get("MemTotal")
    mem_used = (mem_total - mem.get("MemAvailable", 0)) if mem_total else None
    swap_total = mem.get("SwapTotal")
    swap_used = (swap_total - mem.get("SwapFree", 0)) if swap_total else None
    disk_pct, disk_used, disk_total = disk_stats()
    try:
        load1, load5, load15 = (round(v, 2) for v in os.getloadavg())
    except Exception:
        load1 = load5 = load15 = None
    try:
        os_name = os.uname().sysname + " " + os.uname().release
    except Exception:
        os_name = ""

    gpu_name, gpu_pct = gpu_info()
    return {
        "online": True,
        "gpu": gpu_name, "gpu_percent": gpu_pct, "cpu_temp": cpu_temp(),
        "docker_containers": docker_containers(), "top_processes": top_processes(),
        "cpu": cpu_percent(),
        "cpu_cores": os.cpu_count(),
        "cpu_model": cpu_model(),
        "kernel": platform.release(),
        "arch": platform.machine(),
        "virtualization": virtualization(),
        "connections": connection_count(),
        "memory": percent(mem_used, mem_total),
        "mem_used": mem_used,
        "mem_total": mem_total,
        "swap": percent(swap_used, swap_total),
        "swap_used": swap_used,
        "swap_total": swap_total,
        "disk": disk_pct,
        "disk_used": disk_used,
        "disk_total": disk_total,
        "load1": load1,
        "load5": load5,
        "load15": load15,
        "net_in": net_in if net_in is not None else 0,
        "net_out": net_out if net_out is not None else 0,
        "traffic_in": rx,
        "traffic_out": tx,
        "process_count": process_count(),
        "uptime": uptime_seconds(),
        "hostname": socket.gethostname(),
        "os": os_name,
    }


def authorized(headers, token):
    if not token:
        return True
    bearer = headers.get("Authorization", "")
    api_key = headers.get("X-API-Key", "")
    return hmac.compare_digest(bearer, "Bearer " + token) or hmac.compare_digest(api_key, token)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        if path == "/healthz":
            return self._send(200, {"ok": True})
        if path not in ("/metrics", "/"):
            return self._send(404, {"error": "not found, use /metrics"})
        token = os.environ.get("PULSE_TOKEN", "")
        if not authorized(self.headers, token):
            return self._send(401, {"error": "unauthorized"})
        self._send(200, collect_metrics())

    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("PULSE_PORT", "9100"))
    HTTPServer(("0.0.0.0", port), Handler).serve_forever()
