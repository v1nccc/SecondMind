//
//  ReminderSettings.swift
//  SecondMind
//
//  Plan §4 "Dates and reminders": the user's reminder policy per kind of item, and the
//  pure date plan derived from it. Foundation only, so Checks/ can exercise the plan.
//

import Foundation

nonisolated enum ReminderCategory: String, CaseIterable, Sendable {
    case opportunity, event, task, other

    var label: String {
        switch self {
        case .opportunity: "Opportunities"
        case .event: "Events"
        case .task: "Tasks"
        case .other: "Other deadlines"
        }
    }

    var defaultLead: Int { self == .opportunity ? 7 : 1 }
    var defaultCadence: ReminderCadence { self == .other ? .once : .daily }

    /// Notification body — says what the date means for this kind of item.
    func body(daysLeft: Int) -> String {
        let when = daysLeft <= 0 ? "today" : daysLeft == 1 ? "tomorrow" : "in \(daysLeft) days"
        switch self {
        case .opportunity: return "Application closes \(when)"
        case .event: return "Starts \(when)"
        case .task: return "Due \(when)"
        case .other: return "Deadline \(when)"
        }
    }
}

nonisolated enum ReminderCadence: String, CaseIterable, Sendable {
    case daily, once
}

/// Per-category lead time and cadence plus a global hour, in the App Group defaults so a
/// widget can read the same policy later.
nonisolated enum ReminderSettings {
    static let leadOptions = [0, 1, 3, 7, 14]
    static var defaults: UserDefaults { UserDefaults(suiteName: AppGroup.id) ?? .standard }

    static func lead(for c: ReminderCategory) -> Int {
        defaults.object(forKey: "reminder.lead.\(c.rawValue)") as? Int ?? c.defaultLead
    }
    static func setLead(_ days: Int, for c: ReminderCategory) {
        defaults.set(days, forKey: "reminder.lead.\(c.rawValue)")
    }
    static func cadence(for c: ReminderCategory) -> ReminderCadence {
        ReminderCadence(rawValue: defaults.string(forKey: "reminder.cadence.\(c.rawValue)") ?? "") ?? c.defaultCadence
    }
    static func setCadence(_ v: ReminderCadence, for c: ReminderCategory) {
        defaults.set(v.rawValue, forKey: "reminder.cadence.\(c.rawValue)")
    }
    static var hour: Int {
        get { defaults.object(forKey: "reminder.hour") as? Int ?? 9 }
        set { defaults.set(newValue, forKey: "reminder.hour") }
    }

    /// A deadline nobody reviewed becomes usable this many days before it (0 = never).
    static let autoConfirmOptions = [0, 3, 5, 7]
    static var autoConfirmDays: Int {
        get { defaults.object(forKey: "reminder.autoConfirmDays") as? Int ?? 5 }
        set { defaults.set(newValue, forKey: "reminder.autoConfirmDays") }
    }
}

nonisolated enum ReminderPlan {
    /// Fire dates at `hour` in `timeZone`: every day from `deadline − lead` through the deadline
    /// day (daily), or the single day `deadline − lead` (once). Only dates after `now`.
    static func dates(deadline: Date, lead: Int, cadence: ReminderCadence, hour: Int,
                      timeZone: TimeZone = .current, now: Date = .now) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let deadlineDay = cal.startOfDay(for: deadline)
        let offsets = cadence == .daily ? Array(-lead...0) : [-lead]
        return offsets.compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: offset, to: deadlineDay),
                  let fire = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day),
                  fire > now else { return nil }
            return fire
        }
    }
}
