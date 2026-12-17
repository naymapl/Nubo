import AppKit
import Quartz

@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookController()
    private(set) var urls: [URL] = []
    private let cacheDir = AppInfo.tempDirectory("Preview")
    static let maxRemoteSize: Int64 = 200 * 1024 * 1024

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { urls[index] as NSURL }
    }

    func toggle(_ files: [RemoteFile], in fs: FileSystem) {
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        Task { await show(files, in: fs) }
    }

    func show(_ files: [RemoteFile], in fs: FileSystem) async {
        var out: [URL] = []
        let candidates = files.filter { !$0.isDirectory || fs.isLocal }.prefix(20)
        if fs.isLocal {
            out = candidates.map { URL(fileURLWithPath: $0.path) }
        } else {
            do {
                try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let conn = try await fs.transferConnection()
                defer { fs.releaseTransferConnection(conn) }
                for f in candidates where f.size <= Self.maxRemoteSize {
                    let stamp = Int(f.modified?.timeIntervalSince1970 ?? 0)
                    let dir = cacheDir.appendingPathComponent("\(abs((fs.identity + f.path).hashValue))-\(stamp)", isDirectory: true)
                    let local = dir.appendingPathComponent(f.name)
                    if !FileManager.default.fileExists(atPath: local.path) {
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try await conn.download(f.path, to: local, offset: 0) { _ in true }
                    }
                    out.append(local)
                }
            } catch {
                Prompts.error(L("Preview failed"), error)
                return
            }
        }
        guard !out.isEmpty else { return }
        urls = out
        let panel = QLPreviewPanel.shared()!
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: cacheDir) }
}
