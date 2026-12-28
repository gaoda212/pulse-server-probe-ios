#!/usr/bin/env python3
"""pulse-agent 单元测试：python3 -m unittest agent/test_pulse_agent.py（或直接运行本文件）"""
import importlib.util
import json
import os
import subprocess
import threading
import time
import unittest
from unittest import mock

_spec = importlib.util.spec_from_file_location(
    "pulse_agent", os.path.join(os.path.dirname(os.path.abspath(__file__)), "pulse-agent.py"))
agent = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(agent)


class FakeHeaders(dict):
    def get(self, key, default=""):
        return super().get(key, default)


class TestAgent(unittest.TestCase):
    def setUp(self):
        # 指标测试不碰真 tailscale 子进程，tailscale 本身在 TestTailscale 里测
        patcher = mock.patch.object(agent, "tailscale_info", return_value=None)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_percent(self):
        self.assertEqual(agent.percent(50, 200), 25.0)
        self.assertIsNone(agent.percent(1, 0))
        self.assertIsNone(agent.percent(1, None))

    def test_percent_clamped(self):
        self.assertEqual(agent.percent(150, 100), 100.0)
        self.assertEqual(agent.percent(-5, 100), 0.0)

    def test_ping_target_rejects_option_like(self):
        peer = {"ips": [], "dns_name": "", "hostname": "-evil"}
        self.assertEqual(agent._ping_target(peer), "")
        peer["hostname"] = "apple-tv"
        self.assertEqual(agent._ping_target(peer), "apple-tv")

    def test_authorized(self):
        self.assertFalse(agent.authorized(FakeHeaders(), ""))
        self.assertTrue(agent.authorized(FakeHeaders({"Authorization": "Bearer s3cret"}), "s3cret"))
        self.assertTrue(agent.authorized(FakeHeaders({"X-API-Key": "s3cret"}), "s3cret"))
        self.assertFalse(agent.authorized(FakeHeaders({"Authorization": "Bearer wrong"}), "s3cret"))
        self.assertFalse(agent.authorized(FakeHeaders(), "s3cret"))

    def test_request_allowed(self):
        h = FakeHeaders()
        # 无 token：私网放行、公网拒绝
        self.assertTrue(agent.request_allowed(h, "", "192.168.5.20"))
        self.assertFalse(agent.request_allowed(h, "", "203.0.113.9"))
        # 有 token：私网豁免、公网无 token 拒绝、带对 token 放行
        self.assertTrue(agent.request_allowed(h, "s3cret", "100.94.1.2"))
        self.assertFalse(agent.request_allowed(h, "s3cret", "203.0.113.9"))
        good = FakeHeaders({"X-API-Key": "s3cret"})
        self.assertTrue(agent.request_allowed(good, "s3cret", "203.0.113.9"))

    def test_allow_cidrs_narrows_private(self):
        import os
        from unittest import mock
        h = FakeHeaders()
        env = {"PULSE_ALLOW_CIDRS": "192.168.5.0/24,100.64.0.0/10,127.0.0.0/8,::1/128"}
        with mock.patch.dict(os.environ, env):
            self.assertTrue(agent.request_allowed(h, "s3cret", "192.168.5.20"))
            self.assertTrue(agent.request_allowed(h, "s3cret", "100.94.1.2"))
            self.assertTrue(agent.request_allowed(h, "s3cret", "127.0.0.1"))
            # 其它私网段无 token 拒绝（收窄前是放行的）
            self.assertFalse(agent.request_allowed(h, "s3cret", "192.168.1.20"))
            self.assertFalse(agent.request_allowed(h, "s3cret", "10.0.0.5"))
            self.assertFalse(agent.request_allowed(h, "s3cret", "172.16.0.5"))

    def test_collect_metrics_shape(self):
        m = agent.collect_metrics()
        for key in ("online", "cpu", "memory", "disk", "swap", "load1", "load5", "load15",
                    "net_in", "net_out", "traffic_in", "traffic_out",
                    "process_count", "uptime", "hostname", "os", "cpu_cores",
                    "tailscale"):
            self.assertIn(key, m)
        self.assertIsNone(m["tailscale"])  # setUp 里 mock 成无 tailscale
        self.assertTrue(m["online"])
        self.assertGreaterEqual(m["net_in"], 0)
        self.assertGreaterEqual(m["net_out"], 0)

    def test_parse_net_dev_excludes_virtual(self):
        text = (
            "Inter-|   Receive                                                |  Transmit\n"
            " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
            "    lo: 1000 10 0 0 0 0 0 0 1000 10 0 0 0 0 0 0\n"
            "  eth0: 5000 10 0 0 0 0 0 0 6000 10 0 0 0 0 0 0\n"
            "docker0: 5000 10 0 0 0 0 0 0 6000 10 0 0 0 0 0 0\n"
            " veth1: 5000 10 0 0 0 0 0 0 6000 10 0 0 0 0 0 0\n"
        )
        # 只算物理口 eth0，容器网桥/veth/lo 不重复计
        self.assertEqual(agent.parse_net_dev(text), (5000, 6000))

    def test_cpu_percent_no_sleep_and_bounded(self):
        agent._last_cpu = None
        agent._last_cpu_value = None
        first = agent.cpu_percent()  # 第一次只有采样点
        second = agent.cpu_percent()
        for value in (first, second):
            if value is not None:
                self.assertGreaterEqual(value, 0)
                self.assertLessEqual(value, 100)

    def test_percent_none_used(self):
        # SwapTotal 有、SwapFree 缺失时 used=None，不能崩掉整个请求
        self.assertIsNone(agent.percent(None, 100))

    def test_authorized_non_ascii(self):
        self.assertTrue(agent.authorized(
            FakeHeaders({"Authorization": "Bearer tökén"}), "tökén"))
        self.assertFalse(agent.authorized(
            FakeHeaders({"Authorization": "Bearer wrong"}), "tökén"))

    def test_parse_net_dev_bond_only_fallback(self):
        text = ("h\nh\n"
                " bond0: 1000 0 0 0 0 0 0 0 2000 0 0 0 0 0 0 0\n"
                "    lo: 5 0 0 0 0 0 0 0 5 0 0 0 0 0 0 0\n")
        self.assertEqual(agent.parse_net_dev(text), (1000, 2000))

    def test_meminfo_only_needed_keys(self):
        info = agent.meminfo()
        self.assertLessEqual(set(info), agent._MEMINFO_KEYS)
        if os.path.exists("/proc/meminfo"):
            self.assertIn("MemTotal", info)

    def test_connection_count_counts_lines(self):
        import io
        files = {
            "/proc/net/tcp": io.BytesIO(b"header\n" + b"row\n" * 7),
            "/proc/net/tcp6": io.BytesIO(b"header\n" + b"row\n" * 3),
        }
        with mock.patch("builtins.open",
                        side_effect=lambda path, mode="r": files[path]):
            self.assertEqual(agent.connection_count(), 10)

    def test_metrics_body_coalesced_1s(self):
        agent._metrics_body_cache = (0.0, b"")
        self.addCleanup(setattr, agent, "_metrics_body_cache", (0.0, b""))
        calls = []
        with mock.patch.object(
                agent, "collect_metrics",
                side_effect=lambda: calls.append(1) or {"online": True}):
            first = agent.metrics_body(now=1000.0)
            second = agent.metrics_body(now=1000.5)  # 1 秒内共用
            self.assertEqual(first, second)
            self.assertEqual(len(calls), 1)
            agent.metrics_body(now=1001.5)  # 过期重新采集
            self.assertEqual(len(calls), 2)

    def test_net_rate_never_negative(self):
        agent._last_net = (1000.0, 10**12, 10**12)  # 模拟计数器重置
        m = agent.collect_metrics(now=1001.0)
        self.assertGreaterEqual(m["net_in"], 0)
        self.assertGreaterEqual(m["net_out"], 0)


