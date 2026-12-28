import SwiftUI
import UIKit

// MARK: - MCP 服务器（单独页面：全部命令列出来，点选执行）
//
// 命令清单与真实 tvOS Surge MCP tools/list（59 个）逐一对齐：
// 名称、只读/危险标记、参数名/类型/必填/枚举都来自服务端 schema。
// 只读命令点开填参数即可执行；写操作先确认，危险操作（断连接、
// 替换配置段落、重启引擎、停止 Surge）红色确认并说明后果。
// 结果里的敏感字段（密码/密钥/token 等）显示前打码。

struct MCPParam: Identifiable, Hashable {
    let name: String
    let kind: String          // string / integer / boolean / array / object
    let required: Bool
    var options: [String] = [] // 枚举可选值，非空时用选择器
    var id: String { name }
    /// 参数中文名（英文名仍在旁边小字显示，对照 schema 不迷路）。
    var title: String {
        switch name {
        case "group": return "策略组"
        case "policy", "policies": return "策略 / 节点"
        case "domain": return "域名"
        case "address": return "IP 地址"
        case "target": return "目标"
        case "url": return "网址"
        case "name": return "名称"
        case "mode": return "出站模式"
        case "feature": return "功能"
        case "enabled": return "开启"
        case "action": return "操作"
        case "rule": return "规则"
        case "section": return "配置段落"
        case "content": return "内容"
        case "code": return "脚本代码"
        case "key": return "标识"
        case "id": return "请求 ID"
        case "limit": return "条数上限"
        case "offset": return "偏移"
        case "filter": return "关键词过滤"
        case "scope": return "范围"
        case "part": return "部分"
        case "session": return "抓包会话"
        case "type": return "类型"
        case "test": return "测试类型"
        case "level": return "日志级别"
        case "lines": return "行数"
        case "source": return "来源"
        case "seconds": return "秒数"
        case "events": return "事件"
        case "device": return "设备"
        case "direction": return "方向"
        case "benchmark": return "基准类型"
        case "values": return "键值"
        case "argument": return "参数"
        case "variant": return "版本"
        case "revision": return "修订号"
        case "trace": return "显示追踪"
        case "interface": return "接口"
        case "failed_only": return "只看失败"
        case "detail": return "详情"
        case "explain": return "解释过程"
        case "port": return "端口"
        case "protocol": return "协议"
        case "addKeywords": return "新增关键词"
        case "removeKeywords": return "移除关键词"
        case "disableKeywords": return "禁用关键词"
        case "enableKeywords": return "启用关键词"
        case "keywords": return "关键词"
        case "client_mac": return "客户端 MAC"
        case "device_name": return "设备名"
        case "engine": return "引擎"
        case "hideAppleRequests": return "隐藏 Apple 请求"
        case "hideCrashReporterRequests": return "隐藏崩溃报告请求"
        case "hideUDP": return "隐藏 UDP"
        case "httpOnly": return "只看 HTTP"
        case "http_host": return "HTTP 主机名"
        case "include_size": return "包含大小"
        case "is_local": return "本地请求"
        case "listen_port": return "监听端口"
        case "process_path": return "进程路径"
        case "size_mib": return "大小（MiB）"
        case "sni": return "SNI 域名"
        case "source_address": return "来源地址"
        case "source_port": return "来源端口"
        case "timeout": return "超时"
        case "user_agent": return "User-Agent"
        case "value": return "值"
        default: return name
        }
    }
    var kindTitle: String {
        switch kind {
        case "integer": return "数字"
        case "boolean": return "开关"
        case "array": return "列表（每行一个）"
        case "object": return "JSON 对象"
        default: return "文本"
        }
    }
}

struct MCPCommand: Identifiable, Hashable {
    let name: String
    let title: String
    let group: String
    let detail: String
    let readOnly: Bool
    let destructive: Bool
    let params: [MCPParam]
    var id: String { name }
    var badge: String { destructive ? "危险" : readOnly ? "只读" : "写操作" }
    /// 三档系统色：只读绿 / 写橙 / 危险红，点+文字区分，不堆胶囊。
    var tierColor: Color {
        destructive ? NexusPalette.statusRed
            : readOnly ? NexusPalette.statusGreen
            : NexusPalette.statusOrange
    }
}

