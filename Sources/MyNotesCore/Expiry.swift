import Foundation

/// The ready-made choices for when a note should disappear.
public enum ExpiryPreset: String, CaseIterable, Identifiable {
    case hour, day, week, month, quarter, year

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .hour: return "1 Hour"
        case .day: return "1 Day"
        case .week: return "1 Week"
        case .month: return "1 Month"
        case .quarter: return "3 Months"
        case .year: return "1 Year"
        }
    }

    public func date(from start: Date, calendar: Calendar = .current) -> Date {
        let components: DateComponents
        switch self {
        case .hour: components = DateComponents(hour: 1)
        case .day: components = DateComponents(day: 1)
        case .week: components = DateComponents(day: 7)
        case .month: components = DateComponents(month: 1)
        case .quarter: components = DateComponents(month: 3)
        case .year: components = DateComponents(year: 1)
        }
        return calendar.date(byAdding: components, to: start) ?? start
    }
}

public enum ExpiryText {
    /// A short "time left" label such as "29 days" or "3 hours".
    public static func remaining(until date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "now" }
        if seconds < 60 { return "under a minute" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "\(minutes) min" }
        let hours = max(1, Int((seconds / 3600).rounded()))
        if hours < 48 { return hours == 1 ? "1 hour" : "\(hours) hours" }
        let days = Int((seconds / 86_400).rounded())
        if days < 90 { return "\(days) days" }
        let months = Int((Double(days) / 30.4).rounded())
        if months < 24 { return "\(months) months" }
        return "\(months / 12) years"
    }
}
