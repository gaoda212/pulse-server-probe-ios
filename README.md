# Pulse · 服务器探针

Pulse 是一款 iOS 服务器探针监控 App。原生液态玻璃界面，服务器列表、CPU / 内存 / 磁盘 / 网络 / 负载 / 在线状态、历史图表与告警。仅供学习与自用研究。

功能：多站点切换、分组/搜索/排序、面板多节点自动发现导入（哪吒/Komari/Beszel 勾选批量导入）、桌面/锁屏小组件（可自选显示哪几台）、后台巡检告警（离线/恢复/CPU/内存/磁盘/Swap/负载/延迟/流量超额，连续 N 次防抖）、流量统计与配额、到期提醒、历史曲线（保留 7 天）与 CSV 导出、配置导入导出、内置 SSH 终端（纯 Swift SSH 子集：密码/键盘交互/ed25519 密钥登录，密码与私钥存钥匙串；另有复制命令/唤起 SSH App/端口测试）。

自签注意：App 与小组件扩展都要带 App Group `group.com.example.pulse`，小组件 bundle id 为主 App 的 `.widget` 后缀。

参考 Komari（MIT，见 THIRD_PARTY_NOTICES.md）的卡片布局与指标，可直连 Komari 面板。
