# Probe protocol

## Self-hosted agent (your own connection)

Run `agent/pulse-agent.py` on the server (pure Python standard library, reads `/proc`). `GET /metrics` returns:

```json
{"online":true,"cpu":42,"cpu_cores":4,"memory":61,"mem_used":123,"mem_total":456,"swap":8.5,"disk":70,"disk_used":123,"disk_total":456,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"process_count":123,"uptime":86400,"hostname":"vps1","os":"Linux 6.1"}
```

`net_in`/`net_out` are rates (B/s). Percent fields (cpu/memory/disk/swap) are 0–100 percentages, so 0.8 means 0.8%. The agent is multi-threaded and derives CPU from the delta between requests, without sleep sampling. Without `PULSE_TOKEN`, only LAN/tailnet sources may read `/metrics` (public sources are refused unless `PULSE_ALLOW_PUBLIC=1`). With a token set, LAN/tailnet sources are still exempt (narrow with `PULSE_ALLOW_CIDRS`, or disable the exemption with `PULSE_REQUIRE_TOKEN=1` for reverse-proxy/Funnel setups where requests appear local) and other sources must present it; repeated auth failures are rate-limited (429). the app refuses to send credentials over public plaintext HTTP, so public access needs an HTTPS entry point. If you expose the agent through a local reverse proxy, proxy requests look like local sources, so the proxy itself must restrict access. Unreadable metrics are returned as `null`. `GET /healthz` needs no auth and returns `{"ok":true}`.

Optional environment variables: `PULSE_TOKEN` (enter the same token in the app; Bearer or X-API-Key), `PULSE_PORT` (default 9100), `PULSE_HOST` (listen address, default `0.0.0.0`; use `::` for IPv6), `PULSE_DISK_PATH` (default `/`). Agent tests: `python3 agent/test_pulse_agent.py`.

## Probes

HTTP probes check the status code; TCP probes connect to a host/port. They report only online state and latency, no metrics. If you enter only a host and choose the self-hosted agent, the app builds `http://<host>:9100/metrics`; without a scheme, agent URLs default to http.
