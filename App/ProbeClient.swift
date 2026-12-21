import Foundation
import Network

enum ProbeClient {
    static func fetch(_ s: ServerNode) async -> Metrics {
        let start = Date()
        do {
            switch s.kind {
            case .tcpPing:
                let host = s.host.trimmingCharacters(in: .whitespaces)
                guard !host.isEmpty else { throw URLError(.badURL) }
                try await tcp(host: host, port: s.port)
                return Metrics(online: true,
                               latencyMs: Date().timeIntervalSince(start) * 1000,
                               updatedAt: Date())
            case .httpPing:
                var r = URLRequest(url: try url(s))
                r.timeoutInterval = 10
                let (_, resp) = try await URLSession.shared.data(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return Metrics(online: (200..<500).contains(code),
                               latencyMs: Date().timeIntervalSince(start) * 1000,
                               message: FriendlyError.httpStatus(code),
                               updatedAt: Date())
            default:
                var r = URLRequest(url: try url(s))
                r.timeoutInterval = 12
                if !s.token.isEmpty {
                    r.setValue("Bearer \(s.token)", forHTTPHeaderField: "Authorization")
                    r.setValue(s.token, forHTTPHeaderField: "X-API-Key")
                }
                let (data, resp) = try await URLSession.shared.data(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    return Metrics(online: false,
                                   latencyMs: Date().timeIntervalSince(start) * 1000,
                                   message: FriendlyError.httpStatus(code),
                                   updatedAt: Date())
                }
                var m = parse(data: data, kind: s.kind, host: s.host)
                m.latencyMs = Date().timeIntervalSince(start) * 1000
                m.updatedAt = Date()
                return m
            }
        } catch {
            return Metrics(online: false, message: FriendlyError.message(for: error), updatedAt: Date())
        }
    }

    static func url(_ s: ServerNode) throws -> URL { try ProbeURL.build(s) }

    /// 面板多节点发现：拉面板节点列表供勾选批量导入。
    static func discover(kind: ProbeKind, panelURL: String, token: String) async throws -> [DiscoveredNode] {
        var r = URLRequest(url: try ProbeURL.build(kind: kind, urlText: panelURL, host: ""))
        r.timeoutInterval = 15
        if !token.isEmpty {
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue(token, forHTTPHeaderField: "X-API-Key")
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "Pulse", code: code,
                          userInfo: [NSLocalizedDescriptionKey: FriendlyError.httpStatus(code)])
        }
        let nodes = PanelDiscovery.parse(data: data, kind: kind)
        if nodes.isEmpty {
            throw NSError(domain: "Pulse", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "面板返回里没找到节点，检查面板类型和地址"])
        }
        return nodes
    }

    static func tcp(host: String, port: Int) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let conn = NWConnection(host: NWEndpoint.Host(host),
                                    port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 22,
                                    using: .tcp)
            let box = ResumeBox(c)
            conn.stateUpdateHandler = { st in
                switch st {
                case .ready: box.resume(); conn.cancel()
                case .failed(let e): box.resume(e); conn.cancel()
                case .waiting(let e): box.resume(e); conn.cancel()
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                box.resume(URLError(.timedOut)); conn.cancel()
            }
        }
    }

    /// 解析逻辑在 MetricsParser（ProbeLogic.swift），此处保留旧入口。
    static func parse(data: Data, kind: ProbeKind, host: String) -> Metrics {
        MetricsParser.parse(data: data, kind: kind, host: host)
    }
}

final class ResumeBox {
    private var c: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Void, Error>) { self.c = c }
    func resume(_ e: Error? = nil) {
        lock.lock(); let cc = c; c = nil; lock.unlock()
        if let e { cc?.resume(throwing: e) } else { cc?.resume() }
    }
}
