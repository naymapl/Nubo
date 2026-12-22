import SwiftUI
import AppKit

struct TransfersView: View {
    @ObservedObject var manager = TransferManager.shared
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L("Transfers")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("", selection: $tab) {
                    Text(L("Queue")).tag(0)
                    Text(L("History")).tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Menu {
                    if tab == 0 {
                        Button(L("Pause All")) { manager.pauseAll() }
                        Button(L("Resume All")) { manager.resumeAll() }
                        Divider()
                        Button(L("Clear Finished")) { manager.clearFinished() }
                    } else {
                        Button(L("Clear History")) { manager.clearHistory() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if tab == 0 {
                if manager.jobs.isEmpty {
                    placeholder("arrow.up.arrow.down.circle", L("No transfers"), L("Drag files between panes or from Finder."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(manager.jobs) { job in TransferRow(job: job) }
                        }
                        .padding(10)
                    }
                }
            } else {
                if manager.history.isEmpty {
                    placeholder("clock", L("History is empty."), nil)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(manager.history) { h in HistoryRow(entry: h) }
                        }
                        .padding(8)
                    }
                }
            }
        }
    }

    private func placeholder(_ icon: String, _ title: String, _ sub: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 36, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.headline).foregroundStyle(.secondary)
            if let sub { Text(sub).font(.caption).foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func kindIcon(_ k: TransferJob.Kind) -> String {
    switch k {
    case .upload: return "arrow.up"
    case .download: return "arrow.down"
    case .copy: return "arrow.left.arrow.right"
    case .delete: return "trash"
    }
}

/// Soft, brand-coloured icon: tinted glass square with a gradient glyph.
struct TransferKindIcon: View {
    let kind: TransferJob.Kind
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.accentGradient.opacity(0.18))
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.accentGradient.opacity(0.45), lineWidth: 0.75)
            Image(systemName: kindIcon(kind))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accentGradient)
        }
        .frame(width: 30, height: 30)
    }
}

struct TransferRow: View {
    @ObservedObject var job: TransferJob
    let manager = TransferManager.shared
    @State private var hover = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            TransferKindIcon(kind: job.kind)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(job.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    buttons
                }
                Text(job.routeDescription)
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                if job.state == .running || job.state == .paused || job.state == .preparing {
                    ProgressBar(value: job.fraction, paused: job.state == .paused, indeterminate: job.state == .preparing)
                        .padding(.vertical, 2)
                }
                Text(detail)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(isFailed ? Color.red : Color.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.06 : 0.035)))
        .onHover { hover = $0 }
    }

    private var isFailed: Bool { if case .failed = job.state { return true }; return false }

    private var detail: String {
        let progress = LF("%@ of %@", Fmt.size(job.doneBytes), Fmt.size(job.totalBytes))
        let files = job.filesTotal > 1 ? " · " + LF("file %d of %d", min(job.filesDone + 1, job.filesTotal), job.filesTotal) : ""
        switch job.state {
        case .preparing where job.kind == .delete && job.filesTotal > 0:
            return LF("Listing folders… %d files found", job.filesTotal)
        case .running where job.kind == .delete:
            return LF("Deleting… %d of %d", job.filesDone, job.filesTotal) + "\n" + job.currentFile
        case .completed where job.kind == .delete:
            return LF("Deleted %d items", job.filesDone) + " · " + Fmt.duration((job.finishedAt ?? Date()).timeIntervalSince(job.startedAt))
        case .queued: return L("Waiting…")
        case .preparing:
            if job.filesTotal == 0 { return L("Preparing (listing folders)…") }
            return LF("Listing folders… %d files found (%@)", job.filesTotal, Fmt.size(job.totalBytes))
        case .running:
            var s = progress + files
            if job.speed > 0 {
                s += " · " + Fmt.size(Int64(job.speed)) + "/s"
                s += " · " + LF("%@ left", Fmt.duration(Double(job.totalBytes - job.doneBytes) / job.speed))
            }
            if job.filesTotal > 1 { s += "\n" + job.currentFile }
            return s
        case .paused: return L("Paused") + " · " + progress
        case .completed:
            let d = (job.finishedAt ?? Date()).timeIntervalSince(job.startedAt)
            return L("Completed") + " · " + Fmt.size(job.totalBytes) + " · " + Fmt.duration(d)
        case .cancelled: return L("Cancelled")
        case .failed(let m): return L("Error") + ": " + m
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 2) {
            switch job.state {
            case .running, .preparing, .queued:
                if job.kind != .delete {
                    IconButton(systemImage: "pause.fill", help: L("Pause")) { manager.pause(job) }
                }
                IconButton(systemImage: "xmark", help: L("Cancel")) { manager.cancel(job) }
            case .paused:
                IconButton(systemImage: "play.fill", help: L("Resume")) { manager.resume(job) }
                IconButton(systemImage: "xmark", help: L("Cancel")) { manager.cancel(job) }
            case .failed:
                IconButton(systemImage: "arrow.clockwise", help: L("Retry (resumes where it stopped)")) { manager.resume(job) }
                IconButton(systemImage: "trash", help: L("Remove from list")) { manager.remove(job) }
            case .completed, .cancelled:
                if job.state == .completed {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).padding(.horizontal, 4)
                }
                if job.destination.isLocal {
                    IconButton(systemImage: "magnifyingglass", help: L("Show in Finder")) {
                        let target = Path.join(job.destDir, job.destNameOverride ?? job.items.first?.name ?? "")
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target)])
                    }
                }
                IconButton(systemImage: "trash", help: L("Remove from list")) { manager.remove(job) }
            }
        }
    }
}

struct ProgressBar: View {
    let value: Double
    var paused = false
    var indeterminate = false

    private static let flow: [Color] = {
        let cyan = Color(red: 0.22, green: 0.74, blue: 0.97)
        let indigo = Color(red: 0.42, green: 0.45, blue: 0.98)
        let violet = Color(red: 0.66, green: 0.33, blue: 0.97)
        // Two identical periods, so a shift by one period loops seamlessly.
        return [cyan, indigo, violet, indigo, cyan, indigo, violet, indigo, cyan]
    }()

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if paused && !indeterminate {
                    Capsule()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: max(4, w * value))
                } else {
                    TimelineView(.animation) { tl in
                        let t = tl.date.timeIntervalSinceReferenceDate
                        let phase = CGFloat(t.truncatingRemainder(dividingBy: 2.4) / 2.4)
                        let fill = LinearGradient(colors: Self.flow, startPoint: .leading, endPoint: .trailing)
                            .frame(width: w * 2)
                            .offset(x: -phase * w)
                            .frame(width: w, alignment: .leading)
                        if indeterminate {
                            let slide = (sin(Double(t) * 2.6) + 1) / 2
                            fill
                                .mask(alignment: .leading) {
                                    Capsule().frame(width: w * 0.3).offset(x: CGFloat(slide) * w * 0.7)
                                }
                        } else {
                            fill
                                .mask(alignment: .leading) {
                                    Capsule().frame(width: max(4, w * value))
                                }
                                .shadow(color: Theme.accent.opacity(0.45), radius: 2.5)
                        }
                    }
                    .animation(.easeOut(duration: 0.4), value: value)
                }
            }
        }
        .frame(height: 4)
    }
}

struct HistoryRow: View {
    let entry: TransferHistoryEntry
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(entry.success ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: kindIcon(entry.kind)).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    Text(entry.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                Text(entry.route).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.date(entry.date)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Text(entry.success && entry.kind != .delete ? Fmt.size(entry.bytes) : entry.message)
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}
