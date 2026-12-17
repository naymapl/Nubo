import SwiftUI
import AppKit

struct ServerEditorView: View {
    let request: ServerEditorRequest
    @ObservedObject var browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var server: Server
    @State private var password = ""
    @State private var portText = ""
    @State private var addToFavorites = false
    @State private var quickAddress = ""
    @FocusState private var focus: Field?

    enum Field { case name, address, host }
    private enum Kind: String, CaseIterable { case sftp = "SFTP", ftp = "FTP", ftps = "FTPS" }

    init(request: ServerEditorRequest, browser: BrowserModel) {
        self.request = request
        self.browser = browser
        _server = State(initialValue: request.server)
        _portText = State(initialValue: request.server.port.map(String.init) ?? "")
        if request.mode == .edit {
            _password = State(initialValue: Keychain.get(account: Keychain.serverAccount(request.server.id)) ?? "")
        }
    }

    private var isQuick: Bool { request.mode == .quick }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                if isQuick {
                    Section {
                        TextField(L("Address"), text: $quickAddress, prompt: Text("sftp://user@host:22/path"))
                            .focused($focus, equals: .address)
                            .onChange(of: quickAddress) { _, _ in applyQuickAddress() }
                    } footer: {
                        Text(L("Paste a URL or user@host — the fields below fill in automatically."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker(L("Protocol"), selection: kindBinding) {
                        ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if server.proto.isTLS {
                        Picker(L("Encryption"), selection: $server.proto) {
                            Text(L("Explicit (AUTH TLS, port 21)")).tag(ServerProtocol.ftpsExplicit)
                            Text(L("Implicit (port 990)")).tag(ServerProtocol.ftpsImplicit)
                        }
                    }
                    LabeledContent(L("Server")) {
                        HStack(spacing: 6) {
                            TextField("", text: $server.host, prompt: Text("example.com"))
                                .focused($focus, equals: .host)
                            Text(":").foregroundStyle(.tertiary)
                            TextField("", text: $portText, prompt: Text(String(server.proto.defaultPort)))
                                .frame(width: 52)
                                .multilineTextAlignment(.trailing)
                        }
                        .labelsHidden()
                    }
                    TextField(L("User"), text: $server.user, prompt: Text(server.proto.isFTP ? "anonymous" : NSUserName()))
                    SecureField(L("Password"), text: $password,
                                prompt: Text(server.proto == .sftp ? L("optional with an SSH key") : ""))
                    if server.proto == .sftp {
                        LabeledContent(L("SSH key")) {
                            HStack {
                                TextField("", text: $server.keyPath, prompt: Text(L("default (~/.ssh, agent)")))
                                    .labelsHidden()
                                Button { chooseKey() } label: { Image(systemName: "key.fill") }
                                    .help(L("Choose…"))
                            }
                        }
                    }
                }
                Section(L("Folders")) {
                    TextField(L("Remote folder"), text: $server.remotePath, prompt: Text(L("home folder")))
                    LabeledContent(L("Local folder")) {
                        HStack {
                            TextField("", text: $server.localPath, prompt: Text(L("unchanged"))).labelsHidden()
                            Button { chooseLocalFolder() } label: { Image(systemName: "folder") }
                                .help(L("Choose…"))
                        }
                    }
                }
                if server.proto.isFTP {
                    Section(L("FTP options")) {
                        Picker(L("Mode"), selection: $server.passiveMode) {
                            Text(L("Passive (recommended)")).tag(true)
                            Text(L("Active")).tag(false)
                        }
                        Picker(L("File name encoding"), selection: $server.encoding) {
                            ForEach(TextEncodingChoice.allCases) { e in Text(e.title).tag(e) }
                        }
                        if server.proto.isTLS {
                            Toggle(L("Ignore certificate errors (self-signed)"), isOn: $server.ignoreCertificateErrors)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            footer
        }
        .frame(width: 540, height: isQuick ? 640 : 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { focus = isQuick ? .address : (server.name.isEmpty ? .name : nil) }
    }

    // MARK: Header with avatar, name and color

    private var header: some View {
        VStack(spacing: 10) {
            ServerAvatar(server: previewServer, size: 64)
                .padding(.top, 22)
            TextField(L("Server name"), text: $server.name, prompt: Text(namePlaceholder))
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
                .focused($focus, equals: .name)
                .padding(.horizontal, 40)
            HStack(spacing: 6) {
                ForEach(0..<Theme.palette.count, id: \.self) { i in
                    Circle()
                        .fill(Theme.gradient(i))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(.white, lineWidth: previewServer.colorIndex == i ? 2 : 0))
                        .shadow(color: .black.opacity(previewServer.colorIndex == i ? 0.3 : 0), radius: 2)
                        .scaleEffect(previewServer.colorIndex == i ? 1.15 : 1)
                        .onTapGesture { server.color = i }
                        .help(L("Color"))
                }
            }
            .animation(.easeOut(duration: 0.12), value: server.color)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [Theme.palette[previewServer.colorIndex].0.opacity(0.18), .clear],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private var previewServer: Server {
        var s = server
        if s.name.isEmpty && s.host.isEmpty { s.name = "?" }
        return s
    }

    private var namePlaceholder: String {
        server.host.isEmpty ? L("e.g. My website") : server.host
    }

    private var footer: some View {
        HStack {
            if isQuick {
                Toggle(L("Add to favorites"), isOn: $addToFavorites)
                    .toggleStyle(.checkbox)
            } else {
                Label(L("Passwords are stored in the macOS Keychain."), systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Cancel")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if !isQuick {
                Button(L("Save")) { save(); dismiss() }
                    .disabled(server.host.isEmpty)
            }
            Button(L("Connect")) { connect() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(server.host.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    // MARK: Logic

    private var kindBinding: Binding<Kind> {
        Binding(get: {
            switch server.proto {
            case .sftp: return .sftp
            case .ftp: return .ftp
            default: return .ftps
            }
        }, set: { k in
            switch k {
            case .sftp: server.proto = .sftp
            case .ftp: server.proto = .ftp
            case .ftps: if !server.proto.isTLS { server.proto = .ftpsExplicit }
            }
        })
    }

    private func applyQuickAddress() {
        guard let parsed = Server.parse(quick: quickAddress) else { return }
        server.proto = parsed.proto
        server.host = parsed.host
        if !parsed.user.isEmpty { server.user = parsed.user }
        portText = parsed.port.map(String.init) ?? ""
        if !parsed.remotePath.isEmpty { server.remotePath = parsed.remotePath }
    }

    private func normalized() -> Server {
        var s = server
        s.host = s.host.trimmingCharacters(in: .whitespaces)
        s.user = s.user.trimmingCharacters(in: .whitespaces)
        s.name = s.name.trimmingCharacters(in: .whitespaces)
        if s.name.isEmpty { s.name = s.host }
        s.port = Int(portText.trimmingCharacters(in: .whitespaces))
        if s.port == s.proto.defaultPort { s.port = nil }
        return s
    }

    private func save() {
        let s = normalized()
        FavoritesStore.shared.upsert(s)
        if password.isEmpty {
            Keychain.delete(account: Keychain.serverAccount(s.id))
        } else {
            Keychain.set(password, account: Keychain.serverAccount(s.id))
        }
    }

    private func connect() {
        let s = normalized()
        if !isQuick || addToFavorites { save() }
        dismiss()
        browser.connect(s, in: browser.pane(request.targetPane), password: password.isEmpty ? nil : password)
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.message = L("Choose a private key (not the .pub file)")
        if panel.runModal() == .OK, let url = panel.url {
            server.keyPath = url.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }
    }

    private func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { server.localPath = url.path }
    }
}
