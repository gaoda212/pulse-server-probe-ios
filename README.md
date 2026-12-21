# Pulse · 服务器探针

Pulse 是一款 iOS 服务器探针监控 App。原生液态玻璃界面，服务器列表、CPU / 内存 / 磁盘 / 网络 / 负载 / 在线状态、历史图表与告警。仅供学习与自用研究。

功能：多站点切换、分组/搜索/排序、桌面/锁屏小组件、后台巡检告警（离线/恢复/CPU/内存/磁盘/Swap/负载/延迟/流量超额）、流量统计与配额、到期提醒、历史曲线（保留 7 天）、配置导入导出、SSH 入口（复制命令/唤起 SSH App/端口测试）。

自签注意：App 与小组件扩展都要带 App Group `group.com.example.pulse`，小组件 bundle id 为主 App 的 `.widget` 后缀。

参考 Komari（MIT，见 THIRD_PARTY_NOTICES.md）的卡片布局与指标，可直连 Komari 面板。
