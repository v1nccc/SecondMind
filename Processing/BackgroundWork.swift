//
//  BackgroundWork.swift
//  SecondMind
//
//  Plan §4: processing runs in the main app with opportunistic background work.
//  iOS decides when these run; nothing here is a timer. Every run is resumable —
//  an expired task just stops between captures — and the app's own activation
//  remains the guaranteed fallback.
//

import Foundation
import BackgroundTasks
import SwiftData
import UserNotifications

enum BackgroundWork {
    static let processingID = "com.VincentFG.SecondMind.processing"   // long window: OCR, embeddings, enrichment
    static let refreshID = "com.VincentFG.SecondMind.refresh"         // ~30 s: baseline only, more often

    static func register(container: ModelContainer) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: nil) { task in
            handle(task, container: container, stage: .full)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { task in
            handle(task, container: container, stage: .baseline)
        }
    }

    /// Called when the app goes to the background and after every background run.
    static func schedule() {
        let processing = BGProcessingTaskRequest(identifier: processingID)
        processing.requiresNetworkConnectivity = false
        processing.requiresExternalPower = false   // ponytail: set true if pilots report battery drain
        processing.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(processing)

        let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)
    }

    private static func handle(_ task: BGTask, container: ModelContainer, stage: Processor.Stage) {
        nonisolated(unsafe) let task = task
        let work = Task { @MainActor in
            let ctx = container.mainContext
            let before = unprocessed(in: ctx)
            await Processor.shared.run(in: ctx, stage: stage)
            let done = before - unprocessed(in: ctx)
            if done > 0 { await notify(done) }
            schedule()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }   // Processor checks Task.isCancelled between captures
    }

    @MainActor
    private static func unprocessed(in ctx: ModelContext) -> Int {
        ((try? ctx.fetch(FetchDescriptor<Capture>())) ?? [])
            .filter { [.pending, .processing, .failed].contains($0.processingStatus) }.count
    }

    private static func notify(_ count: Int) async {
        let status = await Reminders.authorizationStatus()
        guard status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Second Mind"
        content.body = count == 1 ? "1 capture is ready to search" : "\(count) captures are ready to search"
        let request = UNNotificationRequest(identifier: "processed.\(UUID().uuidString)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
