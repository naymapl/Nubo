import SwiftUI
import AppKit

struct PaneView: View {
    @ObservedObject var pane: PaneModel
    @ObservedObject var browser: BrowserModel
    @ObservedObject var store = FavoritesStore.shared
    @State private var editingPath = false
    @State private var pathText = ""
    @FocusState private var pathFocused: Bool
    @State private var locationHover = false

    private var isActive: Bool { browser.activePaneID == pane.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !pane.showingServers {
                pathBar
            }
            Divider().opacity(0.6)
            errorBanner
            ZStack {
                if pane.showingServers {
                    ServerListView(pane: pane, browser: browser)
                } else {
                    FileListView(pane: pane)
                    if pane.visible.isEmpty && !pane.isLoading && pane.errorMessage == nil {
                        emptyFolder
                    }
                }
                if pane.isConnecting { connectingOverlay }
            }
            if !pane.showingServers {
                Divider().opacity(0.6)
                statusBar
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.accentGradient)
                .frame(height: 2)
                .opacity(isActive ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: isActive)
        }
        .animation(.easeOut(duration: 0.15), value: pane.showingServers)
        .animation(.easeOut(duration: 0.2), value: pane.errorMessage)
        .simultaneousGesture(TapGesture().onEnded { browser.activePaneID = pane.id })
        .onChange(of: pane.path) { _, _ in editingPath = false }
    }

    // MARK: Header (location + navigation)

    private var header: some View {
        HStack(spacing: 8) {
            locationMenu
            Spacer(minLength: 4)
            if !pane.showingServers {
                IconButton(systemImage: "chevron.left", help: L("Back"), disabled: !pane.canGoBack) { pane.goBack() }
                IconButton(systemImage: "chevron.right", help: L("Forward"), disabled: !pane.canGoForward) { pane.goForward() }
                IconButton(systemImage: "arrow.up", help: L("Enclosing folder"), disabled: pane.path == "/") { pane.goUp() }
                Group {
                    if pane.isLoading {
                        ProgressView().controlSize(.small).frame(width: 24, height: 22)
                    } else {
                        IconButton(systemImage: "arrow.clockwise", help: L("Refresh")) { Task { await pane.refresh() } }
                    }
                }
                if pane.isRemote {
                    Divider().frame(height: 16).padding(.horizontal, 2)
                    IconButton(systemImage: "eject", help: L("Disconnect")) { pane.disconnect() }
                }
            } else if pane.isRemote || !pane.files.isEmpty {
                Button(L("Back to files")) { pane.showingServers = false }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var locationMenu: some View {
        Button(action: showLocationMenu) {
            HStack(spacing: 8) {
                if pane.showingServers {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accentGradient))
                } else if let s = pane.server {
                    ServerAvatar(server: s, size: 26, showBadge: false)
                } else {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.gradient(7)))
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(pane.showingServers ? L("Servers") : pane.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .padding(.leading, 3)
            .padding(.trailing, 9)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(locationHover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { locationHover = $0 }
        .fixedSize()
    }

    private func showLocationMenu() {
        browser.activePaneID = pane.id
        let menu = NSMenu()
        func item(_ title: String, _ image: String?, _ action: @escaping () -> Void) -> ClosureMenuItem {
            let i = ClosureMenuItem(title: title, action: action)
            if let image { i.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
            menu.addItem(i)
            return i
        }
        _ = item(L("This Mac"), "laptopcomputer") { pane.disconnect(); pane.showingServers = false }
        _ = item(L("Servers…"), "square.grid.2x2") { pane.showServers() }
        if !store.servers.isEmpty || !store.sshHosts.isEmpty {
            menu.addItem(.separator())
            for s in store.filtered("") + store.sshHosts {
                let i = item(s.displayName, nil) { browser.connect(s, in: pane) }
                let avatar = NSHostingView(rootView: ServerAvatar(server: s, size: 16, showBadge: false).padding(1))
                avatar.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
                if let rep = avatar.bitmapImageRepForCachingDisplay(in: avatar.bounds) {
                    avatar.cacheDisplay(in: avatar.bounds, to: rep)
                    let img = NSImage(size: avatar.bounds.size)
                    img.addRepresentation(rep)
                    i.image = img
                }
                if pane.server?.id == s.id { i.state = .on }
            }
        }
        if pane.isRemote {
            menu.addItem(.separator())
            _ = item(L("Show Connection Log"), "text.alignleft") { browser.showLog(for: pane) }
            _ = item(L("Disconnect"), "eject") { pane.disconnect() }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private var subtitle: String {
        if pane.showingServers { return LF("%d saved", store.servers.count) }
        if let s = pane.server { return s.fromSSHConfig ? "SFTP · ~/.ssh/config" : s.subtitle }
        return L("Local files")
    }

    // MARK: Path bar

    private var pathBar: some View {
        HStack(spacing: 6) {
            if editingPath {
                TextField(L("Path"), text: $pathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .focused($pathFocused)
                    .onSubmit {
                        let p = pathText.trimmingCharacters(in: .whitespaces)
                        editingPath = false
                        guard !p.isEmpty else { return }
                        Task { await pane.navigate(to: p.hasPrefix("/") || p.hasPrefix("~") ? p : Path.join(pane.path, p)) }
                    }
                    .onExitCommand { editingPath = false }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(pane.ancestors.enumerated()), id: \.offset) { i, p in
                            if i > 0 {
                                Image(systemName: "chevron.compact.right")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.quaternary)
                            }
                            BreadcrumbButton(title: p == "/" ? (pane.isRemote ? "/" : "Macintosh HD") : Path.name(p),
                                             isLast: i == pane.ancestors.count - 1) {
                                Task { await pane.navigate(to: p) }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .defaultScrollAnchor(.trailing)
                .onTapGesture(count: 2) { beginEditing() }
            }
            IconButton(systemImage: editingPath ? "xmark" : "character.cursor.ibeam", help: L("Type a path")) {
                if editingPath { editingPath = false } else { beginEditing() }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 28)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.045))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5)
        }
    }

    private func beginEditing() {
        pathText = pane.path
        editingPath = true
        DispatchQueue.main.async { pathFocused = true }
    }

    // MARK: States

    private var emptyFolder: some View {
        VStack(spacing: 6) {
            Image(systemName: pane.filter.isEmpty ? "folder" : "magnifyingglass")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(pane.filter.isEmpty ? L("This folder is empty") : L("Nothing found"))
                .foregroundStyle(.secondary)
            if pane.filter.isEmpty {
                Text(L("Drop files here to copy them."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .allowsHitTesting(false)
    }

    private var connectingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text(L("Connecting…")).font(.headline)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)
    }

    @ViewBuilder private var errorBanner: some View {
        if let err = pane.errorMessage, !pane.isConnecting {
            let parts = err.components(separatedBy: "\n\n")
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(parts[0])
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if parts.count > 1 {
                        Text(parts.dropFirst().joined(separator: "\n"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .textSelection(.enabled)
                Spacer(minLength: 0)
                Button { pane.errorMessage = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Close"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.orange.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.30), lineWidth: 0.75)
            )
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(statusText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                TextField(L("Filter"), text: $pane.filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .frame(width: 110)
                if !pane.filter.isEmpty {
                    Button { pane.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            Button { pane.showHidden.toggle() } label: {
                Image(systemName: pane.showHidden ? "eye" : "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(pane.showHidden ? Theme.accent : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(L("Show hidden files"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var statusText: String {
        let total = pane.visible.count
        let sel = pane.selectedFiles
        if sel.isEmpty { return LF("%d items", total) }
        let bytes = sel.filter { !$0.isDirectory }.reduce(Int64(0)) { $0 + $1.size }
        return LF("%d of %d selected", sel.count, total) + (bytes > 0 ? " · " + Fmt.size(bytes) : "")
    }
}

struct BreadcrumbButton: View {
    let title: String
    let isLast: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? Color.primary : Color.secondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.primary.opacity(0.07) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
