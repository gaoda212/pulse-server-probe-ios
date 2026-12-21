import Foundation
import Network
import CryptoKit
import Security

// 内置 SSH 终端：纯 Swift 实现的 SSH-2 客户端子集（无第三方库）。
// 支持：curve25519-sha256 密钥交换、aes128/256-gcm@openssh.com 加密、
// ed25519 / ecdsa-nistp256 主机密钥验签（RSA 主机密钥只做指纹 TOFU 固定，不验签）、
// 密码 / keyboard-interactive / ed25519 公钥认证、PTY shell 通道。
// 不支持：跳板机、Agent 转发、SFTP/端口转发、rekey（长时间大流量会话会被要求断开重连）、
// 完整 VT 模拟（输出做 ANSI 简化渲染，全屏程序会花屏）。限制在 UI 里如实标注。

enum SSHError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

// MARK: - Keychain（密码 / 私钥 / 主机指纹只存这里，不明文落盘）

enum SSHKeychain {
    private static let service = "com.example.pulse.ssh"

    static func get(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func set(_ data: Data?, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let data else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attrs: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func password(serverID: UUID) -> String? {
        get(account: "password:\(serverID.uuidString)")
            .map { String(decoding: $0, as: UTF8.self) }
    }
    static func setPassword(_ password: String?, serverID: UUID) {
        set(password.flatMap { $0.isEmpty ? nil : Data($0.utf8) },
            account: "password:\(serverID.uuidString)")
    }
    static func hostPin(host: String, port: Int) -> String? {
        get(account: "hostkey:\(host.lowercased()):\(port)")
            .map { String(decoding: $0, as: UTF8.self) }
    }
    static func setHostPin(_ fingerprint: String?, host: String, port: Int) {
        set(fingerprint.map { Data($0.utf8) }, account: "hostkey:\(host.lowercased()):\(port)")
    }
}

/// 每台服务器一把 App 内生成的 ed25519 身份密钥；私钥 raw 只存 Keychain。
enum SSHIdentity {
    static func privateKey(serverID: UUID) -> Curve25519.Signing.PrivateKey? {
        guard let raw = SSHKeychain.get(account: "identity:\(serverID.uuidString)") else { return nil }
        return try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }
    @discardableResult
    static func generate(serverID: UUID) -> Curve25519.Signing.PrivateKey {
        let key = Curve25519.Signing.PrivateKey()
        SSHKeychain.set(key.rawRepresentation, account: "identity:\(serverID.uuidString)")
        return key
    }
    static func delete(serverID: UUID) {
        SSHKeychain.set(nil, account: "identity:\(serverID.uuidString)")
    }
    static func publicKeyLine(serverID: UUID) -> String? {
        guard let key = privateKey(serverID: serverID) else { return nil }
        let blob = SSHWire.string("ssh-ed25519") + SSHWire.string(key.publicKey.rawRepresentation)
        return "ssh-ed25519 \(blob.base64EncodedString()) pulse@ios"
    }
}

// MARK: - 会话

@MainActor final class SSHSession: ObservableObject {
    @Published var output = ""
    @Published var status = "未连接"
    @Published var connected = false
    @Published var connecting = false
    /// 首次连接待用户确认的主机指纹（TOFU）。
    @Published var pendingHostKey: String?

    private var connection: NWConnection?
    private var buffer = Data()
    private var waiters: [(count: Int, cont: CheckedContinuation<Data, Error>)] = []
    private var hostKeyWaiter: CheckedContinuation<Bool, Never>?
    private var generation = 0
    private var userDisconnected = false

    private var sendKey: SymmetricKey?
    private var sendIV = Data()
    private var recvKey: SymmetricKey?
    private var recvIV = Data()
    private var sessionID = Data()
    private var recipientChannel: UInt32 = 0
    private var channelOpen = false
    private var rawOutput = ""
    private var execCommand: String?
    private var execExitCode: Int?
    /// 交互终端可以弹指纹确认；后台 exec（文件/Docker/命令）没界面，必须直接报错而不是挂死等确认。
    private var interactiveHostKeyPrompt = true
    private var keepaliveTask: Task<Void, Never>?

    private static let clientBanner = "SSH-2.0-Pulse_0.3"

    // MARK: 对外接口

    func connect(server: ServerNode, password: String) {
        guard !connecting && !connected else { return }
        interactiveHostKeyPrompt = true
        execCommand = nil
        generation += 1
        let gen = generation
        userDisconnected = false
        connecting = true
        output = ""
        rawOutput = ""
        status = "连接中…"
        Task { await run(server: server, password: password, generation: gen) }
    }

    func disconnect() {
        userDisconnected = true
        generation += 1
        teardown(status: "已断开")
    }

    func confirmHostKey(accept: Bool) {
        pendingHostKey = nil
        hostKeyWaiter?.resume(returning: accept)
        hostKeyWaiter = nil
    }

    func sendText(_ text: String) { sendBytes(Data(text.utf8)) }

    /// 一次性远程执行：exec 通道跑完返回全部输出（文件/Docker/定时命令用）。
    /// stdin 走通道数据分片发送（文件保存用），不拼进命令里，避免大文件撑爆单个 SSH 包。
    /// 远程命令退出码非 0 时抛错，调用方不会把失败当成功。
    func exec(server: ServerNode, password: String, command: String,
              stdin: Data? = nil) async throws -> String {
        execCommand = command
        execExitCode = nil
        interactiveHostKeyPrompt = false
        rawOutput = ""; output = ""
        do {
            try await handshake(server: server, password: password)
            connected = true
            if let stdin {
                sendBytes(stdin)
                try? sendPacket(Data([96]) + SSHWire.uint32(recipientChannel)) // EOF
            }
            try await outputLoop()
            let result = rawOutput
            let code = execExitCode
            execCommand = nil
            teardown(status: "已完成")
            if let code, code != 0 {
                let tail = result.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SSHError.message(tail.isEmpty
                    ? "远程命令失败（退出码 \(code)）"
                    : "远程命令失败（退出码 \(code)）：\(String(tail.suffix(300)))")
            }
            return result
        } catch {
            execCommand = nil
            teardown(status: "失败：\(error.localizedDescription)")
            throw error
        }
    }

    func sendBytes(_ data: Data) {
        guard connected, channelOpen, !data.isEmpty else { return }
        let chunkSize = 16384
        var offset = 0
        while offset < data.count {
            let chunk = data.dropFirst(offset).prefix(chunkSize)
            offset += chunk.count
            let payload = Data([94]) + SSHWire.uint32(recipientChannel) + SSHWire.string(Data(chunk))
            try? sendPacket(payload)
        }
    }

    // MARK: 主流程

    private func run(server: ServerNode, password: String, generation gen: Int) async {
        do {
            try await handshake(server: server, password: password)
            guard gen == generation else { return }
            connecting = false
            connected = true
            status = "已连接 \(server.sshUser)@\(server.sshTarget)"
            keepaliveTask?.cancel()
            keepaliveTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                    guard let self, self.connected, !Task.isCancelled else { return }
                    var packet = Data([80])
                    packet += SSHWire.string("keepalive@openssh.com")
                    packet += SSHWire.boolean(false)
                    try? self.sendPacket(packet)
                }
            }
            try await outputLoop()
            if gen == generation { teardown(status: "连接已关闭") }
        } catch {
            guard gen == generation else { return }
            if userDisconnected {
                teardown(status: "已断开")
            } else {
                appendOutput("\n[\(error.localizedDescription)]\n")
                teardown(status: "失败：\(error.localizedDescription)")
            }
        }
    }

