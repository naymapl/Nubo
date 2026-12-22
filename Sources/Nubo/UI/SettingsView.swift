import SwiftUI
import AppKit

struct SettingsView: View {
    @AppStorage(AppLanguage.defaultsKey) private var language = AppLanguage.system.rawValue
    @AppStorage("showHiddenFiles") private var showHidden = false
    @AppStorage("maxConcurrentTransfers") private var maxConcurrent = 3
    @AppStorage("sftpConnections") private var sftpConnections = 4
    @AppStorage("notifications") private var notifications = true
    @AppStorage("showMenuBarIcon") private var showMenuBar = true
    @AppStorage(EditManager.editorDefaultsKey) private var editorPath = ""
    @State private var languageChanged = false

    var body: some View {
        TabView {
            Form {
                Picker(L("Language"), selection: $language) {
                    ForEach(AppLanguage.allCases) { l in Text(l.title).tag(l.rawValue) }
                }
                .onChange(of: language) { _, _ in languageChanged = true }
                if languageChanged {
                    Text(L("Restart the app to apply the language change."))
                        .font(.caption).foregroundStyle(.orange)
                }
                Toggle(L("Show hidden files by default"), isOn: $showHidden)
                Toggle(L("Show icon in the menu bar"), isOn: $showMenuBar)
                Toggle(L("Notify when transfers finish"), isOn: $notifications)
                UpdateSettings()
            }
            .formStyle(.grouped)
            .tabItem { Label(L("General"), systemImage: "gearshape") }

            SyncSettings()
                .tabItem { Label(L("Sync"), systemImage: "icloud") }

            EditorSettings(editorPath: $editorPath)
                .tabItem { Label(L("Editor"), systemImage: "pencil.and.outline") }

            Form {
                Stepper(value: $maxConcurrent, in: 1...8) {
                    LabeledContent(L("Simultaneous transfers"), value: "\(maxConcurrent)")
                }
                Stepper(value: $sftpConnections, in: 1...8) {
                    LabeledContent(L("SFTP connections per server"), value: "\(sftpConnections)")
                }
                Text(L("More SFTP connections speed up large files. If a server limits logins, choose 1. FTP opens a separate connection for each simultaneous transfer."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label(L("Transfers"), systemImage: "arrow.up.arrow.down") }
        }
        .frame(width: 500, height: 420)
    }
}

struct UpdateSettings: View {
    @AppStorage(Updater.autoCheckKey) private var autoCheck = true
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Section {
            Toggle(L("Check for updates automatically"), isOn: $autoCheck)
            LabeledContent {
                Button(L("Check Now")) { Task { await updater.check(userInitiated: true) } }
                    .disabled(updater.isChecking)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LF("Version %@", Updater.currentVersion))
                    Text(updater.isChecking ? L("Checking…")
                         : updater.lastCheck.map { LF("Last checked %@", Fmt.relative($0)) } ?? L("Not checked yet"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L("Updates"))
        } footer: {
            Text(L("Nubo asks GitHub once a day whether a new version is available. Nothing about you or your servers is sent."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct EditorSettings: View {
    @Binding var editorPath: String
    @State private var editors: [URL] = []

    var body: some View {
        Form {
            Section {
                Picker(L("Default editor"), selection: $editorPath) {
                    Label { Text(L("Default app for the file type")) } icon: { Image(systemName: "doc") }
                        .tag("")
                    Divider()
                    ForEach(allChoices, id: \.path) { app in
                        Label { Text(EditManager.appName(app)) } icon: { Image(nsImage: EditManager.appIcon(app)) }
                            .tag(app.path)
                    }
                }
                HStack {
                    Spacer()
                    Button(L("Other Application…")) {
                        if let url = EditManager.chooseApplication() { editorPath = url.path }
                    }
                }
            } footer: {
                Text(L("Used by “Edit” (⌘E). Saved changes are uploaded to the server automatically. “Edit With” in the context menu still lets you pick another app for a single file."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { editors = EditManager.installedEditors() }
    }

    private var allChoices: [URL] {
        var list = editors
        if !editorPath.isEmpty, !list.contains(where: { $0.path == editorPath }) {
            list.insert(URL(fileURLWithPath: editorPath), at: 0)
        }
        return list
    }
}

struct SyncSettings: View {
    @ObservedObject var store = FavoritesStore.shared
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { store.syncEnabled }, set: { on in
                    error = nil
                    if on {
                        do { try store.enableSync() } catch { self.error = error.localizedDescription }
                    } else {
                        store.disableSync()
                    }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Sync servers via iCloud Drive"))
                        Text(L("Names, addresses, users, ports, folders and colours."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(FavoritesStore.iCloudDriveURL == nil && !store.syncEnabled)
                if store.syncEnabled {
                    LabeledContent(L("Status")) {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.icloud").foregroundStyle(Theme.accent)
                            Text(store.lastSync.map { LF("Up to date · %@", Fmt.relative($0)) } ?? L("Waiting for iCloud…"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let url = FavoritesStore.cloudFileURL {
                        LabeledContent(L("File")) {
                            Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    }
                }
                if FavoritesStore.iCloudDriveURL == nil {
                    Label(L("iCloud Drive is turned off on this Mac. Turn it on in System Settings → Apple Account → iCloud."),
                          systemImage: "exclamationmark.icloud")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } footer: {
                Text(L("Turn this on on each Mac. Passwords stay in this Mac's Keychain and are not synced — on another Mac, Nubo asks for a server's password the first time you connect."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}
