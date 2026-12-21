# Pulse · Server Probe

Pulse is an iOS server monitoring app with a native Liquid Glass interface (system glass on iOS 26, material fallback below): a NeoServer-style metrics home with an all-servers overview card, CPU / Memory / Disk rings and a Network / I/O chart, per-server cards, and bottom tabs for Metrics, Terminal, Files, Containers and More. Full-screen pages, one-level menus whose entries match page titles, and unified buttons throughout. For learning and personal use only.

Pulse only uses its own connections: a self-hosted agent (`agent/pulse-agent.py` running on your server), HTTP probes, and TCP probes. It does not connect to any third-party monitoring panel. If you enter only a host, it connects to your agent at `http://<host>:9100/metrics`.

## Agent

Run the agent on each server you want to monitor:

```sh
curl -fsSL https://raw.githubusercontent.com/gaoda212/pulse-server-probe-ios/main/agent/pulse-agent.py -o pulse-agent.py
PULSE_TOKEN=your-password python3 pulse-agent.py
```

Then add the server in Pulse with the same token.

## Features

Multi-site switching, grouping / search / sorting, Home Screen and Lock Screen widgets (choose which servers to show), background checks with alerts (offline / recovery / CPU / memory / disk / Swap / load / latency / traffic quota, with consecutive-hit debouncing), traffic statistics and quotas, expiry reminders, history charts (30 days retained, 10-minute to 30-day ranges, average / P95 / EWMA aggregation) with CSV export, config import/export, built-in SSH terminal, latency tasks, 90-day uptime, remote file management, Docker containers, scheduled / remote commands, notification channels, and HTML status page export.

## Self-signing

Both the app and the widget extension need the App Group `group.com.example.pulse`. The widget bundle ID is the main app's bundle ID with a `.widget` suffix.
