import Foundation

final class SFTPFileSystem: FileSystem {
    let serverConfig: Server
    let log: ConnectionLog
    private(set) var homePath = "/"
    private let lock = NSLock()
    private var channel: SFTPChannel?
    private var askpass: AskpassServer?
    private var connectTask: Task<Void, Error>?
    private var userClosed = false

    // Credentials state for prompts.
    private var sessionPassword: String?
    private var passwordAttempts = 0
    private var savePasswordAfterLogin: String?

    init(server: Server, password: String? = nil) {
        self.serverConfig = server
        self.log = ConnectionLog(title: server.displayName)
        self.sessionPassword = password ?? (server.fromSSHConfig ? nil : Keychain.get(account: Keychain.serverAccount(server.id)))
    }

    var server: Server? { serverConfig }
    var identity: String { "sftp:\(serverConfig.id.uuidString)" }
    var displayName: String { serverConfig.displayName }
    let isLocal = false

    // MARK: Connection

    /// Extra ssh options (used by the self-test harness only).
    static var extraOptions: [String] = []

    private var sshArguments: [String] {
        var a = Self.extraOptions + ["-x", "-T",
                 "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3",
                 "-o", "ConnectTimeout=20", "-o", "NumberOfPasswordPrompts=3"]
        let s = serverConfig
        if let port = s.port { a += ["-p", String(port)] }
        if !s.user.isEmpty { a += ["-l", s.user] }
        if !s.keyPath.isEmpty { a += ["-i", (s.keyPath as NSString).expandingTildeInPath] }
        a += ["-s", "--", s.host, "sftp"]
        return a
    }

    func connect() async throws {
        let task: Task<Void, Error> = lock.locked {
            if let t = connectTask { return t }
            // Many transfers may notice a dropped connection at once: only the first reconnects.
            if let ch = channel, ch.isAlive { return Task {} }
            let t = Task {
                defer { self.lock.locked { self.connectTask = nil } }
                try await self.doConnect()
            }
            connectTask = t
            return t
        }
        try await task.value
    }

    private func doConnect() async throws {
        userClosed = false
        passwordAttempts = 0
        if askpass == nil {
            askpass = try AskpassServer { [weak self] prompt in self?.answer(prompt: prompt) }
        }
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = Bundle.main.executablePath ?? CommandLine.arguments[0]
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["DISPLAY"] = env["DISPLAY"] ?? ":0"
        env["NUBO_ASKPASS_SOCKET"] = askpass!.socketPath

        let ch = SFTPChannel(log: log)
        ch.onClose = { [weak self] in self?.log.append(L("Connection closed."), .info) }
        log.append(LF("Connecting to %@…", serverConfig.subtitle), .info)
        try ch.start(arguments: sshArguments, environment: env)
        let version = try await ch.handshake()
        log.append("SFTP v\(version)", .info)
        lock.locked { channel = ch }

        let home = try await realpath(".", ch)
        homePath = home
        log.append(LF("Connected. Home folder: %@", home), .info)
        if let pw = savePasswordAfterLogin {
            Keychain.set(pw, account: Keychain.serverAccount(serverConfig.id))
            savePasswordAfterLogin = nil
        }
    }

    func disconnect() {
        userClosed = true
        let ch: SFTPChannel? = lock.locked { defer { channel = nil }; return channel }
        ch?.terminate()
        askpass?.close()
        askpass = nil
    }

    /// Returns a live channel, reconnecting automatically if the connection dropped.
    private func liveChannel() async throws -> SFTPChannel {
        if let ch = lock.locked({ channel }), ch.isAlive { return ch }
        if userClosed { throw FSError.disconnected(L("Disconnected.")) }
        log.append(L("Reconnecting…"), .info)
        try await connect()
        guard let ch = lock.locked({ channel }) else { throw FSError.disconnected("") }
        return ch
    }

    /// Runs an operation; if the connection was lost, reconnects once and retries.
    private func run<T>(_ op: (SFTPChannel) async throws -> T) async throws -> T {
        let ch = try await liveChannel()
        do {
            return try await op(ch)
        } catch FSError.disconnected(let msg) {
            if userClosed { throw FSError.disconnected(msg) }
            let ch2 = try await liveChannel()
            return try await op(ch2)
        }
    }

    // MARK: ssh prompts (called on a background thread)

