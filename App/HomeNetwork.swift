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
    /// Apple TV（Surge tvOS）局域网地址。
    static let appleTVHost = "192.168.5.8"

    static let r2sMetricsURL = "http://192.168.5.10:9100/metrics"
    static let r2sMetricsTailnetURL = "http://100.94.109.120:9100/metrics"
    static let tailscaleURLs = [
        "http://192.168.5.10:9100/tailscale",
        "http://100.94.109.120:9100/tailscale",
    ]
    /// Surge MCP（经 R2S 转发 + Tailscale Serve 暴露）。
    static let surgeMCPEndpoint =
        "https://nanopi-r2s.taild49b3.ts.net:6171/v1/mcp"
}
