import Foundation
import AppKit
import Combine

/// Thread-safe flags/counters shared between a job and its progress callbacks.
final class JobControl {
    private let lock = NSLock()
    private var _pause = false, _cancel = false
    private var _current: Int64 = 0

    var pause: Bool { get { lock.locked { _pause } } set { lock.locked { _pause = newValue } } }
    var cancel: Bool { get { lock.locked { _cancel } } set { lock.locked { _cancel = newValue } } }
    var current: Int64 { get { lock.locked { _current } } set { lock.locked { _current = newValue } } }
    var shouldContinue: Bool { lock.locked { !_pause && !_cancel } }
    func reset() { lock.locked { _pause = false; _cancel = false; _current = 0 } }
}

@MainActor
final class TransferJob: ObservableObject, Identifiable {
    enum Kind: String, Codable { case upload, download, copy }
    enum State: Equatable {
        case queued, preparing, running, paused, completed, cancelled
        case failed(String)

        var isActive: Bool { self == .preparing || self == .running }
        var isFinished: Bool {
            switch self { case .completed, .cancelled: return true; default: return false }
        }
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let source: FileSystem
    let destination: FileSystem
    let items: [RemoteFile]
    let destDir: String
    let destNameOverride: String?
    let control = JobControl()
    var onFinish: ((TransferJob) -> Void)?

    @Published var state: State = .queued
    @Published var totalBytes: Int64 = 0
    @Published var doneBytes: Int64 = 0
    @Published var speed: Double = 0
    @Published var currentFile = ""
    @Published var filesDone = 0
    @Published var filesTotal = 0

    var startedAt = Date()
    var finishedAt: Date?

    // Execution state (kept across pause/resume).
    var plan: [(String, RemoteFile)]?
    var nextIndex = 0
    var completedBytes: Int64 = 0
    var resumeCurrent = false
    var conflictPolicy: Prompts.ConflictChoice?
    var lastSample: (Date, Int64)?

    init(kind: Kind, source: FileSystem, destination: FileSystem, items: [RemoteFile], destDir: String, destName: String?) {
        self.kind = kind
        self.source = source
        self.destination = destination
        self.items = items
        self.destDir = destDir
        self.destNameOverride = destName
        if items.count == 1 {
            title = destName ?? items[0].name
        } else {
            title = LF("%d items", items.count)
        }
    }

    var fraction: Double {
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(doneBytes) / Double(totalBytes))
    }

    var routeDescription: String {
        let from = source.displayName, to = destination.displayName
        return "\(from) → \(to): \(destDir)"
    }
}

struct TransferHistoryEntry: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var title: String
    var kind: TransferJob.Kind
    var route: String
    var bytes: Int64
    var files: Int
    var success: Bool
    var message: String
}

@MainActor
final class TransferManager: ObservableObject {
    static let shared = TransferManager()

    @Published private(set) var jobs: [TransferJob] = []
    @Published private(set) var history: [TransferHistoryEntry] = []
    private var timer: Timer?

    private let historyURL: URL = {
        let dir = AppInfo.supportDirectory
        return dir.appendingPathComponent("history.json")
    }()

