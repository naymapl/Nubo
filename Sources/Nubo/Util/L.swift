import Foundation

/// Localized string lookup (keys are English source strings; Polish lives in pl.lproj).
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// Localized format string.
func LF(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: args)
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, pl, en
    var id: String { rawValue }
    static let defaultsKey = "appLanguage"

    var title: String {
        switch self {
        case .system: return L("System default")
        case .pl: return "Polski"
        case .en: return "English"
        }
    }

    /// Must run before anything touches Bundle.main localizations.
    static func applyOverride() {
        let d = UserDefaults.standard
        let value = AppLanguage(rawValue: d.string(forKey: defaultsKey) ?? "system") ?? .system
        if value == .system {
            d.removeObject(forKey: "AppleLanguages")
        } else {
            d.set([value.rawValue], forKey: "AppleLanguages")
        }
    }
}

enum Fmt {
    static func size(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static func relative(_ d: Date) -> String {
        if Date().timeIntervalSince(d) < 60 { return L("just now") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return f.localizedString(for: d, relativeTo: Date())
    }

    static func date(_ d: Date?) -> String {
        guard let d else { return "—" }
        return dateFormatter.string(from: d)
    }

    static func permissions(_ mode: UInt32?, isDirectory: Bool, isSymlink: Bool) -> String {
        guard let mode else { return "—" }
        var s = isSymlink ? "l" : (isDirectory ? "d" : "-")
        let chars: [Character] = ["r", "w", "x"]
        for i in (0..<9).reversed() {
            s.append((mode >> UInt32(i)) & 1 == 1 ? chars[(8 - i) % 3] : "-")
        }
        return s
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

enum Path {
    static func join(_ dir: String, _ name: String) -> String {
        if dir.isEmpty { return "/" + name }
        return dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    static func parent(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        guard let idx = p.lastIndex(of: "/") else { return "/" }
        let parent = String(p[..<idx])
        return parent.isEmpty ? "/" : parent
    }

    static func name(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if let idx = p.lastIndex(of: "/") { return String(p[p.index(after: idx)...]) }
        return p
    }

    static func normalize(_ path: String) -> String {
        var parts: [String] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." { _ = parts.popLast(); continue }
            parts.append(String(c))
        }
        return "/" + parts.joined(separator: "/")
    }

    /// "file.txt" -> "file 2.txt", "file 3.txt", ...
    static func uniqueName(_ name: String, existing: Set<String>) -> String {
        if !existing.contains(name) { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var i = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            if !existing.contains(candidate) { return candidate }
            i += 1
        }
    }
}

extension NSLock {
    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
