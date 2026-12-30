import CoreGraphics
import EventKit
import Foundation
import notify
import os

public struct CalendarEvent: Hashable, Sendable {
    public var title: String, start: Date, end: Date, isAllDay: Bool, color: RGB
    public init(title: String, start: Date, end: Date, isAllDay: Bool = false, color: RGB = RGB(1, 1, 1)) {
        self.title = title; self.start = start; self.end = end; self.isAllDay = isAllDay; self.color = color
    }
}

public enum CalendarReading: Hashable, Sendable { case notAsked, denied, events([CalendarEvent]) }

/// The coming week's events. They stay in memory and are never written to disk, logged or sent anywhere.
public final class CalendarStore: @unchecked Sendable {
    public static let shared = CalendarStore()
    /// Posted by the app once it has access, so that the wallpaper asks for its own if macOS counts the two separately.
    private static let allowed = "io.github.noahahoward.atmos.calendar-allowed"

    private struct State { var reading: CalendarReading?, nextRead = Date.distantPast }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "io.github.noahahoward.atmos.calendar", qos: .utility)
    private let log = Logger(subsystem: "io.github.noahahoward.atmos", category: "calendar")
    /// Used only on `queue`. Made again after access changes, because an old store stays empty.
    private var store: EKEventStore?
    private var observer: (any NSObjectProtocol)?

    /// Never asks for permission.
    public static var access: CalendarReading {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .events([])
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Cheap enough to ask for on every frame. Reads again every minute, and when an event changes.
    public func latest(now: Date = Date()) -> CalendarReading? {
        let (reading, isDue) = state.withLock { state in
            let isDue = now >= state.nextRead
            if isDue { state.nextRead = now.addingTimeInterval(60) }
            return (state.reading, isDue)
        }
        if isDue { queue.async { self.read(from: now) } }
        return reading
    }

    private func read(from now: Date) {
        var reading = Self.access
        if case .events = reading {
            if store == nil {
                let made = EKEventStore()
                store = made
                observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: made, queue: nil) { [weak self] _ in self?.refresh() }
            }
            reading = .events(events(from: now))
        } else {
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            store = nil
        }
        let changedAccess = state.withLock { [reading] state in
            defer { state.reading = reading }
            return state.reading.map(Self.kind) != Self.kind(reading)
        }
        if changedAccess { log.notice("access: \(Self.kind(reading), privacy: .public)") }
    }

    private static func kind(_ reading: CalendarReading) -> String {
        switch reading { case .notAsked: "not asked"; case .denied: "denied"; case .events: "allowed" }
    }

    private func events(from now: Date) -> [CalendarEvent] {
        guard let store else { return [] }
        let week = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(7 * 86_400), calendars: nil)
        return store.events(matching: week).filter { event in
            event.status != .canceled && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
        }
        .sorted { ($0.startDate, $0.title ?? "") < ($1.startDate, $1.title ?? "") }
        .prefix(20).map { event in
            let color = event.calendar?.cgColor?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components
            return CalendarEvent(title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                                 color: color.flatMap { $0.count >= 3 ? RGB($0[0], $0[1], $0[2]) : nil } ?? RGB(1, 1, 1))
        }
    }

    public func refresh() { state.withLock { $0.nextRead = .distantPast } }

    /// Shows macOS's permission question if it has not been answered yet.
    @discardableResult public func requestAccess() async -> CalendarReading {
        if Self.access == .notAsked {
            do { _ = try await EKEventStore().requestFullAccessToEvents() } catch { log.error("request failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)") }
        }
        refresh()
        return Self.access
    }

    /// For the app, after it has been given access.
    public static func postAllowed() { notify_post(allowed) }

    /// For the wallpaper. Asks only when the app says the user just agreed, so the question never comes out of nowhere.
    public func requestAccessWhenAppHasIt() {
        var token: Int32 = 0
        notify_register_dispatch(Self.allowed, &token, queue) { _ in Task { await self.requestAccess() } }
    }
}
