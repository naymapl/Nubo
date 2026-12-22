import Foundation

final class LocalFileSystem: FileSystem {
    static let shared = LocalFileSystem()

    let identity = "local"
    var displayName: String { L("This Mac") }
    let isLocal = true
    let log = ConnectionLog(title: "Local")
    var homePath: String { FileManager.default.homeDirectoryForCurrentUser.path }
    var server: Server? { nil }

    func connect() async throws {}
    func disconnect() {}

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]

    func list(_ path: String) async throws -> [RemoteFile] {
        try await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Self.keys, options: [])
            } catch {
                throw Self.map(error, path)
            }
            return urls.compactMap { Self.entry(for: $0) }
        }.value
    }

    static func entry(for url: URL) -> RemoteFile? {
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        let isLink = v.isSymbolicLink ?? false
        var isDir = v.isDirectory ?? false
        if isLink {
            var d: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &d) { isDir = d.boolValue }
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return RemoteFile(name: url.lastPathComponent,
                          path: url.path,
                          isDirectory: isDir,
                          isSymlink: isLink,
                          size: Int64(v.fileSize ?? 0),
                          modified: v.contentModificationDate,
                          permissions: (attrs?[.posixPermissions] as? NSNumber)?.uint32Value,
                          owner: attrs?[.ownerAccountName] as? String)
    }

    func stat(_ path: String) async throws -> RemoteFile? {
        guard FileManager.default.fileExists(atPath: path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil else { return nil }
        return Self.entry(for: URL(fileURLWithPath: path))
    }

    func makeDirectory(_ path: String) async throws {
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) }
        catch { throw Self.map(error, path) }
    }

    func createFile(_ path: String) async throws {
        guard FileManager.default.createFile(atPath: path, contents: Data()) else {
            throw FSError.permissionDenied(path)
        }
    }

    func removeFile(_ path: String) async throws {
        do { try FileManager.default.removeItem(atPath: path) } catch { throw Self.map(error, path) }
    }

    func removeDirectory(_ path: String) async throws {
        do { try FileManager.default.removeItem(atPath: path) } catch { throw Self.map(error, path) }
    }

    /// Moves to Trash instead of deleting permanently (used for local deletes from the UI).
    func trash(_ path: String) throws {
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }
        catch { throw Self.map(error, path) }
    }

    func rename(_ from: String, to: String) async throws {
        do { try FileManager.default.moveItem(atPath: from, toPath: to) } catch { throw Self.map(error, from) }
    }

    func chmod(_ path: String, mode: UInt32) async throws {
        do { try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: path) }
        catch { throw Self.map(error, path) }
    }

    func download(_ path: String, to local: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await Self.copy(from: URL(fileURLWithPath: path), to: local, offset: offset, progress: progress)
    }

    func upload(_ local: URL, to path: String, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await Self.copy(from: local, to: URL(fileURLWithPath: path), offset: offset, progress: progress)
    }

    func transferConnection() async throws -> FileSystem { self }
    let maxParallelOperations = 16

    static func copy(from src: URL, to dst: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await Task.detached(priority: .utility) {
            let input = try FileHandle(forReadingFrom: src)
            defer { try? input.close() }
            let output = try openForWriting(dst, offset: offset)
            defer { try? output.close() }
            try input.seek(toOffset: UInt64(offset))
            var pos = offset
            while true {
                guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                try output.write(contentsOf: chunk)
                pos += Int64(chunk.count)
                if !progress(pos) { throw FSError.cancelled }
            }
        }.value
    }

    /// Opens a local file for writing: truncates when offset == 0, otherwise appends at `offset`.
    static func openForWriting(_ url: URL, offset: Int64) throws -> FileHandle {
        let fm = FileManager.default
        if offset == 0 || !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil) else {
                throw FSError.permissionDenied(url.path)
            }
        }
        let h = try FileHandle(forWritingTo: url)
        if offset > 0 {
            try h.truncate(atOffset: UInt64(offset))
            try h.seek(toOffset: UInt64(offset))
        }
        return h
    }

    static func map(_ error: Error, _ path: String) -> Error {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return FSError.notFound(path)
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return FSError.permissionDenied(path)
            default: break
            }
        }
        return FSError.server(ns.localizedDescription)
    }
}
