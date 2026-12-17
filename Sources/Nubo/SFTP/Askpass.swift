import Foundation

private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
        var off = 0
        while off < buf.count {
            let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
            if n <= 0 { return false }
            off += n
        }
        return true
    }
}

private func readExact(_ fd: Int32, _ count: Int) -> Data? {
    var out = Data(count: count)
    var off = 0
    let ok = out.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
        while off < count {
            let n = Darwin.read(fd, buf.baseAddress! + off, count - off)
            if n <= 0 { return false }
            off += n
        }
        return true
    }
    return ok ? out : nil
}

private func frame(_ s: String) -> Data {
    let body = Data(s.utf8)
    var len = UInt32(body.count).bigEndian
    var d = Data(bytes: &len, count: 4)
    d.append(body)
    return d
}

private func readFrame(_ fd: Int32) -> String? {
    guard let h = readExact(fd, 4) else { return nil }
    let len = Int(h.withUnsafeBytes { $0.load(as: UInt32.self) }.bigEndian)
    guard len < 1 << 20, let body = readExact(fd, len) else { return nil }
    return String(decoding: body, as: UTF8.self)
}

private func makeAddress(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for (i, b) in bytes.enumerated() { raw[i] = b }
        raw[bytes.count] = 0
    }
    return addr
}

/// Runs when this executable is launched by ssh as SSH_ASKPASS. Relays the prompt to the app.
enum AskpassHelper {
    static func run(socketPath: String, prompt: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = makeAddress(socketPath) else { return 1 }
        defer { Darwin.close(fd) }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok, writeAll(fd, frame(prompt)) else { return 1 }
        guard let status = readExact(fd, 1), status.first == 1, let answer = readFrame(fd) else { return 1 }
        FileHandle.standardOutput.write(Data((answer + "\n").utf8))
        return 0
    }
}

/// Unix-socket server inside the app that answers ssh prompts (passwords, passphrases, host keys).
final class AskpassServer {
    let socketPath: String
    private var listenFD: Int32 = -1
    private let handler: (String) -> String?

    init(handler: @escaping (String) -> String?) throws {
        self.handler = handler
        let dir = NSTemporaryDirectory()
        socketPath = (dir as NSString).appendingPathComponent("nubo-\(UUID().uuidString.prefix(8)).sock")
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = makeAddress(socketPath) else { throw FSError.server("askpass socket") }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard bound else { Darwin.close(fd); throw FSError.server("askpass bind") }
        chmod(socketPath, 0o600)
        listen(fd, 4)
        listenFD = fd
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "nubo.askpass"
        t.start()
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                defer { Darwin.close(c) }
                guard let self, let prompt = readFrame(c) else { return }
                if let answer = self.handler(prompt) {
                    _ = writeAll(c, Data([1])) && writeAll(c, frame(answer))
                } else {
                    _ = writeAll(c, Data([0]))
                }
            }
        }
    }

    func close() {
        if listenFD >= 0 {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
            listenFD = -1
        }
        unlink(socketPath)
    }

    deinit { close() }
}
