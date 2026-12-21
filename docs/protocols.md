# 探针协议
## 自建 Agent（推荐）
服务器运行 `agent/pulse-agent.py`（纯 Python 标准库，读 /proc），`GET /metrics` 返回：
```json
{"online":true,"cpu":42,"cpu_cores":4,"memory":61,"mem_used":123,"mem_total":456,"swap":8.5,"disk":70,"disk_used":123,"disk_total":456,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"traffic_in":1073741824,"traffic_out":2147483648,"process_count":123,"uptime":86400,"hostname":"vps1","os":"Linux 6.1"}
```
`net_in/net_out` 为速率（B/s），`traffic_in/traffic_out` 为累计字节（流量配额靠它）。
读不到的指标返回 `null`。`GET /healthz` 无需鉴权，只回 `{"ok":true}`。
可选环境变量：`PULSE_TOKEN`（App 里填同一 Token，Bearer 或 X-API-Key 均可）、
`PULSE_PORT`（默认 9100）、`PULSE_DISK_PATH`（统计磁盘的路径，默认 `/`）。
agent 测试：`python3 agent/test_pulse_agent.py`。
## 面板兼容
- 哪吒：填面板域名，自动请求 `/api/v1/server/list`，Token 填 API Token。
- Komari：填域名，自动请求 `/api/nodes`。
- Beszel：填域名，自动请求 `/api/collections/systems/records`。
多节点面板按主机/名称匹配当前服务器。字段名宽松解析（cpu_percent、mem_used/mem_total、swap_used/swap_total、load 数组 [1,5,15] 等）；百分比既可写 42 也可写 0.42。
## 探活
HTTP 探活看状态码；TCP 探活连主机端口。无指标，只有在线与延迟。
## 配置备份
设置页可导出配置 JSON（分享/复制，含 Token，妥善保管），粘贴 JSON 可合并导入：
站点按名称+地址、服务器按名称+主机+URL+类型去重，重复的跳过，不覆盖现有配置。
