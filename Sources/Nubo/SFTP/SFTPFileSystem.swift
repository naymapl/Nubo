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

    // Extra connections that carry only file data, see `warmUp`.
    private let isHelper: Bool
    private var helpers: [SFTPFileSystem] = []
    private let choosing = NSLock()
    private var helpersOpening = false
    private var helpersRefused = false
    private var bytesRequested: Int64 = 0
    private var passphrases: [String: String] = [:]
    /// Uploads stopped with everything before this position safely on the server.
    private var cleanStops: [String: Int64] = [:]

    init(server: Server, password: String? = nil, helperLog: ConnectionLog? = nil) {
        self.serverConfig = server
        self.isHelper = helperLog != nil
        self.log = helperLog ?? ConnectionLog(title: server.displayName)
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
                 "-o", "ConnectTimeout=20", "-o", "NumberOfPasswordPrompts=\(isHelper ? 1 : 3)"]
        // A helper is only useful as a connection of its own.
        if isHelper { a += ["-o", "ControlMaster=no", "-o", "ControlPath=none"] }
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
        lock.locked { helpersRefused = false }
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
        let extra: [SFTPFileSystem] = lock.locked { defer { helpers = [] }; return helpers }
        extra.forEach { $0.disconnect() }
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

        if isHelper { return answerSilently(lower, prompt) }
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
            lock.locked { passphrases[keyPath] = pw }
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

    /// Helpers never ask the user anything: they use what the main connection already knows, or give up.
    private func answerSilently(_ lower: String, _ prompt: String) -> String? {
        guard passwordAttempts == 0 else { return nil }
        if lower.contains("passphrase") {
            passwordAttempts += 1
            let keyPath = Self.extractKeyPath(prompt) ?? serverConfig.keyPath
            return lock.locked { passphrases[keyPath] } ?? Keychain.get(account: Keychain.passphraseAccount(keyPath))
        }
        if lower.contains("password") {
            passwordAttempts += 1
            return sessionPassword.flatMap { $0.isEmpty ? nil : $0 }
        }
        return nil
    }

    // MARK: Extra connections

    /// A single TCP connection often gets only part of the available bandwidth (every lost packet slows
    /// it down), so bigger transfers are spread over several.
    static var maxConnections: Int {
        let v = UserDefaults.standard.integer(forKey: "sftpConnections")
        return v > 0 ? min(v, 8) : 4
    }

    /// Opens the extra connections in the background once enough data is on its way to make it worthwhile.
    private func warmUp(expecting bytes: Int64) {
        let start: Bool = lock.locked {
            bytesRequested += max(0, bytes)
            helpers.removeAll { !$0.isConnected }
            guard !userClosed, !helpersOpening, !helpersRefused, bytesRequested > 8 << 20,
                  helpers.count < Self.maxConnections - 1 else { return false }
            helpersOpening = true
            return true
        }
        guard start else { return }
        Task {
            // One after another: servers may treat a burst of logins as an attack.
            while !userClosed, lock.locked({ helpers.count }) < Self.maxConnections - 1 {
                let h = SFTPFileSystem(server: serverConfig, password: sessionPassword ?? "", helperLog: log)
                h.passphrases = lock.locked { passphrases }
                do {
                    try await h.connect()
                } catch {
                    h.disconnect()
                    // Do not keep knocking when the server does not want more connections.
                    lock.locked { helpersRefused = true }
                    break
                }
                let keep: Bool = lock.locked {
                    if !userClosed { helpers.append(h) }
                    return !userClosed
                }
                if !keep { h.disconnect() }
            }
            lock.locked { helpersOpening = false }
        }
    }

    private var isConnected: Bool { lock.locked { channel }?.isAlive ?? false }

    private var helperChannels: [SFTPChannel] {
        lock.locked { helpers }.compactMap { h in h.lock.locked { h.channel } }.filter(\.isAlive)
    }

    /// Runs a file transfer on the least busy connection. If that was an extra one and it broke, repeats on the main one.
    private func onBestChannel(_ op: (SFTPChannel) async throws -> Void) async throws {
        let main = try await liveChannel()
        let others = helperChannels
        // Chosen and counted in one step, so files starting together spread over the connections.
        let best: SFTPChannel = choosing.locked {
            var best = main
            for ch in others where ch.load < best.load { best = ch }
            best.beginTransfer()
            return best
        }
        do {
            defer { best.endTransfer() }
            try await op(best)
        } catch FSError.disconnected(let m) where best !== main {
            if userClosed { throw FSError.disconnected(m) }
            let ch = try await liveChannel()
            ch.beginTransfer()
            defer { ch.endTransfer() }
            try await op(ch)
        }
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

    /// One file being transferred over one or more connections. Pieces are handed to whichever
    /// connection has room and are settled in file order.
    private final class Lanes {
        final class Lane {
            let ch: SFTPChannel
            var handle: Data?
            var opening: SFTPReply?
            init(_ ch: SFTPChannel, handle: Data?) { self.ch = ch; self.handle = handle }
        }

        struct Piece {
            let off: UInt64
            let len: UInt32
            let data: Data      // empty when downloading
            var lane: Lane
            var reply: SFTPReply
        }

        /// Pieces under way never reach further than this beyond the settled part.
        static let maxSpan: UInt64 = 8 << 20

        let path: String
        let openFlags: UInt32
        let primary: Lane
        private(set) var all: [Lane]
        var inflight: [Piece] = []
        private let signal: AsyncStream<Void>.Continuation
        private var events: AsyncStream<Void>.Iterator

        init(_ ch: SFTPChannel, handle: Data, path: String, openFlags: UInt32) {
            self.path = path
            self.openFlags = openFlags
            primary = Lane(ch, handle: handle)
            all = [primary]
            let (stream, cont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            signal = cont
            events = stream.makeAsyncIterator()
        }

        /// Waits until any answer arrives.
        func wait() async throws {
            _ = await events.next()
            if Task.isCancelled { throw FSError.cancelled }
        }

        /// Adds connections that became available; each needs its own handle of the file.
        func join(_ channels: [SFTPChannel]) async {
            for ch in channels where !all.contains(where: { $0.ch === ch }) {
                let lane = Lane(ch, handle: nil)
                ch.beginTransfer()
                lane.opening = ch.send(SFTPType.open, onComplete: { [signal] in signal.yield() }) {
                    $0.string(path); $0.u32(openFlags); $0.attrs(SFTPAttrs())
                }
                all.append(lane)
            }
            for lane in all {
                guard let o = lane.opening, o.isDone else { continue }
                lane.opening = nil
                if let p = try? await o.value(), p.type == SFTPType.handle { var r = p.reader; lane.handle = try? r.bytes() }
            }
        }

        /// The connection with the most room, if any has room.
        func free() -> Lane? {
            let limit = all.count > 1 ? SFTPChannel.maxInFlight / 2 : SFTPChannel.maxInFlight
            var best: (Lane, Int)?
            for lane in all where lane.handle != nil && (lane === primary || lane.ch.isAlive) {
                let busy = inflight.reduce(0) { $0 + ($1.lane === lane && !$1.reply.isDone ? 1 : 0) }
                let room = lane.ch.transferWindow(of: limit) - busy
                if room > (best?.1 ?? 0) { best = (lane, room) }
            }
            return best?.0
        }

        func send(_ lane: Lane, off: UInt64, len: UInt32, data: Data) -> SFTPReply {
            let h = lane.handle!
            return lane.ch.send(data.isEmpty ? SFTPType.read : SFTPType.write, onComplete: { [signal] in signal.yield() }) {
                $0.bytes(h); $0.u64(off)
                if data.isEmpty { $0.u32(len) } else { $0.bytes(data) }
            }
        }

        func issue(_ lane: Lane, off: UInt64, len: UInt32, data: Data = Data()) {
            inflight.append(Piece(off: off, len: len, data: data, lane: lane, reply: send(lane, off: off, len: len, data: data)))
        }

        /// Answer for the first piece. A piece lost with an extra connection is repeated on the primary one.
        func settleFirst() async throws -> (Piece, SFTPPacket) {
            let piece = inflight.removeFirst()
            do {
                return (piece, try await piece.reply.value())
            } catch {
                guard piece.lane !== primary else { throw error }
                return (piece, try await send(primary, off: piece.off, len: piece.len, data: piece.data).value())
            }
        }

        /// Closes all handles; the answers tell whether the server stored everything.
        func close() -> [(Lane, SFTPReply)] {
            var out: [(Lane, SFTPReply)] = []
            for lane in all {
                if lane !== primary { lane.ch.endTransfer() }   // the primary is counted by the caller
                if let h = lane.handle {
                    out.append((lane, lane.ch.send(SFTPType.close) { $0.bytes(h) }))
                } else if let o = lane.opening {
                    let ch = lane.ch
                    Task {
                        guard let p = try? await o.value(), p.type == SFTPType.handle else { return }
                        var r = p.reader
                        if let h = try? r.bytes() { _ = ch.send(SFTPType.close) { $0.bytes(h) } }
                    }
                }
            }
            all = []
            return out
        }
    }

    /// Parts of files smaller than this stay on one connection.
    private static let splitSize: UInt64 = 2 << 20

    func download(_ path: String, to local: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await onBestChannel { try await self.download(path, to: local, offset: offset, on: $0, progress: progress) }
    }

    private func download(_ path: String, to local: URL, offset: Int64, on ch: SFTPChannel, progress: @escaping ProgressHandler) async throws {
        let h = try handle(try await ch.request(SFTPType.open) {
            $0.string(path); $0.u32(SFTPOpen.read); $0.attrs(SFTPAttrs())
        }, path)
        let lanes = Lanes(ch, handle: h, path: path, openFlags: SFTPOpen.read)
        // Sent after everything else on these handles; the answers do not matter.
        defer { _ = lanes.close() }

        // Ask for the size and the first piece together: small files then need no further round trip.
        let info = ch.send(SFTPType.fstat) { $0.bytes(h) }
        var next = UInt64(offset)
        lanes.issue(lanes.primary, off: next, len: Self.chunk)
        next += UInt64(Self.chunk)

        let st = try await info.value()
        var size: UInt64 = 0
        if st.type == SFTPType.attrs { var r = st.reader; size = (try r.attrs()).size ?? 0 }
        warmUp(expecting: Int64(clamping: size) - offset)
        let out = try LocalFileSystem.openForWriting(local, offset: offset)
        defer { try? out.close() }

        func read(_ off: UInt64, _ len: UInt32) async throws -> Data? {
            try Self.readData(try await lanes.send(lanes.primary, off: off, len: len, data: Data()).value(), path)
        }

        var written = UInt64(offset)
        while true {
            if next < size, size - next > Self.splitSize { await lanes.join(helperChannels(besides: ch)) }
            while next < size, next - written < Lanes.maxSpan, let lane = lanes.free() {
                let len = UInt32(min(UInt64(Self.chunk), size - next))
                lanes.issue(lane, off: next, len: len)
                next += UInt64(len)
            }
            guard let first = lanes.inflight.first else { break }
            if !first.reply.isDone { try await lanes.wait(); continue }

            let (piece, packet) = try await lanes.settleFirst()
            guard var data = try Self.readData(packet, path) else { break }
            // Short read: fetch the rest of this piece before moving on.
            let want = piece.off < size ? min(Int(piece.len), Int(size - piece.off)) : 0
            while data.count < want {
                guard let more = try await read(piece.off + UInt64(data.count), UInt32(want - data.count)), !more.isEmpty else { break }
                data.append(more)
            }
            try out.write(contentsOf: data)
            written += UInt64(data.count)
            if !progress(Int64(written)) { throw FSError.cancelled }
            if data.count < want { break }   // the file got shorter
        }
        // Size unknown (e.g. /proc) or the file has grown since: read on to the end.
        if size == 0 || written > size || Int64(size) < offset {
            while true {
                guard let more = try await read(written, Self.chunk), !more.isEmpty else { break }
                try out.write(contentsOf: more)
                written += UInt64(more.count)
                if !progress(Int64(written)) { throw FSError.cancelled }
            }
        } else if written < size {
            throw FSError.server(LF("Operation failed: %@", path))
        }
    }

    /// Connections other than the one a file already uses.
    private func helperChannels(besides ch: SFTPChannel) -> [SFTPChannel] {
        (helperChannels + [lock.locked { channel }].compactMap { $0 }).filter { $0 !== ch && $0.isAlive }
    }

    func upload(_ local: URL, to path: String, offset: Int64, progress: @escaping ProgressHandler) async throws {
        // With several connections a broken upload may have gaps near its end: send that part again.
        let clean = lock.locked { cleanStops.removeValue(forKey: path) }
        let start = offset > 0 && clean != offset ? max(0, offset - Int64(Lanes.maxSpan)) : offset
        try await onBestChannel { try await self.upload(local, to: path, start: start, truncate: offset == 0, on: $0, progress: progress) }
    }

    private func upload(_ local: URL, to path: String, start: Int64, truncate: Bool, on ch: SFTPChannel, progress: @escaping ProgressHandler) async throws {
        let input = try FileHandle(forReadingFrom: local)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        try input.seek(toOffset: UInt64(start))
        warmUp(expecting: Int64(size) - start)

        let flags = SFTPOpen.write | SFTPOpen.creat | (truncate ? SFTPOpen.trunc : 0)
        let h = try handle(try await ch.request(SFTPType.open) { $0.string(path); $0.u32(flags); $0.attrs(SFTPAttrs()) }, path)
        let lanes = Lanes(ch, handle: h, path: path, openFlags: SFTPOpen.write)
        var acked = UInt64(start)
        func settle(reporting: Bool = true) async throws {
            let (piece, packet) = try await lanes.settleFirst()
            try check(packet, path)
            acked += UInt64(piece.len)
            if reporting, !progress(Int64(acked)) { throw FSError.cancelled }
        }
        do {
            var pos = UInt64(start)
            var ahead = try input.read(upToCount: Int(Self.chunk)) ?? Data()
            while true {
                if size > pos, size - pos > Self.splitSize { await lanes.join(helperChannels(besides: ch)) }
                while !ahead.isEmpty, pos - acked < Lanes.maxSpan, let lane = lanes.free() {
                    // The last piece waits for all others, so a file of full size is always complete.
                    if lanes.all.count > 1, pos + UInt64(ahead.count) >= size, !lanes.inflight.isEmpty { break }
                    lanes.issue(lane, off: pos, len: UInt32(ahead.count), data: ahead)
                    pos += UInt64(ahead.count)
                    ahead = try input.read(upToCount: Int(Self.chunk)) ?? Data()
                }
                guard let first = lanes.inflight.first else { break }
                // On one connection, close goes out right behind the last write instead of waiting for it.
                if ahead.isEmpty && lanes.all.count == 1 { break }
                if first.reply.isDone {
                    try await settle()
                } else {
                    try await lanes.wait()
                }
            }
        } catch {
            // Let everything already sent arrive, then the file can be continued exactly from there.
            do {
                while !lanes.inflight.isEmpty { try await settle(reporting: false) }
                if error.isCancellation { lock.locked { cleanStops[path] = Int64(acked) } }
            } catch {}
            for (_, r) in lanes.close() { _ = try? await r.value() }
            throw error
        }
        let closing = lanes.close()
        while !lanes.inflight.isEmpty { try await settle() }
        for (lane, r) in closing {
            do { try check(try await r.value(), path) } catch {
                // A broken extra connection is harmless: its lost pieces were sent again.
                if lane === lanes.primary || !error.isDisconnect { throw error }
            }
        }
    }

    let maxParallelOperations = 16

    /// SFTP multiplexes requests over one connection, so transfers share it.
    func transferConnection() async throws -> FileSystem {
        _ = try await liveChannel()
        return self
    }
}
