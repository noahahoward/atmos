import Foundation
import os

private let logger = Logger(subsystem: "io.github.noahahoward.atmos.spike", category: "wallpaper")
private let logLock = NSLock()
let spikeLogURL = URL.documentsDirectory.appending(path: "spike.log")

/// Writes to the unified log and, in the extension, to its container.
func spikeLog(_ message: String) {
    logger.notice("\(message, privacy: .public)")
    guard Bundle.main.bundleURL.pathExtension == "appex" else { print(message); return }
    let line = Data("\(Date().formatted(.iso8601)) \(message)\n".utf8)
    logLock.withLock {
        if let handle = try? FileHandle(forWritingTo: spikeLogURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? FileManager.default.createDirectory(at: .documentsDirectory, withIntermediateDirectories: true)
            try? line.write(to: spikeLogURL)
        }
    }
}
