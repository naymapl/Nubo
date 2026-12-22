import SwiftUI
import AppKit
import Quartz
import UniformTypeIdentifiers

enum PaneDrag {
    static let type = NSPasteboard.PasteboardType("pl.nubo.pane-item")

    static func payload(pane: UUID, path: String) -> String {
        let d = try! JSONSerialization.data(withJSONObject: ["pane": pane.uuidString, "path": path])
        return String(decoding: d, as: UTF8.self)
    }

    static func decode(_ s: String) -> (UUID, String)? {
        guard let d = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let p = obj["pane"], let id = UUID(uuidString: p), let path = obj["path"] else { return nil }
        return (id, path)
    }
}

/// File promise (for drags to Finder) that also carries our internal pane payload.
final class RemoteFilePromiseProvider: NSFilePromiseProvider {
    var payload = ""
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [PaneDrag.type]
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == PaneDrag.type ? payload : super.pasteboardPropertyList(forType: type)
    }
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == PaneDrag.type ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
}

/// A row in the outline: a file plus its lazily loaded children.
final class FileNode: NSObject {
    let file: RemoteFile
    var children: [FileNode]?
    var loading = false
    init(_ file: RemoteFile) { self.file = file }
}

final class FileOutlineView: NSOutlineView {
    weak var coordinator: FileListView.Coordinator?

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 49: coordinator?.quickLook(); return                        // space
        case 36, 76:                                                     // return / enter: rename, like Finder
            if coordinator?.beginRenameOfSelection() != true { coordinator?.openSelection() }
            return
        case 51, 117: coordinator?.deleteSelection(); return             // delete
        case 125 where cmd: coordinator?.openSelection(); return         // ⌘↓
        case 126 where cmd: coordinator?.pane.goUp(); return             // ⌘↑
        default: super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { coordinator?.becameActive() }
        return ok
    }

    /// Finder-style "slow second click": clicking the name of the already selected item renames it.
    private var pendingRename: DispatchWorkItem?

    func cancelPendingRename() {
        pendingRename?.cancel()
        pendingRename = nil
    }

    override func mouseDown(with event: NSEvent) {
        cancelPendingRename()
        let wasActive = window?.firstResponder === self
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let onName = row >= 0 && coordinator?.nameTextFrame(row: row)?.contains(point) == true
        let wasOnlySelection = row >= 0 && selectedRowIndexes == IndexSet(integer: row)
        coordinator?.becameActive()
        super.mouseDown(with: event)   // returns after the mouse goes up (or after a drag)
        guard event.clickCount == 1, wasActive, onName, wasOnlySelection,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              let window else { return }
        let up = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard hypot(up.x - point.x, up.y - point.y) < 4 else { return }   // it was a drag
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.selectedRowIndexes == IndexSet(integer: row) else { return }
            _ = self.coordinator?.beginRename(row: row)
        }
        pendingRename = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
    }

    // Quick Look panel support
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = QuickLookController.shared }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}

/// Header menu that shows/hides optional columns.
final class ColumnMenuDelegate: NSObject, NSMenuDelegate {
    weak var outline: NSOutlineView?
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let outline else { return }
        for col in outline.tableColumns where col.identifier.rawValue != "name" {
            let item = ClosureMenuItem(title: col.title) { col.isHidden.toggle() }
            item.state = col.isHidden ? .off : .on
            menu.addItem(item)
        }
    }
}

struct FileListView: NSViewRepresentable {
    @ObservedObject var pane: PaneModel

    func makeCoordinator() -> Coordinator { Coordinator(pane: pane) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FileOutlineView()
        let c = context.coordinator
        outline.coordinator = c
        c.outline = outline
        outline.style = .inset
        outline.usesAlternatingRowBackgroundColors = false
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.rowHeight = 20
        outline.intercellSpacing = NSSize(width: 8, height: 1)
        outline.indentationPerLevel = 13
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.gridStyleMask = []
        outline.backgroundColor = .clear

        func addColumn(_ id: String, _ title: String, width: CGFloat, min: CGFloat, key: SortKey, right: Bool = false, hidden: Bool = false) {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = min
            col.isHidden = hidden
            col.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true)
            if right { col.headerCell.alignment = .right }
            col.headerCell.font = .systemFont(ofSize: 11)
            outline.addTableColumn(col)
        }
        addColumn("name", L("Name"), width: 280, min: 140, key: .name)
        addColumn("size", L("Size"), width: 76, min: 50, key: .size, right: true)
        addColumn("modified", L("Modified"), width: 150, min: 90, key: .modified)
        addColumn("permissions", L("Permissions"), width: 88, min: 60, key: .permissions, hidden: !pane.isRemote)
        addColumn("owner", L("Owner"), width: 80, min: 40, key: .owner, hidden: true)
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.sortDescriptors = [NSSortDescriptor(key: SortKey.name.rawValue, ascending: true)]