    private func teardown(status text: String) {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        connection?.cancel()
        connection = nil
        connected = false
        connecting = false
        channelOpen = false
        sendKey = nil; recvKey = nil
        buffer = Data()
        let pending = waiters
        waiters = []
        pending.forEach { $0.cont.resume(throwing: SSHError.message("连接已断开")) }
        if hostKeyWaiter != nil { confirmHostKey(accept: false) }
        status = text
    }

    private func handshake(server: ServerNode, password: String) async throws {
        let host = server.sshTarget.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { throw SSHError.message("主机为空，先填主机 / IP") }
        guard (1...65535).contains(server.sshPort) else {
            throw SSHError.message("SSH 端口不对（\(server.sshPort)），要在 1–65535")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host),
                                port: NWEndpoint.Port(rawValue: UInt16(clamping: server.sshPort)) ?? 22,
                                using: .tcp)
        connection = conn
        try await startConnection(conn)
        startReceiving(conn)

        // 版本交换（服务器可能先发几行 banner）
        try sendRaw(Data((Self.clientBanner + "\r\n").utf8))
        var serverBanner = ""
        for _ in 0..<50 {
            let line = try await readLine()
            if line.hasPrefix("SSH-") { serverBanner = line; break }
            // exec 模式下 banner 不能混进命令输出（会污染文件列表/文件内容解析）。
            if !line.isEmpty && execCommand == nil { appendOutput(line + "\n") }
        }
        guard serverBanner.hasPrefix("SSH-2") || serverBanner.hasPrefix("SSH-1.99") else {
            throw SSHError.message("对方不是 SSH-2 服务：\(serverBanner)")
        }

