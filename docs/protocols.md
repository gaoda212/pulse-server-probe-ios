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

## 面板多节点导入
服务器页右上角 + →「从面板导入节点」（设置页站点区也有入口）：选哪吒/Komari/Beszel、填面板地址和 Token，拉节点列表勾选批量导入到指定站点；同面板已存在的节点自动跳过。
## 告警防抖
设置页可调「连续 N 次才通知」（默认 3，1 = 立即）。离线与阈值告警连续命中 N 次才发通知，恢复也要连续 N 次正常才发恢复通知；状态持久化，后台巡检接着计数。
## 历史 CSV
服务器详情页导出单台、设置页导出全部：`timestamp_iso8601,server,cpu_percent,memory_percent,disk_percent,net_in_bps,net_out_bps,traffic_in_bytes,traffic_out_bytes,latency_ms`。
## 小组件选机
设置页「小组件」区勾选最多 8 台（可跨站点），小组件只显示选中的；不选则显示当前站点总览。
## 内置 SSH 终端
纯 Swift 实现的 SSH-2 子集，无第三方库：curve25519-sha256 密钥交换、aes128/256-gcm@openssh.com、ed25519/ecdsa-nistp256 主机验签（RSA 主机只做指纹 TOFU 固定）、密码 / keyboard-interactive / App 内生成 ed25519 密钥（公钥加到服务器 authorized_keys）认证、80×24 PTY shell。密码、私钥、主机指纹只存 iOS Keychain。限制：输出为 ANSI 简化渲染（全屏程序花屏）、不支持跳板机/SFTP/端口转发/rekey。
