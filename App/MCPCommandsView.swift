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
}

struct MCPCommandsView: View {
    @EnvironmentObject private var store: SurgeMCPStore
    @State private var query = ""
    @State private var filter = "全部"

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
                HStack(spacing: 8) {
                    ForEach(["全部", "只读", "写操作", "危险"], id: \.self) { name in
                        PulseChip(title: name, selected: filter == name) { filter = name }
                    }
                    Spacer()
                }
                if filtered.isEmpty {
                    EmptyStateCard(systemImage: "magnifyingglass",
                                   title: "没搜到命令",
                                   message: "换个关键词，或切回「全部」。",
                                   actionTitle: "清除筛选") {
                        query = ""; filter = "全部"
                    }
                }
                ForEach(MCPCommandCatalog.groups, id: \.self) { group in
                    let cmds = grouped[group] ?? []
                    if !cmds.isEmpty {
                        SectionHeader(title: group, trailing: "\(cmds.count) 个")
                        VStack(spacing: 0) {
                            ForEach(Array(cmds.enumerated()), id: \.element.id) { index, cmd in
                                if index > 0 { Divider().padding(.leading, 44) }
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
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, 72)
        }
        .pulsePage()
        .navigationTitle("MCP")
        .searchable(text: $query, prompt: "搜索命令")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(store.isConfigured ? "已连接" : "未连接")
                    .font(.subheadline.bold())
                    .foregroundStyle(store.isConfigured ? Color.green : Color.red)
                Text(ConfigBackup.stripURLCredentials(store.config.endpoint))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("共 \(MCPCommandCatalog.all.count) 个命令，点任意一条填参数执行。"
                 + "只读命令不会改动 Surge；写操作执行前会先确认。")
                .font(.caption).foregroundStyle(.secondary)
            if !store.isConfigured {
                Text("还没填 Key：先回 Surge 页右上角填连接信息。")
                    .font(.caption.bold()).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PulseLayout.cardPadding)
        .plainCard()
    }

    private func commandRow(_ cmd: MCPCommand) -> some View {
        HStack(spacing: 12) {
            Image(systemName: cmd.destructive ? "exclamationmark.triangle"
                  : cmd.readOnly ? "eye" : "pencil.line")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(cmd.destructive ? Color.red
                                 : cmd.readOnly ? Color.secondary : NexusPalette.accent)
                .frame(width: 32, height: 32)
                .background((cmd.destructive ? Color.red
                             : cmd.readOnly ? Color.secondary : NexusPalette.accent)
                                .opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(cmd.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                Text(cmd.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(cmd.badge)
                .font(.caption2.bold())
                .foregroundStyle(cmd.destructive ? Color.red
                                 : cmd.readOnly ? Color.secondary : NexusPalette.accent)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background((cmd.destructive ? Color.red
                             : cmd.readOnly ? Color.secondary : NexusPalette.accent)
                                .opacity(0.10), in: Capsule())
            Image(systemName: "chevron.right")
                .font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .frame(minHeight: PulseLayout.menuRowHeight)
        .contentShape(Rectangle())
    }
}

// MARK: - 命令详情：填参数 →（写操作确认）→ 执行 → 看结果

struct MCPCommandDetailView: View {
    @EnvironmentObject private var store: SurgeMCPStore
    let command: MCPCommand
    @State private var textValues: [String: String] = [:]
    @State private var boolValues: [String: Bool] = [:]
    @State private var boolTouched: Set<String> = []
    @State private var running = false
    @State private var confirming = false
    @State private var result: String?
    @State private var errorText: String?
    @State private var copied = false

    private var missingRequired: [String] {
        command.params.filter { param in
            guard param.required else { return false }
            if param.kind == "boolean" { return !boolTouched.contains(param.name) }
            return (textValues[param.name] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map(\.name)
    }

    var body: some View {
        // filtered 只算一次并预分组：旧版 body 里访问约 10 次，
        // 每次全量过滤 59 条命令，搜索打字每键一遍。
        let filtered = self.filtered
        let grouped = Dictionary(grouping: filtered, by: \.group)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: PulseLayout.cardSpacing) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(command.title).font(.title3.bold())
                    Text(command.name)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(command.detail)
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(command.destructive
                         ? "危险操作：执行前会再确认，后果见确认框。"
                         : command.readOnly
                         ? "只读命令，不会改动 Surge。"
                         : "写操作：执行前会先确认。")
                        .font(.caption.bold())
                        .foregroundStyle(command.destructive ? Color.red
                                         : command.readOnly ? Color.secondary
                                         : NexusPalette.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PulseLayout.cardPadding)
                .plainCard()

                if !command.params.isEmpty {
                    SectionHeader(title: "参数",
                                  trailing: "必填 \(command.params.filter(\.required).count) 个")
                    VStack(spacing: 0) {
                        ForEach(Array(command.params.enumerated()),
                                id: \.element.id) { index, param in
                            if index > 0 { Divider() }
                            paramField(param)
                        }
                    }
                    .padding(.horizontal, PulseLayout.cardPadding)
                    .plainCard()
                }

                Button {
                    if command.readOnly { run() } else { confirming = true }
                } label: {
                    Label(running ? "执行中…" : "执行 \(command.title)",
                          systemImage: "play.fill")
                        .lineLimit(1)
                }
                .buttonStyle(PulsePrimaryButtonStyle())
                .disabled(running || !store.isConfigured || !missingRequired.isEmpty)
                if !missingRequired.isEmpty {
                    Text("还缺必填参数：\(missingRequired.joined(separator: "、"))")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !store.isConfigured {
                    Text("还没连接 MCP：先回 Surge 页填地址和 Key。")
                        .font(.caption).foregroundStyle(.orange)
                }

                if let errorText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("执行失败").font(.subheadline.bold()).foregroundStyle(.red)
                        Text(errorText).font(.caption).foregroundStyle(.secondary)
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
                                UIPasteboard.general.string = result
                                copied = true
                            }
                            .font(.subheadline.bold())
                            .frame(minHeight: PulseLayout.iconButtonSize)
                        }
                        Text(result)
                            .font(.subheadline)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(PulseLayout.cardPadding)
                    .plainCard()
                }
            }
            .padding(.horizontal, PulseLayout.page)
            .padding(.vertical, PulseLayout.cardSpacing)
            .padding(.bottom, 72)
        }
        .pulsePage()
        .navigationTitle(command.title)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("执行「\(command.title)」？",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(command.destructive ? "确认执行（危险）" : "确认执行",
                   role: command.destructive ? .destructive : nil) { run() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(command.detail + (command.name == "stop_surge"
                 ? "停止后网络和 MCP 都会断，需要在 Apple TV 上重新打开 Surge。"
                 : command.name == "restart_engine"
                 ? "重启期间连接会断，MCP 可能短暂连不上。"
                 : ""))
        }
    }

    @ViewBuilder
    private func paramField(_ param: MCPParam) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(param.name)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                if param.required {
                    Text("必填").font(.caption2.bold()).foregroundStyle(.orange)
                }
                Spacer()
                Text(param.kindTitle).font(.caption2).foregroundStyle(.secondary)
            }
            if param.kind == "boolean" {
                Toggle(param.name, isOn: Binding(
                    get: { boolValues[param.name] ?? false },
                    set: { boolValues[param.name] = $0; boolTouched.insert(param.name) }))
                    .labelsHidden()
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
                    .keyboardType(param.kind == "integer" ? .numbersAndPunctuation : .default)
            }
        }
        .padding(.vertical, 8)
    }

    private func buildArguments() throws -> [String: Any] {
        var args: [String: Any] = [:]
        for param in command.params {
            if param.kind == "boolean" {
                if boolTouched.contains(param.name) {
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
                guard let data = raw.data(using: .utf8),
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
        Task {
            defer { running = false }
            do {
                let args = try buildArguments()
                result = try await store.executeTool(name: command.name,
                                                     arguments: args,
                                                     isWrite: !command.readOnly)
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
