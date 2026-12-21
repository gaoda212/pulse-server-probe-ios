# Pulse · Server Probe

Pulse is an iOS server monitoring app with a native Liquid Glass interface (system glass on iOS 26, material fallback below): a NeoServer-style metrics home with an all-servers overview card, CPU / Memory / Disk rings and a Network / I/O chart, per-server cards, and bottom tabs for Metrics, Terminal, Files, Containers and More. Full-screen pages, one-level menus whose entries match page titles, and unified buttons throughout. For learning and personal use only.

Pulse only uses its own connections: a self-hosted agent (`agent/pulse-agent.py` running on your server), HTTP probes, and TCP probes. It does not connect to any third-party monitoring panel. If you enter only a host, it connects to your agent at `http://<host>:9100/metrics` (IPv6 hosts are handled too).

## Agent

Run the agent on each server you want to monitor:

```sh
curl -fsSL https://raw.githubusercontent.com/gaoda212/pulse-server-probe-ios/main/agent/pulse-agent.py -o pulse-agent.py
PULSE_TOKEN=<redacted>
```

Then add the server in Pulse with the same token. Optional environment variables: `PULSE_PORT` (default 9100), `PULSE_HOST` (listen address, default `0.0.0.0`; use `::` on IPv6-only hosts), and `PULSE_DISK_PATH` (path whose disk usage is reported, default `/`). See [docs/protocols.md](docs/protocols.md) for the metrics format.

## Features

Multi-site switching, grouping / search / sorting, Home Screen and Lock Screen widgets (choose which servers to show), background checks with alerts (offline / recovery / CPU / memory / disk / Swap / load / latency / traffic quota, with consecutive-hit debouncing), per-cycle traffic statistics and quotas, expiry reminders, history charts (30 days retained, 10-minute to 30-day ranges, average / P95 / EWMA aggregation) with CSV export, config import/export, built-in SSH terminal (ed25519 / ECDSA / RSA host-key verification with fingerprint pinning), latency tasks, 90-day uptime estimate, remote file management, Docker containers, scheduled / remote commands, notification channels (Webhook / Telegram / Bark), and HTML status page export.

## Self-signing

Both the app and the widget extension need the App Group `group.com.example.pulse`. The widget bundle ID is the main app's bundle ID with a `.widget` suffix.
