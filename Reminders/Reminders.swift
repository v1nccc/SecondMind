//
//  Reminders.swift
//  SecondMind
//
//  Local notifications for confirmed deadlines on open items (plan §4, §7). Identifiers
//  are stored on the item so progress, corrections, and deletion cancel them. Never
//  scheduled from a detector match alone — only after the user confirmed the deadline.
//

import Foundation
import SwiftData
import UserNotifications

extension Item {
    var reminderCategory: ReminderCategory {
        switch type {
        case .opportunity: opportunityKind == .event ? .event : .opportunity
        case .task: .task
        default: .other
        }
    }

    var isOpportunity: Bool { type == .opportunity }

    /// Applied, or further along (interviewing, a decision).
    var hasApplied: Bool { [.applied, .interviewing, .accepted, .rejected].contains(applicationState) }

    /// Still needs attention: active, and — for opportunities — not yet applied.
    var isOpen: Bool {
        status == .active && (type != .opportunity || [.unknown, .notApplied].contains(applicationState))
    }

    /// Confirmed by the user, or auto-confirmed close to the date (plan's `.resolved`).
    var deadlineIsUsable: Bool { deadlineResolution == .confirmed || deadlineResolution == .resolved }

    var wantsReminders: Bool {
        isOpen && deadlineIsUsable && (deadline ?? .distantPast) > .now
    }
}

enum Reminders {
    static let perItemCap = 8
    static let totalCap = 60   // ponytail: the system holds 64 pending; earliest-first when over

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func cancel(_ item: Item) {
        if let ids = item.notificationIDs, !ids.isEmpty {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        }
        item.notificationIDs = nil
    }

    /// Planned fire dates for an item under the current settings — empty when it shouldn't remind.
    static func plan(for item: Item) -> [Date] {
        guard item.wantsReminders, let deadline = item.deadline else { return [] }
        let c = item.reminderCategory
        let tz = item.deadlineTimeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        return Array(ReminderPlan.dates(deadline: deadline, lead: ReminderSettings.lead(for: c),
                                        cadence: ReminderSettings.cadence(for: c), hour: ReminderSettings.hour,
                                        timeZone: tz).prefix(perItemCap))
    }

    static func sync(_ item: Item) async {
        cancel(item)
        let dates = plan(for: item)
        guard !dates.isEmpty else { return }
        if await authorizationStatus() == .notDetermined { _ = await requestPermission() }
        item.notificationIDs = await schedule(item, dates: dates)
    }

    /// A deadline still unreviewed close to the date becomes `.resolved` — usable for reminders,
    /// marked as automatic (rule provenance), never mistaken for the user's own confirmation.
    static func autoConfirm(_ items: [Item]) {
        let days = ReminderSettings.autoConfirmDays
        guard days > 0, let horizon = Calendar.current.date(byAdding: .day, value: days, to: .now) else { return }
        for item in items where item.deadlineResolution == .needsReview && item.isOpen {
            guard let d = item.deadline, d > .now, d <= horizon else { continue }
            item.deadlineResolution = .resolved
            item.fieldProvenance["deadline"] = FieldProvenance(origin: .rule, evidence: item.deadlineEvidence, validation: .validated)
            item.updatedAt = .now
        }
    }

    /// Re-plans every item with a deadline; keeps the earliest `totalCap` reminders overall.
    static func syncAll(in ctx: ModelContext) async {
        let items = ((try? ctx.fetch(FetchDescriptor<Item>())) ?? []).filter { $0.deadline != nil }
        guard !items.isEmpty else { return }
        autoConfirm(items)
        for item in items { cancel(item) }
        let queue = items.flatMap { item in plan(for: item).map { (item, $0) } }.sorted { $0.1 < $1.1 }
        var perItem: [UUID: [Date]] = [:]
        for (item, date) in queue.prefix(totalCap) { perItem[item.id, default: []].append(date) }
        for item in items {
            if let dates = perItem[item.id], !dates.isEmpty {
                item.notificationIDs = await schedule(item, dates: dates)
            }
        }
        try? ctx.save()
    }

    private static func schedule(_ item: Item, dates: [Date]) async -> [String] {
        guard let deadline = item.deadline else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = item.deadlineTimeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        let center = UNUserNotificationCenter.current()
        var ids: [String] = []
        for date in dates {
            let content = UNMutableNotificationContent()
            content.title = item.title
            let daysLeft = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: deadline)).day ?? 0
            content.body = item.reminderCategory.body(daysLeft: daysLeft)
                + (item.deadlineResolution == .resolved ? " · date auto-confirmed, tap to check" : "")
            content.sound = .default
            content.userInfo = ["itemID": item.id.uuidString]
            let components = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let id = "item.\(item.id.uuidString).\(Int(date.timeIntervalSince1970))"
            let request = UNNotificationRequest(identifier: id, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
            if (try? await center.add(request)) != nil { ids.append(id) }
        }
        return ids
    }
}

/// A tapped notification lands on its item.
@Observable
final class AppState {
    static let shared = AppState()
    var openItemID: UUID?          // a tapped reminder or iPhone Search result
    var tab: RootTab = .today
    var pendingSearch: String?     // "Search in app" from iPhone Search
}

nonisolated final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let s = response.notification.request.content.userInfo["itemID"] as? String, let id = UUID(uuidString: s) else { return }
        await MainActor.run { AppState.shared.openItemID = id }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
