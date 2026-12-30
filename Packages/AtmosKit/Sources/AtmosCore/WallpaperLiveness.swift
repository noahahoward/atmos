import Foundation
import notify

/// Lets the app ask whether the wallpaper extension is still drawing a real wallpaper.
///
/// macOS ends the extension whenever it re-registers the app, which includes the first launch after an update, and does
/// not bring the wallpaper back. The desktop keeps its last frame, but the lock screen turns black.
public struct WallpaperLiveness: Sendable {
    public static let standard = WallpaperLiveness(name: "io.github.noahahoward.atmos")
    private let question: String, answer: String

    public init(name: String) { question = name + ".are-you-drawing"; answer = name + ".drawing" }

    /// For the extension: answers each question for which `isDrawing` returns true. Lasts as long as the process.
    public func answerQuestions(on queue: DispatchQueue, isDrawing: @escaping @Sendable () -> Bool) {
        var token: Int32 = 0
        let answer = answer
        notify_register_dispatch(question, &token, queue) { _ in
            if isDrawing() { notify_post(answer) }
        }
    }

    /// For the app: whether an answer arrives in time.
    public func isDrawing(within timeout: Duration = .seconds(2)) async -> Bool {
        var token: Int32 = 0
        guard notify_register_check(answer, &token) == NOTIFY_STATUS_OK else { return true }  // Unknown, so change nothing.
        defer { notify_cancel(token) }
        var answered: Int32 = 0
        notify_check(token, &answered)  // The first check always reports a change.
        notify_post(question)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            notify_check(token, &answered)
            if answered != 0 { return true }
        }
        return false
    }
}