    private func answer(prompt: String) -> String? {
        let lower = prompt.lowercased()
        log.append(prompt.components(separatedBy: .newlines).last(where: { !$0.isEmpty }) ?? prompt, .received)

        if lower.contains("continue connecting") || lower.contains("(yes/no") {
            let ok = Prompts.onMain { Prompts.confirmHostKey(server: self.serverConfig.displayName, message: prompt) }
            return ok ? "yes" : "no"
        }
        if lower.contains("passphrase") {
            let keyPath = Self.extractKeyPath(prompt) ?? serverConfig.keyPath
            let account = Keychain.passphraseAccount(keyPath)
            if passwordAttempts == 0, let stored = Keychain.get(account: account) {
                passwordAttempts += 1
                return stored
            }
            passwordAttempts += 1
            guard let (pw, save) = Prompts.onMain({
                Prompts.secret(title: L("Key passphrase"),
                               message: LF("Enter the passphrase for key %@.", keyPath),
                               saveLabel: L("Remember in Keychain"))
            }) else { return nil }
            if save { Keychain.set(pw, account: account) }
            return pw
        }
        if lower.contains("password") {
            if passwordAttempts == 0, let pw = sessionPassword, !pw.isEmpty {
                passwordAttempts += 1
                return pw
            }
            passwordAttempts += 1
            let msg = passwordAttempts > 1 ? L("The password was not accepted. Try again.") : prompt
            guard let (pw, save) = Prompts.onMain({
                Prompts.secret(title: LF("Password for %@", self.serverConfig.displayName), message: msg,
                               saveLabel: self.serverConfig.fromSSHConfig ? nil : L("Remember in Keychain"))
            }) else { return nil }
            sessionPassword = pw
            savePasswordAfterLogin = save ? pw : nil
            return pw
        }
        // Keyboard-interactive (e.g. one-time codes) or anything else.
        guard let (text, _) = Prompts.onMain({
            Prompts.secret(title: self.serverConfig.displayName, message: prompt, saveLabel: nil)
        }) else { return nil }
        return text
    }

    private static func extractKeyPath(_ prompt: String) -> String? {
        guard let a = prompt.firstIndex(of: "'"), let b = prompt.lastIndex(of: "'"), a < b else { return nil }
        return String(prompt[prompt.index(after: a)..<b])
    }

    // MARK: Helpers

    private func check(_ p: SFTPPacket, _ path: String) throws {
        guard let (code, msg) = p.status() else {
            throw FSError.server(L("Unexpected server response."))
        }
        try Self.throwStatus(code, msg, path)
    }

    private static func throwStatus(_ code: UInt32, _ msg: String, _ path: String) throws {
        switch code {
        case SFTPStatus.ok: return
        case SFTPStatus.noSuchFile: throw FSError.notFound(path)
        case SFTPStatus.permissionDenied: throw FSError.permissionDenied(path)
        default: throw FSError.server(msg.isEmpty ? LF("Operation failed: %@", path) : "\(msg): \(path)")
        }
    }

    private func handle(_ p: SFTPPacket, _ path: String) throws -> Data {
        if p.type == SFTPType.handle {
            var r = p.reader
            return try r.bytes()
        }
        try check(p, path)
        throw FSError.server(L("Unexpected server response."))
    }

    private func realpath(_ path: String, _ ch: SFTPChannel) async throws -> String {
        let p = try await ch.request(SFTPType.realpath) { $0.string(path) }
        guard p.type == SFTPType.name else { try check(p, path); return path }
        var r = p.reader
        _ = try r.u32()
        return try r.string()
    }

    private func closeHandle(_ h: Data, _ ch: SFTPChannel) async {
        _ = try? await ch.request(SFTPType.close) { $0.bytes(h) }
    }

    private func makeFile(dir: String, name: String, attrs a: SFTPAttrs, owner: String? = nil) -> RemoteFile {
        RemoteFile(name: name,
                   path: Path.join(dir, name),
                   isDirectory: a.isDirectory,
                   isSymlink: a.isSymlink,
                   size: Int64(a.size ?? 0),
                   modified: a.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                   permissions: a.permissions.map { $0 & 0o7777 },
                   owner: owner)
    }

    // MARK: FileSystem

