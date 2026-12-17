import Foundation

enum FTPListParser {
    static func decodeLines(_ data: Data, encoding: String.Encoding) -> [String] {
        var lines: [String] = []
        var start = data.startIndex
        func emit(_ end: Data.Index) {
            var slice = data[start..<end]
            if slice.last == 0x0D { slice = slice.dropLast() }
            if !slice.isEmpty {
                let s = String(data: Data(slice), encoding: encoding)
                    ?? String(data: Data(slice), encoding: .isoLatin1)
                    ?? ""
                lines.append(s)
            }
        }
        for i in data.indices where data[i] == 0x0A {
            emit(i)
            start = data.index(after: i)
        }
        if start < data.endIndex { emit(data.endIndex) }
        return lines
    }

    // MARK: MLSD (RFC 3659)

    private static let mlsdDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    static func parseMLSD(_ lines: [String], dir: String) -> [RemoteFile] {
        lines.compactMap { line in
            guard let sp = line.firstIndex(of: " ") else { return nil }
            let factsPart = line[..<sp]
            let name = String(line[line.index(after: sp)...])
            var facts: [String: String] = [:]
            for f in factsPart.split(separator: ";") {
                let kv = f.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { facts[kv[0].lowercased()] = String(kv[1]) }
            }
            let type = facts["type"]?.lowercased() ?? "file"
            if type == "cdir" || type == "pdir" || name == "." || name == ".." { return nil }
            let isLink = type.hasPrefix("os.unix=slink") || type.hasPrefix("os.unix=symlink")
            var file = RemoteFile(name: name, path: Path.join(dir, name), isDirectory: type == "dir", isSymlink: isLink)
            file.size = Int64(facts["size"] ?? facts["sizd"] ?? "") ?? 0
            if let m = facts["modify"] {
                file.modified = mlsdDate.date(from: String(m.prefix(14)))
            }
            if let mode = facts["unix.mode"], let v = UInt32(mode, radix: 8) {
                file.permissions = v & 0o7777
            } else if let perm = facts["perm"] {
                _ = perm
            }
            file.owner = facts["unix.ownername"] ?? facts["unix.owner"] ?? facts["unix.uid"]
            return file
        }
    }

    // MARK: LIST (Unix "ls -l" and Windows/IIS formats)

    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                 "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    static func parseLIST(_ lines: [String], dir: String) -> [RemoteFile] {
        lines.compactMap { line in
            if line.hasPrefix("total ") { return nil }
            if let f = parseUnix(line, dir: dir) { return f }
            return parseDOS(line, dir: dir)
        }.filter { $0.name != "." && $0.name != ".." }
    }

    private static func parseUnix(_ line: String, dir: String) -> RemoteFile? {
        guard let first = line.first, "-dlbcps".contains(first) else { return nil }
        // Tokenize while remembering where each token starts (names may contain spaces).
        var tokens: [(String, String.Index)] = []
        var i = line.startIndex
        while i < line.endIndex {
            while i < line.endIndex && line[i] == " " { i = line.index(after: i) }
            guard i < line.endIndex else { break }
            let start = i
            while i < line.endIndex && line[i] != " " { i = line.index(after: i) }
            tokens.append((String(line[start..<i]), start))
        }
        guard tokens.count >= 8 else { return nil }
        // Find the month token: perms links owner [group] size month day time/year name
        var monthIdx: Int?
        for k in 3..<min(tokens.count - 3, 7) where months[tokens[k].0.lowercased().prefix(3).description] != nil && Int(tokens[k - 1].0) != nil {
            monthIdx = k
            break
        }
        guard let m = monthIdx, m + 3 < tokens.count else { return nil }
        let perms = tokens[0].0
        let size = Int64(tokens[m - 1].0) ?? 0
        let owner = tokens.count > 2 ? tokens[2].0 : nil
        let month = months[tokens[m].0.lowercased().prefix(3).description] ?? 1
        let day = Int(tokens[m + 1].0) ?? 1
        let timeOrYear = tokens[m + 2].0
        var name = String(line[tokens[m + 3].1...])
        let isLink = first == "l"
        if isLink, let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }

        var comps = DateComponents()
        comps.month = month
        comps.day = day
        let cal = Calendar(identifier: .gregorian)
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":")
            comps.hour = Int(hm[0]); comps.minute = hm.count > 1 ? Int(hm[1]) : 0
            let now = Date()
            comps.year = cal.component(.year, from: now)
            if let d = cal.date(from: comps), d > now.addingTimeInterval(86400 * 2) { comps.year! -= 1 }
        } else {
            comps.year = Int(timeOrYear)
        }

        var file = RemoteFile(name: name, path: Path.join(dir, name), isDirectory: first == "d", isSymlink: isLink)
        file.size = size
        file.modified = cal.date(from: comps)
        file.permissions = parsePerms(perms)
        file.owner = owner
        return file
    }

    static func parsePerms(_ s: String) -> UInt32? {
        let chars = Array(s)
        guard chars.count >= 10 else { return nil }
        var mode: UInt32 = 0
        for i in 0..<9 {
            let c = chars[1 + i]
            if c != "-" && c != "S" && c != "T" { mode |= 1 << UInt32(8 - i) }
        }
        if chars[3] == "s" || chars[3] == "S" { mode |= 0o4000 }
        if chars[6] == "s" || chars[6] == "S" { mode |= 0o2000 }
        if chars[9] == "t" || chars[9] == "T" { mode |= 0o1000 }
        return mode
    }

    private static let dosDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd-yy hh:mma"
        return f
    }()

    private static func parseDOS(_ line: String, dir: String) -> RemoteFile? {
        // 01-15-24  03:12PM       <DIR>          folder
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count == 4, parts[0].count >= 8, parts[0].contains("-") else { return nil }
        let name = String(parts[3]).trimmingCharacters(in: .whitespaces)
        let isDir = parts[2] == "<DIR>"
        var f = RemoteFile(name: name, path: Path.join(dir, name), isDirectory: isDir)
        f.size = isDir ? 0 : (Int64(parts[2]) ?? 0)
        f.modified = dosDate.date(from: "\(parts[0]) \(parts[1])")
        return f
    }
}
