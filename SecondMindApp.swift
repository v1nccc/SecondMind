//
//  SecondMindApp.swift
//  SecondMind
//

import SwiftUI
import SwiftData
import CoreSpotlight
import UserNotifications

@main
struct SecondMindApp: App {
    init() {
        CSUserQuery.prepare()   // warms Spotlight's semantic search (plan §5)
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        BackgroundWork.register(container: container)   // must happen before launch finishes
    }

    // Store lives in the App Group so a future widget can read prepared data (plan §7)
    // without ever moving the user's corpus.
    let container: ModelContainer = {
        let config = ModelConfiguration(url: AppGroup.store)
        do {
            return try ModelContainer(for: Item.self, Capture.self, Chunk.self, Entity.self, Interaction.self,
                                      configurations: config)
        } catch {
            fatalError("Could not open the store: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
