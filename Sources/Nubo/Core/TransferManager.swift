import Foundation
import AppKit
import Combine

/// Thread-safe flags/counters shared between a job and its progress callbacks.
final class JobControl {
    private let lock = NSLock()
    private var _pause = false, _cancel = false
    private var _abort = false
    private var positions: [Int: Int64] = [:]   // plan index → position in that file
    private var _current: Int64 = 0

    var pause: Bool { get { lock.locked { _pause } } set { lock.locked { _pause = newValue } } }
    var cancel: Bool { get { lock.locked { _cancel } } set { lock.locked { _cancel = newValue } } }
    /// Set when one file failed, to stop the others.
    var abort: Bool { get { lock.locked { _abort } } set { lock.locked { _abort = newValue } } }
    /// Bytes done in all files being transferred right now.
    var current: Int64 { lock.locked { _current } }
    var shouldContinue: Bool { lock.locked { !_pause && !_cancel && !_abort } }
    func reset() { lock.locked { _pause = false; _cancel = false; _abort = false; _current = 0; positions = [:] } }

    func setPosition(_ index: Int, _ pos: Int64) {
        lock.locked { _current += pos - (positions[index] ?? 0); positions[index] = pos }
    }
    func clearPosition(_ index: Int) {
        lock.locked { _current -= positions.removeValue(forKey: index) ?? 0 }
    }
    func hasPosition(_ index: Int) -> Bool { lock.locked { positions[index] != nil } }
}

@MainActor
final class TransferJob: ObservableObject, Identifiable {
    enum Kind: String, Codable { case upload, download, copy, delete }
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
    var finished = Set<Int>()                 // indices into `plan`
    var interrupted: [Int: Interrupted] = [:]  // files that were under way when the job stopped
    var completedBytes: Int64 = 0
    var extraConnections = 0
    // Not published on every file; copied to the published values twice a second.
    var liveFilesDone = 0
    var liveFile = ""

    struct Interrupted {
        let path: String
        /// Data was already written, so the file can be continued.
        let started: Bool
    }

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

    func publishProgress() {
        doneBytes = completedBytes + control.current
        if filesDone != liveFilesDone { filesDone = liveFilesDone }
        if currentFile != liveFile { currentFile = liveFile }
    }

