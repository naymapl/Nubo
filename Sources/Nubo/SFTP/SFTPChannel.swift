import Foundation

/// One running `ssh -s host sftp` process speaking SFTP v3 over its stdin/stdout.
/// Requests are multiplexed by id, so many can be in flight at once.
final class SFTPChannel {
    private let process = Process()
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "nubo.sftp.write")
    private var buffer = Data()
    private var nextID: UInt32 = 1
    private var pending: [UInt32: CheckedContinuation<SFTPPacket, Error>] = [:]
    private var versionWaiter: CheckedContinuation<UInt32, Error>?
    private var closedError: Error?
    private var stderrBuffer = Data()
    private(set) var stderrLines: [String] = []
    let log: ConnectionLog
    var onClose: (() -> Void)?

    init(log: ConnectionLog) { self.log = log }

    var isAlive: Bool { lock.locked { closedError == nil } }

    func start(arguments: [String], environment: [String: String]) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        process.environment = environment
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
            } else {
                self?.consume(d)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self?.consumeStderr(d) }
        }
        process.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            // Give stderr a moment to flush so the error message is complete.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
                guard let self else { return }
                self.log.append("ssh exited (\(status))", .info)
                self.fail(FSError.disconnected(self.errorSummary()))
            }
        }
        log.append("ssh " + arguments.joined(separator: " "), .sent)
        try process.run()
    }

    func terminate() {
        fail(FSError.disconnected(L("Disconnected.")))
        if process.isRunning { process.terminate() }
    }

    /// Human-readable reason taken from ssh's stderr.
    func errorSummary() -> String {
        let lines = lock.locked { stderrLines }.filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
        let all = lines.joined(separator: "\n")
        if all.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return L("HOSTKEY_CHANGED")
        }
        if all.contains("Host key verification failed") {
            return L("Host key verification failed. The server's identity was not confirmed.")
        }
        if all.contains("Permission denied") {
            let detail = lines.last(where: { $0.contains("Permission denied") }) ?? lines.last ?? ""
            // "Permission denied (publickey,…)" without password/keyboard-interactive:
            // the server accepts SSH keys only.
            if let open = detail.range(of: "("), let close = detail.range(of: ")", range: open.upperBound..<detail.endIndex) {
                let methods = detail[open.upperBound..<close.lowerBound]
                if !methods.contains("password") && !methods.contains("keyboard-interactive") {
                    return L("This server accepts SSH key login only. Add your key to the server (e.g. in the hosting panel) and choose it in the server settings.") + "\n\n" + detail
                }
            }
            return L("Login failed: permission denied (wrong password or key).") + "\n\n" + detail
        }
        if all.contains("Could not resolve hostname") {
            return L("Unknown host name.") + "\n\n" + (lines.last ?? "")
        }
        if all.contains("Connection refused") {
            return L("Connection refused. Check the host and port.")
        }
        if all.contains("timed out") {
            return L("Connection timed out.")
        }
        return lines.suffix(3).joined(separator: "\n")
    }

    // MARK: - Handshake & requests

    func handshake() async throws -> UInt32 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt32, Error>) in
            let err: Error? = lock.locked {
                if let e = closedError { return e }
                versionWaiter = cont
                return nil
            }
            if let err { cont.resume(throwing: err); return }
            var body = SFTPWriter()
            body.u8(SFTPType.initPacket)
            body.u32(3)
            send(frame: body.data)
        }
    }

    func request(_ type: UInt8, _ build: (inout SFTPWriter) -> Void) async throws -> SFTPPacket {
        var body = SFTPWriter()
        body.u8(type)
        body.u32(0) // placeholder for id
        build(&body)
        let payload = body.data
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SFTPPacket, Error>) in
            lock.lock()
            if let e = closedError {
                lock.unlock()
                cont.resume(throwing: e)
                return
            }
            let id = nextID
            nextID &+= 1
            if nextID == 0 { nextID = 1 }
            pending[id] = cont
            lock.unlock()
            var data = payload
            withUnsafeBytes(of: id.bigEndian) { idBytes in
                data.replaceSubrange(1..<5, with: idBytes)
            }
            send(frame: data)
        }
    }

    private func send(frame body: Data) {
        var frame = SFTPWriter()
        frame.u32(UInt32(body.count))
        frame.data.append(body)
        let data = frame.data
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.inPipe.fileHandleForWriting.write(contentsOf: data)
            } catch {
                self.fail(FSError.disconnected(self.errorSummary()))
            }
        }
    }

    // MARK: - Reading

    private func consume(_ d: Data) {
        var ready: [(CheckedContinuation<SFTPPacket, Error>, SFTPPacket)] = []
        var version: (CheckedContinuation<UInt32, Error>, UInt32)?
        var protocolError = false

        lock.lock()
        buffer.append(d)
        while buffer.count >= 4 {
            let b = buffer.startIndex
            let len = Int(UInt32(buffer[b]) << 24 | UInt32(buffer[b + 1]) << 16 | UInt32(buffer[b + 2]) << 8 | UInt32(buffer[b + 3]))
            if len < 1 || len > 8 * 1024 * 1024 { protocolError = true; break }
            guard buffer.count >= 4 + len else { break }
            let packet = buffer.subdata(in: b + 4 ..< b + 4 + len)
            buffer = buffer.subdata(in: b + 4 + len ..< buffer.endIndex)
            let type = packet[0]
            if type == SFTPType.version {
                var r = SFTPReader(packet, pos: 1)
                let v = (try? r.u32()) ?? 3
                if let w = versionWaiter { version = (w, v); versionWaiter = nil }
                continue
            }
            guard packet.count >= 5 else { protocolError = true; break }
            var r = SFTPReader(packet, pos: 1)
            let id = (try? r.u32()) ?? 0
            if let cont = pending.removeValue(forKey: id) {
                ready.append((cont, SFTPPacket(type: type, id: id, payload: packet.subdata(in: 5..<packet.count))))
            }
        }
        lock.unlock()

        if let (w, v) = version { w.resume(returning: v) }
        for (c, p) in ready { c.resume(returning: p) }
        if protocolError {
            fail(FSError.server(L("The server sent unexpected data. A login script (e.g. .bashrc) printing text can break SFTP.")))
            if process.isRunning { process.terminate() }
        }
    }

    private func consumeStderr(_ d: Data) {
        let lines: [String] = lock.locked {
            stderrBuffer.append(d)
            var out: [String] = []
            while let nl = stderrBuffer.firstIndex(of: 0x0A) {
                let line = String(decoding: stderrBuffer[stderrBuffer.startIndex..<nl], as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                stderrBuffer = stderrBuffer.subdata(in: nl + 1 ..< stderrBuffer.endIndex)
                out.append(line)
            }
            stderrLines.append(contentsOf: out)
            if stderrLines.count > 200 { stderrLines.removeFirst(stderrLines.count - 200) }
            return out
        }
        for l in lines { log.append(l, .received) }
    }

    private func fail(_ error: Error) {
        let (conts, waiter, first): ([CheckedContinuation<SFTPPacket, Error>], CheckedContinuation<UInt32, Error>?, Bool) = lock.locked {
            let first = closedError == nil
            if first { closedError = error }
            let c = Array(pending.values)
            pending.removeAll()
            let w = versionWaiter
            versionWaiter = nil
            return (c, w, first)
        }
        let err = lock.locked { closedError ?? error }
        waiter?.resume(throwing: err)
        for c in conts { c.resume(throwing: err) }
        if first { onClose?() }
    }
}
