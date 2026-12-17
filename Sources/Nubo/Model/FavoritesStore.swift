import Foundation
import Combine

@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published var servers: [Server] = [] { didSet { save() } }
    @Published private(set) var sshHosts: [Server] = []
    /// Last successful connection per server (local to this Mac).
    @Published private(set) var lastConnected: [UUID: Date] = {
        let raw = UserDefaults.standard.dictionary(forKey: "lastConnected") as? [String: Double] ?? [:]
        var out: [UUID: Date] = [:]
        for (k, v) in raw { if let id = UUID(uuidString: k) { out[id] = Date(timeIntervalSince1970: v) } }
        return out
    }()

    func markConnected(_ id: UUID) {
        lastConnected[id] = Date()
        var raw: [String: Double] = [:]
        for (k, v) in lastConnected { raw[k.uuidString] = v.timeIntervalSince1970 }
        UserDefaults.standard.set(raw, forKey: "lastConnected")
    }

    /// A first word shared by at least two favourite names (e.g. a hosting provider),
    /// shown as a small label instead of repeating it in every title.
    var commonPrefix: String? {
        var counts: [String: Int] = [:]
        for s in servers {
            let parts = s.name.split(separator: " ", maxSplits: 1)
            if parts.count == 2 { counts[String(parts[0]), default: 0] += 1 }
        }
        return counts.filter { $0.value >= 2 }.max { $0.value < $1.value }?.key
    }

    /// (title, provider) for display.
    func titleParts(_ s: Server) -> (String, String?) {
        if let p = commonPrefix, s.name.hasPrefix(p + " ") {
            let rest = String(s.name.dropFirst(p.count + 1)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (rest, p) }
        }
        return (s.displayName, nil)
    }

    // MARK: - Storage (local or iCloud Drive)

    static let syncDefaultsKey = "iCloudSync"

    private let localURL: URL = AppInfo.supportDirectory.appendingPathComponent("favorites.json")

    /// iCloud Drive root, if iCloud Drive is turned on for this Mac.
    static var iCloudDriveURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
    }

    static var cloudFileURL: URL? {
        iCloudDriveURL?.appendingPathComponent(AppInfo.name, isDirectory: true).appendingPathComponent("servers.json")
    }

    @Published private(set) var syncEnabled = UserDefaults.standard.bool(forKey: FavoritesStore.syncDefaultsKey)
    @Published private(set) var lastSync: Date?

    private var fileURL: URL {
        if syncEnabled, let cloud = Self.cloudFileURL { return cloud }
        return localURL
    }

    private var loading = false
    private var knownCloudStamp: Date?
    private var watchTimer: Timer?

    init() {
        loading = true
        servers = Self.read(fileURL) ?? (syncEnabled ? Self.read(localURL) ?? [] : [])
        loading = false
        reloadSSHConfig()
        if syncEnabled { startWatching() }
    }

    private static func read(_ url: URL) -> [Server]? {
        var result: [Server]?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
            if let data = try? Data(contentsOf: u) { result = try? JSONDecoder().decode([Server].self, from: data) }
        }
        return result
    }

    private static func write(_ servers: [Server], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(servers)
        var err: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &err) { u in
            do { try data.write(to: u, options: .atomic) } catch { writeError = error }
        }
        if let e = err ?? writeError { throw e }
    }

    private static func stamp(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Turns iCloud Drive sync on: merges this Mac's list into the shared file.
    func enableSync() throws {
        guard let cloud = Self.cloudFileURL else {
            throw FSError.server(L("iCloud Drive is turned off on this Mac. Turn it on in System Settings → Apple Account → iCloud."))
        }
        let theirs = Self.read(cloud) ?? []
        var merged = theirs
        for s in servers where !merged.contains(where: { $0.id == s.id }) { merged.append(s) }
        try Self.write(merged, to: cloud)
        UserDefaults.standard.set(true, forKey: Self.syncDefaultsKey)
        syncEnabled = true
        knownCloudStamp = Self.stamp(cloud)
        lastSync = Date()
        loading = true
        servers = merged
        loading = false
        startWatching()
    }

    /// Turns sync off: keeps the current list as this Mac's local copy.
    func disableSync() {
        watchTimer?.invalidate()
        watchTimer = nil
        try? Self.write(servers, to: localURL)
        UserDefaults.standard.set(false, forKey: Self.syncDefaultsKey)
        syncEnabled = false
        lastSync = nil
    }

    private func startWatching() {
        knownCloudStamp = Self.stamp(fileURL)
        lastSync = Date()
        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkCloud() }
        }
    }

    private func checkCloud() {
        guard syncEnabled, let cloud = Self.cloudFileURL else { return }
        // Ask iCloud to fetch the file if only a placeholder is present.
        try? FileManager.default.startDownloadingUbiquitousItem(at: cloud)
        let stamp = Self.stamp(cloud)
        guard stamp != knownCloudStamp, let list = Self.read(cloud) else { return }
        knownCloudStamp = stamp
        lastSync = Date()
        if list != servers {
            loading = true
            servers = list
            loading = false
        }
    }

    func reloadSSHConfig() {
        sshHosts = SSHConfig.hostAliases().map { alias in
            var s = Server()
            s.name = alias
            s.host = alias
            s.proto = .sftp
            s.fromSSHConfig = true
            s.id = UUID(uuidString: SSHConfig.stableUUID(for: alias)) ?? UUID()
            return s
        }
    }

    func server(id: UUID) -> Server? {
        servers.first { $0.id == id } ?? sshHosts.first { $0.id == id }
    }

    func upsert(_ server: Server) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            servers[i] = server
        } else {
            servers.append(server)
        }
    }

    func delete(_ server: Server) {
        servers.removeAll { $0.id == server.id }
        Keychain.delete(account: Keychain.serverAccount(server.id))
    }

    @discardableResult
    func duplicate(_ server: Server) -> Server {
        var copy = server
        copy.id = UUID()
        copy.name = server.displayName + " " + L("copy")
        if let pw = Keychain.get(account: Keychain.serverAccount(server.id)) {
            Keychain.set(pw, account: Keychain.serverAccount(copy.id))
        }
        copy.color = server.colorIndex
        // Place the copy right after the original.
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            servers.insert(copy, at: i + 1)
        } else {
            servers.append(copy)
        }
        return copy
    }

    func filtered(_ query: String) -> [Server] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let sorted = servers.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        guard !q.isEmpty else { return sorted }
        return sorted.filter { matches($0, q) }
    }

    func filteredSSHHosts(_ query: String) -> [Server] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sshHosts }
        return sshHosts.filter { matches($0, q) }
    }

    private func matches(_ s: Server, _ q: String) -> Bool {
        [s.name, s.host, s.user, s.remotePath, s.proto.shortTitle].contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private func save() {
        guard !loading else { return }
        let url = fileURL
        do {
            try Self.write(servers, to: url)
            if syncEnabled { knownCloudStamp = Self.stamp(url); lastSync = Date() }
        } catch {
            NSLog("Nubo: could not save servers: \(error)")
        }
    }
}