    var fraction: Double {
        if kind == .delete {
            return filesTotal > 0 ? min(1, Double(filesDone) / Double(filesTotal)) : 0
        }
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(doneBytes) / Double(totalBytes))
    }

    var routeDescription: String {
        let from = source.displayName, to = destination.displayName
        if kind == .delete { return "\(from): \(destDir)" }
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

    /// Deletes files or folders on a server, showing progress like a transfer.
    @discardableResult
    func enqueueDelete(_ items: [RemoteFile], on fs: FileSystem, in dir: String,
                       onFinish: ((TransferJob) -> Void)? = nil) -> TransferJob? {
        guard !items.isEmpty else { return nil }
        let job = TransferJob(kind: .delete, source: fs, destination: fs, items: items, destDir: dir, destName: nil)
        job.onFinish = onFinish
        jobs.insert(job, at: 0)
        if items.count > 1 || items[0].isDirectory {
            NotificationCenter.default.post(name: .nuboShowTransfers, object: nil)
        }
        schedule()
        return job
    }

    func schedule() {
        var running = jobs.filter { $0.state.isActive && $0.kind != .delete }.count
        // Deleting starts at once, it does not wait for transfers.
        for job in jobs.reversed() where job.state == .queued && (job.kind == .delete || running < maxConcurrent) {
            if job.kind != .delete { running += 1 }
            job.state = .preparing
            job.control.reset()
            job.startedAt = job.plan == nil ? Date() : job.startedAt
            Task { job.kind == .delete ? await self.runDelete(job) : await self.run(job) }
        }
        updateTimer()
    }

    func pause(_ job: TransferJob) {
        if job.kind == .delete { return }
        if job.state.isActive { job.control.pause = true }
        else if job.state == .queued { job.state = .paused }
    }

    func resume(_ job: TransferJob) {
        guard job.state == .paused || { if case .failed = job.state { return true }; return false }() else { return }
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
        objectWillChange.send()   // the toolbar ring watches the manager, not single jobs
        let now = Date()
        for job in jobs where job.state == .running {
            job.publishProgress()
            let done = job.doneBytes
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
        var lanes: [Lane] = []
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
            lanes = try await openLanes(for: job)
            job.state = .running
            job.lastSample = nil
            let newFolders = try await makeFolders(job, lanes)
            try await transferFiles(job, lanes, newFolders: newFolders)
            job.publishProgress()
            job.doneBytes = job.totalBytes
            finish(job, .completed)
        } catch {
            job.publishProgress()
            if ctl.pause && !ctl.cancel && error.isCancellation {
                job.state = .paused
                job.speed = 0
            } else if error.isCancellation {
                finish(job, .cancelled)
            } else {
                finish(job, .failed(error.localizedDescription))
            }
        }
        closeLanes(lanes, of: job)
        postDirectoryChanged(job.destination, job.destDir)
        schedule()
    }

    // MARK: Connections

    /// What one file at a time uses. SFTP and local lanes share one connection; FTP lanes have their own.
    private struct Lane {
        let src: FileSystem
        let dst: FileSystem
    }

    private func openLanes(for job: TransferJob) async throws -> [Lane] {
        func open() async throws -> Lane {
            let src = try await job.source.transferConnection()
            do {
                return Lane(src: src, dst: job.kind == .delete ? src : try await job.destination.transferConnection())
            } catch {
                job.source.releaseTransferConnection(src)
                throw error
            }
        }
        func connect(_ lane: Lane) async throws {
            if lane.src !== job.source { try await lane.src.connect() }
            if lane.dst !== job.destination && lane.dst !== lane.src { try await lane.dst.connect() }
        }
        var first = try await open()
        var count = min(job.source.maxParallelOperations, job.destination.maxParallelOperations)
        if job.source.isLocal && job.destination.isLocal { count = 1 }
        if first.src === job.source && first.dst === job.destination {
            return Array(repeating: first, count: count)
        }

        // Separate connections: worth it only for several files, and servers limit how many they accept,
        // so all jobs together get two extra ones. If the server refuses, go on with what there is.
        do {
            // Before the extra ones, so they cannot take its place. A server with a low limit may still
            // count connections that were closed a moment ago, so give it a little time.
            for wait in [0.4, 1.2, 0] {
                do { try await connect(first); break } catch FSError.disconnected(let m) {
                    if wait == 0 || !job.control.shouldContinue { throw FSError.disconnected(m) }
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
            }
        } catch {
            closeLane(first, of: job)
            // Other jobs may hold all connections the server allows: then share the one used for browsing.
            guard jobs.contains(where: { $0 !== job && $0.extraConnections > 0 }) else { throw error }
            first = Lane(src: job.source, dst: job.destination)
            return [first]
        }
        var lanes = [first]
        let used = jobs.reduce(0) { $0 + $1.extraConnections }
        let extra = min(count - 1, (job.plan?.count ?? 1) - 1, 2 - used)
        guard extra > 0 else { return lanes }
        job.extraConnections = extra
        for _ in 0..<extra {
            guard job.control.shouldContinue, let lane = try? await open() else { break }
            do {
                try await connect(lane)
                lanes.append(lane)
            } catch {
                closeLane(lane, of: job)
                break
            }
        }
        return lanes
    }

    private func closeLane(_ lane: Lane, of job: TransferJob) {
        job.source.releaseTransferConnection(lane.src)
        if lane.dst !== lane.src { job.destination.releaseTransferConnection(lane.dst) }
    }

    private func closeLanes(_ lanes: [Lane], of job: TransferJob) {
        lanes.forEach { closeLane($0, of: job) }
        job.extraConnections = 0
    }

    // MARK: Steps of a transfer

    private static func depth(_ rel: String) -> Int { rel.reduce(0) { $1 == "/" ? $0 + 1 : $0 } }

    /// Creates the missing folders, parents first. Returns those that are new (and therefore empty).
    private func makeFolders(_ job: TransferJob, _ lanes: [Lane]) async throws -> Set<String> {
        let plan = job.plan ?? []
        let folders = plan.indices.filter { plan[$0].1.isDirectory && !job.finished.contains($0) }
        var created = Set<String>()
        for (_, level) in Dictionary(grouping: folders, by: { Self.depth(plan[$0].0) }).sorted(by: { $0.key < $1.key }) {
            if !job.control.shouldContinue { throw FSError.cancelled }
            let paths = level.map { Path.join(job.destDir, plan[$0].0) }
            // A folder inside a new folder cannot exist yet. Local disks may ignore case, so always look there.
            let known = try await job.destination.existing(paths.filter {
                job.destination.isLocal || !created.contains(Path.parent($0))
            })
            let missing = paths.filter { known[$0] == nil }
            let ctl = job.control
            try await forEachParallel(missing, limit: job.destination.isLocal ? 1 : lanes.count) { path, slot in
                if !ctl.shouldContinue { throw FSError.cancelled }
                let dst = lanes[slot].dst
                if dst.isLocal, try await dst.stat(path) != nil { return }
                try await dst.makeDirectory(path)
            }
            created.formUnion(missing)
            job.finished.formUnion(level)
        }
        return created
    }

    private enum Decision { case skip, write(path: String, offset: Int64) }

    /// Several small files go at once; big ones mostly one after another.
    private static let maxBytesUnderWay: Int64 = 8 << 20

    private func transferFiles(_ job: TransferJob, _ lanes: [Lane], newFolders: Set<String>) async throws {
        let plan = job.plan ?? []
        let ctl = job.control
        let kind = job.kind
        let todo = plan.indices.filter { !plan[$0].1.isDirectory && !job.finished.contains($0) }
        let byFolder = Dictionary(grouping: todo.filter { job.interrupted[$0] == nil }) { Path.parent(Path.join(job.destDir, plan[$0].0)) }
        var checkedFolders = Set<String>()
        var known: [String: RemoteFile] = [:]
        var claimed = Set<String>()
        var underWay: [Int: String] = [:]   // plan index → destination path
        var bytesUnderWay: Int64 = 0
        var free = Array(lanes.indices)

        func done(_ i: Int) {
            job.completedBytes += plan[i].1.size
            ctl.clearPosition(i)
            job.liveFilesDone += 1
            job.finished.insert(i)
            job.interrupted[i] = nil
        }

        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            @MainActor func collect() async throws {
                guard let (i, lane) = try await group.next() else { return }
                underWay[i] = nil
                bytesUnderWay -= plan[i].1.size
                free.append(lane)
                done(i)
            }
            do {
                for i in todo {
                    let (rel, file) = plan[i]
                    let path = Path.join(job.destDir, rel)
                    let folder = Path.parent(path)
                    while free.isEmpty || (!underWay.isEmpty && bytesUnderWay + file.size > Self.maxBytesUnderWay) {
                        try await collect()
                    }
                    if !ctl.shouldContinue { throw FSError.cancelled }

                    // Names differing only in case are the same file on most Macs: never write both at once.
                    if job.destination.isLocal {
                        if !claimed.insert(path.lowercased()).inserted {
                            while !underWay.isEmpty { try await collect() }
                        }
                        known[path] = try await job.destination.stat(path)
                    } else if !newFolders.contains(folder), checkedFolders.insert(folder).inserted {
                        let paths = (byFolder[folder] ?? []).map { Path.join(job.destDir, plan[$0].0) }
                        known.merge(try await job.destination.existing(paths)) { $1 }
                    }

                    guard case .write(let target, let offset) = try await decide(job, i, path, existing: known[path]) else {
                        done(i)
                        continue
                    }
                    let slot = free.removeLast()
                    let lane = lanes[slot]
                    underWay[i] = target
                    bytesUnderWay += file.size
                    if offset > 0 { ctl.setPosition(i, offset) }
                    job.liveFile = rel
                    group.addTask {
                        try await self.transfer(file, from: lane.src, to: lane.dst, destPath: target, offset: offset, kind: kind) { pos in
                            ctl.setPosition(i, pos)
                            return ctl.shouldContinue
                        }
                        return (i, slot)
                    }
                }
                while !underWay.isEmpty { try await collect() }
            } catch {
                // Stop the other files, but keep those that still made it.
                ctl.abort = true
                while let r = await group.nextResult() {
                    if case .success(let (i, _)) = r { underWay[i] = nil; done(i) }
                }
                for (i, path) in underWay {
                    job.interrupted[i] = .init(path: path, started: ctl.hasPosition(i))
                }
                throw error
            }
        }
    }

    /// Where to write a file and from which position; asks when it already exists.
    private func decide(_ job: TransferJob, _ i: Int, _ path: String, existing: RemoteFile?) async throws -> Decision {
        let (rel, file) = job.plan![i]
        if let last = job.interrupted[i] {
            // Continue only what this job wrote itself.
            if last.started, job.kind != .copy, let ex = try await job.destination.stat(last.path),
               !ex.isDirectory, ex.size <= file.size {
                return .write(path: last.path, offset: ex.size)
            }
            return .write(path: last.path, offset: 0)
        }
        guard let ex = existing else { return .write(path: path, offset: 0) }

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
            return .write(path: path, offset: 0)
        case .resume:
            return .write(path: path, offset: ex.size)
        case .skip:
            return .skip
        case .rename:
            let parent = Path.parent(path)
            // Names of this job's own files count too: they may not be there yet.
            let planned = job.plan!.map { Path.join(job.destDir, $0.0) }.filter { Path.parent($0) == parent }.map { Path.name($0) }
            let names = Set(try await job.destination.list(parent).map(\.name)).union(planned)
            return .write(path: Path.join(parent, Path.uniqueName(Path.name(path), existing: names)), offset: 0)
        case .cancel:
            job.control.cancel = true
            throw FSError.cancelled
        }
    }

    // MARK: Deleting

    private func runDelete(_ job: TransferJob) async {
        let ctl = job.control
        var lanes: [Lane] = []
        do {
            job.filesTotal = 0
            job.liveFilesDone = 0
            var plan: [(String, RemoteFile)] = []
            for item in job.items {
                let base = plan.count
                plan += try await job.source.walkFast(item, followLinks: false) { files, _ in
                    await MainActor.run { job.filesTotal = base + files }
                    return ctl.shouldContinue
                }
            }
            job.plan = plan
            job.filesTotal = plan.count
            lanes = try await openLanes(for: job)
            job.state = .running

            func remove(_ entries: [(String, RemoteFile)], _ op: @escaping (FileSystem, String) async throws -> Void) async throws {
                let open = lanes
                try await forEachParallel(entries, limit: open.count) { entry, slot in
                    if !ctl.shouldContinue { throw FSError.cancelled }
                    do { try await op(open[slot].src, entry.1.path) } catch FSError.notFound { /* already gone */ }
                    await MainActor.run {
                        job.liveFilesDone += 1
                        job.liveFile = entry.0
                    }
                }
            }
            let isFolder = { (f: RemoteFile) in f.isDirectory && !f.isSymlink }
            try await remove(plan.filter { !isFolder($0.1) }) { try await $0.removeFile($1) }
            // Folders last, the deepest first.
            let folders = Dictionary(grouping: plan.filter { isFolder($0.1) }, by: { Self.depth($0.0) })
            for (_, level) in folders.sorted(by: { $0.key > $1.key }) {
                try await remove(level) { try await $0.removeDirectory($1) }
            }
            job.publishProgress()
            finish(job, .completed)
        } catch {
            job.publishProgress()
            finish(job, error.isCancellation ? .cancelled : .failed(error.localizedDescription))
        }
        closeLanes(lanes, of: job)
        postDirectoryChanged(job.destination, job.destDir)
        schedule()
    }

    // MARK: Single file

    private nonisolated func transfer(_ file: RemoteFile, from src: FileSystem, to dst: FileSystem, destPath: String,
                                      offset: Int64, kind: TransferJob.Kind, progress: @escaping ProgressHandler) async throws {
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
        case .completed where job.kind == .delete:
            success = true
            message = L("Deleted")
            if duration > 5 {
                Notifier.post(L("Deleted"), LF("%@ — %@", job.title, job.destination.displayName))
            }
        case .completed:
            success = true
            message = L("Completed")
            if duration > 5 || job.totalBytes > 20_000_000 {
                Notifier.post(L("Transfer completed"), LF("%@ (%@) — %@", job.title, Fmt.size(job.totalBytes), job.destination.displayName))
            }
        case .failed(let m):
            message = m
            Notifier.post(job.kind == .delete ? L("Delete failed") : L("Transfer failed"), "\(job.title): \(m)")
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