        let headerMenu = NSMenu()
        headerMenu.delegate = c.columnMenu
        c.columnMenu.outline = outline
        outline.headerView?.menu = headerMenu

        outline.dataSource = c
        outline.delegate = c
        outline.target = c
        outline.doubleAction = #selector(Coordinator.doubleClick(_:))
        outline.registerForDraggedTypes([.fileURL, PaneDrag.type])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        outline.draggingDestinationFeedbackStyle = .sourceList

        let menu = NSMenu()
        menu.delegate = c
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        c.reload()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.pane = pane
        if c.version != pane.listVersion { c.reload() }
        if let col = c.outline?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("permissions")), c.lastRemote != pane.isRemote {
            col.isHidden = !pane.isRemote
            c.lastRemote = pane.isRemote
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSFilePromiseProviderDelegate, NSTextFieldDelegate {
        var pane: PaneModel
        weak var outline: FileOutlineView?
        var roots: [FileNode] = []
        var version = -1
        var lastRemote: Bool?
        let columnMenu = ColumnMenuDelegate()
        private var expanded = Set<String>()
        private var expandedIdentity = ""
        private var syncing = false
        private var iconCache: [String: NSImage] = [:]
        private let promiseQueue: OperationQueue = {
            let q = OperationQueue()
            q.qualityOfService = .userInitiated
            return q
        }()

        init(pane: PaneModel) {
            self.pane = pane
            super.init()
            pane.inlineRename = { [weak self] file in self?.beginRename(path: file.path) ?? false }
        }

        // MARK: Inline rename

        private var renaming: (node: FileNode, field: NSTextField)?
        private var renameCancelled = false

        func nameTextFrame(row: Int) -> NSRect? {
            guard let outline, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView,
                  let tf = cell.textField else { return nil }
            // Only the text itself counts, not the empty space after a short name.
            let width = min(tf.bounds.width, tf.attributedStringValue.size().width + 6)
            return outline.convert(NSRect(x: 0, y: 0, width: width, height: tf.bounds.height), from: tf)
        }

        @discardableResult
        func beginRenameOfSelection() -> Bool {
            guard let outline, outline.selectedRowIndexes.count == 1 else { return false }
            return beginRename(row: outline.selectedRow)
        }

        func beginRename(path: String) -> Bool {
            guard let outline else { return false }
            for r in 0..<outline.numberOfRows where (outline.item(atRow: r) as? FileNode)?.file.path == path {
                outline.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
                return beginRename(row: r)
            }
            return false
        }

        func beginRename(row: Int) -> Bool {
            guard let outline, renaming == nil, let node = outline.item(atRow: row) as? FileNode else { return false }
            outline.scrollRowToVisible(row)
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let tf = cell.textField else { return false }
            outline.cancelPendingRename()
            renaming = (node, tf)
            renameCancelled = false
            tf.stringValue = node.file.name
            tf.isEditable = true
            tf.isSelectable = true
            tf.drawsBackground = true
            tf.backgroundColor = .textBackgroundColor
            tf.focusRingType = .exterior
            tf.lineBreakMode = .byClipping
            tf.delegate = self
            outline.window?.makeFirstResponder(tf)
            // Select the name without its extension, like Finder.
            let name = node.file.name as NSString
            let ext = name.pathExtension
            let length = (!node.file.isDirectory && !ext.isEmpty && name.length > ext.count + 1)
                ? name.length - ext.count - 1 : name.length
            tf.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
            return true
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard renaming != nil else { return false }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                renameCancelled = true
                outline?.window?.makeFirstResponder(outline)
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.insertTab(_:)) {
                outline?.window?.makeFirstResponder(outline)
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let (node, tf) = renaming else { return }
            renaming = nil
            let newName = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            tf.isEditable = false
            tf.isSelectable = false
            tf.drawsBackground = false
            tf.focusRingType = .none
            tf.lineBreakMode = .byTruncatingMiddle
            tf.delegate = nil
            tf.stringValue = node.file.name
            if outline?.window?.firstResponder !== outline { outline?.window?.makeFirstResponder(outline) }
            guard !renameCancelled, !newName.isEmpty, newName != node.file.name else { return }
            if newName.contains("/") {
                NSSound.beep()
                return
            }
            tf.stringValue = newName   // show the new name right away
            pane.rename(node.file, to: newName)
        }

        // MARK: Loading

        func reload() {
            guard let outline else { return }
            version = pane.listVersion
            let identity = pane.fs.identity + pane.path
            if identity != expandedIdentity {
                // Different folder: forget which subfolders were open.
                expanded.removeAll()
                expandedIdentity = identity
            }
            roots = pane.visible.map(FileNode.init)
            syncing = true
            outline.reloadData()
            reexpand(roots)
            restoreSelection()
            syncing = false
        }

        private func reexpand(_ nodes: [FileNode]) {
            for n in nodes where n.file.isDirectory && expanded.contains(n.file.path) {
                outline?.expandItem(n)
            }
        }

        private func restoreSelection() {
            guard let outline else { return }
            var set = IndexSet()
            for row in 0..<outline.numberOfRows {
                if let n = outline.item(atRow: row) as? FileNode, pane.selection.contains(n.file.path) { set.insert(row) }
            }
            outline.selectRowIndexes(set, byExtendingSelection: false)
            if let first = set.first { outline.scrollRowToVisible(first) }
            pane.selectedItems = set.compactMap { (outline.item(atRow: $0) as? FileNode)?.file }
        }

        private func loadChildren(_ node: FileNode) {
            guard !node.loading else { return }
            node.loading = true
            let fs = pane.fs
            Task {
                do {
                    let list = try await fs.list(node.file.path)
                    guard fs === pane.fs else { return }
                    node.children = pane.arrange(list).map(FileNode.init)
                } catch {
                    node.children = []
                    pane.errorMessage = error.localizedDescription
                }
                node.loading = false
                syncing = true
                outline?.reloadItem(node, reloadChildren: true)
                if expanded.contains(node.file.path) {
                    outline?.expandItem(node)
                    reexpand(node.children ?? [])
                }
                syncing = false
            }
        }

        func becameActive() {
            if pane.browser?.activePaneID != pane.id { pane.browser?.activePaneID = pane.id }
        }

        var selectedFiles: [RemoteFile] {
            guard let outline else { return [] }
            return outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? FileNode)?.file }
        }

        // MARK: Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? FileNode else { return roots.count }
            return node.children?.count ?? 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? FileNode else { return roots[index] }
            return node.children![index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? FileNode)?.file.isDirectory ?? false
        }

        func outlineViewItemWillExpand(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
            expanded.insert(node.file.path)
            if node.children == nil { loadChildren(node) }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FileNode, !syncing else { return }
            expanded.remove(node.file.path)
        }

        // MARK: Cells

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let col = tableColumn, let node = item as? FileNode else { return nil }
            let f = node.file
            let id = col.identifier
            let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? makeCell(id)
            let text: String
            switch id.rawValue {
            case "name":
                text = f.name
                cell.imageView?.image = icon(for: f)
                cell.imageView?.alphaValue = f.isHidden ? 0.8 : 1
            case "size": text = f.isDirectory ? "—" : Fmt.size(f.size)
            case "modified": text = Fmt.date(f.modified)
            case "permissions": text = Fmt.permissions(f.permissions, isDirectory: f.isDirectory, isSymlink: f.isSymlink)
            default: text = f.owner ?? ""
            }
            cell.textField?.stringValue = text
            if id.rawValue == "name" {
                // Hidden files: grey italics, still easy to read.
                cell.textField?.textColor = f.isHidden ? .secondaryLabelColor : .labelColor
                cell.textField?.font = f.isHidden ? Self.hiddenNameFont : Self.nameFont
            }
            return cell
        }

        private static let nameFont = NSFont.systemFont(ofSize: 12)
        private static let hiddenNameFont = NSFont(
            descriptor: nameFont.fontDescriptor.withSymbolicTraits(.italic), size: 12) ?? nameFont

        private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = id.rawValue == "name" ? .byTruncatingMiddle : .byTruncatingTail
            switch id.rawValue {
            case "name": tf.font = Self.nameFont
            case "permissions": tf.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            default: tf.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            }
            if id.rawValue == "size" { tf.alignment = .right }
            if id.rawValue != "name" { tf.textColor = .secondaryLabelColor }
            cell.addSubview(tf)
            cell.textField = tf
            if id.rawValue == "name" {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(iv)
                cell.imageView = iv
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 0),
                    iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 16),
                    iv.heightAnchor.constraint(equalToConstant: 16),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
                ])
            } else {
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 0).isActive = true
            }
            NSLayoutConstraint.activate([
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private func icon(for f: RemoteFile) -> NSImage {
            if pane.fs.isLocal {
                let img = NSWorkspace.shared.icon(forFile: f.path)
                img.size = NSSize(width: 32, height: 32)
                return img
            }
            let key = f.isDirectory ? "/dir" : (f.name as NSString).pathExtension.lowercased()
            if let c = iconCache[key] { return c }
            let type: UTType = f.isDirectory ? .folder : (UTType(filenameExtension: key) ?? .data)
            let img = NSWorkspace.shared.icon(for: type)
            img.size = NSSize(width: 32, height: 32)
            iconCache[key] = img
            return img
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !syncing else { return }
            let sel = selectedFiles
            pane.selectedItems = sel
            pane.selection = Set(sel.map(\.path))
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let d = outlineView.sortDescriptors.first, let key = SortKey(rawValue: d.key ?? "") else { return }
            pane.sortKey = key
            pane.ascending = d.ascending
        }

        // MARK: Actions

        @objc func doubleClick(_ sender: Any?) {
            outline?.cancelPendingRename()
            guard let outline, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
            pane.open(node.file)
        }

        func openSelection() {
            let sel = selectedFiles
            if sel.count == 1 { pane.open(sel[0]) }
            else if sel.allSatisfy({ !$0.isDirectory }) { sel.forEach(pane.open) }
        }

        func deleteSelection() { pane.delete(selectedFiles) }

        func quickLook() {
            let sel = selectedFiles
            if !sel.isEmpty { pane.quickLook(sel) }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline else { return }
            let clicked = outline.clickedRow
            if clicked >= 0 && !outline.selectedRowIndexes.contains(clicked) {
                outline.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
            let sel = clicked >= 0 ? selectedFiles : []
            let other = pane.browser?.other(of: pane)

            func add(_ title: String, _ image: String? = nil, _ action: @escaping () -> Void) {
                let item = ClosureMenuItem(title: title, action: action)
                if let image { item.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
                menu.addItem(item)
            }

            if !sel.isEmpty {
                if sel.count == 1 && sel[0].isDirectory { add(L("Open"), "folder") { self.pane.open(sel[0]) } }
                if let other, !other.showingServers {
                    if pane.isRemote && !other.isRemote {
                        add(LF("Download to “%@”", Path.name(other.path)), "arrow.down.circle") { self.pane.transferSelectionToOtherPane() }
                    } else if !pane.isRemote && other.isRemote {
                        add(LF("Upload to “%@”", Path.name(other.path)), "arrow.up.circle") { self.pane.transferSelectionToOtherPane() }
                    } else {
                        add(L("Copy to other pane"), "arrow.left.arrow.right") { self.pane.transferSelectionToOtherPane() }
                    }
                }
                add(L("Quick Look"), "eye") { self.pane.quickLook(sel) }
                if sel.count == 1 && !sel[0].isDirectory {
                    if let def = EditManager.defaultEditor {
                        let i = ClosureMenuItem(title: LF("Edit in %@", EditManager.appName(def))) { self.pane.edit(sel[0], with: nil) }
                        i.image = EditManager.appIcon(def)
                        menu.addItem(i)
                    } else {
                        add(L("Edit"), "pencil") { self.pane.edit(sel[0], with: nil) }
                    }
                    let sub = NSMenu()
                    for app in EditManager.applications(for: sel[0].name) {
                        let item = ClosureMenuItem(title: EditManager.appName(app)) { self.pane.edit(sel[0], with: app) }
                        item.image = EditManager.appIcon(app)
                        if app.path == EditManager.defaultEditor?.path { item.state = .on }
                        sub.addItem(item)
                    }
                    sub.addItem(.separator())
                    sub.addItem(ClosureMenuItem(title: L("Other…")) {
                        if let app = EditManager.chooseApplication() { self.pane.edit(sel[0], with: app) }
                    })
                    let setDef = NSMenuItem(title: L("Set Default Editor"), action: nil, keyEquivalent: "")
                    let defMenu = NSMenu()
                    let sys = ClosureMenuItem(title: L("Default app for the file type")) { EditManager.setDefaultEditor(nil) }
                    if EditManager.defaultEditor == nil { sys.state = .on }
                    defMenu.addItem(sys)
                    defMenu.addItem(.separator())
                    for app in EditManager.applications(for: sel[0].name) {
                        let item = ClosureMenuItem(title: EditManager.appName(app)) { EditManager.setDefaultEditor(app) }
                        item.image = EditManager.appIcon(app)
                        if app.path == EditManager.defaultEditor?.path { item.state = .on }
                        defMenu.addItem(item)
                    }
                    defMenu.addItem(.separator())
                    defMenu.addItem(ClosureMenuItem(title: L("Other…")) {
                        if let app = EditManager.chooseApplication() { EditManager.setDefaultEditor(app) }
                    })
                    setDef.submenu = defMenu
                    sub.addItem(.separator())
                    sub.addItem(setDef)
                    let editWith = NSMenuItem(title: L("Edit With"), action: nil, keyEquivalent: "")
                    editWith.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
                    editWith.submenu = sub
                    menu.addItem(editWith)
                }
                menu.addItem(.separator())
                if sel.count == 1 { add(L("Rename…"), "character.cursor.ibeam") { self.pane.rename(sel[0]) } }
                add(L("Permissions…"), "lock") { self.pane.browser?.showPermissions(for: self.pane, files: sel) }
                add(L("Copy Path"), "doc.on.doc") { self.pane.copyPaths(sel, asURL: false) }
                if pane.isRemote { add(L("Copy URL"), "link") { self.pane.copyPaths(sel, asURL: true) } }
                if !pane.isRemote { add(L("Show in Finder"), "magnifyingglass") { self.pane.revealInFinder(sel) } }
                menu.addItem(.separator())
            }
            add(L("New Folder…"), "folder.badge.plus") { self.pane.newFolder() }
            add(L("New File…"), "doc.badge.plus") { self.pane.newFile() }
            add(L("Refresh"), "arrow.clockwise") { Task { await self.pane.refresh() } }
            if !sel.isEmpty {
                menu.addItem(.separator())
                add(pane.isRemote ? L("Delete…") : L("Move to Trash"), "trash") { self.pane.delete(sel) }
            }
        }

        // MARK: Drag source

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let f = (item as? FileNode)?.file else { return nil }
            pane.dragCache[f.path] = f
            let payload = PaneDrag.payload(pane: pane.id, path: f.path)
            if pane.fs.isLocal {
                let pb = NSPasteboardItem()
                pb.setString(URL(fileURLWithPath: f.path).absoluteString, forType: .fileURL)
                pb.setString(payload, forType: PaneDrag.type)
                return pb
            }
            let type: UTType = f.isDirectory ? .folder : (UTType(filenameExtension: (f.name as NSString).pathExtension) ?? .data)
            let p = RemoteFilePromiseProvider(fileType: type.identifier, delegate: self)
            p.payload = payload
            p.userInfo = f
            return p
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
            pane.dragCache = Dictionary(draggedItems.compactMap { ($0 as? FileNode)?.file }.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            (provider.userInfo as? RemoteFile)?.name ?? "file"
        }

        nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            MainActor.assumeIsolated { promiseQueue }
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                             completionHandler: @escaping (Error?) -> Void) {
            guard let file = provider.userInfo as? RemoteFile else { completionHandler(nil); return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let job = TransferManager.shared.enqueue([file], from: self.pane.fs, to: LocalFileSystem.shared,
                                                             destDir: url.deletingLastPathComponent().path,
                                                             destName: url.lastPathComponent) { job in
                        if case .failed(let m) = job.state { completionHandler(FSError.server(m)) } else { completionHandler(nil) }
                    }
                    if job == nil { completionHandler(nil) }
                }
            }
        }

        // MARK: Drop target

        private func draggedPaths(_ info: NSDraggingInfo) -> [(UUID, String)] {
            (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: PaneDrag.type).flatMap(PaneDrag.decode) }
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                         proposedChildIndex index: Int) -> NSDragOperation {
            let fromSelf = (info.draggingSource as? NSOutlineView) === outlineView
            if let node = item as? FileNode, node.file.isDirectory, index == NSOutlineViewDropOnItemIndex {
                if fromSelf {
                    let dragged = draggedPaths(info).map(\.1)
                    if dragged.contains(where: { node.file.path == $0 || node.file.path.hasPrefix($0 + "/") }) { return [] }
                    return .move
                }
                return .copy
            }
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return fromSelf ? [] : .copy
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            let dir = (item as? FileNode)?.file.path ?? pane.path
            let paneItems = draggedPaths(info)
            if !paneItems.isEmpty {
                var bySource: [UUID: [String]] = [:]
                for (id, path) in paneItems { bySource[id, default: []].append(path) }
                for (id, paths) in bySource {
                    guard let source = PaneModel.pane(id) else { continue }
                    let items = paths.compactMap { source.dragCache[$0] }
                    if source === pane { pane.move(items, into: dir) }
                    else { pane.receive(items, from: source.fs, into: dir) }
                }
                return true
            }
            let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return false }
            pane.receiveLocal(urls, into: dir)
            return true
        }
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}
