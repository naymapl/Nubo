import Foundation
import Combine

final class ConnectionLog: ObservableObject {
    enum Kind { case info, sent, received, error }
    struct Line: Identifiable {
        let id = UUID()
        let date: Date
        let kind: Kind
        let text: String
    }

    let title: String
    @Published private(set) var lines: [Line] = []
    private var pendingLines: [Line] = []
    private let lock = NSLock()
    private var flushScheduled = false

    init(title: String) { self.title = title }

    func append(_ text: String, _ kind: Kind = .info) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        lock.locked {
            pendingLines.append(Line(date: Date(), kind: kind, text: trimmed))
            if !flushScheduled {
                flushScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.flush() }
            }
        }
    }

    private func flush() {
        let batch: [Line] = lock.locked {
            flushScheduled = false
            defer { pendingLines.removeAll() }
            return pendingLines
        }
        lines.append(contentsOf: batch)
        if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
    }

    func clear() { lines.removeAll() }

    var plainText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return lines.map { line in
            let prefix: String
            switch line.kind {
            case .sent: prefix = "> "
            case .received: prefix = "< "
            case .error: prefix = "! "
            case .info: prefix = "  "
            }
            return "\(f.string(from: line.date)) \(prefix)\(line.text)"
        }.joined(separator: "\n")
    }
}
