import AppKit
import SwiftUI
import CryptoKit

/// Checks GitHub Releases for a newer Nubo, asks the user, then downloads, verifies and installs it.
///
/// A release is installed only when its notes contain the line `SHA-256: <hash of Nubo.zip>`
/// (written by scripts/release.sh) and the archive holds a Nubo.app with the expected bundle id and version.
@MainActor
final class Updater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = Updater()

    static let repository = "naymapl/Nubo"
    static let autoCheckKey = "autoCheckUpdates"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let skippedKey = "skippedUpdateVersion"
    private static let assetName = "Nubo.zip"

    struct Release {
        let version: String
        let notes: String
        let pageURL: URL
        let assetURL: URL?
        let sha256: String?
    }

    enum Phase: Equatable {
        case idle, downloading(Double), installing, failed(String)
    }

    @Published private(set) var isChecking = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: lastCheckKey) as? Date

    private var timer: Timer?
    private var progressWindow: NSWindow?
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var downloadTask: URLSessionDownloadTask?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: Scheduling

    /// Called at launch: checks now (if a day has passed) and then once a day.
    func start() {
        UserDefaults.standard.register(defaults: [Self.autoCheckKey: true])
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.checkIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.checkIfDue() }
    }

    private func checkIfDue() {
        guard UserDefaults.standard.bool(forKey: Self.autoCheckKey), phase == .idle, !isChecking else { return }
        if let last = lastCheck, Date().timeIntervalSince(last) < 24 * 60 * 60 { return }
        Task { await check(userInitiated: false) }
    }

    // MARK: Checking

    func check(userInitiated: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let release = try await fetchLatest()
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
            let newer = Self.compare(release.version, Self.currentVersion) == .orderedDescending
            if !newer {
                if userInitiated {
                    Prompts.message(L("You’re up to date"),
                                    LF("Nubo %@ is the newest version available.", Self.currentVersion))
                }
                return
            }
            if !userInitiated, UserDefaults.standard.string(forKey: Self.skippedKey) == release.version { return }
            offer(release)
        } catch {
            if userInitiated { Prompts.error(L("Could not check for updates"), error) }
        }
    }

    private func fetchLatest() async throws -> Release {
        let feed = ProcessInfo.processInfo.environment["NUBO_UPDATE_FEED"]
            .flatMap(URL.init(string:))
            ?? URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        var req = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Nubo/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw FSError.server(LF("GitHub answered with status %d.", http.statusCode))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw FSError.server(L("Unexpected answer from GitHub."))
        }
        let body = json["body"] as? String ?? ""
        let assets = json["assets"] as? [[String: Any]] ?? []
        let asset = assets.first { ($0["name"] as? String) == Self.assetName }
        return Release(
            version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
            notes: Self.notesWithoutChecksum(body),
            pageURL: page,
            assetURL: (asset?["browser_download_url"] as? String).flatMap(URL.init(string:)),
            sha256: Self.checksum(in: body)
        )
    }

    static func checksum(in body: String) -> String? {
        guard let r = body.range(of: #"SHA-256:\s*`?([0-9a-fA-F]{64})"#, options: .regularExpression) else { return nil }
        return body[r].components(separatedBy: CharacterSet(charactersIn: ": `")).last { $0.count == 64 }?.lowercased()
    }

    static func notesWithoutChecksum(_ body: String) -> String {
        var lines = body.components(separatedBy: "\n")
            .filter { $0.range(of: "SHA-256:", options: .caseInsensitive) == nil }
        while let last = lines.last?.trimmingCharacters(in: .whitespaces), last.isEmpty || last == "---" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Compares dotted version numbers ("1.10" > "1.9").
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: Asking

    private var offerWindow: NSWindow?

    private func offer(_ release: Release) {
        let canInstall = release.assetURL != nil && release.sha256 != nil
        let view = UpdateOfferView(
            version: release.version,
            current: Self.currentVersion,
            notes: release.notes,
            canInstall: canInstall
        ) { [weak self] choice in
            guard let self else { return }
            self.offerWindow?.orderOut(nil)
            self.offerWindow = nil
            switch choice {
            case .install:
                if canInstall { Task { await self.install(release) } } else { NSWorkspace.shared.open(release.pageURL) }
            case .skip:
                UserDefaults.standard.set(release.version, forKey: Self.skippedKey)
            case .later:
                break
            }
        }
        offerWindow?.orderOut(nil)
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        // No traffic lights: the content starts right at the top (Later / Esc closes the window).
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        w.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        hosting.safeAreaRegions = []   // lay out from the very top, under the hidden title bar
        w.contentView = hosting
        w.setContentSize(hosting.fittingSize)
        w.center()
        offerWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    // MARK: Installing

    private func install(_ release: Release) async {
        guard let assetURL = release.assetURL, let expected = release.sha256 else { return }
        showProgressWindow()
        phase = .downloading(0)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Nubo-Update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = try await download(assetURL, to: work.appendingPathComponent(Self.assetName))
            phase = .installing

            let digest = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { throw FSError.server(L("The downloaded file is damaged (checksum mismatch).")) }

            let unpacked = work.appendingPathComponent("unpacked")
            try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            let newApp = unpacked.appendingPathComponent("Nubo.app")
            guard let info = Bundle(url: newApp),
                  info.bundleIdentifier == Bundle.main.bundleIdentifier,
                  (info.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == release.version else {
                throw FSError.server(L("The downloaded file is not a valid Nubo update."))
            }
            try await Self.run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])
            try? await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            try replaceRunningApp(with: newApp, backup: work.appendingPathComponent("previous.app"))
            relaunch()
        } catch {
            if !error.isCancellation { phase = .failed(error.localizedDescription) } else { closeProgressWindow() }
        }
    }

    private func replaceRunningApp(with newApp: URL, backup: URL) throws {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL
        do {
            try fm.moveItem(at: current, to: backup)
        } catch {
            throw FSError.server(LF("Nubo cannot replace itself in “%@”. Move it to the Applications folder and try again.",
                                    current.deletingLastPathComponent().path))
        }
        do {
            try fm.moveItem(at: newApp, to: current)
        } catch {
            try? fm.moveItem(at: backup, to: current)   // put the old version back
            throw error
        }
    }

    /// Starts the new version once this process has quit, then quits.
    private func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", path]
        try? p.run()
        closeProgressWindow()
        NSApp.terminate(nil)
    }

    func cancelInstall() {
        downloadTask?.cancel()
        phase = .idle
        closeProgressWindow()
    }

    // MARK: Download with progress

    private func download(_ url: URL, to destination: URL) async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        let file: URL = try await withCheckedThrowingContinuation { cont in
            downloadContinuation = cont
            let task = session.downloadTask(with: url)
            downloadTask = task
            task.resume()
        }
        session.finishTasksAndInvalidate()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let value = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { phase = .downloading(value) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is removed when this returns, so keep a copy.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("Nubo-dl-\(UUID().uuidString).zip")
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let result: Result<URL, Error>
        if status != 200 {
            result = .failure(FSError.server(LF("GitHub answered with status %d.", status)))
        } else {
            do { try FileManager.default.moveItem(at: location, to: keep); result = .success(keep) }
            catch { result = .failure(error) }
        }
        MainActor.assumeIsolated {
            downloadContinuation?.resume(with: result)
            downloadContinuation = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            downloadContinuation?.resume(throwing: error)
            downloadContinuation = nil
        }
    }

    // MARK: Helpers

    private static func run(_ tool: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { p in
                if p.terminationStatus == 0 { cont.resume() }
                else { cont.resume(throwing: FSError.server(LF("%@ failed (%d).", (tool as NSString).lastPathComponent, Int(p.terminationStatus)))) }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    private func showProgressWindow() {
        if progressWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 130),
                             styleMask: [.titled], backing: .buffered, defer: false)
            w.title = L("Updating Nubo")
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: UpdateProgressView(updater: self))
            w.center()
            progressWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        progressWindow?.makeKeyAndOrderFront(nil)
    }

    func closeProgressWindow() {
        progressWindow?.orderOut(nil)
        progressWindow = nil
        if case .failed = phase { phase = .idle }
    }
}

