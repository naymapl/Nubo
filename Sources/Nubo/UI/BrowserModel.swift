import SwiftUI

struct ServerEditorRequest: Identifiable {
    enum Mode { case new, edit, quick }
    let id = UUID()
    var mode: Mode
    var server: Server
    var targetPane: UUID?
}

struct PermissionsRequest: Identifiable {
    let id = UUID()
    let paneID: UUID
    let files: [RemoteFile]
}

struct LogRequest: Identifiable {
    let id = UUID()
    let log: ConnectionLog
}

@MainActor
final class BrowserModel: ObservableObject {
    let left = PaneModel()
    let right = PaneModel()
    @Published var activePaneID: UUID
    @Published var showTransfers = false
    @Published var editorRequest: ServerEditorRequest?
    @Published var permissionsRequest: PermissionsRequest?
    @Published var logRequest: LogRequest?

    init() {
        activePaneID = right.id
        left.browser = self
        right.browser = self
        Task {
            await left.navigate(to: left.path, record: false, revealFiles: false)
            await right.navigate(to: right.path, record: false, revealFiles: false)
        }
    }

    var active: PaneModel { activePaneID == left.id ? left : right }
    func other(of pane: PaneModel) -> PaneModel { pane.id == left.id ? right : left }
    func pane(_ id: UUID?) -> PaneModel? { id == left.id ? left : (id == right.id ? right : nil) }

    var title: String {
        if right.isRemote { return right.title }
        if left.isRemote { return left.title }
        return AppInfo.name
    }

    var subtitle: String {
        let remote = right.isRemote ? right : (left.isRemote ? left : nil)
        guard let remote else { return "" }
        return remote.path
    }

    /// Default target for new connections: the right pane, unless only the left one is free.
    func connect(_ server: Server, in pane: PaneModel? = nil, password: String? = nil) {
        let target = pane ?? (active.showingServers ? active : (left.showingServers ? left : (right.isRemote && !left.isRemote ? left : right)))
        activePaneID = target.id
        Task {
            await target.connect(server, password: password)
            if target.isRemote, target.server?.id == server.id {
                FavoritesStore.shared.markConnected(server.id)
            }
        }
    }

    func quickConnect(in pane: PaneModel? = nil) {
        editorRequest = ServerEditorRequest(mode: .quick, server: Server(), targetPane: pane?.id)
    }

    func newFavorite() {
        editorRequest = ServerEditorRequest(mode: .new, server: Server(), targetPane: nil)
    }

    func editFavorite(_ s: Server) {
        editorRequest = ServerEditorRequest(mode: .edit, server: s, targetPane: nil)
    }

    func showPermissions(for pane: PaneModel, files: [RemoteFile]) {
        guard !files.isEmpty else { return }
        permissionsRequest = PermissionsRequest(paneID: pane.id, files: files)
    }

    func showLog(for pane: PaneModel? = nil) {
        logRequest = LogRequest(log: (pane ?? active).fs.log)
    }

    func disconnectAll() {
        left.disconnect(silently: true)
        right.disconnect(silently: true)
    }
}
