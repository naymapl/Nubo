import SwiftUI
import AppKit

struct LogView: View {
    @ObservedObject var log: ConnectionLog
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(LF("Connection log: %@", log.title)).font(.headline)
                Spacer()
                Button(L("Copy All")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.plainText, forType: .string)
                }
                Button(L("Clear")) { log.clear() }
                Button(L("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(log.lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(line.date, format: .dateTime.hour().minute().second())
                                    .foregroundStyle(.tertiary)
                                Text(line.text)
                                    .foregroundStyle(color(line.kind))
                                    .textSelection(.enabled)
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .id(line.id)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: log.lines.count) { _, _ in
                    if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 640, minHeight: 400)
    }

    private func color(_ k: ConnectionLog.Kind) -> Color {
        switch k {
        case .sent: return .blue
        case .received: return .primary
        case .error: return .red
        case .info: return .secondary
        }
    }
}
