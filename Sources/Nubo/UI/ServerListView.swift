import SwiftUI

/// The server picker shown inside a pane (favorites grid + ~/.ssh/config hosts).
struct ServerListView: View {
    @ObservedObject var pane: PaneModel
    @ObservedObject var browser: BrowserModel
    @ObservedObject var store = FavoritesStore.shared
    @State private var query = ""
    @State private var selected: UUID?
    @FocusState private var searchFocused: Bool

    /// The typed text, when it looks like an address rather than a search.
    private var quickTarget: Server? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !q.contains(" ") else { return nil }
        let looksLikeAddress = q.contains("://") || q.contains("@")
            || (q.contains(".") && store.filtered(q).isEmpty && store.filteredSSHHosts(q).isEmpty)
        guard looksLikeAddress, var s = Server.parse(quick: q), s.host.contains(".") || q.contains("@") || q.contains("://") else { return nil }
        s.name = s.host
        return s
    }

    private func connectQuick(_ s: Server) {
        query = ""
        browser.connect(s, in: pane)
    }

    /// Enter: connect to a typed address, otherwise to the first matching server.
    private func submit() {
        if let t = quickTarget { connectQuick(t); return }
        let first = store.filtered(query).first ?? store.filteredSSHHosts(query).first
        if let first, !query.isEmpty {
            query = ""
            browser.connect(first, in: pane)
        }
    }
    @Environment(\.openWindow) private var openWindow

    private func duplicate(_ s: Server) {
        let copy = store.duplicate(s)
        selected = copy.id
        browser.editFavorite(copy)
    }

    private func isOpenElsewhere(_ s: Server) -> Bool {
        [browser.left, browser.right].contains { $0.isRemote && $0.server?.id == s.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: quickTarget == nil ? "magnifyingglass" : "bolt.fill")
                        .foregroundStyle(quickTarget == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.accent))
                        .frame(width: 14)
                    TextField(L("Search or enter an address (sftp://user@host)"), text: $query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit(submit)
                        .onExitCommand { query = "" }
                    if let target = quickTarget {
                        Button(action: { connectQuick(target) }) {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold))
                                Text(L("Connect"))
                                Text("⏎").opacity(0.75)
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.accent))
                        }
                        .buttonStyle(.plain)
                        .help(LF("Connect to %@", target.host))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    } else if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, quickTarget == nil ? 9 : 4)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(searchFocused ? Theme.accent.opacity(0.55) : .clear, lineWidth: 1))
                .animation(.easeOut(duration: 0.15), value: quickTarget?.host)
                Button { browser.newFavorite() } label: {
                    Image(systemName: "plus").frame(width: 16, height: 16)
                }
                .help(L("New favorite…"))
                Menu {
                    Button(L("Quick Connect…")) { browser.quickConnect(in: pane) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("More"))
            }
            .controlSize(.regular)
            .padding(12)

            let favs = store.filtered(query)
            let hosts = store.filteredSSHHosts(query)
            if favs.isEmpty && hosts.isEmpty, let target = quickTarget {
                quickHint(target)
            } else if favs.isEmpty && hosts.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !favs.isEmpty {
                            section(L("Favorites"), favs)
                        }
                        if !hosts.isEmpty {
                            section("~/.ssh/config", hosts)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func section(_ title: String, _ servers: [Server]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            LazyVStack(spacing: 4) {
                ForEach(servers) { s in
                    ServerRow(server: s,
                              title: store.titleParts(s),
                              lastConnected: store.lastConnected[s.id],
                              isOpen: isOpenElsewhere(s),
                              selected: selected == s.id,
                              select: { selected = s.id },
                              connect: { browser.connect(s, in: pane) },
                              edit: s.fromSSHConfig ? nil : { browser.editFavorite(s) },
                              duplicate: s.fromSSHConfig ? nil : { duplicate(s) })
                        .contextMenu { menu(for: s) }
                }
            }
        }
    }

    @ViewBuilder private func menu(for s: Server) -> some View {
        Button(L("Connect")) { browser.connect(s, in: pane) }
        Button(L("Open in New Tab")) {
            TabHelper.requestTab()
            openWindow(id: "browser", value: OpenRequest(serverID: s.id, asTab: true))
        }
        Button(L("Open in New Window")) { openWindow(id: "browser", value: OpenRequest(serverID: s.id)) }
        Divider()
        if s.fromSSHConfig {
            Button(L("Save as Favorite…")) {
                var copy = s
                copy.id = UUID()
                copy.fromSSHConfig = false
                browser.editorRequest = ServerEditorRequest(mode: .new, server: copy, targetPane: pane.id)
            }
        } else {
            Button(L("Edit…")) { browser.editFavorite(s) }
            Button(L("Duplicate")) { duplicate(s) }
            Button(L("Copy URL")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s.url(for: s.remotePath.isEmpty ? "/" : s.remotePath), forType: .string)
            }
            Divider()
            Button(L("Delete"), role: .destructive) {
                if Prompts.confirm(LF("Delete favorite “%@”?", s.displayName), L("The saved password will also be removed from the Keychain."), ok: L("Delete"), destructive: true) {
                    store.delete(s)
                }
            }
        }
    }

    private func quickHint(_ t: Server) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.accent)
            Text(LF("Press Return to connect to %@", (t.user.isEmpty ? "" : t.user + "@") + t.host))
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
            Text(t.proto.title + (t.port.map { " · " + LF("port %d", $0) } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("Not saved as a favorite. Use + to save a server for later."))
                .font(.caption).foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: query.isEmpty ? "server.rack" : "magnifyingglass")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accentGradient)
            Text(query.isEmpty ? L("No servers yet") : L("Nothing found"))
                .font(.title3.weight(.semibold))
            if query.isEmpty {
                Text(L("Add a server to keep its address, login and folders in one place."))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 280)
                Button(L("Add Server…")) { browser.newFavorite() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct ServerRow: View {
    let server: Server
    let title: (String, String?)
    let lastConnected: Date?
    let isOpen: Bool
    let selected: Bool
    let select: () -> Void
    let connect: () -> Void
    let edit: (() -> Void)?
    let duplicate: (() -> Void)?
    @State private var hover = false
    @State private var copied = false

    private var showActions: Bool { hover || selected }

    /// Initials from the shown title (the domain), colour kept from the full name.
    private var avatarServer: Server {
        var s = server
        s.color = server.colorIndex
        if title.1 != nil { s.name = title.0 }
        return s
    }

    var body: some View {
        HStack(spacing: 12) {
            ServerAvatar(server: avatarServer, size: 28, showBadge: false, settingsStyle: true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title.0)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(hover || selected ? Color.primary : Color.primary.opacity(0.52))
                        .tracking(-0.1)
                        .lineLimit(1)
                    if isOpen {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                            .help(L("Connected in a pane"))
                    }
                }

            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                if let provider = title.1 {
                    Text(provider)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                Text(addressLine)
                    .font(.system(size: 11, weight: .regular))
                    .tracking(0.15)
                    .foregroundStyle(active ? Color.primary.opacity(0.75) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProtocolPill(proto: server.proto)
            }
            .layoutPriority(-1)
            ZStack(alignment: .trailing) {
            if showActions {
                HStack(spacing: 6) {
                    if let edit {
                        RowActionButton(systemImage: "pencil", help: L("Edit…"), action: edit)
                    }
                    if let duplicate {
                        RowActionButton(systemImage: "plus.square.on.square", help: L("Duplicate"), action: duplicate)
                    }
                    RowActionButton(systemImage: copied ? "checkmark" : "doc.on.doc", help: L("Copy URL")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(server.url(for: server.remotePath.isEmpty ? "/" : server.remotePath), forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    }
                    Button(action: connect) {
                        Text(L("Connect"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if let lastConnected {
                Text(Fmt.relative(lastConnected))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .transition(.opacity)
            }
            }
            .frame(width: 176, alignment: .trailing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                shape.fill(Color.primary.opacity(0.04))
                // Accent wash that fades from the left edge.
                shape.fill(LinearGradient(colors: [Theme.accent.opacity(selected ? 0.24 : 0.20),
                                                   Theme.accent.opacity(selected ? 0.10 : 0.05)],
                                          startPoint: .leading, endPoint: .trailing))
                    .opacity(active ? 1 : 0)
            }
        }
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 3, topTrailingRadius: 3, style: .continuous)
                .fill(Theme.accent)
                .frame(width: 3)
                .padding(.vertical, 7)
                .scaleEffect(x: 1, y: active ? 1 : 0.2, anchor: .center)
                .opacity(active ? 1 : 0)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hover = $0 }
        .pointingHandCursor()
        .onTapGesture(count: 2, perform: connect)
        .onTapGesture(perform: select)
        .animation(.easeOut(duration: 0.14), value: showActions)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: active)
    }

    private var active: Bool { hover || selected }

    private var addressLine: String {
        if server.fromSSHConfig { return "~/.ssh/config" }
        var s = ""
        if !server.user.isEmpty { s += server.user + "@" }
        s += server.host
        if let p = server.port, p != server.proto.defaultPort { s += ":\(p)" }
        return s
    }
}

struct RowActionButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 27, height: 25)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.1 : 0.05)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Small coloured label for the connection type.
struct ProtocolPill: View {
    let proto: ServerProtocol
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(proto.shortTitle)
            .font(.system(size: 8.5, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(scheme == .dark ? Color(white: 0.38) : Color(red: 0.27, green: 0.27, blue: 0.26)))
    }
}

extension View {
    /// Pointing-hand cursor while the pointer is over this view.
    @ViewBuilder func pointingHandCursor() -> some View {
        if #available(macOS 15.0, *) {
            self.pointerStyle(.link)
        } else {
            self.onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.pointingHand.set()
                case .ended: NSCursor.arrow.set()
                }
            }
        }
    }
}
