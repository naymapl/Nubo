import Foundation
import CryptoKit

enum SSHConfig {
    /// Concrete host aliases from ~/.ssh/config (and files it Includes), without wildcards.
    static func hostAliases() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var seen = Set<String>()
        var result: [String] = []
        var visited = Set<String>()

        func parse(_ path: String) {
            guard !visited.contains(path), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            visited.insert(path)
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
                guard let key = parts.first?.lowercased() else { continue }
                if key == "host" {
                    for alias in parts.dropFirst() where !alias.contains("*") && !alias.contains("?") && !alias.hasPrefix("!") {
                        if seen.insert(alias).inserted { result.append(alias) }
                    }
                } else if key == "include" {
                    for pattern in parts.dropFirst() {
                        var p = pattern
                        if p.hasPrefix("~") { p = home + p.dropFirst() }
                        else if !p.hasPrefix("/") { p = home + "/.ssh/" + p }
                        for file in glob(p) { parse(file) }
                    }
                }
            }
        }
        parse(home + "/.ssh/config")
        return result
    }

    static func glob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard Darwin.glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_matchc)).compactMap { i in g.gl_pathv[i].map { String(cString: $0) } }
    }

    static func stableUUID(for alias: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(("ssh-config:" + alias).utf8))
        let b = Array(digest)
        return String(format: "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
                      b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
    }
}