FAKE_STATUS = {
    "Version": "1.80.0",
    "BackendState": "Running",
    "Self": {
        "ID": "nSELF",
        "PublicKey": "nodekey:self",
        "HostName": "nanopi-r2s",
        "DNSName": "nanopi-r2s.tail1234.ts.net.",
        "OS": "linux",
        "TailscaleIPs": ["100.64.0.1", "fd7a:115c:a1e0::1"],
        "Online": True,
    },
    "Peer": {
        "nodekey:offline": {
            "HostName": "old-laptop",
            "DNSName": "old-laptop.tail1234.ts.net.",
            "OS": "windows",
            "TailscaleIPs": ["100.64.0.3"],
            "Online": False,
            "Active": False,
            "Relay": "sin",
            "CurAddr": "",
            "RxBytes": 100,
            "TxBytes": 200,
            "LastSeen": "2026-12-24T10:00:00Z",
            "ExitNode": False,
        },
        "nodekey:online": {
            "HostName": "macbook",
            "DNSName": "macbook.tail1234.ts.net.",
            "OS": "macOS",
            "TailscaleIPs": ["100.64.0.2", "fd7a:115c:a1e0::2"],
            "Online": True,
            "Active": True,
            "Relay": "hkg",
            "CurAddr": "203.0.113.9:41641",
            "RxBytes": 123456,
            "TxBytes": 654321,
            "LastSeen": "0001-01-01T00:00:00Z",
            "ExitNode": True,
        },
    },
}


