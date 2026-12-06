import Foundation

public enum AutomaticSwitchPolicy {
    public static func target(accounts: [AccountProfile], activeID: UUID?,
                              freshUsage: [UUID: WeeklyUsage], threshold: Int) -> UUID? {
        guard AppSettings.lowUsageThresholdRange.contains(threshold), let activeID,
              let active = freshUsage[activeID], let activeRemaining = remaining(active),
              activeRemaining < threshold else { return nil }
        var target: UUID?
        var best = threshold - 1
        for account in accounts where account.id != activeID {
            guard let usage = freshUsage[account.id], let value = remaining(usage), value >= threshold else { continue }
            if value > best { target = account.id; best = value }
        }
        return target
    }

    private static func remaining(_ usage: WeeklyUsage) -> Int? {
        let windows = [usage.remainingPercent] + (usage.fiveHourRemainingPercent.map { [$0] } ?? [])
        guard windows.allSatisfy({ (0...100).contains($0) }) else { return nil }
        return windows.min()
    }
}
