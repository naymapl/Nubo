import SwiftUI

struct PermissionsView: View {
    let request: PermissionsRequest
    @ObservedObject var browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode: UInt32
    @State private var octal: String
    @State private var recursive = false

    init(request: PermissionsRequest, browser: BrowserModel) {
        self.request = request
        self.browser = browser
        let m = request.files.first?.permissions ?? 0o644
        _mode = State(initialValue: m & 0o777)
        _octal = State(initialValue: String(m & 0o777, radix: 8))
    }

    private let rows: [(String, UInt32)] = [("Owner", 6), ("Group", 3), ("Others", 0)]
    private let cols: [(String, UInt32)] = [("Read", 2), ("Write", 1), ("Execute", 0)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Permissions")).font(.title2.bold())
            Text(request.files.count == 1 ? request.files[0].path : LF("%d items", request.files.count))
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Text("")
                    ForEach(cols, id: \.0) { c in Text(L(c.0)).font(.callout.bold()) }
                }
                ForEach(rows, id: \.0) { r in
                    GridRow {
                        Text(L(r.0))
                        ForEach(cols, id: \.0) { c in
                            Toggle("", isOn: bit(1 << (r.1 + c.1)))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                        }
                    }
                }
            }
            HStack {
                Text(L("Numeric:"))
                TextField("644", text: $octal)
                    .frame(width: 60)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: octal) { _, v in
                        if let n = UInt32(v, radix: 8), n <= 0o777 { mode = n }
                    }
                Text(Fmt.permissions(mode, isDirectory: false, isSymlink: false).dropFirst())
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if request.files.contains(where: { $0.isDirectory }) {
                Toggle(L("Apply to folder contents too"), isOn: $recursive)
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Apply")) {
                    browser.pane(request.paneID)?.applyPermissions(request.files, mode: mode, recursive: recursive)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func bit(_ b: UInt32) -> Binding<Bool> {
        Binding(get: { mode & b != 0 },
                set: { on in
                    if on { mode |= b } else { mode &= ~b }
                    octal = String(mode, radix: 8)
                })
    }
}