    func list(_ path: String) async throws -> [RemoteFile] {
        try await run { ch in
            let h = try handle(try await ch.request(SFTPType.opendir) { $0.string(path) }, path)
            var result: [RemoteFile] = []
            var links: [Int] = []
            do {
                loop: while true {
                    let p = try await ch.request(SFTPType.readdir) { $0.bytes(h) }
                    if let (code, msg) = p.status() {
                        if code == SFTPStatus.eof { break loop }
                        try Self.throwStatus(code, msg, path)
                    }
                    guard p.type == SFTPType.name else { break }
                    var r = p.reader
                    let count = try r.u32()
                    for _ in 0..<count {
                        let name = try r.string()
                        let longname = try r.string()
                        let attrs = try r.attrs()
                        if name == "." || name == ".." { continue }
                        let cols = longname.split(separator: " ", omittingEmptySubsequences: true)
                        let owner = cols.count >= 9 ? String(cols[2]) : attrs.uid.map(String.init)
                        if attrs.isSymlink { links.append(result.count) }
                        result.append(makeFile(dir: path, name: name, attrs: attrs, owner: owner))
                    }
                }
            } catch {
                await closeHandle(h, ch)
                throw error
            }
            await closeHandle(h, ch)
            // Resolve symlinks so links to folders can be opened.
            for i in links {
                let p = try? await ch.request(SFTPType.stat) { $0.string(result[i].path) }
                if let p, p.type == SFTPType.attrs {
                    var r = p.reader
                    if let a = try? r.attrs() {
                        result[i].isDirectory = a.isDirectory
                        if !a.isDirectory { result[i].size = Int64(a.size ?? 0) }
                    }
                }
            }
            return result
        }
    }

    func stat(_ path: String) async throws -> RemoteFile? {
        try await run { ch in
            let p = try await ch.request(SFTPType.stat) { $0.string(path) }
            if let (code, msg) = p.status() {
                if code == SFTPStatus.noSuchFile { return nil }
                try Self.throwStatus(code, msg, path)
            }
            guard p.type == SFTPType.attrs else { return nil }
            var r = p.reader
            return makeFile(dir: Path.parent(path), name: Path.name(path), attrs: try r.attrs())
        }
    }

    func makeDirectory(_ path: String) async throws {
        try await run { ch in try check(try await ch.request(SFTPType.mkdir) { $0.string(path); $0.attrs(SFTPAttrs()) }, path) }
    }

    func createFile(_ path: String) async throws {
        try await run { ch in
            let h = try handle(try await ch.request(SFTPType.open) {
                $0.string(path); $0.u32(SFTPOpen.write | SFTPOpen.creat | SFTPOpen.trunc); $0.attrs(SFTPAttrs())
            }, path)
            await closeHandle(h, ch)
        }
    }

    func removeFile(_ path: String) async throws {
        try await run { ch in try check(try await ch.request(SFTPType.remove) { $0.string(path) }, path) }
    }

    func removeDirectory(_ path: String) async throws {
        try await run { ch in try check(try await ch.request(SFTPType.rmdir) { $0.string(path) }, path) }
    }

    func rename(_ from: String, to: String) async throws {
        try await run { ch in try check(try await ch.request(SFTPType.rename) { $0.string(from); $0.string(to) }, from) }
    }

    func chmod(_ path: String, mode: UInt32) async throws {
        try await run { ch in
            var a = SFTPAttrs()
            a.permissions = mode
            try check(try await ch.request(SFTPType.setstat) { $0.string(path); $0.attrs(a) }, path)
        }
    }

    private static let chunk: UInt32 = 32 * 1024

    /// Data from a read answer; nil at the end of the file.
    private static func readData(_ p: SFTPPacket, _ path: String) throws -> Data? {
        if p.type == SFTPType.data { var r = p.reader; return try r.bytes() }
        if let (code, msg) = p.status() {
            if code == SFTPStatus.eof { return nil }
            try throwStatus(code, msg, path)
        }
        throw FSError.server(L("Unexpected server response."))
    }