/// "New version available": icon beside the title, release notes below, buttons in one row.
struct UpdateOfferView: View {
    enum Choice { case install, later, skip }

    let version: String
    let current: String
    let notes: String
    let canInstall: Bool
    let choose: (Choice) -> Void

    private var renderedNotes: AttributedString {
        let text = notes.components(separatedBy: "\n")
            .map { $0.hasPrefix("#") ? $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) : $0 }
            .joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(LF("Nubo %@ is available", version))
                        .font(.system(size: 15, weight: .semibold))
                    Text(LF("You have version %@. Would you like to install the new version now?", current))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !notes.isEmpty {
                ScrollView {
                    Text(renderedNotes)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 150)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            }
            HStack(spacing: 8) {
                Button(L("Skip This Version")) { choose(.skip) }
                Spacer()
                Button(L("Later")) { choose(.later) }
                    .keyboardShortcut(.cancelAction)
                Button(canInstall ? L("Install and Restart") : L("Open Release Page")) { choose(.install) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 480)
    }
}

struct UpdateProgressView: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 6) {
                    switch updater.phase {
                    case .downloading(let v):
                        Text(L("Downloading update…")).font(.headline)
                        ProgressView(value: v)
                    case .installing:
                        Text(L("Installing…")).font(.headline)
                        ProgressView().progressViewStyle(.linear)
                    case .failed(let message):
                        Text(L("The update could not be installed")).font(.headline)
                        Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    case .idle:
                        EmptyView()
                    }
                }
            }
            HStack {
                Spacer()
                if case .failed = updater.phase {
                    Button(L("Close")) { updater.closeProgressWindow() }.keyboardShortcut(.defaultAction)
                } else if case .downloading = updater.phase {
                    Button(L("Cancel")) { updater.cancelInstall() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}