    init() {
        if let d = try? Data(contentsOf: historyURL) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            history = (try? dec.decode([TransferHistoryEntry].self, from: d)) ?? []
        }
    }

    var maxConcurrent: Int {
        let v = UserDefaults.standard.integer(forKey: "maxConcurrentTransfers")
        return v > 0 ? v : 3
    }

    var activeCount: Int { jobs.filter { $0.state.isActive || $0.state == .queued }.count }

    @discardableResult
    func enqueue(_ items: [RemoteFile], from source: FileSystem, to destination: FileSystem, destDir: String,
                 destName: String? = nil, onFinish: ((TransferJob) -> Void)? = nil) -> TransferJob? {
        guard !items.isEmpty else { return nil }
        let kind: TransferJob.Kind = source.isLocal && !destination.isLocal ? .upload
            : (!source.isLocal && destination.isLocal ? .download : .copy)
        let job = TransferJob(kind: kind, source: source, destination: destination, items: items, destDir: destDir, destName: destName)
        job.onFinish = onFinish
        jobs.insert(job, at: 0)
        NotificationCenter.default.post(name: .nuboShowTransfers, object: nil)
        schedule()
        return job
    }

    func schedule() {
        var running = jobs.filter { $0.state.isActive }.count
        for job in jobs.reversed() where job.state == .queued && running < maxConcurrent {
            running += 1
            job.state = .preparing
            job.control.reset()
            job.startedAt = job.plan == nil ? Date() : job.startedAt
            Task { await self.run(job) }
        }
        updateTimer()
    }

    func pause(_ job: TransferJob) {
        if job.state.isActive { job.control.pause = true }
        else if job.state == .queued { job.state = .paused }
    }

    func resume(_ job: TransferJob) {
        guard job.state == .paused || { if case .failed = job.state { return true }; return false }() else { return }
        job.resumeCurrent = true
        job.state = .queued
        schedule()
    }

    func cancel(_ job: TransferJob) {
        if job.state.isActive { job.control.cancel = true }
        else if !job.state.isFinished { finish(job, .cancelled) }
    }

    func remove(_ job: TransferJob) {
        cancel(job)
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { job in
            if job.state.isFinished { return true }
            if case .failed = job.state { return true }
            return false
        }
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
    }

    func pauseAll() { jobs.forEach(pause) }
    func resumeAll() { jobs.filter { $0.state == .paused }.forEach(resume) }

    // MARK: - Progress sampling

    private func updateTimer() {
        let needs = jobs.contains { $0.state.isActive }
        if needs && timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else if !needs, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    private func tick() {
        let now = Date()
        for job in jobs where job.state == .running {
            let done = job.completedBytes + job.control.current
            job.doneBytes = done
            if let (t, b) = job.lastSample {
                let dt = now.timeIntervalSince(t)
                if dt > 0 {
                    let inst = Double(done - b) / dt
                    job.speed = job.speed == 0 ? inst : job.speed * 0.7 + inst * 0.3
                }
            }
            job.lastSample = (now, done)
        }
    }

    // MARK: - Running

    private func run(_ job: TransferJob) async {
        var src: FileSystem?
        var dst: FileSystem?
        let ctl = job.control
        do {
            if job.plan == nil {
                job.filesTotal = 0
                job.totalBytes = 0
                var plan: [(String, RemoteFile)] = []
                for item in job.items {
                    if !ctl.shouldContinue { throw FSError.cancelled }
                    var entries: [(String, RemoteFile)]
                    if item.isDirectory {
                        let baseFiles = job.filesTotal, baseBytes = job.totalBytes
                        entries = try await job.source.walkFast(item) { files, bytes in
                            await MainActor.run {
                                job.filesTotal = baseFiles + files
                                job.totalBytes = baseBytes + bytes
                            }
                            return ctl.shouldContinue
                        }
                    } else {
                        entries = [(item.name, item)]
                        job.filesTotal += 1
                        job.totalBytes += item.size
                    }
                    if let override = job.destNameOverride, job.items.count == 1 {
                        entries = entries.map { (rel, f) in
                            let rest = rel.dropFirst(item.name.count)
                            return (override + rest, f)
                        }
                    }
                    plan += entries
                }
                job.plan = plan
                job.filesTotal = plan.filter { !$0.1.isDirectory }.count
                job.totalBytes = plan.filter { !$0.1.isDirectory }.reduce(0) { $0 + $1.1.size }
            }
            src = try await job.source.transferConnection()
            dst = try await job.destination.transferConnection()
            job.state = .running
            job.lastSample = nil
            let plan = job.plan ?? []

            while job.nextIndex < plan.count {
                if ctl.cancel || ctl.pause { throw FSError.cancelled }
                let (rel, file) = plan[job.nextIndex]
                let destPath = Path.join(job.destDir, rel)
                job.currentFile = rel

                if file.isDirectory {
                    let existing = try await dst!.stat(destPath)
                    if existing == nil { try await dst!.makeDirectory(destPath) }
                    job.nextIndex += 1
                    continue
                }

                var offset: Int64 = 0
                var finalPath = destPath
                if job.resumeCurrent {
                    job.resumeCurrent = false
                    if let ex = try await dst!.stat(destPath), !ex.isDirectory, ex.size <= file.size, job.kind != .copy {
                        offset = ex.size
                    }
                } else if let ex = try await dst!.stat(destPath) {
                    var choice: Prompts.ConflictChoice
                    if let p = job.conflictPolicy {
                        choice = p
                    } else {
                        let (c, all) = Prompts.conflict(name: rel, existingSize: ex.size, newSize: file.size,
                                                        existingDate: ex.modified, newDate: file.modified,
                                                        canResume: !ex.isDirectory && ex.size < file.size && job.kind != .copy)
                        choice = c
                        if all && c != .cancel { job.conflictPolicy = c }
                    }
                    if choice == .resume && (ex.size >= file.size || job.kind == .copy) { choice = ex.size == file.size ? .skip : .overwrite }
                    switch choice {
                    case .overwrite:
                        if ex.isDirectory { throw FSError.server(LF("A folder named “%@” already exists.", rel)) }
                    case .resume:
                        offset = ex.size
                    case .skip:
                        job.completedBytes += file.size
                        job.filesDone += 1
                        job.nextIndex += 1
                        continue
                    case .rename:
                        let parent = Path.parent(destPath)
                        let names = Set(try await dst!.list(parent).map(\.name))
                        finalPath = Path.join(parent, Path.uniqueName(Path.name(destPath), existing: names))
                    case .cancel:
                        ctl.cancel = true
                        throw FSError.cancelled
                    }
                }

                ctl.current = offset
                try await transfer(file, from: src!, to: dst!, destPath: finalPath, offset: offset, kind: job.kind, ctl: ctl)
                job.completedBytes += file.size
                ctl.current = 0
                job.filesDone += 1
                job.nextIndex += 1
            }
            job.doneBytes = job.totalBytes
            finish(job, .completed)
        } catch {
            if ctl.pause && !ctl.cancel && error.isCancellation {
                job.resumeCurrent = true
                job.state = .paused
                job.speed = 0
            } else if error.isCancellation {
                finish(job, .cancelled)
            } else {
                job.resumeCurrent = true
                finish(job, .failed(error.localizedDescription))
            }
        }
        job.doneBytes = job.completedBytes + (job.state == .completed ? 0 : ctl.current)
        if let s = src { job.source.releaseTransferConnection(s) }
        if let d = dst { job.destination.releaseTransferConnection(d) }
        postDirectoryChanged(job.destination, job.destDir)
        schedule()
    }

    private func transfer(_ file: RemoteFile, from src: FileSystem, to dst: FileSystem, destPath: String,
                          offset: Int64, kind: TransferJob.Kind, ctl: JobControl) async throws {
        let progress: ProgressHandler = { pos in
            ctl.current = pos
            return ctl.shouldContinue
        }
        if src.isLocal && dst.isLocal {
            try await LocalFileSystem.copy(from: URL(fileURLWithPath: file.path), to: URL(fileURLWithPath: destPath), offset: offset, progress: progress)
        } else if src.isLocal {
            try await dst.upload(URL(fileURLWithPath: file.path), to: destPath, offset: offset, progress: progress)
        } else if dst.isLocal {
            try await src.download(file.path, to: URL(fileURLWithPath: destPath), offset: offset, progress: progress)
            if let m = file.modified {
                try? FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: destPath)
            }
        } else {
            // Server to server: go through a temporary local file.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nubo-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await src.download(file.path, to: tmp, offset: 0) { pos in progress(pos / 2) }
            let half = file.size / 2
            try await dst.upload(tmp, to: destPath, offset: 0) { pos in progress(half + pos / 2) }
        }
    }

    private func finish(_ job: TransferJob, _ state: TransferJob.State) {
        job.state = state
        job.speed = 0
        job.finishedAt = Date()
        let duration = job.finishedAt!.timeIntervalSince(job.startedAt)
        var success = false
        var message = ""
        switch state {
        case .completed:
            success = true
            message = L("Completed")
            if duration > 5 || job.totalBytes > 20_000_000 {
                Notifier.post(L("Transfer completed"), LF("%@ (%@) — %@", job.title, Fmt.size(job.totalBytes), job.destination.displayName))
            }
        case .failed(let m):
            message = m
            Notifier.post(L("Transfer failed"), "\(job.title): \(m)")
        case .cancelled:
            message = L("Cancelled")
        default: break
        }
        job.onFinish?(job)
        history.insert(TransferHistoryEntry(date: Date(), title: job.title, kind: job.kind, route: job.routeDescription,
                                            bytes: job.completedBytes + (success ? 0 : job.control.current),
                                            files: job.filesDone, success: success, message: message), at: 0)
        if history.count > 300 { history.removeLast(history.count - 300) }
        saveHistory()
        updateTimer()
    }

    private func saveHistory() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(history) { try? d.write(to: historyURL, options: .atomic) }
    }
}

extension Notification.Name {
    static let nuboShowTransfers = Notification.Name("NuboShowTransfers")
}
