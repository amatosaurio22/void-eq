import Foundation

private final class HeadTrackingLogStore: @unchecked Sendable {
    let lock = NSLock()
    var lines: [String] = []
}

enum HeadTrackingDiagnostics {
    private static let store = HeadTrackingLogStore()
    private static let writeQueue = DispatchQueue(label: "local.voideq.head-tracking-log")
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "VOID EQ")-head-tracking.log")

    private static let maxFileBytes: UInt64 = 1_000_000
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    static func record(_ message: String) {
        store.lock.lock()
        let timestamp = formatter.string(from: Date())
        store.lock.unlock()
        let line = "\(timestamp)  \(message)"

        store.lock.lock()
        store.lines.append(line)
        if store.lines.count > 500 { store.lines.removeFirst(store.lines.count - 500) }
        store.lock.unlock()

        NSLog("VOID EQ head: %@", message)
        writeQueue.async {
            let data = Data((line + "\n").utf8)
            let directory = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Rotación: un solo archivo viejo (.1) y el actual, cada uno de ~1 MB como máximo.
            if let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? UInt64,
               size > maxFileBytes {
                let old = fileURL.appendingPathExtension("1")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: fileURL, to: old)
            }
            if let file = try? FileHandle(forWritingTo: fileURL) {
                _ = try? file.seekToEnd()
                try? file.write(contentsOf: data)
                try? file.close()
            } else {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    static func snapshot() -> String {
        store.lock.lock()
        let lines = store.lines
        store.lock.unlock()
        return ([
            "VOID EQ head-tracking diagnostics",
            "Bundle: \(Bundle.main.bundleIdentifier ?? "unknown")",
            "App: \(Bundle.main.bundleURL.path)",
            "File: \(fileURL.path)",
            "",
        ] + lines).joined(separator: "\n")
    }
}