    func download(_ path: String, to local: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        let ch = try await liveChannel()
        ch.beginTransfer()
        defer { ch.endTransfer() }
        let h = try handle(try await ch.request(SFTPType.open) {
            $0.string(path); $0.u32(SFTPOpen.read); $0.attrs(SFTPAttrs())
        }, path)
        // Sent after everything else on this handle; the answer does not matter.
        defer { _ = ch.send(SFTPType.close) { $0.bytes(h) } }

        func read(_ off: UInt64, _ len: UInt32) -> SFTPReply {
            ch.send(SFTPType.read) { $0.bytes(h); $0.u64(off); $0.u32(len) }
        }

        // Ask for the size and the first piece together: small files then need no further round trip.
        let info = ch.send(SFTPType.fstat) { $0.bytes(h) }
        var next = UInt64(offset)
        var inflight: [(UInt64, UInt32, SFTPReply)] = [(next, Self.chunk, read(next, Self.chunk))]
        next += UInt64(Self.chunk)

        let st = try await info.value()
        var size: UInt64 = 0
        if st.type == SFTPType.attrs { var r = st.reader; size = (try r.attrs()).size ?? 0 }
        let out = try LocalFileSystem.openForWriting(local, offset: offset)
        defer { try? out.close() }

        var written = UInt64(offset)
        func fill() {
            let window = ch.transferWindow
            while inflight.count < window && next < size {
                let len = UInt32(min(UInt64(Self.chunk), size - next))
                inflight.append((next, len, read(next, len)))
                next += UInt64(len)
            }
        }
        fill()
        while !inflight.isEmpty {
            let (off, len, reply) = inflight.removeFirst()
            guard var data = try Self.readData(try await reply.value(), path) else { break }
            // Short read: fetch the rest of this piece before moving on.
            let want = off < size ? min(Int(len), Int(size - off)) : 0
            while data.count < want {
                guard let more = try Self.readData(try await read(off + UInt64(data.count), UInt32(want - data.count)).value(), path),
                      !more.isEmpty else { break }
                data.append(more)
            }
            try out.write(contentsOf: data)
            written += UInt64(data.count)
            if !progress(Int64(written)) { throw FSError.cancelled }
            if data.count < want { break }   // the file got shorter
            fill()
        }
        // Size unknown (e.g. /proc) or the file has grown since: read on to the end.
        if size == 0 || written > size || Int64(size) < offset {
            while true {
                guard let more = try Self.readData(try await read(written, Self.chunk).value(), path), !more.isEmpty else { break }
                try out.write(contentsOf: more)
                written += UInt64(more.count)
                if !progress(Int64(written)) { throw FSError.cancelled }
            }
        } else if written < size {
            throw FSError.server(LF("Operation failed: %@", path))
        }
    }

    func upload(_ local: URL, to path: String, offset: Int64, progress: @escaping ProgressHandler) async throws {
        let ch = try await liveChannel()
        ch.beginTransfer()
        defer { ch.endTransfer() }
        let input = try FileHandle(forReadingFrom: local)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        let flags = SFTPOpen.write | SFTPOpen.creat | (offset == 0 ? SFTPOpen.trunc : 0)
        let h = try handle(try await ch.request(SFTPType.open) { $0.string(path); $0.u32(flags); $0.attrs(SFTPAttrs()) }, path)
        var inflight: [(Int, SFTPReply)] = []
        var acked = offset
        func settleFirst() async throws {
            let (n, reply) = inflight.removeFirst()
            try check(try await reply.value(), path)
            acked += Int64(n)
            if !progress(acked) { throw FSError.cancelled }
        }
        do {
            var pos = UInt64(offset)
            while let data = try input.read(upToCount: Int(Self.chunk)), !data.isEmpty {
                while inflight.count >= ch.transferWindow { try await settleFirst() }
                let off = pos
                pos += UInt64(data.count)
                // Writes reach the server in order, so an interrupted file never has holes and can be resumed.
                inflight.append((data.count, ch.send(SFTPType.write) { $0.bytes(h); $0.u64(off); $0.bytes(data) }))
            }
        } catch {
            await closeHandle(h, ch)
            throw error
        }
        // Close goes out right behind the last write instead of waiting for it.
        let closing = ch.send(SFTPType.close) { $0.bytes(h) }
        while !inflight.isEmpty { try await settleFirst() }
        try check(try await closing.value(), path)
    }

    let maxParallelOperations = 16

    /// SFTP multiplexes requests over one connection, so transfers share it.
    func transferConnection() async throws -> FileSystem {
        _ = try await liveChannel()
        return self
    }
}
