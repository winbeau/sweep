import Foundation

/// 每日定时：计算下一次 05:00（可配置）的触发时间。
public enum SweepSchedule {
    public static func nextFire(hour: Int, minute: Int, now: Date = Date()) -> Date {
        let cal = Calendar.current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        var d = cal.date(from: comps) ?? now
        if d <= now { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
        return d
    }
}
