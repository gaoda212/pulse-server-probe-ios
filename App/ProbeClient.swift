import Foundation
import Network

/// 响应体上限错误：对端返回超大 body 时及时断开，不让整包进内存。
struct ResponseTooLargeError: LocalizedError {
    var errorDescription: String? { "服务器返回的数据过大，已中断读取，检查接口地址是否填对" }
}

/// 有上限的 HTTP 拉取（全 App 共用一个 session，保留连接池）。
/// URLSession.data(for:) 会把整个响应体读进内存：Agent 地址填错成
/// 大文件、或对端异常返回几百 MB 时直接爆内存。这里用 delegate
/// 分块累积，超过上限立即取消并释放已读数据。
/// truncate=true 时超限不报错，返回已收到的响应头 + 空 body
/// （HTTP 探活只看状态码，不需要 body）。
final class BoundedHTTP: NSObject, URLSessionDataDelegate {
    static let shared = BoundedHTTP()

    private struct Pending {
        var data = Data()
        var response: URLResponse?
        let limit: Int
        let truncate: Bool
        var exceeded = false
        var redirects = 0
        let originalURL: URL?
        let continuation: CheckedContinuation<(Data, URLResponse), Error>
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        // 全是实时数据（指标/MCP/Tailscale）：关掉 HTTP 缓存，
        // 不读旧响应、不写缓存盘，省 IO 也避免拿到过期指标。
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 不存 Cookie/凭据：API 客户端不需要会话状态，
        // 共享存储会让重定向把 Cookie 带去别的主机。
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        // 总时长截止：timeoutInterval 只是空闲超时，
        // 慢滴响应能无限拖住刷新轮次。
        config.timeoutIntervalForResource = 35
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func fetch(_ request: URLRequest, limit: Int,
               truncate: Bool = false) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                pending[task.taskIdentifier] = Pending(
                    limit: limit, truncate: truncate,
                    originalURL: request.url, continuation: continuation)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        pending[dataTask.taskIdentifier]?.response = response
        // 已知总长就超限：不用等 body 读进来再断。
        let overLimit = response.expectedContentLength > 0
            && pending[dataTask.taskIdentifier].map {
                response.expectedContentLength > Int64($0.limit)
            } == true
        if overLimit { pending[dataTask.taskIdentifier]?.exceeded = true }
        if !overLimit, response.expectedContentLength > 0 {
            pending[dataTask.taskIdentifier]?.data
                .reserveCapacity(Int(response.expectedContentLength))
        }
        lock.unlock()
        completionHandler(overLimit ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive data: Data) {
        // 原地 append：先把 Pending 拷出来再 append 会因 COW
        // 每块都复制一遍已累积的 body，大响应 O(n^2)。
        lock.lock()
        // 只读标量，不把 Pending（连同 Data）拷出来持有，
        // 否则 append 时 COW 仍会整段复制。
        guard let exceeded = pending[dataTask.taskIdentifier]?.exceeded, !exceeded,
              let currentCount = pending[dataTask.taskIdentifier]?.data.count,
              let limit = pending[dataTask.taskIdentifier]?.limit else {
            lock.unlock()
            return
        }
        if currentCount + data.count > limit {
            pending[dataTask.taskIdentifier]?.exceeded = true
            pending[dataTask.taskIdentifier]?.data = Data()  // 立刻释放已累积的 body
            lock.unlock()
            dataTask.cancel()
            return
        }
        pending[dataTask.taskIdentifier]?.data.append(data)
        lock.unlock()
    }