enum MCPCommandCatalog {
    static let groups = ["状态与网络", "策略与规则", "请求与抓包", "配置与资源",
                         "模式与功能", "日志与诊断", "测试", "脚本", "系统"]
    static let all: [MCPCommand] = [
        MCPCommand(name: "get_status", title: "查看状态", group: "状态与网络", detail: "配置、出站模式、功能开关、运行时长与版本。先看这个了解 Surge 当前状态。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "get_network_summary", title: "网络摘要", group: "状态与网络", detail: "接口、路由器、IPv4/IPv6、DNS 与当前警告，不发流量。排查网络问题先看。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "get_environment", title: "运行环境", group: "状态与网络", detail: "策略组选择、代理模式、功能开关等运行时原始值。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "list_policy_groups", title: "策略组列表", group: "策略与规则", detail: "所有策略组的类型、当前选择与选项；可只看某一组。", readOnly: true, destructive: false, params: [MCPParam(name: "group", kind: "string", required: false, options: [])]),
        MCPCommand(name: "list_policies", title: "全部策略", group: "策略与规则", detail: "当前配置的全部代理策略与策略组。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "get_policy_detail", title: "策略详情", group: "策略与规则", detail: "某个策略的定义与参数。", readOnly: true, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: true, options: [])]),
        MCPCommand(name: "get_proxy_runtime_status", title: "策略运行状态", group: "策略与规则", detail: "某个策略的连接与流量等运行时状态。", readOnly: true, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: true, options: [])]),
        MCPCommand(name: "list_rules", title: "规则列表", group: "策略与规则", detail: "当前配置的全部规则。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "list_temporary_rules", title: "临时规则列表", group: "策略与规则", detail: "当前生效的临时规则。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "match_rule", title: "规则匹配测试", group: "策略与规则", detail: "给一个目标，查会命中哪条规则、走哪个策略。", readOnly: true, destructive: false, params: [MCPParam(name: "source_port", kind: "integer", required: false, options: []), MCPParam(name: "protocol", kind: "string", required: false, options: []), MCPParam(name: "source_address", kind: "string", required: false, options: []), MCPParam(name: "is_local", kind: "boolean", required: false, options: []), MCPParam(name: "explain", kind: "boolean", required: false, options: []), MCPParam(name: "url", kind: "string", required: false, options: []), MCPParam(name: "sni", kind: "string", required: false, options: []), MCPParam(name: "http_host", kind: "string", required: false, options: []), MCPParam(name: "client_mac", kind: "string", required: false, options: []), MCPParam(name: "target", kind: "string", required: true, options: []), MCPParam(name: "device_name", kind: "string", required: false, options: []), MCPParam(name: "process_path", kind: "string", required: false, options: []), MCPParam(name: "user_agent", kind: "string", required: false, options: []), MCPParam(name: "listen_port", kind: "integer", required: false, options: []), MCPParam(name: "port", kind: "integer", required: false, options: [])]),
        MCPCommand(name: "edit_temporary_rules", title: "编辑临时规则", group: "策略与规则", detail: "添加、删除临时规则，改其策略，或全部清空。", readOnly: false, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: false, options: []), MCPParam(name: "action", kind: "string", required: true, options: ["add", "remove", "set-policy", "flush"]), MCPParam(name: "rule", kind: "string", required: false, options: [])]),
        MCPCommand(name: "dns_lookup", title: "DNS 查询", group: "状态与网络", detail: "用 Surge 的 DNS 解析域名，可看追踪过程。", readOnly: true, destructive: false, params: [MCPParam(name: "trace", kind: "boolean", required: false, options: []), MCPParam(name: "interface", kind: "string", required: false, options: []), MCPParam(name: "domain", kind: "string", required: true, options: [])]),
        MCPCommand(name: "geoip_lookup", title: "GeoIP 查询", group: "状态与网络", detail: "查 IP 的地理位置信息。", readOnly: true, destructive: false, params: [MCPParam(name: "address", kind: "string", required: true, options: [])]),
        MCPCommand(name: "list_requests", title: "请求记录", group: "请求与抓包", detail: "最近/活动请求列表，可只看失败、按关键词过滤。", readOnly: true, destructive: false, params: [MCPParam(name: "scope", kind: "string", required: false, options: ["all", "active", "recent"]), MCPParam(name: "filter", kind: "string", required: false, options: []), MCPParam(name: "failed_only", kind: "boolean", required: false, options: []), MCPParam(name: "id", kind: "integer", required: false, options: []), MCPParam(name: "detail", kind: "boolean", required: false, options: []), MCPParam(name: "limit", kind: "integer", required: false, options: [])]),
        MCPCommand(name: "get_captured_body", title: "抓包内容", group: "请求与抓包", detail: "读某条请求的请求体或响应体。", readOnly: true, destructive: false, params: [MCPParam(name: "id", kind: "integer", required: true, options: []), MCPParam(name: "part", kind: "string", required: false, options: ["request", "response"])]),
        MCPCommand(name: "list_capture_sessions", title: "抓包会话列表", group: "请求与抓包", detail: "已保存的抓包会话。", readOnly: true, destructive: false, params: [MCPParam(name: "include_size", kind: "boolean", required: false, options: [])]),
        MCPCommand(name: "list_capture_session_requests", title: "会话内请求", group: "请求与抓包", detail: "某个抓包会话里的请求列表。", readOnly: true, destructive: false, params: [MCPParam(name: "filter", kind: "string", required: false, options: []), MCPParam(name: "session", kind: "string", required: true, options: []), MCPParam(name: "offset", kind: "integer", required: false, options: []), MCPParam(name: "detail", kind: "boolean", required: false, options: []), MCPParam(name: "limit", kind: "integer", required: false, options: [])]),
        MCPCommand(name: "get_capture_session_body", title: "会话抓包内容", group: "请求与抓包", detail: "读抓包会话里某条请求的内容。", readOnly: true, destructive: false, params: [MCPParam(name: "key", kind: "string", required: true, options: []), MCPParam(name: "session", kind: "string", required: true, options: []), MCPParam(name: "offset", kind: "integer", required: false, options: []), MCPParam(name: "part", kind: "string", required: false, options: ["request", "response"])]),
        MCPCommand(name: "kill_connection", title: "断开连接", group: "请求与抓包", detail: "按请求 ID 断开一条连接。", readOnly: false, destructive: true, params: [MCPParam(name: "id", kind: "integer", required: true, options: [])]),
        MCPCommand(name: "dump_runtime_data", title: "运行时数据", group: "状态与网络", detail: "DNS、流量统计、策略/规则用量、性能等数据集。", readOnly: true, destructive: false, params: [MCPParam(name: "type", kind: "string", required: true, options: ["dns", "dns-lookup-times", "traffic", "traffic-stat", "traffic-stat-hourly", "traffic-stat-host", "traffic-stat-breakdown", "traffic-stat-records", "auto-test-group-result", "smart-group-info", "policy-group-sub-policies", "policy-usage", "rule-usage", "performance", "event", "map-remote", "map-local", "virtual-ip-db", "virtual-ip"]), MCPParam(name: "argument", kind: "string", required: false, options: [])]),
        MCPCommand(name: "get_profile", title: "查看配置全文", group: "配置与资源", detail: "当前配置文本（敏感字段自动打码显示）。", readOnly: true, destructive: false, params: [MCPParam(name: "variant", kind: "string", required: false, options: ["effective", "original"])]),
        MCPCommand(name: "switch_profile", title: "切换配置", group: "配置与资源", detail: "切换到另一份配置。", readOnly: false, destructive: false, params: [MCPParam(name: "name", kind: "string", required: true, options: [])]),
        MCPCommand(name: "reload_profile", title: "重载配置", group: "配置与资源", detail: "重新加载当前配置。", readOnly: false, destructive: false, params: []),
        MCPCommand(name: "list_external_resources", title: "外部资源列表", group: "配置与资源", detail: "规则集、脚本等外部资源及更新状态。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "update_external_resource", title: "更新外部资源", group: "配置与资源", detail: "按 key 更新一份外部资源。", readOnly: false, destructive: false, params: [MCPParam(name: "key", kind: "string", required: true, options: [])]),
        MCPCommand(name: "list_profile_sections", title: "配置段落列表", group: "配置与资源", detail: "配置里有哪些段落。tvOS 上段落读写可能不可用。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "get_profile_section", title: "查看配置段落", group: "配置与资源", detail: "读某个配置段落（敏感字段自动打码）。", readOnly: true, destructive: false, params: [MCPParam(name: "section", kind: "string", required: true, options: [])]),
        MCPCommand(name: "replace_profile_section", title: "替换配置段落", group: "配置与资源", detail: "整段替换配置内容，危险，改错可能断网。", readOnly: false, destructive: true, params: [MCPParam(name: "section", kind: "string", required: true, options: []), MCPParam(name: "content", kind: "string", required: true, options: []), MCPParam(name: "revision", kind: "string", required: false, options: [])]),
        MCPCommand(name: "set_outbound_mode", title: "切换出站模式", group: "模式与功能", detail: "规则 rule / 全局 proxy / 直连 direct。", readOnly: false, destructive: false, params: [MCPParam(name: "mode", kind: "string", required: true, options: ["rule", "direct", "proxy"])]),
        MCPCommand(name: "set_global_policy", title: "设置全局策略", group: "模式与功能", detail: "全局模式下走哪个策略。", readOnly: false, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: true, options: [])]),
        MCPCommand(name: "select_group_policy", title: "策略组选节点", group: "模式与功能", detail: "在策略组里选一个节点或子组。", readOnly: false, destructive: false, params: [MCPParam(name: "group", kind: "string", required: true, options: []), MCPParam(name: "policy", kind: "string", required: true, options: [])]),
        MCPCommand(name: "set_policy_avoidance", title: "自动组避让", group: "模式与功能", detail: "查看/添加/移除自动策略组的避让选项。", readOnly: false, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: false, options: []), MCPParam(name: "action", kind: "string", required: true, options: ["list", "add", "remove", "clear"])]),
        MCPCommand(name: "set_feature", title: "功能开关", group: "模式与功能", detail: "MITM、重写、脚本、抓包、蜂窝模式等开关。", readOnly: false, destructive: false, params: [MCPParam(name: "feature", kind: "string", required: true, options: ["mitm", "rewrite", "scripting", "capture", "packet-capture", "cellular-mode"]), MCPParam(name: "enabled", kind: "boolean", required: true, options: [])]),
        MCPCommand(name: "get_capture_filters", title: "抓包过滤设置", group: "请求与抓包", detail: "当前抓包关键词过滤。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "set_capture_filter", title: "设置抓包过滤", group: "请求与抓包", detail: "按关键词过滤抓包记录。", readOnly: false, destructive: false, params: [MCPParam(name: "removeKeywords", kind: "array", required: false, options: []), MCPParam(name: "keywords", kind: "array", required: false, options: []), MCPParam(name: "scope", kind: "string", required: true, options: ["in-memory", "on-disk"]), MCPParam(name: "disableKeywords", kind: "array", required: false, options: []), MCPParam(name: "httpOnly", kind: "boolean", required: false, options: []), MCPParam(name: "addKeywords", kind: "array", required: false, options: []), MCPParam(name: "enableKeywords", kind: "array", required: false, options: []), MCPParam(name: "hideCrashReporterRequests", kind: "boolean", required: false, options: []), MCPParam(name: "type", kind: "string", required: false, options: ["off", "with-keywords", "without-keywords", "pattern"]), MCPParam(name: "hideAppleRequests", kind: "boolean", required: false, options: []), MCPParam(name: "hideUDP", kind: "boolean", required: false, options: [])]),
        MCPCommand(name: "set_environment", title: "设置运行环境", group: "模式与功能", detail: "按 key path 改运行时值，高级操作。", readOnly: false, destructive: false, params: [MCPParam(name: "values", kind: "object", required: true, options: [])]),
        MCPCommand(name: "get_logs", title: "查看日志", group: "日志与诊断", detail: "最近日志，可选行数与来源。", readOnly: true, destructive: false, params: [MCPParam(name: "lines", kind: "integer", required: false, options: []), MCPParam(name: "source", kind: "string", required: false, options: ["memory", "file"])]),
        MCPCommand(name: "set_log_level", title: "设置日志级别", group: "日志与诊断", detail: "warning / notify / info / verbose / trace。", readOnly: false, destructive: false, params: [MCPParam(name: "level", kind: "string", required: true, options: ["warning", "notify", "info", "verbose", "trace"])]),
        MCPCommand(name: "get_diagnostic_settings", title: "诊断设置", group: "日志与诊断", detail: "当前诊断相关设置。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "set_diagnostic_setting", title: "修改诊断设置", group: "日志与诊断", detail: "日志级别、文件大小等诊断项。", readOnly: false, destructive: false, params: [MCPParam(name: "name", kind: "string", required: true, options: ["log-level", "log-file-size-limit", "debug-cpu-usage", "ponte-debug-notification"]), MCPParam(name: "value", kind: "string", required: true, options: [])]),
        MCPCommand(name: "watch_events", title: "监听事件", group: "日志与诊断", detail: "收集一段时间的速度、请求、日志等事件。", readOnly: true, destructive: false, params: [MCPParam(name: "seconds", kind: "integer", required: false, options: []), MCPParam(name: "events", kind: "array", required: true, options: ["real-time-speed", "traffic", "request", "request-update", "log", "dns", "dns-flush", "summary", "environment", "auto-test-group", "policy-benchmark", "network-changed", "reload", "device-name-map"])]),
        MCPCommand(name: "test_policies", title: "节点测速", group: "测试", detail: "测指定节点的延迟/UDP/出口 IP/NAT 类型。", readOnly: true, destructive: false, params: [MCPParam(name: "policies", kind: "array", required: true, options: []), MCPParam(name: "test", kind: "string", required: false, options: ["latency", "udp-latency", "external-ip", "nat-type"])]),
        MCPCommand(name: "test_policy_group", title: "策略组测速", group: "测试", detail: "测一个策略组。", readOnly: false, destructive: false, params: [MCPParam(name: "group", kind: "string", required: true, options: [])]),
        MCPCommand(name: "test_all_policies", title: "全部测速", group: "测试", detail: "测全部策略，耗时较长。", readOnly: false, destructive: false, params: []),
        MCPCommand(name: "test_policy_bandwidth", title: "节点带宽测试", group: "测试", detail: "测节点下载/上传带宽，会消耗流量。", readOnly: true, destructive: false, params: [MCPParam(name: "policy", kind: "string", required: true, options: []), MCPParam(name: "direction", kind: "string", required: false, options: ["download", "upload"])]),
        MCPCommand(name: "test_network", title: "网络测试", group: "测试", detail: "延迟、路由器、DNS、出口 IP、NAT 等。", readOnly: true, destructive: false, params: [MCPParam(name: "test", kind: "string", required: true, options: ["latency", "v4-router", "dns", "encrypted-dns", "external-ip", "nat-type"])]),
        MCPCommand(name: "http_probe", title: "HTTP 探测", group: "测试", detail: "经指定策略请求一个 URL 看结果。", readOnly: true, destructive: false, params: [MCPParam(name: "url", kind: "string", required: true, options: []), MCPParam(name: "policy", kind: "string", required: false, options: [])]),
        MCPCommand(name: "run_diagnostics", title: "运行诊断", group: "日志与诊断", detail: "跑一遍 Surge 内置诊断。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "run_benchmark", title: "性能基准", group: "测试", detail: "规则匹配或加密性能测试。", readOnly: true, destructive: false, params: [MCPParam(name: "benchmark", kind: "string", required: true, options: ["rule-matching", "encryption"]), MCPParam(name: "size_mib", kind: "integer", required: false, options: [])]),
        MCPCommand(name: "test_ponte", title: "Ponte 测试", group: "测试", detail: "测 Ponte 设备连通性。", readOnly: true, destructive: false, params: [MCPParam(name: "device", kind: "string", required: true, options: [])]),
        MCPCommand(name: "list_scripts", title: "脚本列表", group: "脚本", detail: "配置里的脚本。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "run_cron_script", title: "运行定时脚本", group: "脚本", detail: "立即运行一个 cron 脚本。", readOnly: false, destructive: false, params: [MCPParam(name: "name", kind: "string", required: true, options: [])]),
        MCPCommand(name: "evaluate_script", title: "执行脚本", group: "脚本", detail: "在 Surge 里执行一段脚本代码。", readOnly: false, destructive: false, params: [MCPParam(name: "code", kind: "string", required: true, options: []), MCPParam(name: "argument", kind: "string", required: false, options: []), MCPParam(name: "engine", kind: "string", required: false, options: ["auto", "jsc", "webview"]), MCPParam(name: "type", kind: "string", required: false, options: ["generic", "cron", "event", "rule", "dns", "http-request", "http-response"]), MCPParam(name: "timeout", kind: "integer", required: false, options: [])]),
        MCPCommand(name: "flush_dns_cache", title: "清 DNS 缓存", group: "系统", detail: "清掉记住的域名解析，下次重新解析。", readOnly: false, destructive: false, params: []),
        MCPCommand(name: "list_security_bans", title: "安全封禁列表", group: "系统", detail: "被安全机制封禁的来源。", readOnly: true, destructive: false, params: []),
        MCPCommand(name: "clear_security_bans", title: "清除安全封禁", group: "系统", detail: "清掉全部安全封禁。", readOnly: false, destructive: false, params: []),
        MCPCommand(name: "restart_ponte_server", title: "重启 Ponte 服务", group: "系统", detail: "重启 Ponte 服务端。", readOnly: false, destructive: false, params: []),
        MCPCommand(name: "restart_engine", title: "重启引擎", group: "系统", detail: "重启 Surge 引擎，连接会断，MCP 可能短暂不可用。", readOnly: false, destructive: true, params: []),
        MCPCommand(name: "stop_surge", title: "停止 Surge", group: "系统", detail: "停止 Surge，网络与 MCP 都会断，慎用。", readOnly: false, destructive: true, params: []),
    ]

    /// 筛选计数与常用命令预计算一次：body 每轮渲染不再
    /// 对 59 条命令反复 filter / first 扫描。
    static let readOnlyCount = all.filter(\.readOnly).count
    static let writeCount = all.filter { !$0.readOnly && !$0.destructive }.count
    static let destructiveCount = all.filter(\.destructive).count
    static let quick: [MCPCommand] = [
        "get_status", "list_requests", "dns_lookup",
        "get_network_summary", "test_network", "get_logs",
    ].compactMap { name in all.first { $0.name == name } }
}

/// 最近使用（最多 4 条，存命令名）：常用之外，刚用过的
/// 不用再翻 59 条。只存名字，不存参数（参数可能含敏感值）。
enum MCPRecent {
    private static let key = "mcpRecentCommands"
    static func record(_ name: String) {
        var names = UserDefaults.standard.stringArray(forKey: key) ?? []
        names.removeAll { $0 == name }
        names.insert(name, at: 0)
        UserDefaults.standard.set(Array(names.prefix(4)), forKey: key)
    }
    static var commands: [MCPCommand] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .compactMap { name in MCPCommandCatalog.all.first { $0.name == name } }
    }
}

struct MCPCommandsView: View {
    @EnvironmentObject private var store: SurgeMCPStore
    @Environment(\.nexusTheme) private var theme
    @State private var query = ""
    @State private var filter = "全部"
    @State private var expandedGroups: Set<String> = []
    @State private var recent: [MCPCommand] = []

    private var filtered: [MCPCommand] {
        MCPCommandCatalog.all.filter { cmd in
            let matchFilter: Bool
            switch filter {
            case "只读": matchFilter = cmd.readOnly
            case "写操作": matchFilter = !cmd.readOnly && !cmd.destructive
            case "危险": matchFilter = cmd.destructive
            default: matchFilter = true
            }
            guard matchFilter else { return false }
            let q = query.trimmingCharacters(in: .whitespaces)
            if q.isEmpty { return true }
            return cmd.title.localizedCaseInsensitiveContains(q)
                || cmd.name.localizedCaseInsensitiveContains(q)
                || cmd.detail.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        // filtered 只算一次并预分组：旧版 body 里访问约 10 次，
        // 每次全量过滤 59 条命令，搜索打字每键一遍。
        let filtered = self.filtered
        let grouped = Dictionary(grouping: filtered, by: \.group)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                header
                if query.isEmpty && filter == "全部" {
                    if !recent.isEmpty { recentSection }
                    quickSection
                }
                Picker("命令筛选", selection: $filter) {
                    ForEach(["全部", "只读", "写操作", "危险"], id: \.self) { name in
                        Text("\(name) \(count(for: name))").tag(name)
                    }
                }
                .pickerStyle(.segmented)
                if filtered.isEmpty {
                    EmptyStateCard(systemImage: "magnifyingglass",
                                   title: "没搜到命令",
                                   message: "换个关键词，或切回「全部」。",
                                   actionTitle: "清除筛选") {
                        query = ""; filter = "全部"
                    }
                }
                // 命令列表按组折叠，默认全收起；搜索/筛选时自动展开命中组。
                ForEach(MCPCommandCatalog.groups, id: \.self) { group in
                    let cmds = grouped[group] ?? []
                    if !cmds.isEmpty {
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedGroups.contains(group) },
                            set: { open in
                                if open { expandedGroups.insert(group) }
                                else { expandedGroups.remove(group) }
                            })) {
                            VStack(spacing: 0) {
                                ForEach(Array(cmds.enumerated()),
                                        id: \.element.id) { index, cmd in
                                    if index > 0 {
                                        Divider().padding(.leading, 36)
                                    }
                                    NavigationLink {
                                        MCPCommandDetailView(command: cmd)
                                    } label: {
                                        commandRow(cmd)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            HStack(spacing: 8) {
                                Text(group).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(cmds.count) 个")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: PulseLayout.iconButtonSize)
                            .contentShape(Rectangle())
                        }
                        .padding(.horizontal, PulseLayout.cardPadding)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainCard()
                    }
                }
            }
            .padding(PulseLayout.page)
        }
        .pulsePage()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh() }
        .searchable(text: $query, prompt: "搜索命令")
        .onChange(of: query) { _ in expandForSearch() }
        .onChange(of: filter) { _ in expandForSearch() }
        .onAppear { recent = MCPRecent.commands }
    }

    private func expandForSearch() {
        if query.trimmingCharacters(in: .whitespaces).isEmpty
            && filter == "全部" {
            expandedGroups = []
        } else {
            expandedGroups = Set(MCPCommandCatalog.groups)
        }
    }

    private func count(for filterName: String) -> Int {
        switch filterName {
        case "只读": return MCPCommandCatalog.readOnlyCount
        case "写操作": return MCPCommandCatalog.writeCount
        case "危险": return MCPCommandCatalog.destructiveCount
        default: return MCPCommandCatalog.all.count
        }
    }

    /// 常用命令：一级直达，不用在 59 条里翻。
    private var quickSection: some View {
        let cmds = MCPCommandCatalog.quick
        return VStack(alignment: .leading, spacing: PulseLayout.cardInnerSpacing) {
            SectionHeader(title: "常用命令")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 12) {
                ForEach(cmds) { cmd in
                    NavigationLink { MCPCommandDetailView(command: cmd) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.blue)
                            Text(cmd.title).font(.system(size: 15))
                                .foregroundStyle(.primary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, PulseLayout.cardPadding)
                        .padding(.vertical, 12)
                        .background(NexusPalette.card,
                                    in: RoundedRectangle(
                                        cornerRadius: PulseLayout.cardRadius,
                                        style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: PulseLayout.cardInnerSpacing) {
            SectionHeader(title: "最近使用")
            VStack(spacing: 0) {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, cmd in
                    if index > 0 { Divider().padding(.leading, 36) }
                    NavigationLink { MCPCommandDetailView(command: cmd) } label: {
                        commandRow(cmd)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, PulseLayout.cardPadding)
            .plainCard()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            BrandHeader(
                title: "MCP",
                statusText: store.isConfigured ? "已连接" : "未填 Key",
                statusColor: store.isConfigured
                    ? NexusPalette.statusGreen
                    : NexusPalette.statusOrange,
                subtitle: URLCredentials
                    .stripURLCredentials(store.config.endpoint),
                trailing: "\(MCPCommandCatalog.all.count) 个命令",
                trailingSubtitle: "只读 \(MCPCommandCatalog.readOnlyCount)"
                    + " · 写 \(MCPCommandCatalog.writeCount)")
            Text("点任意一条填参数执行。只读命令不会改动 Surge；"
                 + "写操作执行前会先确认。")
                .font(.system(size: 13)).foregroundStyle(.secondary)
            if !store.isConfigured {
                Text("还没填 Key：去 Surge 页填一次。")
                    .font(.caption.bold())
                    .foregroundStyle(NexusPalette.statusOrange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commandRow(_ cmd: MCPCommand) -> some View {
        HStack(spacing: 10) {
            IconBadge(systemImage: cmd.destructive ? "exclamationmark.triangle"
                      : cmd.readOnly ? "eye" : "pencil.line",
                      color: cmd.tierColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(cmd.title).font(.system(size: 17)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                Text(cmd.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Circle().fill(cmd.tierColor).frame(width: 8, height: 8)
                Text(cmd.badge).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(cmd.tierColor)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
        .contentShape(Rectangle())
    }
}

// MARK: - 命令详情：填参数 →（写操作确认）→ 执行 → 看结果

struct MCPCommandDetailView: View {
    @EnvironmentObject private var store: SurgeMCPStore
    @Environment(\.nexusTheme) private var theme
    let command: MCPCommand
    @State private var textValues: [String: String] = [:]
    @State private var boolValues: [String: Bool] = [:]
    @State private var boolTouched: Set<String> = []
    @State private var running = false
    @State private var confirming = false
    @State private var result: String?
    @State private var errorText: String?
    @State private var copied = false
    @State private var resultExpanded = false

    init(command: MCPCommand) {
        self.command = command
        // 常用参数预填合理默认（可选参数不填用默认的口径不变，
        // 预填值可见可改，发送的就是界面上看到的）。
        var defaults: [String: String] = [:]
        for param in command.params where param.kind != "boolean" {
            switch param.name {
            case "limit": defaults[param.name] = "50"
            case "lines": defaults[param.name] = "100"
            case "seconds": defaults[param.name] = "5"
            case "timeout": defaults[param.name] = "30"
            default: break
            }
        }
        switch command.name {
        case "list_requests": defaults["scope"] = "all"
        case "get_logs": defaults["source"] = "memory"
        case "get_profile": defaults["variant"] = "effective"
        case "test_policies": defaults["test"] = "latency"
        case "watch_events": defaults["events"] = "real-time-speed"
        default: break
        }
        _textValues = State(initialValue: defaults)
    }

    /// 就地校验：格式不对在字段下红字说明，不等执行才报错。
    private func fieldIssue(_ param: MCPParam) -> String? {
        if param.kind == "boolean" { return nil }
        let raw = (textValues[param.name] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        switch param.kind {
        case "integer":
            guard let value = Int64(raw) else { return "要填数字。" }
            if ["port", "listen_port", "source_port"].contains(param.name),
               !(1...65535).contains(value) { return "端口要在 1–65535 之间。" }
            if ["limit", "lines", "seconds", "timeout", "size_mib"].contains(param.name),
               value <= 0 { return "要填大于 0 的数字。" }
        case "array":
            if !param.options.isEmpty {
                let values = raw.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if let bad = values.first(where: { !param.options.contains($0) }) {
                    return "「\(bad)」不在可选值里，每行填一个可选值。"
                }
            }
        case "object":
            guard let data = raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  object is [String: Any] else {
                return "要填 JSON 对象，例如 {\"key\":\"value\"}。"
            }
        default:
            if param.name == "url" {
                guard let url = URL(string: raw),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      url.host != nil else {
                    return "网址要以 http:// 或 https:// 开头。"
                }
            } else if param.name == "address" || param.name == "source_address" {
                let ok = raw.allSatisfy { $0.isHexDigit || ".:".contains($0) }
                    && (raw.contains(".") || raw.contains(":"))
                if !ok { return "填 IP 地址，如 1.1.1.1。" }
            } else if ["domain", "sni", "http_host"].contains(param.name) {
                if raw.contains(" ") || !raw.contains(".") {
                    return "填域名，如 example.com。"
                }
            }
        }
        return nil
    }

    private var invalidParams: [MCPParam] {
        command.params.filter { fieldIssue($0) != nil }
    }

    private var missingRequired: [String] {
        command.params.filter { param in
            guard param.required else { return false }
            if param.kind == "boolean" { return false } // 开关默认关且显示状态，关也是有效值
            return (textValues[param.name] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map(\.title)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(command.title).font(.title3.bold())
                    Text(command.name)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(command.detail)
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        Circle().fill(command.tierColor)
                            .frame(width: 8, height: 8)
                        Text(command.destructive
                             ? "危险操作：执行前会再确认，后果见确认框。"
                             : command.readOnly
                             ? "只读命令，不会改动 Surge。"
                             : "写操作：执行前会先确认。")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(command.tierColor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PulseLayout.cardPadding)
                .plainCard()

                if !requiredParams.isEmpty {
                    SectionHeader(title: "必填参数",
                                  trailing: "\(requiredParams.count) 个")
                    paramCard(requiredParams)
                }
                if !optionalParams.isEmpty {
                    DisclosureGroup {
                        paramCard(optionalParams)
                            .padding(.top, 8)
                    } label: {
                        Text("可选参数（\(optionalParams.count) 个，不填用默认）")
                            .font(.body)
                            .frame(maxWidth: .infinity, minHeight: PulseLayout.iconButtonSize,
                                   alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .padding(.horizontal, PulseLayout.cardPadding)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainCard()
                }
                if command.params.isEmpty {
                    Text("这个命令不用填参数，点下面执行就行。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PulseLayout.cardPadding)
                        .plainCard()
                }

                if let errorText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("执行失败").font(.subheadline.bold()).foregroundStyle(NexusPalette.statusRed)
                        Text(errorText).font(.system(size: 13)).foregroundStyle(.secondary)
                        Button {
                            if command.readOnly { run() } else { confirming = true }
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(minHeight: PulseLayout.iconButtonSize)
                        }
                        .disabled(running || !store.isConfigured
                                  || !missingRequired.isEmpty
                                  || !invalidParams.isEmpty)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(PulseLayout.cardPadding)
                    .plainCard()
                }
                if let result {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("结果").font(.headline)
                            Spacer()
                            Button(copied ? "已复制" : "复制") {
                                UIPasteboard.general.setItems(
                                    [[UIPasteboard.typeAutomatic: result]],
                                    options: [.localOnly: true,
                                              .expirationDate: Date().addingTimeInterval(300)])
                                copied = true
                            }
                            .font(.subheadline.bold())
                            .frame(minHeight: PulseLayout.iconButtonSize)
                        }
                        // 长结果封顶折叠：整段 Text 渲染几万字会卡滚动，
                        // 复制仍是全文。
                        Text(resultExpanded || result.count <= 3000
                             ? result : String(result.prefix(3000)) + "…")
                            .font(.system(size: 15))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if result.count > 3000 {
                            Button(resultExpanded
                                   ? "收起" : "展开全部（共 \(result.count) 字）") {
                                resultExpanded.toggle()
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .frame(minHeight: PulseLayout.iconButtonSize)
                        }
                    }
                    .padding(PulseLayout.cardPadding)
                    .plainCard()
                }
            }
            .padding(PulseLayout.page)
            .disabled(running)
        }
        .pulsePage()
        .navigationTitle(command.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if !invalidParams.isEmpty {
                    Text("参数格式不对：\(invalidParams.map(\.title).joined(separator: "、"))，看字段下红字。")
                        .font(.system(size: 12)).foregroundStyle(NexusPalette.statusRed)
                } else if !missingRequired.isEmpty {
                    Text("还缺必填参数：\(missingRequired.joined(separator: "、"))")
                        .font(.system(size: 12)).foregroundStyle(NexusPalette.statusOrange)
                } else if !store.isConfigured {
                    Text("还没连接 MCP：去 Surge 页填 Key。")
                        .font(.caption).foregroundStyle(NexusPalette.statusOrange)
                }
                Button {
                    if command.readOnly { run() } else { confirming = true }
                } label: {
                    HStack(spacing: 8) {
                        if running {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(running ? "执行中…" : "执行 \(command.title)")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(running || !store.isConfigured
                          || !missingRequired.isEmpty
                          || !invalidParams.isEmpty)
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.top, 8)
            // 执行按钮粘底：原生底栏由系统安全区避让，
            // safeAreaInset 自动坐在底栏上方，不被遮挡。
            .padding(.bottom, 8)
            .background(NexusPalette.pageBackground)
        }
        .confirmationDialog("执行「\(command.title)」？",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(command.destructive ? "确认执行（危险）" : "确认执行",
                   role: command.destructive ? .destructive : nil) { run() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(confirmSummary + "\n\n" + command.detail + (command.name == "stop_surge"
                 ? "停止后网络和 MCP 都会断，需要在 Apple TV 上重新打开 Surge。"
                 : command.name == "restart_engine"
                 ? "重启期间连接会断，MCP 可能短暂连不上。"
                 : ""))
        }
    }

    /// 确认框写清将执行什么：命令 + 已填参数（长文本/敏感
    /// 参数只报字数，不回显内容）。
    private var confirmSummary: String {
        var lines = ["将执行：\(command.title)（\(command.name)）"]
        for param in command.params {
            if param.kind == "boolean" {
                if boolTouched.contains(param.name) || param.required {
                    lines.append("· \(param.title)：\(boolValues[param.name] == true ? "开" : "关")")
                }
                continue
            }
            let raw = (textValues[param.name] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            let sensitive = ["content", "code", "values", "key"]
                .contains(param.name)
            lines.append(sensitive
                ? "· \(param.title)：已填写（\(raw.count) 字）"
                : "· \(param.title)：\(raw)")
        }
        return lines.joined(separator: "\n")
    }

    private var requiredParams: [MCPParam] {
        command.params.filter(\.required)
    }
    private var optionalParams: [MCPParam] {
        command.params.filter { !$0.required }
    }

    private func paramCard(_ params: [MCPParam]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(params.enumerated()), id: \.element.id) { index, param in
                if index > 0 { Divider() }
                paramField(param)
            }
        }
        .padding(.horizontal, PulseLayout.cardPadding)
        .plainCard()
    }

    @ViewBuilder
    private func paramField(_ param: MCPParam) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(param.title).font(.system(size: 15, weight: .semibold))
                if param.required {
                    Text("*").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(NexusPalette.statusRed)
                }
                if param.title != param.name {
                    Text(param.name)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(param.kindTitle).font(.caption2).foregroundStyle(.secondary)
            }
            if param.kind == "boolean" {
                HStack(spacing: 12) {
                    Toggle(param.name, isOn: Binding(
                        get: { boolValues[param.name] ?? false },
                        set: { boolValues[param.name] = $0; boolTouched.insert(param.name) }))
                        .labelsHidden()
                    Text(boolValues[param.name] == true ? "开" : "关")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(minHeight: PulseLayout.iconButtonSize)
            } else if param.kind == "array" || param.kind == "object"
                        || param.name == "content" || param.name == "code" {
                // 数组参数即使带枚举选项（如 watch_events 的 events）
                // 也必须多行填、按数组发送；走单选 Picker 会把字符串
                // 发给服务端，schema 校验必失败。
                VStack(alignment: .leading, spacing: 4) {
                    TextEditor(text: Binding(
                        get: { textValues[param.name] ?? "" },
                        set: { textValues[param.name] = $0 }))
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 88)
                        .padding(6)
                        .background(NexusPalette.inset,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !param.options.isEmpty {
                        Text("可选值（每行一个）：\(param.options.joined(separator: "、"))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else if !param.options.isEmpty {
                Picker(param.name, selection: Binding(
                    get: { textValues[param.name] ?? "" },
                    set: { textValues[param.name] = $0 })) {
                    Text(param.required ? "请选择" : "不填").tag("")
                    ForEach(param.options, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(minHeight: PulseLayout.iconButtonSize)
            } else {
                TextField(param.name, text: Binding(
                    get: { textValues[param.name] ?? "" },
                    set: { textValues[param.name] = $0 }))
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: PulseLayout.iconButtonSize)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(keyboardType(for: param))
                    .submitLabel(.done)
            }
            if let issue = fieldIssue(param) {
                Text(issue).font(.system(size: 12))
                    .foregroundStyle(NexusPalette.statusRed)
            }
        }
        .padding(.vertical, 8)
    }

    private func keyboardType(for param: MCPParam) -> UIKeyboardType {
        if param.kind == "integer" { return .numberPad }
        switch param.name {
        case "url", "domain", "sni", "http_host": return .URL
        case "address", "source_address": return .numbersAndPunctuation
        default: return .default
        }
    }

    private func buildArguments() throws -> [String: Any] {
        var args: [String: Any] = [:]
        for param in command.params {
            if param.kind == "boolean" {
                if boolTouched.contains(param.name) || param.required {
                    args[param.name] = boolValues[param.name] ?? false
                }
                continue
            }
            let raw = (textValues[param.name] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { continue }
            switch param.kind {
            case "integer":
                guard let value = Int64(raw) else {
                    throw MCPInputError(message: "参数 \(param.name) 要填数字。")
                }
                args[param.name] = value
            case "array":
                let values = raw.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !param.options.isEmpty,
                   let bad = values.first(where: { !param.options.contains($0) }) {
                    throw MCPInputError(message: "参数 \(param.name) 的值「\(bad)」不在可选范围内。")
                }
                args[param.name] = values
            case "object":
                guard let data = raw.data(using: .utf8), data.count <= 64 * 1024,
                      JSONGuard.isSafe(data),
                      let object = try? JSONSerialization.jsonObject(with: data),
                      object is [String: Any] else {
                    throw MCPInputError(message: "参数 \(param.name) 要填 JSON 对象，例如 {\"key\":\"value\"}。")
                }
                args[param.name] = object
            default:
                if !param.options.isEmpty, !param.options.contains(raw) {
                    throw MCPInputError(message: "参数 \(param.name) 要从可选值里选。")
                }
                args[param.name] = raw
            }
        }
        return args
    }

    private func run() {
        running = true
        errorText = nil
        copied = false
        resultExpanded = false
        Task {
            defer { running = false }
            do {
                let args = try buildArguments()
                result = try await store.executeTool(name: command.name,
                                                     arguments: args,
                                                     isWrite: !command.readOnly)
                MCPRecent.record(command.name)
            } catch let error as MCPInputError {
                errorText = error.message
            } catch {
                errorText = (error as? SurgeMCPError)?.errorDescription
                    ?? FriendlyError.message(for: error)
            }
        }
    }
}

private struct MCPInputError: Error {
    let message: String
}
