import AppKit
import Combine

enum SortKey: String { case name, size, modified, permissions, owner }

private final class WeakPane { weak var pane: PaneModel?; init(_ p: PaneModel) { pane = p } }

@MainActor
final class PaneModel: ObservableObject, Identifiable {
    let id = UUID()
    private static var registry: [UUID: WeakPane] = [:]
    static func pane(_ id: UUID) -> PaneModel? { registry[id]?.pane }

    @Published private(set) var fs: FileSystem = LocalFileSystem.shared
    @Published private(set) var path: String
    @Published private(set) var files: [RemoteFile] = []
    @Published private(set) var visible: [RemoteFile] = []
    @Published private(set) var listVersion = 0
    @Published var selection: Set<String> = []
    /// Selected entries, including ones inside expanded folders.
    @Published var selectedItems: [RemoteFile] = []
    /// When true the pane shows the server list instead of files.
    @Published var showingServers = false
    /// Entries most recently dragged out of this pane, by path.
    var dragCache: [String: RemoteFile] = [:]
    /// The last choice is remembered: new windows and the next launch start with it.
    @Published var showHidden: Bool {
        didSet {
            UserDefaults.standard.set(showHidden, forKey: "showHiddenFiles")
            recompute()
        }
    }
    @Published var filter = "" { didSet { recompute() } }
    @Published var sortKey: SortKey = .name { didSet { recompute() } }
    @Published var ascending = true { didSet { recompute() } }
    @Published private(set) var isLoading = false
    @Published private(set) var isConnecting = false
    @Published var errorMessage: String?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Selection to apply after the next reload (e.g. a newly created folder).
    var pendingSelection: Set<String>?

    weak var browser: BrowserModel?
    private var back: [String] = []
    private var forward: [String] = []
    private var keepAlive: Timer?
    private var loadToken = 0
    private var observer: NSObjectProtocol?