    /// 重定向凭据转发收紧：只有同 origin（协议+主机+端口全一致）
    /// 才保留 Authorization/X-Key/X-API-Key；跨主机、HTTPS 降级、
    /// 同主机换端口都剥。URLSession 只自动剥 Authorization，
    /// 自定义头会原样跟到新目标，等于把 Key 送给重定向目标。
    /// 目标是公网 http 时同样剥（明文不带凭据）。
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var request = request
        func origin(_ url: URL?) -> String {
            guard let url else { return "" }
            let scheme = url.scheme?.lowercased() ?? ""
            let host = url.host?.lowercased() ?? ""
            let port = url.port ?? (scheme == "https" ? 443 : 80)
            return "\(scheme)://\(host):\(port)"
        }
        let sameOrigin = origin(response.url) == origin(request.url)
            && !origin(request.url).isEmpty
        let publicPlaintext = request.url.map {
            !CredentialSafety.allowsCredential($0)
        } ?? true
        // 跳数封顶 5：重定向链不能无限跟。
        lock.lock()
        let hops = (pending[task.taskIdentifier]?.redirects ?? 0) + 1
        pending[task.taskIdentifier]?.redirects = hops
        let original = pending[task.taskIdentifier]?.originalURL
        lock.unlock()
        if hops > 5 { completionHandler(nil); return }
        // 禁 https 降级 http；禁公网目标跳私网（借手机发内网请求），
        // 原始目标本身是私网时除外。
        let fromScheme = response.url?.scheme?.lowercased()
        let toScheme = request.url?.scheme?.lowercased()
        if fromScheme == "https", toScheme == "http" {
            completionHandler(nil); return
        }
        if let original, let target = request.url,
           !CredentialSafety.isPrivateHost(original.host ?? ""),
           CredentialSafety.isPrivateHost(target.host ?? "") {
            completionHandler(nil); return
        }
        if !sameOrigin || publicPlaintext {
            for field in ["Authorization", "X-Key", "X-API-Key"] {
                request.setValue(nil, forHTTPHeaderField: field)
            }
            // 跨源不转发 body（MCP POST 可能含配置/密码参数）：
            // 只许无 body 的 GET/HEAD 跨源跟随。
            let method = (request.httpMethod ?? "GET").uppercased()
            if request.httpBody != nil || !["GET", "HEAD"].contains(method) {
                completionHandler(nil); return
            }
            request.setValue(nil, forHTTPHeaderField: "Content-Type")
            request.setValue(nil, forHTTPHeaderField: "Content-Length")
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let entry else { return }
        if entry.exceeded {
            if entry.truncate, let response = entry.response {
                entry.continuation.resume(returning: (Data(), response))
            } else {
                entry.continuation.resume(throwing: ResponseTooLargeError())
            }
            return
        }
        if let error {
            entry.continuation.resume(throwing: error)
        } else if let response = entry.response {
            entry.continuation.resume(returning: (entry.data, response))
        } else {
            entry.continuation.resume(throwing: URLError(.badServerResponse))
        }
    }
}

enum ProbeClient {
    /// Agent metrics JSON 上限：正常几 KB，带几千台 Tailscale peer
    /// 也在 1MB 内；4MB 足够宽容，又能挡住填错地址拉大文件。
    static let metricsLimit = 4 * 1024 * 1024
    /// HTTP 探活只看状态码，body 读到 64KB 就断开不再下载。
    static let httpPingLimit = 64 * 1024