def _completed(args, stdout="", returncode=0):
    return subprocess.CompletedProcess(args, returncode, stdout=stdout, stderr="")


class TestPrivateClient(unittest.TestCase):
    def test_lan_and_tailnet_allowed(self):
        for ip in ("192.168.5.20", "10.0.0.2", "172.16.1.2",
                   "100.94.1.2", "127.0.0.1", "::1", "fe80::1"):
            self.assertTrue(agent.is_private_client(ip), ip)

    def test_public_rejected(self):
        for ip in ("8.8.8.8", "1.2.3.4", "203.0.113.9", "", "nope", None):
            self.assertFalse(agent.is_private_client(ip), ip)

    def test_ipv4_mapped_unwrapped(self):
        # 双栈监听的局域网来源是 ::ffff:192.168.x.x，不能误拒；
        # 公网 mapped 仍拒绝。
        self.assertTrue(agent.is_private_client("::ffff:192.168.5.20"))
        self.assertFalse(agent.is_private_client("::ffff:8.8.8.8"))


class TestTailscale(unittest.TestCase):
    def setUp(self):
        agent._tailscale_cache = (None, None)
        self.addCleanup(setattr, agent, "_tailscale_cache", (None, None))

    def test_parse_status_shape(self):
        result = agent.parse_tailscale_status(FAKE_STATUS)
        self.assertEqual(result["self"], {
            "hostname": "nanopi-r2s",
            "dns_name": "nanopi-r2s.tail1234.ts.net",  # 尾随点去掉
            "ips": ["100.64.0.1", "fd7a:115c:a1e0::1"],
            "online": True,
        })
        # 在线 peer 排前面
        self.assertEqual([p["hostname"] for p in result["peers"]],
                         ["macbook", "old-laptop"])
        mac = result["peers"][0]
        self.assertEqual(mac["dns_name"], "macbook.tail1234.ts.net")
        self.assertEqual(mac["ips"], ["100.64.0.2", "fd7a:115c:a1e0::2"])
        self.assertEqual(mac["os"], "macOS")
        self.assertTrue(mac["online"])
        self.assertTrue(mac["active"])
        self.assertEqual(mac["relay"], "hkg")
        self.assertEqual(mac["cur_addr"], "203.0.113.9:41641")
        self.assertEqual(mac["rx_bytes"], 123456)
        self.assertEqual(mac["tx_bytes"], 654321)
        self.assertEqual(mac["last_seen"], "")  # Go 零值时间归一为空
        self.assertTrue(mac["exit_node"])
        self.assertIsNone(mac["latency_ms"])  # 解析阶段还没 ping
        offline = result["peers"][1]
        self.assertFalse(offline["online"])
        self.assertEqual(offline["last_seen"], "2026-12-24T10:00:00Z")
        self.assertFalse(offline["exit_node"])

    def test_parse_status_garbage(self):
        self.assertIsNone(agent.parse_tailscale_status(None))
        self.assertIsNone(agent.parse_tailscale_status({}))
        self.assertIsNone(agent.parse_tailscale_status({"Self": "nope"}))
        # Peer 缺失/为 null 时 peers 为空列表，不崩
        result = agent.parse_tailscale_status(
            {"Self": {"HostName": "h", "Online": True}, "Peer": None})
        self.assertEqual(result["peers"], [])
        self.assertEqual(result["self"]["ips"], [])

    def test_parse_ping_output(self):
        self.assertEqual(agent.parse_tailscale_ping(
            "pong from macbook (100.64.0.2) via DERP(hkg) in 12.3ms\n"), 12.3)
        self.assertEqual(agent.parse_tailscale_ping(
            "pong from macbook (100.64.0.2) via 203.0.113.9:41641 in 1.234ms"),
            1.23)
        self.assertEqual(agent.parse_tailscale_ping(
            "pong from macbook (100.64.0.2) via DERP(hkg) in 1.5s"), 1500.0)
        self.assertIsNone(agent.parse_tailscale_ping(
            "ping \"100.64.0.2\" timed out"))
        self.assertIsNone(agent.parse_tailscale_ping(""))
        self.assertIsNone(agent.parse_tailscale_ping(None))

    def _fake_run_factory(self, calls, ping_stdout="pong from macbook "
                          "(100.64.0.2) via DERP(hkg) in 8.5ms"):
        def fake_run(args, **kwargs):
            calls.append((args, kwargs))
            if args[1] == "status":
                return _completed(args, stdout=json.dumps(FAKE_STATUS))
            return _completed(args, stdout=ping_stdout)
        return fake_run

    def test_info_pings_only_online_peers(self):
        calls = []
        with mock.patch.object(agent.subprocess, "run",
                               side_effect=self._fake_run_factory(calls)):
            result = agent.tailscale_info(now=1000.0)
        status_calls = [c for c in calls if c[0][1] == "status"]
        ping_calls = [c for c in calls if c[0][1] == "ping"]
        self.assertEqual(status_calls[0][0],
                         ["tailscale", "status", "--json"])
        self.assertEqual(status_calls[0][1]["timeout"], 3)
        # 只 ping 在线的 macbook，目标用 IPv4
        self.assertEqual(len(ping_calls), 1)
        self.assertEqual(ping_calls[0][0],
                         ["tailscale", "ping", "--c", "1",
                          "--timeout", "2s", "100.64.0.2"])
        peers = {p["hostname"]: p for p in result["peers"]}
        self.assertEqual(peers["macbook"]["latency_ms"], 8.5)
        self.assertIsNone(peers["old-laptop"]["latency_ms"])

    def test_info_cached_15s(self):
        calls = []
        with mock.patch.object(agent.subprocess, "run",
                               side_effect=self._fake_run_factory(calls)):
            first = agent.tailscale_info(now=1000.0)
            second = agent.tailscale_info(now=1014.0)  # 缓存期内
            self.assertEqual(len([c for c in calls if c[0][1] == "status"]), 1)
            stale = agent.tailscale_info(now=1016.0)  # 过期先回旧值
            self.assertEqual(stale, second)
            # 后台刷新随后完成，再拉一次 status
            self.assertTrue(agent._tailscale_refresh_done.wait(timeout=5))
            self.assertEqual(len([c for c in calls if c[0][1] == "status"]), 2)
        self.assertEqual(first, second)
        # 返回的是拷贝，改返回值不污染缓存
        first["peers"][0]["latency_ms"] = 999
        with mock.patch.object(agent.subprocess, "run",
                               side_effect=AssertionError("过期只回旧值")):
            again = agent.tailscale_info(now=1020.0)
            agent._tailscale_refresh_done.wait(timeout=5)
        self.assertNotEqual(again["peers"][0]["latency_ms"], 999)

    def test_info_no_tailscale_returns_null(self):
        with mock.patch.object(agent.subprocess, "run",
                               side_effect=FileNotFoundError("tailscale")):
            self.assertIsNone(agent.tailscale_info(now=1000.0))
            # 失败结果也缓存，不每次请求都 spawn
            self.assertIsNone(agent.tailscale_info(now=1005.0))

    def test_info_status_failures_return_null(self):
        failures = [
            _completed([], stdout="not json"),
            _completed([], stdout=json.dumps(FAKE_STATUS), returncode=1),
        ]
        for failure in failures:
            agent._tailscale_cache = (None, None)
            with mock.patch.object(agent.subprocess, "run",
                                   return_value=failure):
                self.assertIsNone(agent.tailscale_info(now=1000.0))
        agent._tailscale_cache = (None, None)
        with mock.patch.object(
                agent.subprocess, "run",
                side_effect=subprocess.TimeoutExpired("tailscale", 3)):
            self.assertIsNone(agent.tailscale_info(now=1000.0))

    def test_info_ping_failure_keeps_structure(self):
        def fake_run(args, **kwargs):
            if args[1] == "status":
                return _completed(args, stdout=json.dumps(FAKE_STATUS))
            raise subprocess.TimeoutExpired("tailscale ping", 3)
        with mock.patch.object(agent.subprocess, "run", side_effect=fake_run):
            result = agent.tailscale_info(now=1000.0)
        self.assertIsNotNone(result)
        self.assertIsNone(result["peers"][0]["latency_ms"])

    def test_pings_run_concurrently(self):
        # 4 个在线 peer 的 ping 必须同时在跑才能凑齐 barrier，
        # 串行实现会超时破 barrier、延迟全为 None。
        barrier = threading.Barrier(4)

        def fake_run(args, **kwargs):
            if args[1] == "status":
                status = json.loads(json.dumps(FAKE_STATUS))
                status["Peer"] = {
                    f"nodekey:{i}": {
                        "HostName": f"peer{i}",
                        "TailscaleIPs": [f"100.64.0.{10 + i}"],
                        "Online": True,
                    } for i in range(4)
                }
                return _completed(args, stdout=json.dumps(status))
            barrier.wait(timeout=5)
            return _completed(args, stdout="pong from x (100.64.0.10) "
                                           "via DERP(hkg) in 3ms")

        with mock.patch.object(agent.subprocess, "run", side_effect=fake_run):
            result = agent.tailscale_info(now=1000.0)
        self.assertEqual([p["latency_ms"] for p in result["peers"]],
                         [3.0, 3.0, 3.0, 3.0])

    def test_ping_total_budget_bounded(self):
        def fake_run(args, **kwargs):
            if args[1] == "status":
                return _completed(args, stdout=json.dumps(FAKE_STATUS))
            time.sleep(1)  # 慢 ping 不能拖住 /metrics
            return _completed(args, stdout="pong from x (100.64.0.2) "
                                           "via DERP(hkg) in 3ms")
        with mock.patch.object(agent, "_TAILSCALE_PING_BUDGET", 0.2), \
                mock.patch.object(agent.subprocess, "run", side_effect=fake_run):
            start = time.monotonic()
            result = agent.tailscale_info(now=1000.0)
            elapsed = time.monotonic() - start
        self.assertLess(elapsed, 0.9)
        self.assertIsNone(result["peers"][0]["latency_ms"])

    def test_collect_metrics_includes_tailscale(self):
        fake = {"self": {"hostname": "h", "dns_name": "", "ips": [],
                         "online": True},
                "peers": []}
        with mock.patch.object(agent, "tailscale_info", return_value=fake), \
                mock.patch.object(agent, "_expensive_info",
                                  return_value=("", None, None)):
            metrics = agent.collect_metrics()
        self.assertEqual(metrics["tailscale"], fake)


if __name__ == "__main__":
    unittest.main()
