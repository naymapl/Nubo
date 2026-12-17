import AppKit
import UniformTypeIdentifiers

/// Downloads a remote file, opens it in an editor and uploads it back every time it is saved.
@MainActor
final class EditManager {
    static let shared = EditManager()

    private final class Session {
        let fs: FileSystem
        let remotePath: String
        let local: URL
        var lastModified: Date
        var uploading = false
        init(fs: FileSystem, remotePath: String, local: URL, lastModified: Date) {
            self.fs = fs; self.remotePath = remotePath; self.local = local; self.lastModified = lastModified
        }
    }

    private var sessions: [String: Session] = [:]
    private var timer: Timer?
    let tempRoot: URL = AppInfo.tempDirectory("Edit")

    static let editorDefaultsKey = "editorAppPath"

    static var defaultEditor: URL? {
        guard let p = UserDefaults.standard.string(forKey: editorDefaultsKey), !p.isEmpty,
              FileManager.default.fileExists(atPath: p) else { return nil }
        return URL(fileURLWithPath: p)
    }

    /// Applications that can open a file with this name (best ones first).
    static func applications(for name: String) -> [URL] {
        let ext = (name as NSString).pathExtension
        let type = UTType(filenameExtension: ext) ?? .plainText
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: type)
        for extra in [UTType.plainText, .sourceCode] where apps.count < 3 {
            apps += NSWorkspace.shared.urlsForApplications(toOpen: extra)
        }
        var seen = Set<String>()
        return apps.filter { seen.insert($0.path).inserted }.prefix(15).map { $0 }
    }

    /// Installed apps suitable for editing text/code, for the settings picker.
    static func installedEditors() -> [URL] {
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: .plainText)
        apps += NSWorkspace.shared.urlsForApplications(toOpen: .sourceCode)
        apps += NSWorkspace.shared.urlsForApplications(toOpen: UTType(filenameExtension: "php") ?? .sourceCode)
        var seen = Set<String>()
        return apps.filter { seen.insert($0.path).inserted }
            .sorted { appName($0).localizedCaseInsensitiveCompare(appName($1)) == .orderedAscending }
    }

    static func appName(_ url: URL) -> String {
        (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
    }

    static func setDefaultEditor(_ url: URL?) {
        UserDefaults.standard.set(url?.path ?? "", forKey: editorDefaultsKey)
    }

    static func appIcon(_ url: URL, size: CGFloat = 16) -> NSImage {
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: size, height: size)
        return img
    }

    static func chooseApplication() -> URL? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.prompt = L("Choose")
        panel.message = L("Choose an application to edit the file with")
        return panel.runModal() == .OK ? panel.url : nil
    }

    func edit(_ file: RemoteFile, in fs: FileSystem, with app: URL?) async {
        let editor = app ?? Self.defaultEditor
        if fs.isLocal {
            open(URL(fileURLWithPath: file.path), with: editor)
            return
        }
        let key = fs.identity + ":" + file.path
        if let existing = sessions[key] {
            open(existing.local, with: editor)
            return
        }
        do {
            let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let local = dir.appendingPathComponent(file.name)
            let conn = try await fs.transferConnection()
            try await conn.download(file.path, to: local, offset: 0) { _ in true }
            let mod = Self.modDate(local) ?? Date()
            sessions[key] = Session(fs: conn, remotePath: file.path, local: local, lastModified: mod)
            fs.log.append(LF("Editing %@ (changes are uploaded on save)", file.path), .info)
            open(local, with: editor)
            startTimer()
        } catch {
            Prompts.error(LF("Could not open “%@”", file.name), error)
        }
    }

    private func open(_ url: URL, with app: URL?) {
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            // No editor chosen: prefer the default app for the type, fall back to TextEdit.
            if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
            } else if let te = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
                NSWorkspace.shared.open([url], withApplicationAt: te, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    private static func modDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        for s in sessions.values where !s.uploading {
            guard let m = Self.modDate(s.local), m > s.lastModified else { continue }
            s.uploading = true
            s.lastModified = m
            Task {
                do {
                    try await s.fs.upload(s.local, to: s.remotePath, offset: 0) { _ in true }
                    s.fs.log.append(LF("Saved %@ to the server", s.remotePath), .info)
                    Notifier.post(L("File saved on server"), s.remotePath)
                    postDirectoryChanged(s.fs, Path.parent(s.remotePath))
                } catch {
                    s.lastModified = .distantPast   // retry on the next tick
                    Notifier.post(L("Upload of edited file failed"), "\(s.remotePath): \(error.localizedDescription)")
                }
                s.uploading = false
            }
        }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: tempRoot)
    }
}
