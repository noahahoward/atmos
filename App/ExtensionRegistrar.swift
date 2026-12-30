import AppKit
import AtmosCore

/// Makes sure macOS knows about the wallpaper extension inside this copy of the app.
enum ExtensionRegistrar {
    static let extensionID = "io.github.noahahoward.atmos.wallpaper"

    struct Failure: LocalizedError { let errorDescription: String? }

    /// Launching the app does not always register an embedded wallpaper extension, so check and add it.
    static func ensureRegistered() async throws {
        guard let url = Bundle.main.builtInPlugInsURL?.deletingLastPathComponent().appending(path: "Extensions/AtmosWallpaper.appex"),
              FileManager.default.fileExists(atPath: url.path) else { throw Failure(errorDescription: "this copy of Atmos is incomplete.") }
        if try await pluginkit("-m", "-v", "-i", extensionID).contains(url.path) { return }
        _ = try await pluginkit("-a", url.path)
        guard try await pluginkit("-m", "-v", "-i", extensionID).contains(url.path) else {
            throw Failure(errorDescription: "move Atmos to the Applications folder and open it again.")
        }
    }

    /// Brings the wallpaper back if macOS ended its extension. Returns whether it had to.
    static func reviveIfNeeded() async -> Bool {
        guard isSelectedAsWallpaper(), await !WallpaperLiveness.standard.isDrawing() else { return false }
        // macOS only asks for a new wallpaper after its own wallpaper process restarts, which launchd does at once.
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.wallpaper.agent").forEach { $0.forceTerminate() }
        return true
    }

    /// Reads, and never writes, the record macOS keeps of the chosen wallpaper.
    static func isSelectedAsWallpaper() -> Bool {
        let index = URL.homeDirectory.appending(path: "Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: index) else { return false }
        return data.range(of: Data(extensionID.utf8)) != nil
    }

    private static func pluginkit(_ arguments: String...) async throws -> String {
        try await Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/pluginkit")
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }.value
    }
}