    init(path: String? = nil) {
        self.path = path ?? FileManager.default.homeDirectoryForCurrentUser.path
        self.showHidden = UserDefaults.standard.bool(forKey: "showHiddenFiles")
        Self.registry[id] = WeakPane(self)
        observer = NotificationCenter.default.addObserver(forName: .nuboDirectoryChanged, object: nil, queue: .main) { [weak self] n in
            guard let identity = n.userInfo?["identity"] as? String, let p = n.userInfo?["path"] as? String else { return }
            MainActor.assumeIsolated {
                guard let self, self.fs.identity == identity else { return }
                if p == self.path || p.hasPrefix(self.path + "/") || self.path.hasPrefix(p + "/") || p == Path.parent(self.path) || Path.parent(p) == self.path {
                    Task { await self.refresh() }
                }
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var isRemote: Bool { !fs.isLocal }
    var server: Server? { fs.server }
    var title: String { fs.displayName }
    var isActive: Bool { browser?.activePaneID == id }

    var selectedFiles: [RemoteFile] { selectedItems }

    // MARK: Listing

    func recompute() {
        visible = arrange(files, applyFilter: true)
        listVersion += 1
    }

    /// Hidden-file filter, optional name filter and sorting (folders first).
    func arrange(_ input: [RemoteFile], applyFilter: Bool = false) -> [RemoteFile] {
        var list = input
        if !showHidden { list = list.filter { !$0.isHidden } }
        let q = filter.trimmingCharacters(in: .whitespaces)
        if applyFilter && !q.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        let key = sortKey, asc = ascending
        list.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let r: ComparisonResult
            switch key {
            case .name: r = a.name.localizedStandardCompare(b.name)
            case .size: r = a.size == b.size ? a.name.localizedStandardCompare(b.name) : (a.size < b.size ? .orderedAscending : .orderedDescending)
            case .modified:
                let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
                r = da == db ? .orderedSame : (da < db ? .orderedAscending : .orderedDescending)
            case .permissions: r = (a.permissions ?? 0) == (b.permissions ?? 0) ? .orderedSame : ((a.permissions ?? 0) < (b.permissions ?? 0) ? .orderedAscending : .orderedDescending)
            case .owner: r = (a.owner ?? "").localizedStandardCompare(b.owner ?? "")
            }
            return asc ? r == .orderedAscending : r == .orderedDescending
        }
        return list
    }

    /// Quick-jump locations shown above the file list.
    func navigate(to newPath: String, record: Bool = true, revealFiles: Bool = true) async {
        let target = fs.isLocal ? (newPath as NSString).expandingTildeInPath : newPath
        loadToken += 1
        let token = loadToken
        isLoading = true
        errorMessage = nil
        do {
            let list = try await fs.list(target)
            guard token == loadToken else { return }
            if record && target != path {
                back.append(path)
                forward.removeAll()
            }
            let changedDir = target != path
            if revealFiles { showingServers = false }
            path = target
            files = list
            if changedDir { selection = []; selectedItems = []; filter = "" }
            if let p = pendingSelection { selection = p; pendingSelection = nil }
            else { selection = selection.filter { s in list.contains { $0.path == s } } }
            recompute()
        } catch {
            guard token == loadToken else { return }
            errorMessage = error.localizedDescription
            if case FSError.disconnected = error { handleDisconnect() }
        }
        isLoading = false
        canGoBack = !back.isEmpty
        canGoForward = !forward.isEmpty
    }

    func refresh() async { await navigate(to: path, record: false, revealFiles: false) }

    func goUp() {
        guard path != "/" else { return }
        let child = path
        pendingSelection = [child]
        Task { await navigate(to: Path.parent(path)) }
    }

    func goBack() {
        guard let p = back.popLast() else { return }
        forward.append(path)
        Task { await navigate(to: p, record: false) }
    }

    func goForward() {
        guard let p = forward.popLast() else { return }
        back.append(path)
        Task { await navigate(to: p, record: false) }
    }

    /// Ancestors of the current path, from the root down.
    var ancestors: [String] {
        var out: [String] = []
        var p = path
        while true {
            out.insert(p, at: 0)
            if p == "/" || p.isEmpty { break }
            p = Path.parent(p)
        }
        return out
    }

    // MARK: Connection

    func connect(_ server: Server, password: String? = nil) async {
        disconnect(silently: true)
        isConnecting = true
        errorMessage = nil
        var pw = password
        var attempt = 0
        while true {
            attempt += 1
            let newFS: FileSystem
            if server.proto == .sftp {
                newFS = SFTPFileSystem(server: server, password: pw)
            } else {
                if pw == nil { pw = Keychain.get(account: Keychain.serverAccount(server.id)) }
                if pw == nil && !server.user.isEmpty && server.user != "anonymous" {
                    guard let (entered, save) = Prompts.secret(title: LF("Password for %@", server.displayName),
                                                               message: server.subtitle,
                                                               saveLabel: L("Remember in Keychain")) else {
                        isConnecting = false
                        await stayOnServerList()
                        return
                    }
                    pw = entered
                    if save { Keychain.set(entered, account: Keychain.serverAccount(server.id)) }
                }
                newFS = FTPFileSystem(server: server, password: pw ?? "")
            }
            do {
                try await newFS.connect()
                fs = newFS
                back.removeAll(); forward.removeAll()
                path = ""
                let start = server.remotePath.isEmpty ? newFS.homePath : server.remotePath
                await navigate(to: start, record: false)
                if errorMessage != nil && start != newFS.homePath {
                    await navigate(to: newFS.homePath, record: false)
                }
                startKeepAlive()
                if !server.localPath.isEmpty, let other = browser?.other(of: self), other.fs.isLocal {
                    await other.navigate(to: server.localPath)
                }
                break
            } catch FSError.authFailed(let msg) where server.proto.isFTP && attempt < 4 {
                newFS.disconnect()
                guard let (entered, save) = Prompts.secret(title: LF("Password for %@", server.displayName),
                                                           message: L("The password was not accepted. Try again.") + "\n\n" + msg,
                                                           saveLabel: L("Remember in Keychain")) else {
                    isConnecting = false
                    await stayOnServerList()
                    return
                }
                pw = entered
                if save { Keychain.set(entered, account: Keychain.serverAccount(server.id)) }
            } catch {
                newFS.disconnect()
                isConnecting = false
                if !error.isCancellation {
                    errorMessage = error.localizedDescription
                    Prompts.error(LF("Could not connect to %@", server.displayName), error)
                }
                await stayOnServerList()
                return
            }
        }
        isConnecting = false
        browser?.objectWillChange.send()
    }

    /// After a failed or cancelled connection: keep the server list on screen instead of local files.
    private func stayOnServerList() async {
        showingServers = true
        browser?.activePaneID = id
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) || !isDir.boolValue {
            await navigate(to: FileManager.default.homeDirectoryForCurrentUser.path, record: false, revealFiles: false)
        }
        browser?.objectWillChange.send()
    }

    func showServers() {
        showingServers = true
        browser?.activePaneID = id
    }

    func disconnect(silently: Bool = false) {
        keepAlive?.invalidate()
        keepAlive = nil
        guard !fs.isLocal else { if !silently { showingServers = false }; return }
        let old = fs
        old.disconnect()
        old.log.append(L("Disconnected."), .info)
        fs = LocalFileSystem.shared
        files = []
        recompute()
        if !silently {
            back.removeAll(); forward.removeAll()
            showingServers = true
            Task { await navigate(to: FileManager.default.homeDirectoryForCurrentUser.path, record: false, revealFiles: false) }
        }
        browser?.objectWillChange.send()
    }

    private func handleDisconnect() {
        // SFTP reconnects automatically; for FTP curl re-establishes on the next request.
    }

    private func startKeepAlive() {
        keepAlive?.invalidate()
        guard fs.server?.proto.isFTP == true else { return }
        keepAlive = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.fs.isLocal else { return }
                let fs = self.fs
                Task { await fs.keepAlive() }
            }
        }
    }

    // MARK: Actions

    func open(_ file: RemoteFile) {
        if file.isDirectory {
            Task { await navigate(to: file.path) }
        } else if fs.isLocal {
            NSWorkspace.shared.open(URL(fileURLWithPath: file.path))
        } else if let other = browser?.other(of: self), other.fs.isLocal {
            TransferManager.shared.enqueue([file], from: fs, to: other.fs, destDir: other.path)
        } else {
            Task { await EditManager.shared.edit(file, in: fs, with: nil) }
        }
    }

    func transferSelectionToOtherPane() {
        guard let other = browser?.other(of: self) else { return }
        let items = selectedFiles
        guard !items.isEmpty else { return }
        if other.fs.identity == fs.identity && other.path == path {
            Prompts.message(L("Nothing to do"), L("Both panes show the same folder."))
            return
        }
        TransferManager.shared.enqueue(items, from: fs, to: other.fs, destDir: other.path)
    }

    func receive(_ items: [RemoteFile], from source: FileSystem, into dir: String) {
        TransferManager.shared.enqueue(items, from: source, to: fs, destDir: dir)
    }

    func receiveLocal(_ urls: [URL], into dir: String) {
        let items = urls.compactMap { LocalFileSystem.entry(for: $0) }
        TransferManager.shared.enqueue(items, from: LocalFileSystem.shared, to: fs, destDir: dir)
    }

    func move(_ items: [RemoteFile], into dir: String) {
        Task {
            do {
                for f in items where f.path != dir && !dir.hasPrefix(f.path + "/") {
                    try await fs.rename(f.path, to: Path.join(dir, f.name))
                }
            } catch {
                Prompts.error(L("Move failed"), error)
            }
            await refresh()
        }
    }

    func newFolder() {
        guard let name = Prompts.text(L("New folder"), L("Name of the new folder:"), value: L("untitled folder"), ok: L("Create")) else { return }
        let p = Path.join(path, name)
        Task {
            do {
                try await fs.makeDirectory(p)
                pendingSelection = [p]
            } catch { Prompts.error(L("Could not create folder"), error) }
            await refresh()
        }
    }

    func newFile() {
        guard let name = Prompts.text(L("New file"), L("Name of the new file:"), value: L("untitled.txt"), ok: L("Create")) else { return }
        let p = Path.join(path, name)
        Task {
            do {
                if await fs.fileExists(p) { throw FSError.server(LF("“%@” already exists.", name)) }
                try await fs.createFile(p)
                pendingSelection = [p]
            } catch { Prompts.error(L("Could not create file"), error) }
            await refresh()
        }
    }

    /// Set by the file list: edits the name in place. Returns false when the row is not on screen.
    var inlineRename: ((RemoteFile) -> Bool)?

    func rename(_ file: RemoteFile) {
        if inlineRename?(file) == true { return }
        guard let name = Prompts.text(L("Rename"), LF("New name for “%@”:", file.name), value: file.name, ok: L("Rename")),
              name != file.name else { return }
        rename(file, to: name)
    }

    func rename(_ file: RemoteFile, to name: String) {
        let target = Path.join(Path.parent(file.path), name)
        Task {
            do {
                if await fs.fileExists(target) { throw FSError.server(LF("“%@” already exists.", name)) }
                try await fs.rename(file.path, to: target)
                pendingSelection = [target]
            } catch { Prompts.error(L("Rename failed"), error) }
            await refresh()
        }
    }

    func delete(_ items: [RemoteFile]) {
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "“\(items[0].name)”" : LF("%d items", items.count)
        if fs.isLocal {
            guard Prompts.confirm(LF("Move %@ to the Trash?", what), L("You can restore it from the Trash."), ok: L("Move to Trash")) else { return }
            do {
                for f in items { try LocalFileSystem.shared.trash(f.path) }
            } catch { Prompts.error(L("Delete failed"), error) }
            Task { await refresh() }
            return
        }
        let hasFolders = items.contains { $0.isDirectory && !$0.isSymlink }
        guard Prompts.confirm(LF("Delete %@ from the server?", what),
                              (hasFolders ? L("Folders are deleted with all their contents. ") : "") + L("This cannot be undone."),
                              ok: L("Delete"), destructive: true) else { return }
        isLoading = true
        Task {
            do {
                for f in items { try await fs.removeRecursively(f) }
            } catch { Prompts.error(L("Delete failed"), error) }
            await refresh()
        }
    }

    func applyPermissions(_ items: [RemoteFile], mode: UInt32, recursive: Bool) {
        isLoading = true
        Task {
            do {
                for f in items {
                    if recursive && f.isDirectory {
                        for (_, entry) in try await fs.walk(f) { try await fs.chmod(entry.path, mode: mode) }
                    } else {
                        try await fs.chmod(f.path, mode: mode)
                    }
                }
            } catch { Prompts.error(L("Could not change permissions"), error) }
            await refresh()
        }
    }

    func copyPaths(_ items: [RemoteFile], asURL: Bool) {
        let text = items.map { f -> String in
            if asURL {
                if let s = fs.server { return s.url(for: f.path) }
                return URL(fileURLWithPath: f.path).absoluteString
            }
            return f.path
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func revealInFinder(_ items: [RemoteFile]) {
        guard fs.isLocal else { return }
        NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
    }

    func edit(_ file: RemoteFile, with app: URL?) {
        Task { await EditManager.shared.edit(file, in: fs, with: app) }
    }

    func quickLook(_ items: [RemoteFile]) {
        QuickLookController.shared.toggle(items, in: fs)
    }
}
