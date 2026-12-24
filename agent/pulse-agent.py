#!/usr/bin/env python3
"""Pulse 自建探针 agent：纯标准库，GET /metrics 返回 JSON。

环境变量：PULSE_TOKEN 可选鉴权（Bearer 或 X-API-Key），PULSE_PORT 默认 9100，
PULSE_HOST 监听地址（默认 0.0.0.0，纯 IPv6 机器可设 ::），
PULSE_DISK_PATH 统计磁盘的路径（默认 /）。
指标：cpu/memory/disk/swap 百分比、load1/5/15、net_in/net_out 速率(B/s)、
traffic_in/traffic_out 累计字节、process_count、uptime、os、hostname、cpu_cores，
以及 tailscale（self/peers 状态与在线 peer 的 ping 延迟，没装 tailscale 时为 null）。
读不到的指标返回 null，不让整个请求崩掉。
"""
import copy
import hmac
import json
import os
import platform
import re
import socket
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor, wait
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except Exception:
        return ""


_last_cpu = None  # (total, idle) 上次采样，CPU 用两次请求之间的差值算，不睡眠采样
_last_cpu_value = None


def _cpu_snapshot():
    lines = read("/proc/stat").splitlines()
    if not lines:
        return None
    try:
        values = [int(x) for x in lines[0].split()[1:]]
    except ValueError:
        return None
    if len(values) < 5:
        return None
    return sum(values), values[3] + values[4]  # total, idle+iowait


def cpu_percent():
    """两次调用之间的平均 CPU%。旧实现每次 sleep 0.2 秒采样，
    让 App 测到的延迟至少 200ms、单线程时还堵住其他请求。"""
    global _last_cpu, _last_cpu_value
    snap = _cpu_snapshot()
    if snap is None:
        return None
    prev, _last_cpu = _last_cpu, snap
    if prev is None or snap[0] <= prev[0]:
        return _last_cpu_value
    value = round((1 - (snap[1] - prev[1]) / (snap[0] - prev[0])) * 100, 1)
    _last_cpu_value = min(max(value, 0.0), 100.0)
    return _last_cpu_value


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
    if used is None or not total:
        return None
    return round(used / total * 100, 1)


def disk_stats(path=None):
    path = path or os.environ.get("PULSE_DISK_PATH", "/")
    try:
        s = os.statvfs(path)
    except Exception:
        return None, None, None
    total = s.f_blocks * s.f_frsize
    # used 按 df 口径：total - 空闲(f_bfree)；百分比的分母是 used+可用(f_bavail)，
    # 把 root 保留块算进 used 会让 ext4 凭空多出约 5%。
    used = (s.f_blocks - s.f_bfree) * s.f_frsize
    avail = s.f_bavail * s.f_frsize
    return percent(used, used + avail), used, total


# 虚拟网卡（容器网桥/veth/VPN 隧道）的流量在物理网卡上已经算过一遍，
# 全加起来累计流量会翻倍，只统计物理口。
_VIRTUAL_PREFIXES = ("lo", "docker", "veth", "vnet", "br-", "virbr", "tun", "tap",
                     "wg", "tailscale", "zt", "cni", "flannel", "cali", "kube",
                     "bond", "team", "ppp", "gre", "sit", "ip6tnl", "dummy", "ifb")


def parse_net_dev(text):
    rows = []
    for line in text.splitlines()[2:]:
        if ":" not in line:
            continue
        name, rest = line.split(":", 1)
        fields = rest.split()
        if len(fields) < 9:
            continue
        try:
            rows.append((name.strip(), int(fields[0]), int(fields[8])))
        except ValueError:
            continue
    physical = [r for r in rows if not r[0].startswith(_VIRTUAL_PREFIXES)]
    # 只看得到 bond/隧道口的环境（某些容器）退回统计非 lo 接口，
    # 总比流量恒为 null 强。
    chosen = physical or [r for r in rows if r[0] != "lo"]
    if not chosen:
        return (None, None)
    return (sum(r[1] for r in chosen), sum(r[2] for r in chosen))


def net_totals():
    return parse_net_dev(read("/proc/net/dev"))


def cpu_model():
    # cpuinfo 在多核机器上可以很大，逐行读到 model name 就停，
    # 不整文件读进内存（结果还会进下面的静态信息缓存）。
    try:
        with open("/proc/cpuinfo") as f:
            for line in f:
                if line.lower().startswith("model name") and ":" in line:
                    return line.split(":", 1)[1].strip()
    except Exception:
        pass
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
    # 流式数行：连接表大时不把整个文件和行列表都 materialize。
    total = 0
    seen = False
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(path) as f:
                count = sum(1 for _ in f) - 1  # 去表头
        except Exception:
            continue
        if count > 0:
            seen = True
            total += count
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

