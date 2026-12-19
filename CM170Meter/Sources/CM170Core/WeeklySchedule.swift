import Foundation

/// A recurring weekly recording window, in the Mac's local time.
/// Times are wall-clock ("6:00 AM"), so the window follows daylight saving changes.
public struct WeeklySchedule: Equatable, Codable {
    public var enabled: Bool
    /// Calendar weekday: 1 = Sunday ... 7 = Saturday.
    public var weekday: Int
    public var startMinutes: Int
    public var endMinutes: Int

    public init(enabled: Bool, weekday: Int, startMinutes: Int, endMinutes: Int) {
        self.enabled = enabled; self.weekday = weekday
        self.startMinutes = startMinutes; self.endMinutes = endMinutes
    }

    /// Every Sunday, 6:00 AM to 1:00 PM.
    public static let sundayMorning = WeeklySchedule(enabled: true, weekday: 1,
                                                     startMinutes: 6 * 60, endMinutes: 13 * 60)

    private func date(minutes: Int, onDayOf day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0,
                      of: calendar.startOfDay(for: day))
    }

    /// The window (start inclusive, end exclusive) that contains `date`, if any.
    /// Ignores `enabled`; callers decide whether the schedule is active.
    public func window(containing date: Date, calendar: Calendar) -> DateInterval? {
        guard endMinutes > startMinutes,
              calendar.component(.weekday, from: date) == weekday,
              let start = self.date(minutes: startMinutes, onDayOf: date, calendar: calendar),
              let end = self.date(minutes: endMinutes, onDayOf: date, calendar: calendar),
              date >= start, date < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// The next window start strictly after `date`.
    public func nextWindowStart(after date: Date, calendar: Calendar) -> Date? {
        guard endMinutes > startMinutes else { return nil }
        let today = calendar.startOfDay(for: date)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  calendar.component(.weekday, from: day) == weekday,
                  let start = self.date(minutes: startMinutes, onDayOf: day, calendar: calendar)
            else { continue }
            if start > date { return start }
        }
        return nil
    }

    public var summary: String {
        let days = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        func clock(_ m: Int) -> String {
            let h = m / 60, min = m % 60
            let h12 = h % 12 == 0 ? 12 : h % 12
            return String(format: "%d:%02d %@", h12, min, h < 12 ? "AM" : "PM")
        }
        return "\(days[max(1, min(7, weekday))])s, \(clock(startMinutes)) to \(clock(endMinutes))"
    }
}