    /// nonisolated：Store 是 @MainActor，任务组子任务默认继承主线程，
    /// JSON 解析会堵滑动；标 nonisolated 后在后台执行。
    nonisolated static func fetch(_ s: ServerNode) async -> Metrics {
        let start = Date()
        // 公网明文 http 不发送 Token：拦截在发请求前，文案说清改法。
        // 私网/tailnet http 与 https 照常（Agent 私网免 token、
        // 公网要 token 的口径不变，只是公网必须走 https）。
        if !s.token.isEmpty, s.kind != .tcpPing,
           let built = try? url(s), !CredentialSafety.allowsCredential(built) {
            return Metrics(online: false,
                           message: "公网明文 http 不发送 Token，请把地址改成 https，或只在局域网/tailnet 内用 http。",
                           updatedAt: Date())
        }
        do {
            switch s.kind {
            case .tcpPing:
                guard let host = ProbeURL.hostOnly(s.host) else { throw URLError(.badURL) }
                try await tcp(host: host, port: s.port)
                return Metrics(online: true,
                               latencyMs: Date().timeIntervalSince(start) * 1000,
                               updatedAt: Date())
            case .httpPing:
                var r = URLRequest(url: try url(s))
                r.timeoutInterval = 10
                if !s.token.isEmpty {
                    r.setValue("Bearer \(s.token)", forHTTPHeaderField: "Authorization")
                    r.setValue(s.token, forHTTPHeaderField: "X-API-Key")
                }
                let (_, resp) = try await BoundedHTTP.shared.fetch(
                    r, limit: httpPingLimit, truncate: true)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return Metrics(online: (200..<500).contains(code),
                               latencyMs: Date().timeIntervalSince(start) * 1000,
                               message: code >= 400 ? FriendlyError.httpStatus(code) : "",
                               updatedAt: Date())
            default:
                // R2S 双地址互为兜底：局域网不通（外网）或
                // 401/403（来源网段不在 Agent 白名单、免密被
                // 挡）都自动改走另一地址重试，带同一 Token，
                // 不用用户改配置。旧版只在网络抛错时兜底，
                // 401 直接判离线，是真机连不上的原因之一。
                let primary = try url(s)
                let hosts = [primary.host].compactMap { $0 }
                var candidates = [primary]
                if hosts.first == HomeNetwork.r2sLANHost
                    || hosts.first == HomeNetwork.r2sTailnetHost {
                    var comps = URLComponents(url: primary,
                                              resolvingAgainstBaseURL: false)
                    comps?.host = hosts.first == HomeNetwork.r2sLANHost
                        ? HomeNetwork.r2sTailnetHost
                        : HomeNetwork.r2sLANHost
                    if let alt = comps?.url { candidates.append(alt) }
                }
                var lastError: Error?
                var lastCode = 0
                for (index, candidate) in candidates.enumerated() {
                    var r = URLRequest(url: candidate)
                    r.timeoutInterval = index == 0 ? 12 : 8
                    if !s.token.isEmpty,
                       CredentialSafety.allowsCredential(candidate) {
                        r.setValue("Bearer \(s.token)",
                                   forHTTPHeaderField: "Authorization")
                        r.setValue(s.token,
                                   forHTTPHeaderField: "X-API-Key")
                    }
                    do {
                        let (data, resp) = try await BoundedHTTP.shared
                            .fetch(r, limit: metricsLimit)
                        let code = (resp as? HTTPURLResponse)?
                            .statusCode ?? 0
                        if (200..<300).contains(code) {
                            var m = parse(data: data, kind: s.kind,
                                          host: s.host)
                            m.latencyMs = Date()
                                .timeIntervalSince(start) * 1000
                            m.updatedAt = Date()
                            return m
                        }
                        lastCode = code
                        // 只有鉴权失败值得换地址重试；其它状态码
                        // 换地址结果一样，直接报。
                        if code != 401 && code != 403 { break }
                    } catch {
                        lastError = error
                    }
                }
                if lastCode != 0 {
                    return Metrics(
                        online: false,
                        latencyMs: Date().timeIntervalSince(start) * 1000,
                        message: FriendlyError.httpStatus(lastCode),
                        updatedAt: Date())
                }
                throw lastError ?? URLError(.cannotConnectToHost)
            }
        } catch {
            return Metrics(online: false, message: FriendlyError.message(for: error), updatedAt: Date())
        }
    }

    static func url(_ s: ServerNode) throws -> URL { try ProbeURL.build(s) }

    static func tcp(host: String, port: Int) async throws {
        guard (1...65535).contains(port) else { throw URLError(.badURL) }
        let conn = NWConnection(host: NWEndpoint.Host(host),
                                port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 22,
                                using: .tcp)
        // 任务被取消（刷新被放弃）时立刻断连接，
        // 不能干等 8 秒超时才释放 continuation。
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let box = ResumeBox(c)
                // 超时任务在连接先结束时取消掉，不再白白保留
                // conn/box 闭包 8 秒（高频探活时堆积）。
                let timeout = DispatchWorkItem {
                    box.resume(URLError(.timedOut)); conn.cancel()
                }
                box.onResume = { timeout.cancel() }
                conn.stateUpdateHandler = { st in
                    switch st {
                    case .ready: box.resume(); conn.cancel()
                    case .failed(let e): box.resume(e); conn.cancel()
                    case .waiting(let e): box.resume(e); conn.cancel()
                    case .cancelled: box.resume(URLError(.cancelled))
                    default: break
                    }
                }
                conn.start(queue: .global())
                DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
            }
        } onCancel: {
            conn.cancel()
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
    /// 首次 resume 时回调一次（取消超时任务用）。
    var onResume: (() -> Void)?
    init(_ c: CheckedContinuation<Void, Error>) { self.c = c }
    func resume(_ e: Error? = nil) {
        lock.lock(); let cc = c; c = nil; let callback = onResume; onResume = nil; lock.unlock()
        guard cc != nil else { return }
        callback?()
        if let e { cc?.resume(throwing: e) } else { cc?.resume() }
    }
}
