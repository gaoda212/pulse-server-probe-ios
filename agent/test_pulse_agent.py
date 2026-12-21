#!/usr/bin/env python3
"""pulse-agent 单元测试：python3 -m unittest agent/test_pulse_agent.py（或直接运行本文件）"""
import importlib.util
import os
import unittest

_spec = importlib.util.spec_from_file_location(
    "pulse_agent", os.path.join(os.path.dirname(os.path.abspath(__file__)), "pulse-agent.py"))
agent = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(agent)


class FakeHeaders(dict):
    def get(self, key, default=""):
        return super().get(key, default)


class TestAgent(unittest.TestCase):
    def test_percent(self):
        self.assertEqual(agent.percent(50, 200), 25.0)
        self.assertIsNone(agent.percent(1, 0))
        self.assertIsNone(agent.percent(1, None))

    def test_authorized(self):
        self.assertTrue(agent.authorized(FakeHeaders(), ""))
        self.assertTrue(agent.authorized(FakeHeaders({"Authorization": "Bearer s3cret"}), "s3cret"))
        self.assertTrue(agent.authorized(FakeHeaders({"X-API-Key": "s3cret"}), "s3cret"))
        self.assertFalse(agent.authorized(FakeHeaders({"Authorization": "Bearer wrong"}), "s3cret"))
        self.assertFalse(agent.authorized(FakeHeaders(), "s3cret"))

    def test_collect_metrics_shape(self):
        m = agent.collect_metrics()
        for key in ("online", "cpu", "memory", "disk", "swap", "load1", "load5", "load15",
                    "net_in", "net_out", "traffic_in", "traffic_out",
                    "process_count", "uptime", "hostname", "os", "cpu_cores"):
            self.assertIn(key, m)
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

    def test_net_rate_never_negative(self):
        agent._last_net = (1000.0, 10**12, 10**12)  # 模拟计数器重置
        m = agent.collect_metrics(now=1001.0)
        self.assertGreaterEqual(m["net_in"], 0)
        self.assertGreaterEqual(m["net_out"], 0)


if __name__ == "__main__":
    unittest.main()
