//
//  SettingsView.swift
//  SecondMind
//
//  Reminder policy per kind of item (plan §4: "ask for or offer useful lead time").
//

import SwiftUI
import SwiftData
import UserNotifications
import Translation

struct SettingsView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var status: UNAuthorizationStatus = .notDetermined
    @State private var revision = 0   // settings live in UserDefaults; bump to re-read after a write
    @AppStorage(Indexer.Backend.settingKey, store: ReminderSettings.defaults) private var searchBackend: Indexer.Backend = .fused
    @AppStorage(Indexer.systemSearchKey, store: ReminderSettings.defaults) private var showInSystemSearch = true
    @State private var rebuilding = false
    @State private var translation: LanguageAvailability.Status?
    @State private var download: TranslationSession.Configuration?

    /// The pilot's language; the bridge itself works for whatever pack is installed.
    private static let bridgeLanguage = "id"

    var body: some View {
        NavigationStack {
            Form {
                Section("Notifications") {
                    LabeledContent("Permission", value: label(status))
                    if status == .notDetermined {
                        Button("Allow notifications") {
                            Task { _ = await Reminders.requestPermission(); status = await Reminders.authorizationStatus() }
                        }
                    } else if status == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Turn on in Settings", destination: url)
                    }
                    Picker("Reminder time", selection: hourBinding) {
                        ForEach(6..<22, id: \.self) { Text(hourLabel($0)).tag($0) }
                    }
                    Picker("Auto-confirm unreviewed deadlines", selection: autoConfirmBinding) {
                        ForEach(ReminderSettings.autoConfirmOptions, id: \.self) { days in
                            Text(days == 0 ? "Never" : "\(days) days before").tag(days)
                        }
                    }
                }

                if let summary = Processor.shared.lastEnrichmentSummary {
                    Section("Last enrichment run") {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("Search mode", selection: $searchBackend) {
                        ForEach(Indexer.Backend.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Button {
                        Task {
                            rebuilding = true
                            await Indexer.rebuildAll(in: ctx)
                            rebuilding = false
                        }
                    } label: {
                        HStack {
                            Label("Rebuild search index", systemImage: "arrow.clockwise")
                            Spacer()
                            if rebuilding { ProgressView() }
                        }
                    }
                    .disabled(rebuilding)
                } header: {
                    Text("Search")
                } footer: {
                    Text(searchBackend.explanation + " Rebuild the index if results look out of date after many edits.")
                }

                Section {
                    Toggle("Show in iPhone Search", isOn: $showInSystemSearch)
                        .disabled(rebuilding)
                        .onChange(of: showInSystemSearch) { _, on in
                            Task {
                                rebuilding = true
                                if on { await Indexer.rebuildAll(in: ctx) } else { try? await Indexer.spotlight.clear() }
                                rebuilding = false
                            }
                        }
                } header: {
                    Text("iPhone Search")
                } footer: {
                    Text("Saved items appear when you search from the Home Screen, with a short description and a thumbnail; tapping one opens it here. Turning this off also empties the Spotlight search mode above, since both use the same system index. iOS's own Siri & Search settings for the app can hide them too.")
                }

                Section("Screenshots") {
                    Toggle("Ignore interface chrome", isOn: chromeBinding)
                    Text("Skips the status bar, tab bars, like and comment counts, and on-screen keyboards when reading a screenshot. The image itself is always kept, and the recognized text stays editable.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Translation for enrichment") {
                    LabeledContent("\(Translator.displayName(Self.bridgeLanguage)) ↔ English", value: translationLabel)
                    if translation == .supported {
                        Button("Download translation pack", systemImage: "arrow.down.circle") {
                            download = TranslationSession.Configuration(
                                source: Locale.Language(identifier: Self.bridgeLanguage), target: Translator.english)
                        }
                    }
                    Text("Captures in a language the on-device model doesn't list yet are read via translation when the pack is installed. Results are labeled as such.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .translationTask(download) { session in
                    try? await session.prepareTranslation()   // system download sheet
                    translation = await Translator.status(Self.bridgeLanguage)
                    if translation == .installed { CaptureStore.requeueUnavailableEnrichment(in: ctx) }
                }

                ForEach(ReminderCategory.allCases, id: \.self) { category in
                    Section(category.label) {
                        Picker("Start", selection: leadBinding(category)) {
                            ForEach(ReminderSettings.leadOptions, id: \.self) { days in
                                Text(days == 0 ? "On the day" : "\(days) day\(days == 1 ? "" : "s") before").tag(days)
                            }
                        }
                        Picker("Repeat", selection: cadenceBinding(category)) {
                            Text("Every day until the deadline").tag(ReminderCadence.daily)
                            Text("Once").tag(ReminderCadence.once)
                        }
                    }
                }

                Section {
                    Text("Reminders run only for confirmed deadlines on open items: an opportunity stops once you mark it applied, a task once it's done. Dismissed and archived items never remind. A deadline you haven't reviewed is auto-confirmed close to the date and labeled as such — you can still change or remove it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .id(revision)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                status = await Reminders.authorizationStatus()
                translation = await Translator.status(Self.bridgeLanguage)
            }
            .onDisappear {
                Task {
                    await Reminders.syncAll(in: ctx)
                    await Processor.shared.run(in: ctx)   // picks up anything requeued by a new pack
                }
            }
        }
    }

    private var translationLabel: String {
        switch translation {
        case .installed: "Installed"
        case .supported: "Available to download"
        case .unsupported: "Not supported"
        default: "Checking…"
        }
    }

    private var chromeBinding: Binding<Bool> {
        Binding(get: { ScreenNoise.isEnabled }, set: { ScreenNoise.isEnabled = $0; revision += 1 })
    }
    private var autoConfirmBinding: Binding<Int> {
        Binding(get: { ReminderSettings.autoConfirmDays }, set: { ReminderSettings.autoConfirmDays = $0; revision += 1 })
    }
    private var hourBinding: Binding<Int> {
        Binding(get: { ReminderSettings.hour }, set: { ReminderSettings.hour = $0; revision += 1 })
    }
    private func leadBinding(_ c: ReminderCategory) -> Binding<Int> {
        Binding(get: { ReminderSettings.lead(for: c) }, set: { ReminderSettings.setLead($0, for: c); revision += 1 })
    }
    private func cadenceBinding(_ c: ReminderCategory) -> Binding<ReminderCadence> {
        Binding(get: { ReminderSettings.cadence(for: c) }, set: { ReminderSettings.setCadence($0, for: c); revision += 1 })
    }

    private func hourLabel(_ h: Int) -> String {
        (Calendar.current.date(from: DateComponents(hour: h)) ?? .now).formatted(date: .omitted, time: .shortened)
    }

    private func label(_ s: UNAuthorizationStatus) -> String {
        switch s {
        case .authorized, .provisional, .ephemeral: "Allowed"
        case .denied: "Denied"
        default: "Not asked yet"
        }
    }
}
