import AppKit

/// Modal dialogs built on NSAlert. All functions must run on the main thread.
enum Prompts {
    /// Runs `body` on the main thread synchronously (safe to call from background threads).
    static func onMain<T>(_ body: @escaping () -> T) -> T {
        if Thread.isMainThread { return body() }
        return DispatchQueue.main.sync { body() }
    }

    static func error(_ title: String, _ error: Error) {
        guard !error.isCancellation else { return }
        message(title, error.localizedDescription, style: .warning)
    }

    static func message(_ title: String, _ text: String, style: NSAlert.Style = .informational) {
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    static func confirm(_ title: String, _ text: String, ok: String, destructive: Bool = false) -> Bool {
        let a = NSAlert()
        a.alertStyle = destructive ? .critical : .warning
        a.messageText = title
        a.informativeText = text
        let b = a.addButton(withTitle: ok)
        let cancel = a.addButton(withTitle: L("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        if destructive {
            b.hasDestructiveAction = true
            // macOS takes Return away from destructive buttons when the alert opens; the user expects
            // it to confirm, so give it back once the alert is running.
            RunLoop.main.perform(inModes: [.modalPanel]) { b.keyEquivalent = "\r" }
        }
        return a.runModal() == .alertFirstButtonReturn
    }

    static func text(_ title: String, _ message: String = "", value: String = "", ok: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: ok)
        a.addButton(withTitle: L("Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        a.accessoryView = field
        a.window.initialFirstResponder = field
        // Select the base name (without extension) like Finder does.
        DispatchQueue.main.async {
            if let editor = field.currentEditor() {
                let ext = (value as NSString).pathExtension
                let len = ext.isEmpty ? value.count : value.count - ext.count - 1
                editor.selectedRange = NSRange(location: 0, length: max(0, (value as NSString).length - (value.count - len)))
            }
        }
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Password-style prompt with optional "remember" checkbox.
    static func secret(title: String, message: String, saveLabel: String?) -> (String, Bool)? {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: L("OK"))
        a.addButton(withTitle: L("Cancel"))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(field)
        var check: NSButton?
        if let saveLabel {
            let c = NSButton(checkboxWithTitle: saveLabel, target: nil, action: nil)
            c.state = .on
            stack.addArrangedSubview(c)
            check = c
        }
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: check == nil ? 24 : 50)
        a.accessoryView = stack
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return (field.stringValue, check?.state == .on)
    }

    static func confirmHostKey(server: String, message: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = LF("First connection to %@", server)
        a.informativeText = L("The server's identity (host key) is not yet known. Compare the fingerprint below with the one provided by your server administrator or hosting provider.")
            + "\n\n" + message
                .replacingOccurrences(of: "Are you sure you want to continue connecting (yes/no/[fingerprint])?", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        a.addButton(withTitle: L("Trust and connect"))
        a.addButton(withTitle: L("Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    enum ConflictChoice { case overwrite, resume, skip, rename, cancel }

    static func conflict(name: String, existingSize: Int64, newSize: Int64, existingDate: Date?, newDate: Date?, canResume: Bool) -> (ConflictChoice, Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = LF("“%@” already exists at the destination.", name)
        a.informativeText = LF("Existing: %@, %@\nNew: %@, %@",
                               Fmt.size(existingSize), Fmt.date(existingDate), Fmt.size(newSize), Fmt.date(newDate))
        var choices: [ConflictChoice] = [.overwrite]
        a.addButton(withTitle: L("Replace"))
        if canResume { a.addButton(withTitle: L("Resume")); choices.append(.resume) }
        a.addButton(withTitle: L("Skip")); choices.append(.skip)
        a.addButton(withTitle: L("Keep both")); choices.append(.rename)
        a.addButton(withTitle: L("Stop")); choices.append(.cancel)
        a.showsSuppressionButton = true
        a.suppressionButton?.title = L("Apply to all")
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let choice = (r >= 0 && r < choices.count) ? choices[r] : .cancel
        return (choice, a.suppressionButton?.state == .on)
    }
}
