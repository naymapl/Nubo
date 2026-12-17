import Foundation

enum ServerProtocol: String, Codable, CaseIterable, Identifiable {
    case sftp, ftp, ftpsExplicit, ftpsImplicit
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .ftpsExplicit: return L("FTPS (explicit TLS)")
        case .ftpsImplicit: return L("FTPS (implicit TLS)")
        }
    }

    var shortTitle: String {
        switch self {
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .ftpsExplicit, .ftpsImplicit: return "FTPS"
        }
    }

    var defaultPort: Int {
        switch self {
        case .sftp: return 22
        case .ftp, .ftpsExplicit: return 21
        case .ftpsImplicit: return 990
        }
    }

    var isFTP: Bool { self != .sftp }
    var isTLS: Bool { self == .ftpsExplicit || self == .ftpsImplicit }
    var scheme: String { self == .sftp ? "sftp" : (self == .ftpsImplicit ? "ftps" : "ftp") }
}

enum TextEncodingChoice: String, Codable, CaseIterable, Identifiable {
    case utf8, windows1250, isoLatin2, isoLatin1, windows1252, macRoman
    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8: return "UTF-8"
        case .windows1250: return "Windows-1250 (CP1250)"
        case .isoLatin2: return "ISO-8859-2 (Latin-2)"
        case .isoLatin1: return "ISO-8859-1 (Latin-1)"
        case .windows1252: return "Windows-1252"
        case .macRoman: return "Mac Roman"
        }
    }

    var encoding: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .windows1250: return .windowsCP1250
        case .isoLatin2: return .isoLatin2
        case .isoLatin1: return .isoLatin1
        case .windows1252: return .windowsCP1252
        case .macRoman: return .macOSRoman
        }
    }
}

struct Server: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var proto: ServerProtocol = .sftp
    var host = ""
    var port: Int? = nil
    var user = ""
    var keyPath = ""
    var remotePath = ""
    var localPath = ""
    var passiveMode = true
    var encoding: TextEncodingChoice = .utf8
    var ignoreCertificateErrors = false
    /// Index into the avatar color palette (nil = derived from the name).
    var color: Int? = nil
    /// Not persisted: a host taken from ~/.ssh/config (ssh resolves the details itself).
    var fromSSHConfig = false

    init() {}

    var effectivePort: Int { port ?? proto.defaultPort }

    var displayName: String {
        if !name.isEmpty { return name }
        if user.isEmpty { return host }
        return "\(user)@\(host)"
    }

    var subtitle: String {
        var s = proto.shortTitle + " · "
        if !user.isEmpty { s += user + "@" }
        s += host
        if let port, port != proto.defaultPort { s += ":\(port)" }
        return s
    }

    func url(for path: String) -> String {
        var s = "\(proto.scheme)://"
        if !user.isEmpty { s += (user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user) + "@" }
        s += host
        if let port, port != proto.defaultPort { s += ":\(port)" }
        s += path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return s
    }

    enum CodingKeys: String, CodingKey {
        case id, name, proto, host, port, user, keyPath, remotePath, localPath, passiveMode, encoding, ignoreCertificateErrors, color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        proto = try c.decodeIfPresent(ServerProtocol.self, forKey: .proto) ?? .sftp
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        remotePath = try c.decodeIfPresent(String.self, forKey: .remotePath) ?? ""
        localPath = try c.decodeIfPresent(String.self, forKey: .localPath) ?? ""
        passiveMode = try c.decodeIfPresent(Bool.self, forKey: .passiveMode) ?? true
        encoding = try c.decodeIfPresent(TextEncodingChoice.self, forKey: .encoding) ?? .utf8
        ignoreCertificateErrors = try c.decodeIfPresent(Bool.self, forKey: .ignoreCertificateErrors) ?? false
        color = try c.decodeIfPresent(Int.self, forKey: .color)
    }

    /// Up to two letters for the avatar.
    var initials: String {
        let source = name.isEmpty ? host : name
        // A domain ("example.pl") → first two letters of its first label ("EX").
        if !source.contains(" "), source.contains("."), let label = source.split(separator: ".").first, label.count >= 2 {
            return String(label.prefix(2)).uppercased()
        }
        let words = source.split(whereSeparator: { " .-_@".contains($0) }).filter { !$0.isEmpty }
        if words.count >= 2 { return (String(words[0].prefix(1)) + String(words[1].prefix(1))).uppercased() }
        return String(source.prefix(2)).uppercased()
    }

    var colorIndex: Int {
        if let color { return color }
        var h: UInt32 = 5381
        for b in (name.isEmpty ? host : name).utf8 { h = (h &* 33) &+ UInt32(b) }
        return Int(h % 8)
    }

    /// Parses "sftp://user@host:port/path", "ftp://...", "user@host" or plain "host".
    static func parse(quick input: String) -> Server? {
        var s = Server()
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let r = text.range(of: "://") {
            let scheme = text[..<r.lowerBound].lowercased()
            switch scheme {
            case "sftp", "ssh": s.proto = .sftp
            case "ftp": s.proto = .ftp
            case "ftps": s.proto = .ftpsImplicit
            case "ftpes": s.proto = .ftpsExplicit
            default: return nil
            }
            text = String(text[r.upperBound...])
        }
        if let slash = text.firstIndex(of: "/") {
            s.remotePath = String(text[slash...])
            text = String(text[..<slash])
        }
        if let at = text.lastIndex(of: "@") {
            s.user = String(text[..<at]).removingPercentEncoding ?? String(text[..<at])
            text = String(text[text.index(after: at)...])
        }
        if let colon = text.lastIndex(of: ":"), let p = Int(text[text.index(after: colon)...]) {
            s.port = p
            text = String(text[..<colon])
        }
        s.host = text
        return s.host.isEmpty ? nil : s
    }
}
