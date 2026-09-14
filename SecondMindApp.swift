//
//  SecondMindApp.swift
//  SecondMind
//

import SwiftUI
import SwiftData

@main
struct SecondMindApp: App {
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
            RecentView()
        }
        .modelContainer(container)
    }
}
