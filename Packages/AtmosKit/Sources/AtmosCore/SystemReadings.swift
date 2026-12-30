import Foundation
import IOKit.ps
import os

/// Facts about this Mac that widgets show.
public struct SystemReadings: Hashable, Sendable {
    public struct Battery: Hashable, Sendable {
        /// 0 to 100.
        public var percent: Int
        public var isCharging: Bool
        public var isPluggedIn: Bool
        /// Minutes until empty, or until full while charging. nil while macOS is still estimating.
        public var minutesLeft: Int?
        public init(percent: Int, isCharging: Bool = false, isPluggedIn: Bool = false, minutesLeft: Int? = nil) {
            self.percent = percent; self.isCharging = isCharging; self.isPluggedIn = isPluggedIn; self.minutesLeft = minutesLeft
        }
    }
    /// nil on a Mac without a battery.
    public var battery: Battery?
    public init(battery: Battery? = nil) { self.battery = battery }

    private static let cache = OSAllocatedUnfairLock<(readings: SystemReadings, time: ContinuousClock.Instant)?>(initialState: nil)

    /// Read again at most every five seconds, so this is cheap enough to ask for on every frame.
    public static func latest() -> SystemReadings {
        cache.withLock { cached in
            if let cached, ContinuousClock.now - cached.time < .seconds(5) { return cached.readings }
            let fresh = SystemReadings(battery: readBattery())
            cached = (fresh, .now)
            return fresh
        }
    }

    private static func readBattery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let facts = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  facts[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = facts[kIOPSCurrentCapacityKey] as? Int, let full = facts[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            let isCharging = facts[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = facts[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
            return Battery(percent: min(max(now * 100 / full, 0), 100), isCharging: isCharging,
                           isPluggedIn: facts[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, minutesLeft: minutes > 0 ? minutes : nil)
        }
        return nil
    }
}
