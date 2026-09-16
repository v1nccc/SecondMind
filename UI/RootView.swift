//
//  RootView.swift
//  SecondMind
//
//  Plan §6: Search is primary; Browse and Recently saved are secondary. Today arrives
//  with its build step. A tapped reminder opens its item here.
//

import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @State private var openItem: Item?

    var body: some View {
        TabView {
            Tab("Today", systemImage: "sun.max") { TodayView() }
            Tab("Search", systemImage: "magnifyingglass") { SearchView() }
            Tab("Browse", systemImage: "square.grid.2x2") { BrowseView() }
            Tab("Recent", systemImage: "tray") { RecentView() }
        }
        .task(id: phase) {
            switch phase {
            case .active: await Processor.shared.run(in: ctx)   // the guaranteed fallback: every open processes everything pending
            case .background: BackgroundWork.schedule()          // opportunistic; iOS decides when
            default: break
            }
        }
        .onChange(of: AppState.shared.openItemID) { _, id in
            guard let id else { return }
            openItem = (try? ctx.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })))?.first
            AppState.shared.openItemID = nil
        }
        .sheet(item: $openItem) { item in
            NavigationStack {
                ItemDetailView(item: item)
                    .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            }
        }
    }
}
