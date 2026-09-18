//
//  RootView.swift
//  SecondMind
//
//  Plan §6: Search is primary; Browse and Recently saved are secondary. Today arrives
//  with its build step. A tapped reminder or iPhone Search result opens its item here,
//  and "Search in app" from iPhone Search lands on Search with the query filled in.
//

import SwiftUI
import SwiftData
import CoreSpotlight

enum RootTab: Hashable { case today, search, browse, recent }

struct RootView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @Bindable private var state = AppState.shared
    @State private var openItem: Item?

    var body: some View {
        TabView(selection: $state.tab) {
            Tab("Today", systemImage: "sun.max", value: RootTab.today) { TodayView() }
            Tab("Search", systemImage: "magnifyingglass", value: RootTab.search) { SearchView() }
            Tab("Browse", systemImage: "square.grid.2x2", value: RootTab.browse) { BrowseView() }
            Tab("Recent", systemImage: "tray", value: RootTab.recent) { RecentView() }
        }
        .task(id: phase) {
            switch phase {
            case .active: await Processor.shared.run(in: ctx)   // the guaranteed fallback: every open processes everything pending
            case .background: BackgroundWork.schedule()          // opportunistic; iOS decides when
            default: break
            }
        }
        // A result tapped in iPhone Search.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            state.openItemID = UUID(uuidString: id)
        }
        // "Search in Second Mind" at the bottom of iPhone Search.
        .onContinueUserActivity(CSQueryContinuationActionType) { activity in
            guard let query = activity.userInfo?[CSSearchQueryString] as? String else { return }
            state.pendingSearch = query
            state.tab = .search
        }
        .onChange(of: state.openItemID) { _, id in
            guard let id else { return }
            openItem = (try? ctx.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })))?.first
            state.openItemID = nil
        }
        .sheet(item: $openItem) { item in
            NavigationStack {
                ItemDetailView(item: item)
                    .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            }
        }
    }
}
