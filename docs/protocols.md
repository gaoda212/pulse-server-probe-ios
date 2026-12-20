# 探针协议
## 自建 Agent（推荐）
服务器运行 `agent/pulse-agent.py`（纯 Python 标准库，读 /proc），`GET /metrics` 返回：
```json
{"online":true,"cpu":42,"memory":61,"disk":70,"load1":0.5,"load5":0.4,"load15":0.3,"net_in":1024,"net_out":2048,"uptime":86400,"os":"Linux"}
```
可选环境变量 `PULSE_TOKEN`，App 里填同一 Token（Bearer）。
## 面板兼容
- 哪吒：填面板域名，自动请求 `/api/v1/server/list`，Token 填 API Token。
- Komari：填域名，自动请求 `/api/nodes`。
- Beszel：填域名，自动请求 `/api/collections/systems/records`。
多节点面板按主机/名称匹配当前服务器。字段名宽松解析（cpu_percent、mem_used/mem_total 等）。
## 探活
HTTP 探活看状态码；TCP 探活连主机端口。无指标，只有在线与延迟。