# ---- Tailscale 状态与 peer 延迟 ----
# tailscale status / ping 都是子进程，整体缓存 15 秒（含失败结果，
# 免得没装 tailscale 的机器每次请求都白 spawn 一次）。
_TAILSCALE_CACHE_TTL = 15
_TAILSCALE_STATUS_TIMEOUT = 3   # status 子进程超时(秒)
_TAILSCALE_PING_TIMEOUT = 3     # 单个 ping 子进程超时(秒)，命令本身 --timeout 2s
_TAILSCALE_PING_BUDGET = 3.5    # 所有 peer 并发 ping 的总预算(秒)，超了延迟记 null
_tailscale_cache = (None, None)  # (monotonic 时刻, 结果或 None)
_tailscale_lock = threading.Lock()


def _ts_str(value):
    return value if isinstance(value, str) else ""


def _ts_int(value):
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


def _ts_ips(node):
    ips = node.get("TailscaleIPs")
    if not isinstance(ips, list):
        return []
    return [ip for ip in ips if isinstance(ip, str) and ip]


def _ts_dns_name(node):
    # DNSName 带尾随点（host.tailnet.ts.net.），去掉方便直接展示/使用
    return _ts_str(node.get("DNSName")).rstrip(".")


def parse_tailscale_status(data):
    """把 `tailscale status --json` 的解析结果收敛成固定结构。

    只暴露展示需要的字段，不带 PublicKey/UserID 等标识。
    结构不对（没有 Self）返回 None。
    """
    if not isinstance(data, dict):
        return None
    self_node = data.get("Self")
    if not isinstance(self_node, dict):
        return None
    peers = []
    peer_map = data.get("Peer")
    if isinstance(peer_map, dict):
        for node in peer_map.values():
            if not isinstance(node, dict):
                continue
            last_seen = _ts_str(node.get("LastSeen"))
            if last_seen.startswith("0001-"):  # Go 零值时间，在线节点常见
                last_seen = ""
            peers.append({
                "hostname": _ts_str(node.get("HostName")),
                "dns_name": _ts_dns_name(node),
                "ips": _ts_ips(node),
                "os": _ts_str(node.get("OS")),
                "online": bool(node.get("Online")),
                "active": bool(node.get("Active")),
                "relay": _ts_str(node.get("Relay")),
                "cur_addr": _ts_str(node.get("CurAddr")),
                "rx_bytes": _ts_int(node.get("RxBytes")),
                "tx_bytes": _ts_int(node.get("TxBytes")),
                "last_seen": last_seen,
                "exit_node": bool(node.get("ExitNode")),
                "latency_ms": None,
            })
    # 在线靠前、同组按主机名排，输出顺序稳定
    peers.sort(key=lambda p: (not p["online"], p["hostname"].lower()))
    # 封顶 1000 台（在线优先保留）：超大 tailnet 不让 /metrics
    # 响应无界膨胀到 App 侧读不下。
    peers = peers[:1000]
    return {
        "self": {
            "hostname": _ts_str(self_node.get("HostName")),
            "dns_name": _ts_dns_name(self_node),
            "ips": _ts_ips(self_node),
            "online": bool(self_node.get("Online")),
        },
        "peers": peers,
    }


_PING_RE = re.compile(
    r"pong\b.*?\bin\s+([0-9]*\.?[0-9]+)\s*(ns|µs|us|ms|s)\b",
    re.IGNORECASE)


def parse_tailscale_ping(output):
    """从 `tailscale ping` 输出解析延迟毫秒数，解析不到返回 None。

    形如：pong from host (100.64.0.2) via DERP(sin) in 12.3ms
          pong from host (100.64.0.2) via 1.2.3.4:41641 in 1.234ms
    """
    if not output:
        return None
    match = _PING_RE.search(output)
    if not match:
        return None
    value = float(match.group(1))
    unit = match.group(2).lower()
    factor = {"ns": 1e-6, "µs": 1e-3, "us": 1e-3, "ms": 1.0, "s": 1000.0}[unit]
    return round(value * factor, 2)


def _ping_target(peer):
    # 优先 IPv4，其次任意 IP，最后 DNS 名/主机名
    for ip in peer["ips"]:
        if ":" not in ip:
            return ip
    if peer["ips"]:
        return peer["ips"][0]
    return peer["dns_name"] or peer["hostname"]


