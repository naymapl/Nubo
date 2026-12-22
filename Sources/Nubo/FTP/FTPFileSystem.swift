import Foundation
import CCurl

final class FTPFileSystem: FileSystem {
    let serverConfig: Server
    let password: String
    let log: ConnectionLog
    private(set) var homePath = "/"
    private let queue = DispatchQueue(label: "nubo.ftp")
    private var handle: CurlHandle?
    private let errorBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: 512)
    private var lastReply = ""
    private var listCommand: String?
    private var cancelled = false

    init(server: Server, password: String, log: ConnectionLog? = nil) {
        _ = Curl.initOnce
        self.serverConfig = server
        self.password = password
        self.log = log ?? ConnectionLog(title: server.displayName)
    }

    deinit {
        if let h = handle { curl_easy_cleanup(h) }
        errorBuffer.deallocate()
    }

    var server: Server? { serverConfig }
    var identity: String { "ftp:\(serverConfig.id.uuidString)" }
    var displayName: String { serverConfig.displayName }
    let isLocal = false
    private var enc: String.Encoding { serverConfig.encoding.encoding }

    // MARK: URLs & encoding

    private var baseURL: String {
        let scheme = serverConfig.proto == .ftpsImplicit ? "ftps" : "ftp"
        var host = serverConfig.host
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        return "\(scheme)://\(host):\(serverConfig.effectivePort)"
    }

    private func encodedBytes(_ s: String) -> Data {
        s.data(using: enc, allowLossyConversion: false) ?? Data(s.utf8)
    }

    private func percentEncode(_ path: String) -> String {
        var out = ""
        for b in encodedBytes(path) {
            let c = Character(UnicodeScalar(b))
            if (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || "-._~/".contains(c) {
                out.append(c)
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    /// Absolute path URL (with curl's NOCWD method the decoded path is sent as-is).
    private func url(_ path: String, directory: Bool = false) -> String {
        var p = Path.normalize(path)
        p.removeFirst()   // drop leading "/", replaced by %2F
        var u = baseURL + "/%2F" + percentEncode(p)
        if directory && !u.hasSuffix("/") { u += "/" }
        return u
    }

    // MARK: Execution

    private func exec<T>(_ body: @escaping (CurlHandle) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                if self.handle == nil { self.handle = curl_easy_init() }
                guard let h = self.handle else {
                    cont.resume(throwing: FSError.server("curl_easy_init"))
                    return
                }
                curl_easy_reset(h)
                do { cont.resume(returning: try body(h)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    private func applyCommon(_ h: CurlHandle, _ cb: CurlCallbacks) {
        let s = serverConfig
        Curl.setLong(h, CURLOPT_NOSIGNAL, 1)
        Curl.setString(h, CURLOPT_USERNAME, s.user.isEmpty ? "anonymous" : s.user)
        Curl.setString(h, CURLOPT_PASSWORD, s.user.isEmpty && password.isEmpty ? "anonymous@" : password)
        Curl.setLong(h, CURLOPT_CONNECTTIMEOUT, 20)
        Curl.setLong(h, CURLOPT_SERVER_RESPONSE_TIMEOUT, 60)
        Curl.setLong(h, CURLOPT_FTP_FILEMETHOD, Int(CURLFTPMETHOD_NOCWD.rawValue))
        Curl.setLong(h, CURLOPT_FTP_USE_EPSV, 1)
        Curl.setLong(h, CURLOPT_TCP_KEEPALIVE, 1)
        // curl's defaults (16 KB / 64 KB) hold back fast connections.
        Curl.setLong(h, CURLOPT_BUFFERSIZE, 512 * 1024)
        Curl.setLong(h, CURLOPT_UPLOAD_BUFFERSIZE, 512 * 1024)
        if s.proto == .ftpsExplicit { Curl.setLong(h, CURLOPT_USE_SSL, Int(CURLUSESSL_ALL)) }
        if s.proto.isTLS && s.ignoreCertificateErrors {
            Curl.setLong(h, CURLOPT_SSL_VERIFYPEER, 0)
            Curl.setLong(h, CURLOPT_SSL_VERIFYHOST, 0)
        }
        if !s.passiveMode { Curl.setString(h, CURLOPT_FTPPORT, "-") }
        errorBuffer[0] = 0
        Curl.setPointer(h, CURLOPT_ERRORBUFFER, UnsafeMutableRawPointer(errorBuffer))
        cb.onDebug = { [weak self] type, text in
            guard let self else { return }
            for line in text.components(separatedBy: "\r\n") where !line.isEmpty {
                switch type {
                case CURLINFO_HEADER_OUT:
                    self.log.append(line.hasPrefix("PASS ") ? "PASS ••••••" : line, .sent)
                case CURLINFO_HEADER_IN:
                    self.lastReply = line
                    self.log.append(line, .received)
                default:
                    if line.hasPrefix("Connected") || line.hasPrefix("SSL") || line.hasPrefix("TLS") || line.contains("Server certificate") {
                        self.log.append(line, .info)
                    }
                }
            }
        }
    }

    private func perform(_ h: CurlHandle, url: String, _ cb: CurlCallbacks, path: String) throws {
        Curl.setString(h, CURLOPT_URL, url)
        Curl.install(h, cb)
        lastReply = ""
        let code = withExtendedLifetime(cb) { curl_easy_perform(h) }
        guard code != CURLE_OK else { return }
        throw mapError(code, path: path)
    }

    private func mapError(_ code: CURLcode, path: String) -> Error {
        if code == CURLE_ABORTED_BY_CALLBACK { return FSError.cancelled }
        let buf = String(cString: errorBuffer)
        let reply = lastReply
        let detail = reply.isEmpty ? (buf.isEmpty ? Curl.errorString(code) : buf) : reply
        log.append(detail, .error)
        if code == CURLE_LOGIN_DENIED { return FSError.authFailed(L("Login failed: wrong user name or password.") + "\n\n" + detail) }
        if code == CURLE_COULDNT_RESOLVE_HOST { return FSError.disconnected(L("Unknown host name.")) }
        if code == CURLE_COULDNT_CONNECT { return FSError.disconnected(L("Connection refused. Check the host and port.") + "\n\n" + buf) }
        if code == CURLE_OPERATION_TIMEDOUT { return FSError.disconnected(L("Connection timed out.")) }
        if code == CURLE_PEER_FAILED_VERIFICATION || code == CURLE_SSL_CACERT_BADFILE || code == CURLE_SSL_CONNECT_ERROR {
            return FSError.server(L("TLS certificate problem. If the server uses a self-signed certificate, enable “Ignore certificate errors” in the server settings.") + "\n\n" + buf)
        }
        if code == CURLE_USE_SSL_FAILED { return FSError.server(L("The server does not support FTPS (TLS).")) }
        if code == CURLE_REMOTE_FILE_NOT_FOUND || reply.hasPrefix("550") {
            if reply.lowercased().contains("permission") || reply.lowercased().contains("denied") {
                return FSError.permissionDenied(path)
            }
            return FSError.server(reply.isEmpty ? LF("No such file or folder: %@", path) : reply)
        }
        return FSError.server(detail)
    }

    private func quote(_ commands: [String], path: String) async throws {
        let items = commands.map { cmd -> Data in
            // Command verb is ASCII; the argument uses the server encoding.
            if let sp = cmd.firstIndex(of: " ") {
                var d = Data(cmd[...sp].utf8)
                d.append(encodedBytes(String(cmd[cmd.index(after: sp)...])))
                return d
            }
            return Data(cmd.utf8)
        }
        try await exec { h in
            let cb = CurlCallbacks()
            self.applyCommon(h, cb)
            let slist = CurlSList(items)
            Curl.setLong(h, CURLOPT_NOBODY, 1)
            Curl.setPointer(h, CURLOPT_QUOTE, UnsafeMutableRawPointer(slist.list))
            try withExtendedLifetime(slist) { try self.perform(h, url: self.baseURL + "/", cb, path: path) }
        }
    }

    // MARK: FileSystem

    func connect() async throws {
        log.append(LF("Connecting to %@…", serverConfig.subtitle), .info)
        homePath = try await exec { h in
            let cb = CurlCallbacks()
            self.applyCommon(h, cb)
            Curl.setLong(h, CURLOPT_NOBODY, 1)
            try self.perform(h, url: self.baseURL + "/", cb, path: "/")
            var p: UnsafeMutablePointer<CChar>?
            kc_getinfo_str(h, CURLINFO_FTP_ENTRY_PATH, &p)
            guard let p else { return "/" }
            let len = strlen(p)
            let data = Data(bytes: p, count: len)
            let s = String(data: data, encoding: self.enc) ?? String(cString: p)
            return s.hasPrefix("/") ? s : "/" + s
        }
        log.append(LF("Connected. Home folder: %@", homePath), .info)
    }

    func disconnect() {
        queue.async {
            if let h = self.handle { curl_easy_cleanup(h); self.handle = nil }
        }
    }

    func keepAlive() async {
        try? await quote(["NOOP"], path: "/")
    }

    func list(_ path: String) async throws -> [RemoteFile] {
        let commands = listCommand.map { [$0] } ?? ["MLSD", "LIST -a", "LIST"]
        var lastError: Error = FSError.server("LIST")
        for cmd in commands {
            do {
                let data: Data = try await exec { h in
                    let cb = CurlCallbacks()
                    self.applyCommon(h, cb)
                    var out = Data()
                    cb.onWrite = { buf in out.append(contentsOf: buf); return true }
                    Curl.setString(h, CURLOPT_CUSTOMREQUEST, cmd)
                    try self.perform(h, url: self.url(path, directory: true), cb, path: path)
                    return out
                }
                listCommand = cmd
                let lines = FTPListParser.decodeLines(data, encoding: enc)
                return cmd == "MLSD"
                    ? FTPListParser.parseMLSD(lines, dir: path)
                    : FTPListParser.parseLIST(lines, dir: path)
            } catch {
                lastError = error
                // Only fall back when the command itself is unsupported (5xx "not understood"/"not implemented").
                let r = lastReply
                let unsupported = r.hasPrefix("500") || r.hasPrefix("501") || r.hasPrefix("502") || r.hasPrefix("504")
                if listCommand != nil || !unsupported { throw error }
            }
        }
        throw lastError
    }

    func stat(_ path: String) async throws -> RemoteFile? {
        let name = Path.name(path)
        let entries = try await list(Path.parent(path))
        return entries.first { $0.name == name }
    }

    /// FTP has no cheap way to look up one file, so read each parent folder once.
    func existing(_ paths: [String]) async throws -> [String: RemoteFile] {
        var found: [String: RemoteFile] = [:]
        for (parent, group) in Dictionary(grouping: paths, by: { Path.parent($0) }) {
            let entries = Dictionary(try await list(parent).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for p in group { found[p] = entries[Path.name(p)] }
        }
        return found
    }

    func makeDirectory(_ path: String) async throws { try await quote(["MKD \(path)"], path: path) }
    func removeFile(_ path: String) async throws { try await quote(["DELE \(path)"], path: path) }
    func removeDirectory(_ path: String) async throws { try await quote(["RMD \(path)"], path: path) }
    func rename(_ from: String, to: String) async throws { try await quote(["RNFR \(from)", "RNTO \(to)"], path: from) }
    func chmod(_ path: String, mode: UInt32) async throws {
        try await quote(["SITE CHMOD \(String(mode, radix: 8)) \(path)"], path: path)
    }

    func createFile(_ path: String) async throws {
        try await exec { h in
            let cb = CurlCallbacks()
            self.applyCommon(h, cb)
            cb.onRead = { _ in 0 }
            Curl.setLong(h, CURLOPT_UPLOAD, 1)
            Curl.setOff(h, CURLOPT_INFILESIZE_LARGE, 0)
            try self.perform(h, url: self.url(path), cb, path: path)
        }
    }

    func download(_ path: String, to local: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await exec { h in
            let out = try LocalFileSystem.openForWriting(local, offset: offset)
            defer { try? out.close() }
            let cb = CurlCallbacks()
            self.applyCommon(h, cb)
            var writeError: Error?
            cb.onWrite = { buf in
                do { try out.write(contentsOf: Data(buf)); return true } catch { writeError = error; return false }
            }
            cb.onProgress = { dl, _ in progress(offset + dl) }
            if offset > 0 { Curl.setOff(h, CURLOPT_RESUME_FROM_LARGE, offset) }
            do {
                try self.perform(h, url: self.url(path), cb, path: path)
            } catch {
                throw writeError ?? error
            }
        }
    }

    func upload(_ local: URL, to path: String, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await exec { h in
            let input = try FileHandle(forReadingFrom: local)
            defer { try? input.close() }
            let total = Int64((try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? NSNumber)??.int64Value ?? 0)
            try input.seek(toOffset: UInt64(offset))
            let cb = CurlCallbacks()
            self.applyCommon(h, cb)
            cb.onRead = { buf in
                guard let d = try? input.read(upToCount: buf.count) else { return -1 }
                d.copyBytes(to: buf.bindMemory(to: UInt8.self), count: d.count)
                return d.count
            }
            cb.onProgress = { _, ul in progress(offset + ul) }
            Curl.setLong(h, CURLOPT_UPLOAD, 1)
            Curl.setOff(h, CURLOPT_INFILESIZE_LARGE, total - offset)
            if offset > 0 { Curl.setLong(h, CURLOPT_APPEND, 1) }
            try self.perform(h, url: self.url(path), cb, path: path)
        }
    }

    /// Each needs its own connection, and servers often allow only a few per user.
    let maxParallelOperations = 3

    /// FTP can only do one thing per connection, so transfers get their own.
    func transferConnection() async throws -> FileSystem {
        let fs = FTPFileSystem(server: serverConfig, password: password, log: log)
        fs.homePath = homePath
        fs.listCommand = listCommand
        return fs
    }
}
