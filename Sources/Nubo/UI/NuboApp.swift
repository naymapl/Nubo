import SwiftUI
import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        }
        Notifier.requestAuthorization()
        if Bundle.main.bundleIdentifier != nil {
            MainActor.assumeIsolated { Updater.shared.start() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "showMenuBarIcon") && UserDefaults.standard.object(forKey: "showMenuBarIcon") != nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = MainActor.assumeIsolated { TransferManager.shared.activeCount }
        if active > 0 {
            let quit = MainActor.assumeIsolated {
                Prompts.confirm(L("Transfers are in progress"), LF("%d transfers will be stopped. Quit anyway?", active), ok: L("Quit"))
            }
            return quit ? .terminateNow : .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            EditManager.shared.cleanUp()
            QuickLookController.shared.cleanUp()
        }
    }
}

struct NuboApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("showMenuBarIcon") private var showMenuBar = true

    var body: some Scene {
        WindowGroup(id: "browser", for: OpenRequest.self) { $request in
            BrowserView(request: request)
                .frame(minWidth: 820, minHeight: 480)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1280, height: 780)
        .commands { NuboCommands() }

        Settings { SettingsView() }

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarContent()
        } label: {
            Image(systemName: "cloud")
        }
    }
}

struct MenuBarContent: View {
    @ObservedObject var store = FavoritesStore.shared
    @ObservedObject var transfers = TransferManager.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let active = transfers.jobs.filter { $0.state.isActive || $0.state == .queued }.count
        if active > 0 {
            Text(LF("Active transfers: %d", active))
            Divider()
        }
        if store.servers.isEmpty && store.sshHosts.isEmpty {
            Text(L("No favorites yet"))
        }
        ForEach(store.filtered("")) { s in
            Button(s.displayName) { open(s.id) }
        }
        if !store.sshHosts.isEmpty {
            Divider()
            Text("~/.ssh/config")
            ForEach(store.sshHosts) { s in
                Button(s.displayName) { open(s.id) }
            }
        }
        Divider()
        Button(L("New Window")) { open(nil) }
        SettingsLink { Text(L("Settings…")) }
        Divider()
        Button(LF("Quit %@", AppInfo.name)) { NSApp.terminate(nil) }
    }

    private func open(_ id: UUID?) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "browser", value: OpenRequest(serverID: id))
    }
}

struct NuboCommands: Commands {
    @FocusedObject private var browser: BrowserModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L("Check for Updates…")) { Task { await Updater.shared.check(userInitiated: true) } }
        }
        CommandGroup(after: .newItem) {
            Button(L("New Tab")) {
                TabHelper.requestTab()
                openWindow(id: "browser", value: OpenRequest(asTab: true))
            }
            .keyboardShortcut("t", modifiers: .command)
            Divider()
            Button(L("Quick Connect…")) { browser?.quickConnect() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(browser == nil)
            Button(L("New favorite…")) { browser?.newFavorite() }
                .disabled(browser == nil)
            Button(L("Disconnect")) { browser?.active.disconnect() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(browser?.active.isRemote != true)
        }

        CommandMenu(L("Files")) {
            Button(L("New Folder…")) { browser?.active.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(L("New File…")) { browser?.active.newFile() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button(L("Transfer to Other Pane")) { browser?.active.transferSelectionToOtherPane() }
                .keyboardShortcut(.return, modifiers: .command)
            Button(L("Edit")) {
                if let p = browser?.active, let f = p.selectedFiles.first(where: { !$0.isDirectory }) { p.edit(f, with: nil) }
            }
            .keyboardShortcut("e", modifiers: .command)
            Button(L("Quick Look")) {
                if let p = browser?.active { p.quickLook(p.selectedFiles) }
            }
            .keyboardShortcut("y", modifiers: .command)
            Button(L("Rename…")) {
                if let p = browser?.active, let f = p.selectedFiles.first { p.rename(f) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button(L("Permissions…")) {
                if let b = browser { b.showPermissions(for: b.active, files: b.active.selectedFiles) }
            }
            .keyboardShortcut("i", modifiers: .command)
            Button(L("Copy Path")) {
                if let p = browser?.active { p.copyPaths(p.selectedFiles, asURL: false) }
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            Divider()
            Button(L("Delete…")) {
                if let p = browser?.active { p.delete(p.selectedFiles) }
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }

        CommandGroup(after: .toolbar) {
            Button(L("Refresh")) { Task { await browser?.active.refresh() } }
                .keyboardShortcut("r", modifiers: .command)
            Button(L("Show Hidden Files")) {
                if let p = browser?.active { p.showHidden.toggle() }
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Button(L("Enclosing Folder")) { browser?.active.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button(L("Back")) { browser?.active.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            Button(L("Forward")) { browser?.active.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            Button(L("Switch Pane")) {
                if let b = browser { b.activePaneID = b.other(of: b.active).id }
            }
            .keyboardShortcut(.tab, modifiers: .control)
            Divider()
            Button(L("Show Servers")) { browser?.active.showServers() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button(L("Show Transfers")) { browser?.showTransfers.toggle() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button(L("Show Connection Log")) { browser?.showLog() }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
        }
    }
}
