import os

private let logger = Logger(subsystem: "io.github.noahahoward.atmos", category: "extension")

/// The unified log is the only place the app and developer can read this from.
func extensionLog(_ message: String) { logger.notice("\(message, privacy: .public)") }
