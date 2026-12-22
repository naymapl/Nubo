import Foundation

struct RemoteFile: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var isDirectory: Bool
    var isSymlink: Bool = false
    var size: Int64 = 0
    var modified: Date? = nil
    var permissions: UInt32? = nil
    var owner: String? = nil

    var isHidden: Bool { name.hasPrefix(".") }
}

enum FSError: LocalizedError {
    case cancelled
    case disconnected(String)
    case authFailed(String)
    case notFound(String)
    case permissionDenied(String)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return L("Operation cancelled.")
        case .disconnected(let m): return m.isEmpty ? L("Connection closed.") : m
        case .authFailed(let m): return m.isEmpty ? L("Login failed.") : m
        case .notFound(let p): return LF("No such file or folder: %@", p)
        case .permissionDenied(let p): return LF("Permission denied: %@", p)
        case .server(let m): return m
        }
    }

    var isCancelled: Bool { if case .cancelled = self { return true }; return false }
}

extension Error {
    var isDisconnect: Bool {
        if case .disconnected? = self as? FSError { return true }
        return false
    }

    var isCancellation: Bool {
        if let e = self as? FSError, e.isCancelled { return true }
        if (self as? URLError)?.code == .cancelled { return true }
        return self is CancellationError
    }
}

/// Progress reporter: receives the absolute byte position in the file; return false to abort.
typealias ProgressHandler = (Int64) -> Bool

protocol FileSystem: AnyObject {
    /// Stable key used to match panes showing the same server/location.
    var identity: String { get }
    var displayName: String { get }
    var isLocal: Bool { get }
    var log: ConnectionLog { get }
    var homePath: String { get }
    var server: Server? { get }

    func connect() async throws
    func disconnect()
    func list(_ path: String) async throws -> [RemoteFile]
    func stat(_ path: String) async throws -> RemoteFile?
    func makeDirectory(_ path: String) async throws
    func createFile(_ path: String) async throws
    func removeFile(_ path: String) async throws
    func removeDirectory(_ path: String) async throws
    func rename(_ from: String, to: String) async throws
    func chmod(_ path: String, mode: UInt32) async throws
    /// Copies remote `path` into local file `local`, starting at `offset` (resume).
    func download(_ path: String, to local: URL, offset: Int64, progress: @escaping ProgressHandler) async throws
    /// Copies local file into remote `path`, starting at `offset` (resume).
    func upload(_ local: URL, to path: String, offset: Int64, progress: @escaping ProgressHandler) async throws
    /// A connection suitable for a long transfer (may be self, or a new one).
    func transferConnection() async throws -> FileSystem
    /// Called when a transfer connection obtained above is no longer needed.
    func releaseTransferConnection(_ fs: FileSystem)
    func keepAlive() async
    /// How many files one job may process at the same time.
    var maxParallelOperations: Int { get }
    /// Looks up several paths at once; paths that do not exist are left out.
    func existing(_ paths: [String]) async throws -> [String: RemoteFile]
}

/// Runs `body` for every element, at most `limit` at a time; stops at the first error.
/// `body` also gets a slot number (0..<limit) that no other running call has.
func forEachParallel<T>(_ items: [T], limit: Int, _ body: @escaping (T, Int) async throws -> Void) async throws {
    try await withThrowingTaskGroup(of: Int.self) { group in
        var free = Array(0..<max(1, limit))
        for item in items {
            let slot: Int
            if let s = free.popLast() { slot = s } else { slot = try await group.next()! }
            group.addTask {
                try await body(item, slot)
                return slot
            }
        }
        try await group.waitForAll()
    }
}

extension FileSystem {
    func releaseTransferConnection(_ fs: FileSystem) {
        if fs !== self { fs.disconnect() }
    }

    func keepAlive() async {}

    func existing(_ paths: [String]) async throws -> [String: RemoteFile] {
        let lock = NSLock()
        var found: [String: RemoteFile] = [:]
        try await forEachParallel(paths, limit: isLocal ? 4 : 32) { path, _ in
            if let f = try await self.stat(path) { lock.locked { found[path] = f } }
        }
        return found
    }

    /// Recursively enumerates a folder. Returns (path relative to `file`'s parent, entry) pairs, folders before their contents.
    func walk(_ file: RemoteFile, relative: String = "", depth: Int = 0) async throws -> [(String, RemoteFile)] {
        let rel = relative.isEmpty ? file.name : relative + "/" + file.name
        var out: [(String, RemoteFile)] = [(rel, file)]
        if file.isDirectory {
            // Guard against symlink loops.
            if depth > 40 { throw FSError.server(LF("Folder nesting too deep: %@", file.path)) }
            for child in try await list(file.path).sorted(by: { $0.name < $1.name }) {
                try Task.checkCancellation()
                out += try await walk(child, relative: rel, depth: depth + 1)
            }
        }
        return out
    }

    /// Like `walk`, but lists several folders at once (level by level) and reports
    /// progress as (files found, bytes found). Result order: parents before children.
    /// With `followLinks: false` links to folders are listed but never entered (required for deleting).
    func walkFast(_ root: RemoteFile, maxParallel: Int = 16, followLinks: Bool = true,
                  progress: @escaping @Sendable (Int, Int64) async -> Bool) async throws -> [(String, RemoteFile)] {
        var out: [(String, RemoteFile)] = [(root.name, root)]
        guard root.isDirectory && (followLinks || !root.isSymlink) else { return out }
        var files = 0
        var bytes: Int64 = 0
        var level: [(String, RemoteFile)] = [(root.name, root)]
        var depth = 0
        while !level.isEmpty {
            if depth > 40 { throw FSError.server(LF("Folder nesting too deep: %@", root.path)) }
            var results = [[RemoteFile]](repeating: [], count: level.count)
            try await withThrowingTaskGroup(of: (Int, [RemoteFile]).self) { group in
                var next = 0
                func add() {
                    let i = next; next += 1
                    let path = level[i].1.path
                    group.addTask { (i, try await self.list(path)) }
                }
                while next < min(maxParallel, level.count) { add() }
                while let (i, children) = try await group.next() {
                    try Task.checkCancellation()
                    results[i] = children.sorted { $0.name < $1.name }
                    for c in children where !c.isDirectory { files += 1; bytes += c.size }
                    if await !progress(files, bytes) {
                        group.cancelAll()
                        throw FSError.cancelled
                    }
                    if next < level.count { add() }
                }
            }
            var nextLevel: [(String, RemoteFile)] = []
            for (i, (rel, _)) in level.enumerated() {
                for c in results[i] {
                    let entry = (rel + "/" + c.name, c)
                    out.append(entry)
                    if c.isDirectory && (followLinks || !c.isSymlink) { nextLevel.append(entry) }
                }
            }
            level = nextLevel
            depth += 1
        }
        return out
    }

    func fileExists(_ path: String) async -> Bool {
        ((try? await stat(path)) ?? nil) != nil
    }
}

extension Notification.Name {
    /// userInfo: ["identity": String, "path": String]
    static let nuboDirectoryChanged = Notification.Name("NuboDirectoryChanged")
}

@MainActor
func postDirectoryChanged(_ fs: FileSystem, _ path: String) {
    NotificationCenter.default.post(name: .nuboDirectoryChanged, object: nil,
                                    userInfo: ["identity": fs.identity, "path": path])
}