def _tailscale_ping(target):
    try:
        out = subprocess.run(
            ["tailscale", "ping", "--c", "1", "--timeout", "2s", target],
            capture_output=True, text=True, timeout=_TAILSCALE_PING_TIMEOUT)
    except Exception:
        return None
    return parse_tailscale_ping(out.stdout)


def _add_peer_latencies(peers):
    """并发 ping 所有在线 peer，总时长受 _TAILSCALE_PING_BUDGET 约束，
    没赶上/失败的 peer latency_ms 保持 None。"""
    targets = [(peer, _ping_target(peer)) for peer in peers if peer["online"]]
    targets = [(peer, target) for peer, target in targets if target]
    # 最多 ping 前 128 台在线 peer（已按在线+主机名排序）：
    # futures/子进程队列不随 tailnet 规模无界增长。
    targets = targets[:128]
    if not targets:
        return
    executor = ThreadPoolExecutor(max_workers=min(32, len(targets)))
    try:
        futures = {executor.submit(_tailscale_ping, target): peer
                   for peer, target in targets}
        done, pending = wait(futures, timeout=_TAILSCALE_PING_BUDGET)
        for future in done:
            try:
                futures[future]["latency_ms"] = future.result()
            except Exception:
                pass
        for future in pending:
            future.cancel()
    finally:
        # 不等超预算的 ping 线程：它们各自有子进程超时兜底，
        # 不能让 /metrics 被单个慢 peer 拖住。
        executor.shutdown(wait=False, cancel_futures=True)


def _fetch_tailscale():
    try:
        out = subprocess.run(["tailscale", "status", "--json"],
                             capture_output=True, text=True,
                             timeout=_TAILSCALE_STATUS_TIMEOUT)
    except Exception:
        return None  # 没装 tailscale / 超时 / 起不来
    if out.returncode != 0:
        return None
    try:
        data = json.loads(out.stdout)
    except ValueError:
        return None
    result = parse_tailscale_status(data)
    if result is not None:
        _add_peer_latencies(result["peers"])
    return result


def tailscale_info(now=None):
    """带 15 秒缓存的 Tailscale 状态；无 tailscale 时返回 None。"""
    global _tailscale_cache
    now = time.monotonic() if now is None else now
    cached_at, cached = _tailscale_cache
    if cached_at is not None and now - cached_at < _TAILSCALE_CACHE_TTL:
        return copy.deepcopy(cached)
    with _tailscale_lock:
        # 拿到锁后再查一次：等锁期间可能已有别的请求刷新过缓存，
        # 避免并发请求各 spawn 一轮 status+ping。
        cached_at, cached = _tailscale_cache
        if cached_at is not None and now - cached_at < _TAILSCALE_CACHE_TTL:
            return copy.deepcopy(cached)
        result = _fetch_tailscale()
        _tailscale_cache = (now, result)
        return copy.deepcopy(result)


_expensive_cache = (0.0, "", None, None)  # (时刻, gpu 名, gpu%, docker 数)
_expensive_lock = threading.Lock()


def _expensive_info():
    """nvidia-smi / docker ps 是子进程，每次请求都跑太重，缓存 15 秒。
    带锁双检：缓存过期瞬间并发请求只让一个去 spawn 子进程，
    其余等它填好缓存，不 stampede。"""
    global _expensive_cache
    now = time.time()
    if now - _expensive_cache[0] < 15:
        return _expensive_cache[1], _expensive_cache[2], _expensive_cache[3]
    with _expensive_lock:
        now = time.time()
        if now - _expensive_cache[0] < 15:
            return _expensive_cache[1], _expensive_cache[2], _expensive_cache[3]
        gpu_name, gpu_pct = gpu_info()
        docker_count = docker_containers()
        _expensive_cache = (now, gpu_name, gpu_pct, docker_count)
        return gpu_name, gpu_pct, docker_count


_static_info = None


def _static_info_cached():
    """不变的机器信息只算一次：cpu 型号/内核/架构/虚拟化/主机名/OS
    以前每次请求都重读 /proc、重调 platform/socket。"""
    global _static_info
    if _static_info is None:
        try:
            os_name = os.uname().sysname + " " + os.uname().release
        except Exception:
            os_name = ""
        _static_info = {
            "cpu_model": cpu_model(),
            "cpu_cores": os.cpu_count(),
            "kernel": platform.release(),
            "arch": platform.machine(),
            "virtualization": virtualization(),
            "hostname": socket.gethostname(),
            "os": os_name,
        }
    return _static_info


_last_net = None  # (timestamp, rx, tx)
_collect_lock = threading.Lock()
_UNSET = object()  # 区分「没传」和 tailscale 的合法结果 None


