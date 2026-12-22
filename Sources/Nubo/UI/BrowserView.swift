import SwiftUI
import AppKit

struct OpenRequest: Codable, Hashable {
    var id = UUID()
    var serverID: UUID?
    var asTab = false
}

/// Opens new windows as tabs of the current window when requested.
@MainActor
enum TabHelper {
    static weak var pendingParent: NSWindow?
    static func requestTab() { pendingParent = NSApp.keyWindow ?? NSApp.mainWindow }
}

struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct BrowserView: View {
    let request: OpenRequest?
    @StateObject private var model = BrowserModel()
    @State private var didStart = false

    var body: some View {
        HSplitView {
            PaneView(pane: model.left, browser: model)
                .frame(minWidth: 340, maxWidth: .infinity)
            PaneView(pane: model.right, browser: model)
                .frame(minWidth: 340, maxWidth: .infinity)
        }
        .tint(Theme.accent)
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .toolbar { toolbar }
        .sheet(item: $model.editorRequest) { req in ServerEditorView(request: req, browser: model) }
        .sheet(item: $model.permissionsRequest) { req in PermissionsView(request: req, browser: model) }
        .sheet(item: $model.logRequest) { req in LogView(log: req.log) }
        .focusedSceneObject(model)
        .background(WindowAccessor { window in
            window.tabbingMode = .preferred
            window.titlebarSeparatorStyle = .line
            if request?.asTab == true, let parent = TabHelper.pendingParent, parent !== window {
                parent.addTabbedWindow(window, ordered: .above)
                window.makeKeyAndOrderFront(nil)
            }
            TabHelper.pendingParent = nil
        })
        .onReceive(NotificationCenter.default.publisher(for: .nuboShowTransfers)) { _ in
            if NSApp.keyWindow?.isKeyWindow == true && (model.left.isActive || model.right.isActive) {
                model.showTransfers = true
            }
        }
        .onDisappear { model.disconnectAll() }
        .task {
            guard !didStart else { return }
            didStart = true
            if let id = request?.serverID, let s = FavoritesStore.shared.server(id: id) {
                model.connect(s)
            } else {
                model.right.showingServers = true
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.active.showServers() } label: { Label(L("Servers"), systemImage: "square.grid.2x2") }
                .help(L("Show servers") + " (⇧⌘S)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.quickConnect() } label: { Label(L("Quick Connect"), systemImage: "bolt") }
                .help(L("Quick Connect…") + " (⌘K)")
            Button { model.active.transferSelectionToOtherPane() } label: {
                Label(L("Transfer"), systemImage: model.activePaneID == model.left.id ? "arrow.right" : "arrow.left")
            }
            .help(L("Transfer selection to the other pane") + " (⌘⏎)")
            .disabled(model.active.selectedItems.isEmpty || model.active.showingServers)
            Button { model.active.newFolder() } label: { Label(L("New Folder"), systemImage: "folder.badge.plus") }
                .help(L("New Folder…"))
                .disabled(model.active.showingServers)
            Button { model.showLog() } label: { Label(L("Log"), systemImage: "text.alignleft") }
                .help(L("Show Connection Log"))
            TransfersToolbarButton(isPresented: $model.showTransfers)
        }
    }
}

/// Toolbar button with a progress ring; opens the transfers popover.
struct TransfersToolbarButton: View {
    @Binding var isPresented: Bool
    @ObservedObject var manager = TransferManager.shared
    @State private var hover = false

    var body: some View {
        let active = manager.jobs.filter { $0.state.isActive || $0.state == .queued }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.doneBytes }
        // Deleting has no bytes to count, so then use the average of all jobs.
        let fraction = active.contains { $0.kind == .delete }
            ? active.reduce(0) { $0 + $1.fraction } / Double(active.count)
            : (total > 0 ? Double(done) / Double(total) : 0)
        let preparing = !active.isEmpty && active.allSatisfy { $0.state != .running && $0.state != .paused }
        Button { isPresented.toggle() } label: {
            ZStack {
                if active.isEmpty {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                } else {
                    TransferRing(fraction: fraction, preparing: preparing)
                }
            }
            .frame(width: 28, height: 28)
            .overlay(alignment: .topTrailing) {
                if active.count > 1 {
                    Text("\(active.count)")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(Circle().fill(Theme.accent))
                        .offset(x: 5, y: -4)
                }
            }
            .padding(3)
            .background(Circle().fill(Color.primary.opacity(isPresented ? 0.1 : (hover ? 0.06 : 0))))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .help(L("Transfers") + " (⌥⌘T)")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            TransfersView()
                .frame(width: 470, height: 440)
        }
    }
}

/// Circular progress with the percentage centered inside.
struct TransferRing: View {
    let fraction: Double
    let preparing: Bool
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: 2.25)
            if preparing {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(Theme.accentGradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
                Image(systemName: "ellipsis")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            } else {
                Circle()
                    .trim(from: 0, to: max(0.02, min(1, fraction)))
                    .stroke(AngularGradient(colors: [Theme.palette[5].0, Theme.accent, Theme.palette[1].1, Theme.palette[5].0],
                                            center: .center),
                            style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: fraction)
                percent
            }
        }
        .padding(1.25)
    }

    @ViewBuilder private var percent: some View {
        let value = Int((min(1, fraction) * 100).rounded(.down))
        if value >= 100 {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Theme.accent)
        } else {
            (Text("\(value)").font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
             + Text("%").font(.system(size: 6, weight: .bold, design: .rounded)).foregroundColor(.secondary))
                .fixedSize()
                .offset(x: 0.5)
        }
    }
}
