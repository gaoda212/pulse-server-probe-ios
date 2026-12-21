# Probe protocol

## Self-hosted agent (your own connection)

Run `agent/pulse-agent.py` on the server (pure Python standard library, reads `/proc`). `GET /metrics` returns:

```json
{"online":true,"cpu":42,"cpu_cores":4,"memory":61,"mem_used":123,"mem_total":456,"swap":8.5,"disk":70,"disk_used":123,"disk_total":456,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"traffic_in":1073741824,"traffic_out":2147483648,"process_count":123,"uptime":86400,"hostname":"vps1","os":"Linux 6.1"}
```

`net_in`/`net_out` are rates (B/s); `traffic_in`/`traffic_out` are cumulative bytes since boot. Traffic quotas are computed per billing cycle: the app subtracts the cumulative total at the start of the cycle (from its history) instead of comparing the since-boot total against a monthly quota. Percent fields (cpu/memory/disk/swap) are 0–100 percentages, so 0.8 means 0.8%. Cumulative traffic counts physical interfaces only; container bridges, veth pairs and VPN tunnels are not double-counted. The agent is multi-threaded and derives CPU from the delta between requests, without sleep sampling. Without `PULSE_TOKEN` anyone can read the metrics, and the agent prints a warning at startup. Unreadable metrics are returned as `null`. `GET /healthz` needs no auth and returns `{"ok":true}`.

Optional environment variables: `PULSE_TOKEN` (enter the same token in the app; Bearer or X-API-Key), `PULSE_PORT` (default 9100), `PULSE_HOST` (listen address, default `0.0.0.0`; use `::` for IPv6), `PULSE_DISK_PATH` (default `/`). Agent tests: `python3 agent/test_pulse_agent.py`.

## Probes

HTTP probes check the status code; TCP probes connect to a host/port. They report only online state and latency, no metrics. If you enter only a host and choose the self-hosted agent, the app builds `http://<host>:9100/metrics`; without a scheme, agent URLs default to http.

## Config backup

Settings can export the config as JSON (share/copy; it contains tokens, keep it safe). Pasting JSON merges it in: sites are de-duplicated by name+address, servers by name+host+URL+type; duplicates are skipped and existing config is never overwritten. Imported values are clamped to valid ranges.

## Alert debouncing

Settings can require N consecutive hits before notifying (default 3, 1 = immediate). Offline and threshold alerts notify after N consecutive hits, and recovery after N consecutive healthy checks. State is persisted so background checks continue the count.

## History CSV

Export one server from its detail page or all servers from Settings: `timestamp_iso8601,server,cpu_percent,memory_percent,disk_percent,net_in_bps,net_out_bps,traffic_in_bytes,traffic_out_bytes,latency_ms`.

## Widget server selection

In Settings → Widgets, pick up to 8 servers (across sites) for the widget to show; with none picked it shows the current site overview.

## Built-in SSH terminal

A pure-Swift SSH-2 subset with no third-party libraries: curve25519-sha256 key exchange, aes128/256-gcm@openssh.com, ed25519 / ecdsa-nistp256 / RSA host-key signature verification plus fingerprint pinning (TOFU), password / keyboard-interactive / in-app ed25519 key authentication (add the public key to the server's `authorized_keys`), and an 80×24 PTY shell. Passwords, private keys and host fingerprints live only in the iOS Keychain. Limitations: simplified ANSI rendering (full-screen programs will look garbled), no jump hosts, SFTP, port forwarding or rekey.
