import Foundation

// 家庭网络连接信息写死（用户要求不用填）：
// R2S Agent、Tailscale 数据源、Surge MCP 地址全部内置，
// 打开 App 直接连。唯一例外是 Surge MCP 的 X-Key——那是密钥，
// 仓库公开，写进代码等于公开密钥，只能填一次存钥匙串。
enum HomeNetwork {
    /// nanopi-r2s 局域网地址。
    static let r2sLANHost = "192.168.5.10"
    /// nanopi-r2s tailnet 地址（外网走这个）。
    static let r2sTailnetHost = "100.94.109.120"

    static let r2sMetricsURL = "http://192.168.5.10:9100/metrics"

    /// R2S Agent 内置 Token（用户要求带 token 连，不再靠
    /// 局域网免密）：App 请求自动带 Authorization/X-API-Key，
    /// 编辑页可改、改后存钥匙串。
    /// 风险说清：仓库公开，写死等于公开——它只挡同网段随手
    /// 扫端口的设备，挡不住看过仓库的人；Agent 本身只在
    /// 局域网/tailnet 可达、只读指标。真要保密须仓库转私有
    /// 或改填一次存钥匙串（编辑页改掉内置值即可）。
    static let r2sAgentToken = "nexus-a3fab77fa418777e0e64636205ee9efe3837"
    static let tailscaleURLs = [
        "http://192.168.5.10:9100/tailscale",
        "http://100.94.109.120:9100/tailscale",
    ]
    /// Surge MCP（经 R2S 转发 + Tailscale Serve 暴露）。
    static let surgeMCPEndpoint =
        "https://nanopi-r2s.taild49b3.ts.net:6171/v1/mcp"

    /// 精确认 R2S：主机/URL 的 host 必须与写死地址逐字相等，
    /// 不能用 contains——192.168.5.100 含 192.168.5.10 子串，
    /// 别的设备会被误认成 R2S、种子设备也不再添加。
    static func isR2S(host: String, url: String, name: String) -> Bool {
        let hosts = [r2sLANHost, r2sTailnetHost]
        if let h = ProbeURL.hostOnly(host), hosts.contains(h) { return true }
        let urlText = url.contains("://") ? url : "http://" + url
        if let h = URLComponents(string: urlText)?.host, hosts.contains(h) {
            return true
        }
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        return n == "nanopi-r2s" || n == "r2s"
    }
}
