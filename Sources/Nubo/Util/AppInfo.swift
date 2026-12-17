import Foundation

enum AppInfo {
    static let name = "Nubo"

    /// ~/Library/Application Support/Nubo
    static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func tempDirectory(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(suffix)", isDirectory: true)
    }

    /// Removes askpass sockets left behind by a previous run that did not exit cleanly.
    static func removeStaleSockets() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        for f in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
        where f.hasSuffix(".sock") && f.hasPrefix("nubo-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(f))
        }
    }
}