        // KEXINIT
        let clientKexInit = makeKexInit()
        try sendPacket(clientKexInit)
        let serverKexInit = try await readPacket()
        let negotiated = try negotiate(serverKexInit: serverKexInit)
        if negotiated.discardGuessedPacket {
            _ = try await readPacket() // 服务器猜测包，丢弃
        }

        // curve25519 密钥交换
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let clientPublic = ephemeral.publicKey.rawRepresentation
        try sendPacket(Data([30]) + SSHWire.string(clientPublic))
        let reply = try await readPacket()
        var reader = SSHReader(data: reply)
        guard reader.byte() == 31,
              let hostKeyBlob = reader.stringData(),
              let serverPublic = reader.stringData(),
              let signatureBlob = reader.stringData(),
              serverPublic.count == 32 else {
            throw SSHError.message("密钥交换回复格式不对")
        }
        let serverPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverPublic)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: serverPubKey)
        let sharedBytes = shared.withUnsafeBytes { Data($0) }
        guard sharedBytes.contains(where: { $0 != 0 }) else {
            throw SSHError.message("密钥交换失败（共享秘密为零）")
        }
        let mpintK = SSHWire.mpint(sharedBytes)
        var hashInput = Data()
        hashInput += SSHWire.string(Self.clientBanner)
        hashInput += SSHWire.string(serverBanner)
        hashInput += SSHWire.string(clientKexInit)
        hashInput += SSHWire.string(serverKexInit)
        hashInput += SSHWire.string(hostKeyBlob)
        hashInput += SSHWire.string(clientPublic)
        hashInput += SSHWire.string(serverPublic)
        hashInput += mpintK
        let exchangeHash = Data(SHA256.hash(data: hashInput))
        sessionID = exchangeHash

        try verifyHostSignature(hostKeyBlob: hostKeyBlob, signatureBlob: signatureBlob,
                                exchangeHash: exchangeHash, negotiatedHostKey: negotiated.hostKey)
        try await confirmHostPin(host: host, port: server.sshPort, hostKeyBlob: hostKeyBlob,
                                 algorithm: negotiated.hostKey)

        // NEWKEYS 后切换到 AES-GCM
        try sendPacket(Data([21]))
        let keyLength = negotiated.cipher == "aes256-gcm@openssh.com" ? 32 : 16
        sendIV = deriveKey(mpintK: mpintK, hash: exchangeHash, letter: 0x41, length: 12) // A
        recvIV = deriveKey(mpintK: mpintK, hash: exchangeHash, letter: 0x42, length: 12) // B
        sendKey = SymmetricKey(data: deriveKey(mpintK: mpintK, hash: exchangeHash, letter: 0x43, length: keyLength)) // C
        recvKey = nil // 服务器 NEWKEYS 还是明文，读到再启用接收解密
        let newKeys = try await readPacket()
        guard newKeys.first == 21 else { throw SSHError.message("服务器未确认 NEWKEYS") }
        recvKey = SymmetricKey(data: deriveKey(mpintK: mpintK, hash: exchangeHash, letter: 0x44, length: keyLength)) // D

        // 认证
        try sendPacket(Data([5]) + SSHWire.string("ssh-userauth"))
        while true {
            let msg = try await nextMessage()
            if msg.first == 6 { break }
            if msg.first == 7 { continue } // ext-info
            throw SSHError.message("服务器拒绝 userauth 服务")
        }
        try await authenticate(server: server, password: password)

        // 打开 session 通道 + PTY + shell
        var open = Data([90])
        open += SSHWire.string("session")
        open += SSHWire.uint32(0)          // 本地通道号
        open += SSHWire.uint32(2_097_152)  // 初始窗口
        open += SSHWire.uint32(32768)      // 最大包
        try sendPacket(open)
        while true {
            let msg = try await nextMessage()
            var r = SSHReader(data: msg)
            let type = r.byte()
            if type == 91 {
                _ = r.uint32() // 本地通道号
                recipientChannel = r.uint32() ?? 0
                break
            }
            if type == 92 { throw SSHError.message("服务器拒绝打开 shell 通道") }
            if type == 7 { continue }
        }
        channelOpen = true

        if let execCommand {
            var exec = Data([98])
            exec += SSHWire.uint32(recipientChannel)
            exec += SSHWire.string("exec")
            exec += SSHWire.boolean(true)
            exec += SSHWire.string(execCommand)
            try sendPacket(exec)
            try await expectChannelReply(what: "exec")
            return
        }

        var pty = Data([98])
        pty += SSHWire.uint32(recipientChannel)
        pty += SSHWire.string("pty-req")
        pty += SSHWire.boolean(true)
        pty += SSHWire.string("xterm-256color")
        pty += SSHWire.uint32(80) + SSHWire.uint32(24) + SSHWire.uint32(0) + SSHWire.uint32(0)
        pty += SSHWire.string(Data([0])) // 终端模式以 0 结尾
        try sendPacket(pty)
        try await expectChannelReply(what: "PTY")

        var shell = Data([98])
        shell += SSHWire.uint32(recipientChannel)
        shell += SSHWire.string("shell")
        shell += SSHWire.boolean(true)
        try sendPacket(shell)
        try await expectChannelReply(what: "shell")
    }

    private func expectChannelReply(what: String) async throws {
        while true {
            let msg = try await nextMessage()
            switch msg.first {
            case 99: return
            case 100: throw SSHError.message("服务器拒绝 \(what) 请求")
            case 94, 95: handleChannelData(msg)
            default: continue
            }
        }
    }

    private func outputLoop() async throws {
        while true {
            let msg = try await nextMessage()
            var r = SSHReader(data: msg)
            switch r.byte() {
            case 94, 95:
                handleChannelData(msg)
            case 97: // close
                try? sendPacket(Data([97]) + SSHWire.uint32(recipientChannel))
                return
            case 96: // eof
                continue
            case 98: // channel request（exit-status 等）
                _ = r.uint32()
                let type = r.string() ?? ""
                _ = r.boolean()
                if type == "exit-status", let code = r.uint32() {
                    execExitCode = Int(code)
                    if execCommand == nil { appendOutput("\n[进程退出，状态码 \(code)]\n") }
                }
            case 93: // window adjust
                continue
            default:
                continue
            }
        }
    }

    private func handleChannelData(_ msg: Data) {
        var r = SSHReader(data: msg)
        let type = r.byte()
        _ = r.uint32()
        if type == 95 { _ = r.uint32() } // extended data 类型
        guard let data = r.stringData() else { return }
        appendOutput(String(decoding: data, as: UTF8.self))
        // 补窗口，免得服务器发满 2MB 后停住
        let adjust = Data([93]) + SSHWire.uint32(recipientChannel) + SSHWire.uint32(UInt32(data.count))
        try? sendPacket(adjust)
    }

    private func appendOutput(_ text: String) {
        rawOutput += text
        if rawOutput.count > 200_000 { rawOutput = String(rawOutput.suffix(200_000)) }
        output = ANSITerminal.sanitize(rawOutput)
    }

    // MARK: 认证

    private func authenticate(server: ServerNode, password: String) async throws {
        let user = server.sshUser.isEmpty ? "root" : server.sshUser
        var methods: [String] = []
        if server.sshAuthMethod == "key", SSHIdentity.privateKey(serverID: server.id) != nil {
            methods.append("publickey")
        }
        if !password.isEmpty { methods.append(contentsOf: ["password", "keyboard-interactive"]) }
        if server.sshAuthMethod != "key", SSHIdentity.privateKey(serverID: server.id) != nil {
            methods.append("publickey")
        }
        guard !methods.isEmpty else {
            throw SSHError.message("没有可用的认证方式：填密码，或先生成密钥并把公钥加到服务器")
        }
        var lastFailure = "认证失败"
        for method in methods {
            do {
                if try await authAttempt(method: method, user: user, server: server, password: password) {
                    return
                }
            } catch let error as SSHError {
                lastFailure = error.localizedDescription
            }
        }
        throw SSHError.message(lastFailure + "（检查用户名/密码，或公钥是否已加入 authorized_keys）")
    }

    /// 返回 true = 成功，false = 被拒可换下一种方式。
    private func authAttempt(method: String, user: String, server: ServerNode, password: String) async throws -> Bool {
        switch method {
        case "publickey":
            guard let identity = SSHIdentity.privateKey(serverID: server.id) else { return false }
            let blob = SSHWire.string("ssh-ed25519") + SSHWire.string(identity.publicKey.rawRepresentation)
            var query = Data([50])
            query += SSHWire.string(user) + SSHWire.string("ssh-connection")
            query += SSHWire.string("publickey") + SSHWire.boolean(false)
            query += SSHWire.string("ssh-ed25519") + SSHWire.string(blob)
            try sendPacket(query)
            while true {
                let msg = try await nextMessage()
                switch msg.first {
                case 52: return true
                case 51: return false
                case 53: showBanner(msg); continue
                case 60: // PK_OK，正式签名
                    var signed = Data([50])
                    signed += SSHWire.string(user) + SSHWire.string("ssh-connection")
                    signed += SSHWire.string("publickey") + SSHWire.boolean(true)
                    signed += SSHWire.string("ssh-ed25519") + SSHWire.string(blob)
                    let signData = SSHWire.string(sessionID) + signed
                    let signature = try identity.signature(for: signData)
                    let sigBlob = SSHWire.string("ssh-ed25519") + SSHWire.string(signature)
                    try sendPacket(signed + SSHWire.string(sigBlob))
                    continue
                default: continue
                }
            }
        case "password":
            var packet = Data([50])
            packet += SSHWire.string(user) + SSHWire.string("ssh-connection")
            packet += SSHWire.string("password") + SSHWire.boolean(false)
            packet += SSHWire.string(password)
            try sendPacket(packet)
            return try await authResult()
        default: // keyboard-interactive
            var packet = Data([50])
            packet += SSHWire.string(user) + SSHWire.string("ssh-connection")
            packet += SSHWire.string("keyboard-interactive")
            packet += SSHWire.string("") + SSHWire.string("")
            try sendPacket(packet)
            while true {
                let msg = try await nextMessage()
                switch msg.first {
                case 52: return true
                case 51: return false
                case 53: showBanner(msg); continue
                case 60: // info request：每个提示都回密码（常见单提示 PAM）
                    var r = SSHReader(data: msg)
                    _ = r.byte(); _ = r.string(); _ = r.string(); _ = r.string()
                    let prompts = min(Int(r.uint32() ?? 0), 10)
                    var response = Data([61]) + SSHWire.uint32(UInt32(prompts))
                    for _ in 0..<prompts {
                        _ = r.string(); _ = r.boolean()
                        response += SSHWire.string(password)
                    }
                    try sendPacket(response)
                    continue
                default: continue
                }
            }
        }
    }

    private func authResult() async throws -> Bool {
        while true {
            let msg = try await nextMessage()
            switch msg.first {
            case 52: return true
            case 51: return false
            case 53: showBanner(msg); continue
            case 60: return false // 需要改密码等，不支持
            default: continue
            }
        }
    }

    private func showBanner(_ msg: Data) {
        guard execCommand == nil else { return }
        var r = SSHReader(data: msg)
        _ = r.byte()
        if let text = r.string(), !text.isEmpty { appendOutput(text) }
    }

    // MARK: KEXINIT / 主机密钥

    private func makeKexInit() -> Data {
        var payload = Data([20])
        payload += Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let lists = [
            "curve25519-sha256,curve25519-sha256@libssh.org",
            "ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256,ssh-rsa",
            "aes256-gcm@openssh.com,aes128-gcm@openssh.com",
            "aes256-gcm@openssh.com,aes128-gcm@openssh.com",
            "hmac-sha2-256", "hmac-sha2-256",
            "none", "none", "", "",
        ]
        for list in lists { payload += SSHWire.string(list) }
        payload += SSHWire.boolean(false)
        payload += SSHWire.uint32(0)
        return payload
    }

    private struct Negotiated {
        var hostKey: String
        var cipher: String
        var discardGuessedPacket: Bool
    }

    private func negotiate(serverKexInit: Data) throws -> Negotiated {
        var r = SSHReader(data: serverKexInit)
        guard r.byte() == 20 else { throw SSHError.message("服务器 KEXINIT 格式不对") }
        for _ in 0..<16 { _ = r.byte() }
        var lists: [[String]] = []
        for _ in 0..<10 {
            let text = r.string() ?? ""
            lists.append(text.isEmpty ? [] : text.split(separator: ",").map(String.init))
        }
        let follows = r.boolean()
        func pick(_ client: [String], _ server: [String]) -> String? {
            client.first { server.contains($0) }
        }
        guard pick(["curve25519-sha256", "curve25519-sha256@libssh.org"], lists[0]) != nil else {
            throw SSHError.message("服务器不支持 curve25519-sha256 密钥交换")
        }
        guard let hostKey = pick(["ssh-ed25519", "ecdsa-sha2-nistp256", "rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"], lists[1]) else {
            throw SSHError.message("服务器主机密钥算法不受支持")
        }
        // 双向都要同一种 aes-gcm（收发共用一种算法派生密钥）。
        guard let cipher = ["aes256-gcm@openssh.com", "aes128-gcm@openssh.com"]
            .first(where: { lists[2].contains($0) && lists[3].contains($0) }) else {
            throw SSHError.message("服务器不支持 aes-gcm 加密（内置终端只做这一种）")
        }
        guard lists[6].contains("none") && lists[7].contains("none") else {
            throw SSHError.message("服务器要求压缩，内置终端暂不支持")
        }
        // 猜测包按客户端首选算法发的；服务器首选与客户端首选不一致即猜错，要丢弃
        let guessedWrong = lists[0].first != "curve25519-sha256" || lists[1].first != "ssh-ed25519"
        return Negotiated(hostKey: hostKey, cipher: cipher,
                          discardGuessedPacket: follows && guessedWrong)
    }

    private func verifyHostSignature(hostKeyBlob: Data, signatureBlob: Data,
                                     exchangeHash: Data, negotiatedHostKey: String) throws {
        var keyReader = SSHReader(data: hostKeyBlob)
        let keyAlgorithm = keyReader.string() ?? ""
        var sigReader = SSHReader(data: signatureBlob)
        let sigAlgorithm = sigReader.string() ?? ""
        guard let signature = sigReader.stringData() else {
            throw SSHError.message("主机签名格式不对")
        }
        // 实际主机密钥类型必须和协商结果一致（RSA 协商名是 rsa-sha2-*，密钥 blob 里仍是 ssh-rsa）。
        let expectedKeyAlgorithm = negotiatedHostKey.hasPrefix("rsa-sha2-") ? "ssh-rsa" : negotiatedHostKey
        guard keyAlgorithm == expectedKeyAlgorithm else {
            throw SSHError.message("主机密钥类型与协商不一致，已断开")
        }
        switch keyAlgorithm {
        case "ssh-ed25519":
            guard sigAlgorithm == "ssh-ed25519",
                  let raw = keyReader.stringData(), raw.count == 32,
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
                  publicKey.isValidSignature(signature, for: exchangeHash) else {
                throw SSHError.message("主机密钥签名校验失败，可能被中间人攻击，已断开")
            }
        case "ecdsa-sha2-nistp256":
            guard sigAlgorithm == "ecdsa-sha2-nistp256" else {
                throw SSHError.message("主机签名算法不一致，已断开")
            }
            _ = keyReader.string() // 曲线名
            guard let point = keyReader.stringData(),
                  let publicKey = try? P256.Signing.PublicKey(x963Representation: point) else {
                throw SSHError.message("主机密钥格式不对")
            }
            var inner = SSHReader(data: signature)
            guard let rData = inner.stringData(), let sData = inner.stringData() else {
                throw SSHError.message("主机签名格式不对")
            }
            func padded(_ data: Data) -> Data {
                var bytes = [UInt8](data)
                while bytes.count > 32 && bytes.first == 0 { bytes.removeFirst() }
                while bytes.count < 32 { bytes.insert(0, at: 0) }
                return Data(bytes.suffix(32))
            }
            guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: padded(rData) + padded(sData)),
                  publicKey.isValidSignature(sig, for: exchangeHash) else {
                throw SSHError.message("主机密钥签名校验失败，可能被中间人攻击，已断开")
            }
        default:
            // RSA 等：CryptoKit 无 RSA 验签，靠指纹 TOFU 固定（UI 已标注）。
            break
        }
    }

    private func confirmHostPin(host: String, port: Int, hostKeyBlob: Data, algorithm: String) async throws {
        let digest = Data(SHA256.hash(data: hostKeyBlob)).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let fingerprint = "SHA256:\(digest)"
        if let pin = SSHKeychain.hostPin(host: host, port: port) {
            guard pin == fingerprint else {
                throw SSHError.message("主机指纹变了（已固定 \(pin)，现在 \(fingerprint)），可能被中间人攻击或服务器换了密钥。确认无误后在 SSH 页重置指纹再连。")
            }
            return
        }
        guard interactiveHostKeyPrompt else {
            throw SSHError.message("还没确认过这台主机的指纹（\(fingerprint)）。先到该服务器的 SSH 页连接一次并确认指纹，再用文件/Docker/命令。")
        }
        pendingHostKey = "\(algorithm)\n\(fingerprint)"
        let accept = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            hostKeyWaiter = cont
        }
        guard accept else { throw SSHError.message("已取消（未信任主机指纹）") }
        SSHKeychain.setHostPin(fingerprint, host: host, port: port)
    }

    private func deriveKey(mpintK: Data, hash: Data, letter: UInt8, length: Int) -> Data {
        var out = Data(SHA256.hash(data: mpintK + hash + Data([letter]) + sessionID))
        while out.count < length {
            out += Data(SHA256.hash(data: mpintK + hash + out))
        }
        return Data(out.prefix(length))
    }

    // MARK: 包收发

    /// 读下一条业务消息，跳过 ignore/debug；disconnect 直接抛错。
    private func nextMessage() async throws -> Data {
        while true {
            let payload = try await readPacket()
            switch payload.first {
            case 2, 4: continue
            case 1:
                var r = SSHReader(data: payload)
                _ = r.byte(); _ = r.uint32()
                throw SSHError.message("服务器断开：\(r.string() ?? "")")
            case 20:
                throw SSHError.message("服务器要求 rekey，内置终端暂不支持，请断开重连")
            case 80: // global request（如 hostkeys 通知）：要回复就回失败，不支持
                var r = SSHReader(data: payload)
                _ = r.byte(); _ = r.string()
                if r.boolean() { try? sendPacket(Data([82])) }
                continue
            case 81, 82:
                continue
            default:
                return payload
            }
        }
    }

    /// 同步发包：加密 IV 递增与 NWConnection 入队都在 MainActor 上串行完成，顺序不乱。
    private func sendPacket(_ payload: Data) throws {
        if let sendKey {
            let pad = SSHWire.gcmPadding(payloadLength: payload.count)
            let packetLength = 1 + payload.count + pad
            var plain = Data([UInt8(pad)]) + payload
            plain += Data((0..<pad).map { _ in UInt8.random(in: 0...255) })
            let lengthField = SSHWire.uint32(UInt32(packetLength))
            let nonce = try AES.GCM.Nonce(data: sendIV)
            let sealed = try AES.GCM.seal(plain, using: sendKey, nonce: nonce, authenticating: lengthField)
            incrementIV(&sendIV)
            try sendRaw(lengthField + sealed.ciphertext + sealed.tag)
        } else {
            let pad = SSHWire.plainPadding(payloadLength: payload.count)
            var packet = SSHWire.uint32(UInt32(1 + payload.count + pad))
            packet += Data([UInt8(pad)]) + payload
            packet += Data((0..<pad).map { _ in UInt8.random(in: 0...255) })
            try sendRaw(packet)
        }
    }

    private func readPacket() async throws -> Data {
        let lengthField = try await readExact(4)
        var lengthReader = SSHReader(data: lengthField)
        let packetLength = Int(lengthReader.uint32() ?? 0)
        guard packetLength >= 5, packetLength <= 262_144 else {
            throw SSHError.message("SSH 包长度异常（\(packetLength)）")
        }
        if let recvKey {
            let body = try await readExact(packetLength + 16)
            let ciphertext = body.prefix(packetLength)
            let tag = body.suffix(16)
            let nonce = try AES.GCM.Nonce(data: recvIV)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plain = try AES.GCM.open(box, using: recvKey, authenticating: lengthField)
            incrementIV(&recvIV)
            guard let pad = plain.first, Int(pad) < plain.count - 1 else {
                throw SSHError.message("SSH 包 padding 异常")
            }
            return Data(plain.dropFirst().dropLast(Int(pad)))
        }
        let body = try await readExact(packetLength)
        guard let pad = body.first, Int(pad) < body.count - 1 else {
            throw SSHError.message("SSH 包 padding 异常")
        }
        return Data(body.dropFirst().dropLast(Int(pad)))
    }

    private func incrementIV(_ iv: inout Data) {
        var bytes = [UInt8](iv)
        var i = bytes.count - 1
        while i >= 4 {
            bytes[i] &+= 1
            if bytes[i] != 0 { break }
            i -= 1
        }
        iv = Data(bytes)
    }

    // MARK: 底层 TCP

    private func startConnection(_ conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = ResumeBox(cont)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: box.resume()
                case .failed(let error): box.resume(error)
                case .waiting(let error): box.resume(error)
                case .cancelled: box.resume(SSHError.message("连接已取消"))
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                box.resume(SSHError.message("连接超时（15 秒）"))
            }
        }
        conn.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { @MainActor in self?.failWaiters(error) }
            }
        }
    }

    private func startReceiving(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === conn else { return }
                if let data, !data.isEmpty {
                    self.buffer += data
                    self.fulfillWaiters()
                }
                if let error {
                    self.failWaiters(error)
                    return
                }
                if isComplete {
                    self.failWaiters(SSHError.message("服务器关闭了连接"))
                    return
                }
                self.startReceiving(conn)
            }
        }
    }

    private func fulfillWaiters() {
        while let first = waiters.first, buffer.count >= first.count {
            let data = Data(buffer.prefix(first.count))
            buffer = Data(buffer.dropFirst(first.count))
            waiters.removeFirst()
            first.cont.resume(returning: data)
        }
    }

    private func failWaiters(_ error: Error) {
        let pending = waiters
        waiters = []
        pending.forEach { $0.cont.resume(throwing: error) }
    }

    private func readExact(_ count: Int) async throws -> Data {
        if buffer.count >= count {
            let data = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            return data
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append((count: count, cont: cont))
        }
    }

    private func readLine() async throws -> String {
        var line = Data()
        while line.count < 4096 {
            let byte = try await readExact(1)
            if byte.first == 0x0A { break }
            line += byte
        }
        return String(decoding: line, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
    }

    private func sendRaw(_ data: Data) throws {
        guard let connection else { throw SSHError.message("连接已断开") }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }
}