def _collect_metrics_locked(now=None, expensive=None, tailscale=_UNSET):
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
    if mem_total and "MemAvailable" in mem:
        mem_used = mem_total - mem["MemAvailable"]
    elif mem_total:
        # 老内核没有 MemAvailable 时退回 Free+Buffers+Cached，
        # 不能拿 0 当可用内存把使用率算成 100%。
        available = mem.get("MemFree", 0) + mem.get("Buffers", 0) + mem.get("Cached", 0)
        mem_used = max(mem_total - available, 0)
    else:
        mem_used = None
    swap_total = mem.get("SwapTotal")
    swap_used = (swap_total - mem["SwapFree"]) if swap_total and "SwapFree" in mem else None
    disk_pct, disk_used, disk_total = disk_stats()
    try:
        load1, load5, load15 = (round(v, 2) for v in os.getloadavg())
    except Exception:
        load1 = load5 = load15 = None
    static = _static_info_cached()
    gpu_name, gpu_pct, docker_count = expensive or _expensive_info()
    if tailscale is _UNSET:
        tailscale = tailscale_info()
    return {
        "online": True,
        "tailscale": tailscale,
        "gpu": gpu_name, "gpu_percent": gpu_pct, "cpu_temp": cpu_temp(),
        "docker_containers": docker_count,
        "cpu": cpu_percent(),
        "cpu_cores": static["cpu_cores"],
        "cpu_model": static["cpu_model"],
        "kernel": static["kernel"],
        "arch": static["arch"],
        "virtualization": static["virtualization"],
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
        "hostname": static["hostname"],
        "os": static["os"],
    }


def collect_metrics(now=None):
    # nvidia-smi/docker/tailscale 子进程可能慢几秒，先在锁外跑（都有 15 秒缓存），
    # 免得一个慢请求堵住所有 /metrics；差值采样状态仍串行化。
    expensive = _expensive_info()
    tailscale = tailscale_info()
    with _collect_lock:
        return _collect_metrics_locked(now=now, expensive=expensive,
                                       tailscale=tailscale)


def authorized(headers, token):
    if not token:
        return True
    bearer = headers.get("Authorization", "").encode("utf-8", "surrogateescape")
    api_key = headers.get("X-API-Key", "").encode("utf-8", "surrogateescape")
    token_bytes = token.encode("utf-8")
    return (hmac.compare_digest(bearer, b"Bearer " + token_bytes)
            or hmac.compare_digest(api_key, token_bytes))


class _BoundedThreadingHTTPServer(ThreadingHTTPServer):
    """并发连接封顶：ThreadingHTTPServer 每连接一线程且无上限，
    慢连接/连接洪泛能把线程和内存堆爆。超过上限直接回 503。"""
    daemon_threads = True
    allow_reuse_address = True
    max_concurrent = 32

    def __init__(self, *args, **kwargs):
        self._slots = threading.BoundedSemaphore(self.max_concurrent)
        super().__init__(*args, **kwargs)

    def process_request(self, request, client_address):
        if not self._slots.acquire(blocking=False):
            try:
                request.sendall(
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Length: 0\r\nConnection: close\r\n\r\n")
            except OSError:
                pass
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self._slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()


class Handler(BaseHTTPRequestHandler):
    timeout = 10  # 慢连接不能无限占线程

    def do_HEAD(self):
        if self.path.split("?", 1)[0].rstrip("/") in ("/healthz", ""):
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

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
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    try:
        port = int(os.environ.get("PULSE_PORT", "9100"))
        if not 1 <= port <= 65535:
            raise ValueError
    except ValueError:
        raise SystemExit("PULSE_PORT 不对，要在 1-65535")
    if not os.environ.get("PULSE_TOKEN"):
        print("警告：没设 PULSE_TOKEN，任何人都能读这台机器的指标。"
              "建议 PULSE_TOKEN=你的令牌 python3 pulse-agent.py", flush=True)
    host = os.environ.get("PULSE_HOST", "0.0.0.0")
    print(f"pulse-agent 监听 {host}:{port}，GET /metrics", flush=True)
    collect_metrics()  # 预热 CPU/网速差值采样，第一次请求就有数
    # 多线程（并发封顶 32）：一个慢请求（子进程探测）不能堵住
    # 健康检查和其他请求，连接洪泛也不能把线程堆爆。
    class Server(_BoundedThreadingHTTPServer):
        pass
    if ":" in host:  # IPv6 监听
        import socket as _socket
        Server.address_family = _socket.AF_INET6
    Server((host, port), Handler).serve_forever()
