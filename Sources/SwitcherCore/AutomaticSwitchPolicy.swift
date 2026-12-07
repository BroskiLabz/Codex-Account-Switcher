import Foundation

public enum AutomaticSwitchPolicy {
    public static func target(accounts: [AccountProfile], activeID: UUID?,
                              freshUsage: [UUID: WeeklyUsage], threshold: Int,
                              window: StatusBarUsageWindow) -> UUID? {
        guard AppSettings.lowUsageThresholdRange.contains(threshold), let activeID,
              let active = freshUsage[activeID],
              let activeRemaining = remaining(active, window: window, excludingExhausted: false),
              activeRemaining < Double(threshold) else { return nil }
        var target: UUID?
        var best = Double(threshold) - 1
        for account in accounts where account.id != activeID {
            guard let usage = freshUsage[account.id],
                  let value = remaining(usage, window: window, excludingExhausted: true),
                  value >= Double(threshold) else { continue }
            if value > best { target = account.id; best = value }
        }
        return target
    }

    private static func remaining(_ usage: WeeklyUsage, window: StatusBarUsageWindow,
                                  excludingExhausted: Bool) -> Double? {
        let weekly = usage.rawRemainingPercent ?? Double(usage.remainingPercent)
        let fiveHour = usage.rawFiveHourRemainingPercent ?? usage.fiveHourRemainingPercent.map(Double.init)
        let windows = [weekly] + (fiveHour.map { [$0] } ?? [])
        guard windows.allSatisfy({ $0.isFinite && (0...100).contains($0) && (!excludingExhausted || $0 > 0) }) else { return nil }
        return window == .fiveHour ? fiveHour : weekly
    }
}
