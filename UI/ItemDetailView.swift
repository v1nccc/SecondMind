//
//  ItemDetailView.swift
//  SecondMind
//
//  Originals, source text, detected candidates, and corrections. Every extracted
//  field is editable: an edit carries `.user` provenance, survives re-enrichment,
//  and becomes an example later enrichment learns from (§3 "User corrections").
//  Source text stays read-only — evidence ranges point into it.
//

import SwiftUI
import SwiftData
import PhotosUI

struct ItemDetailView: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var item: Item
    @State private var attaching = false
    @State private var askReenrich = false

    var body: some View {
        List {
            Section {
                TextField("Title", text: $item.title)
                    .onSubmit {
                        item.fieldProvenance["title"] = FieldProvenance(origin: .user)
                        item.updatedAt = .now
                        Task { await Indexer.reindex(item) }
                    }
                if let p = item.fieldProvenance["title"] {
                    Text("Title from \(p.origin.rawValue)").font(.caption).foregroundStyle(.secondary)
                }
            }

            ProgressSection(item: item)
            GeneratedSection(item: item)

            // Pictures read from a link's page live in that link's gallery, not as sections of their own.
            ForEach(item.captures.filter { !$0.isFromLinkedPage }.sorted { $0.capturedAt < $1.capturedAt }) { capture in
                Section {
                    CaptureCard(capture: capture) { askReenrich = true }
                } header: {
                    Label(capture.kind.label, systemImage: capture.kind.symbol)
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            StarButton(item: item, labelled: false)
            Button("Add to this item", systemImage: "plus") { attaching = true }
        }
        .sheet(isPresented: $attaching) { CaptureSheet(item: item) }
        .confirmationDialog("The source changed", isPresented: $askReenrich, titleVisibility: .visible) {
            Button("Re-enrich now") { Task { await Processor.shared.reEnrich(item, in: ctx) } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Run the on-device extraction again with the updated content? Fields you set by hand are kept.")
        }
        .onAppear {
            item.lastOpenedAt = .now
            ctx.insert(Interaction(kind: .opened, item: item))
        }
    }
}

/// Where the user records what happened (plan §3: state is explicit, absence means unknown).
/// Every change logs an Interaction and re-syncs reminders.
struct ProgressSection: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var item: Item

    var body: some View {
        Section("Progress") {
            switch item.reminderCategory {
            case .opportunity:
                Picker("Application", selection: applicationBinding) {
                    ForEach([ApplicationState.unknown, .notApplied, .applied, .interviewing, .accepted, .rejected], id: \.self) {
                        Text(label($0)).tag($0)
                    }
                }
            case .event:
                Toggle("Attended", isOn: doneBinding)
            case .task, .other:
                Toggle("Done", isOn: doneBinding)
            }
            HStack {
                if item.status == .active {
                    Button("Dismiss", systemImage: "hand.thumbsdown") { set(status: .dismissed) }
                    Button("Archive", systemImage: "archivebox") { set(status: .archived) }
                } else {
                    Text(item.status.rawValue.capitalized).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reopen", systemImage: "arrow.uturn.backward") { set(status: .active) }
                }
            }
            .font(.caption).buttonStyle(.bordered)
            Text(reminderLine).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var reminderLine: String {
        guard item.deadline != nil else { return "No deadline — set one below to get reminders." }
        guard item.deadlineIsUsable else {
            let days = ReminderSettings.autoConfirmDays
            return "Confirm the deadline below to get reminders" + (days > 0 ? " — or it auto-confirms \(days) days before." : ".")
        }
        guard item.isOpen else { return "No reminders — this item is no longer open." }
        guard let next = Reminders.plan(for: item).first else { return "Deadline has passed." }
        let c = item.reminderCategory
        let auto = item.deadlineResolution == .resolved ? " · date auto-confirmed, worth a check" : ""
        return "Next reminder \(next.formatted(date: .abbreviated, time: .shortened)) · \(ReminderSettings.cadence(for: c) == .daily ? "daily" : "once") from \(ReminderSettings.lead(for: c)) day(s) before\(auto)"
    }

    private var applicationBinding: Binding<ApplicationState> {
        Binding(get: { item.applicationState }, set: { new in
            item.applicationState = new
            record(.actioned)
        })
    }

    private var doneBinding: Binding<Bool> {
        Binding(get: { item.status == .done }, set: { set(status: $0 ? .done : .active) })
    }

    private func set(status: ItemStatus) {
        item.status = status
        record(status == .dismissed ? .dismissed : .actioned)
    }

    private func record(_ kind: InteractionKind) {
        item.progressUpdatedAt = .now
        item.updatedAt = .now
        ctx.insert(Interaction(kind: kind, item: item))
        Task { await Reminders.sync(item) }
    }

    private func label(_ s: ApplicationState) -> String {
        switch s {
        case .unknown: "Not recorded"
        case .notApplied: "Not applied"
        case .applied: "Applied"
        case .interviewing: "Interviewing"
        case .accepted: "Accepted"
        case .rejected: "Rejected"
        }
    }
}

/// Model output, every field editable. Bindings stamp `.user` provenance only when the
/// control itself changes the value, so a background enrichment updating a field is never
/// mistaken for a correction. Re-indexing is debounced behind the edits.
struct GeneratedSection: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var item: Item
    @State private var newEntity = ""
    @State private var newEntityKind: EntityKind = .org
    @State private var reindexTask: Task<Void, Never>?

    private var status: (EnrichmentStatus, String?) {
        let ready = item.captures.filter { $0.processingStatus == .ready }
        let worst = ready.map(\.enrichmentStatus).first { $0 != .enriched } ?? (ready.isEmpty ? .notRequested : .enriched)
        return (worst, ready.first { $0.enrichmentNote != nil }?.enrichmentNote)
    }

    var body: some View {
        Section {
            TextField("Summary", text: text("summary", \.summary), axis: .vertical).lineLimit(1...6)
            Picker("Type", selection: typeBinding) {
                ForEach(ItemType.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            if item.type == .opportunity {
                Picker("Kind", selection: kindBinding) {
                    Text("Unsorted").tag(OpportunityKind?.none)
                    ForEach(OpportunityKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
            }
            TextField("Action required", text: text("actionRequired", \.actionRequired), axis: .vertical).lineLimit(1...3)
        } header: {
            Text("Generated · editable")
        }

        Section("Entities") {
            ForEach(item.entities) { e in
                Label(e.displayName, systemImage: e.kind.symbol).badge(e.kind.rawValue)
            }
            .onDelete { offsets in
                let ids = offsets.map { item.entities[$0].id }
                item.entities.removeAll { ids.contains($0.id) }
                edited("entities")
            }
            HStack {
                TextField("Add entity", text: $newEntity).onSubmit(addEntity)
                Picker("Kind", selection: $newEntityKind) {
                    ForEach(EntityKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden()
                Button("Add", action: addEntity)
                    .disabled(newEntity.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let relations = item.suggestedRelations, !relations.isEmpty {
                let targets = relatedItems
                ForEach(relations, id: \.self) { r in
                    if let target = targets[r.itemID] {
                        NavigationLink(value: target) {
                            Label(target.title, systemImage: r.kind == "sameThing" ? "equal.circle" : "link").lineLimit(1)
                        }
                        .swipeActions {
                            Button("Not related", role: .destructive) {
                                item.suggestedRelations?.removeAll { $0 == r }
                                item.fieldProvenance["relations"] = FieldProvenance(origin: .user)
                            }
                        }
                    }
                }
                Text("Related (suggested) · swipe to remove").font(.caption2).foregroundStyle(.secondary)
            }
        }

        Section("Deadline") {
            if item.deadline != nil {
                DatePicker("Date", selection: dateBinding, displayedComponents: .date)
                Picker("Role", selection: roleBinding) {
                    Text("Unspecified").tag(DateRole?.none)
                    ForEach([DateRole.applicationClose, .eventStart, .other], id: \.self) { Text(label($0)).tag(Optional($0)) }
                }
                if let expression = item.deadlineExpression {
                    LabeledContent("From source", value: expression)
                }
                HStack {
                    Text(resolutionLabel)
                        .font(.caption2).padding(4)
                        .background(item.deadlineResolution == .confirmed ? .green.opacity(0.2) : .orange.opacity(0.2), in: Capsule())
                    Spacer()
                    if item.deadlineResolution != .confirmed {
                        Button("Confirm") { item.deadlineResolution = .confirmed; edited("deadline") }
                    }
                    Button("Remove", role: .destructive) {
                        item.deadline = nil; item.deadlineRole = nil; item.deadlineExpression = nil
                        item.deadlineEvidence = nil; item.deadlineResolution = .absent
                        edited("deadline")
                    }
                }
                .buttonStyle(.bordered).font(.caption)
            } else {
                Button("Set a deadline", systemImage: "calendar.badge.plus") {
                    item.deadline = Calendar.current.startOfDay(for: .now)
                    item.deadlineResolution = .confirmed
                    edited("deadline")
                }
            }
        }

        Section {
            let (state, note) = status
            HStack {
                Text(state == .enriched
                     ? "Generated on device" + (item.enrichmentLanguage.map { " · read via translation (\($0))" } ?? "")
                     : "Enrichment: \(state.rawValue)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Re-enrich", systemImage: "sparkles") { Task { await Processor.shared.reEnrich(item, in: ctx) } }
                    .font(.caption)
                    .disabled(state == .pending)
            }
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            Text("Your edits are kept on re-enrich and shown to the model as confirmed examples.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    // MARK: Editing

    /// Stamps the field as the user's, and re-indexes once the edits settle.
    private func edited(_ field: String) {
        item.fieldProvenance[field] = FieldProvenance(origin: .user, validation: .confirmed)
        item.updatedAt = .now
        if field == "deadline" { Task { await Reminders.sync(item) } }
        reindexTask?.cancel()
        reindexTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await Indexer.reindex(item)
        }
    }

    private func text(_ field: String, _ keyPath: ReferenceWritableKeyPath<Item, String?>) -> Binding<String> {
        Binding(get: { item[keyPath: keyPath] ?? "" }, set: { new in
            item[keyPath: keyPath] = new.isEmpty ? nil : new
            edited(field)
        })
    }

    private var typeBinding: Binding<ItemType> {
        Binding(get: { item.type }, set: { new in
            item.type = new
            if new != .opportunity { item.opportunityKind = nil }
            edited("type")
        })
    }

    private var kindBinding: Binding<OpportunityKind?> {
        Binding(get: { item.opportunityKind }, set: { item.opportunityKind = $0; edited("opportunityKind") })
    }

    private var dateBinding: Binding<Date> {
        Binding(get: { item.deadline ?? .now }, set: { item.deadline = $0; item.deadlineResolution = .confirmed; edited("deadline") })
    }

    private var roleBinding: Binding<DateRole?> {
        Binding(get: { item.deadlineRole }, set: { item.deadlineRole = $0; edited("deadline") })
    }

    private func addEntity() {
        let name = newEntity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let entity = Enricher.findOrCreateEntity(name, kind: newEntityKind, in: ctx)
        if !item.entities.contains(where: { $0.id == entity.id }) { item.entities.append(entity) }
        newEntity = ""
        edited("entities")
    }

    /// Targets of suggested relations, resolved live so a deleted item simply disappears.
    private var relatedItems: [UUID: Item] {
        let ids = (item.suggestedRelations ?? []).map(\.itemID)
        guard !ids.isEmpty else { return [:] }
        let found = (try? ctx.fetch(FetchDescriptor<Item>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        return Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
    }

    private func label(_ role: DateRole) -> String {
        switch role {
        case .applicationClose: "Application closes"
        case .eventStart: "Event starts"
        case .other: "Other"
        }
    }

    private var resolutionLabel: String {
        switch item.deadlineResolution {
        case .confirmed: "Confirmed by you"
        case .resolved: "Auto-confirmed"
        case .needsReview: "Needs review"
        case .absent: ""
        }
    }
}

/// One source: the original (tap an image to view it full-size), its text, its detected
/// candidates — and the ways to change it. Any change re-runs the baseline with a new
/// revision, then `onSourceChanged` lets the parent ask about re-enriching.
struct CaptureCard: View {
    @Environment(\.modelContext) private var ctx
    let capture: Capture
    var onSourceChanged: () -> Void = {}
    @State private var expanded = false
    @State private var viewing = false
    @State private var editing = false
    @State private var confirmingRemove = false
    @State private var replacement: PhotosPickerItem?
    @State private var pending: PendingImage?
    @State private var addingScreenshot = false

    struct PendingImage: Identifiable {
        let id = UUID()
        let data: Data
        let ext: String
        let image: UIImage
    }

    var body: some View {
        if !capture.isDeleted {
            if let name = capture.assetFilename,
               let ui = UIImage(contentsOfFile: AppGroup.assets.appending(path: name).path()) {
                Image(uiImage: ui).resizable().scaledToFit().frame(maxHeight: 220)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { viewing = true }
                    .fullScreenCover(isPresented: $viewing) { ImageViewer(image: ui) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Opens the image full screen")
            }
            if capture.kind == .link, let url = capture.sourceURL {
                Link(destination: url) {
                    Label(capture.sourceTitle ?? url.absoluteString, systemImage: "safari").lineLimit(2)
                }
                linkStatus
                PagePictures(link: capture)
            }

            LabeledContent("Status", value: capture.processingStatus.label)
            if let e = capture.lastProcessingError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            if capture.processingStatus == .failed || capture.processingStatus == .needsReview {
                Button("Retry processing") { Task { await Processor.shared.retry(capture, in: ctx) } }
            }

            if !capture.rawText.isEmpty {
                Text(capture.rawText)
                    .font(.callout)
                    .lineLimit(expanded ? nil : 6)
                    .onTapGesture { expanded.toggle() }
                Text(originLabel).font(.caption2).foregroundStyle(.secondary)
            }

            if let filtered = capture.filteredLineCount, filtered > 0 {
                Text("\(filtered) interface line\(filtered == 1 ? "" : "s") ignored — tap the image to check nothing was missed")
                    .font(.caption2).foregroundStyle(.tertiary)
            }

            if !capture.detectedFields.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(capture.detectedFields, id: \.self) { FieldChip(field: $0) }
                    }
                }
            }

            HStack {
                Button(capture.kind == .link ? "Edit link or text" : "Edit text", systemImage: "pencil") { editing = true }
                if capture.kind == .screenshot {
                    PhotosPicker(selection: $replacement, matching: .images) {
                        Label("Replace image", systemImage: "photo.on.rectangle.angled")
                    }
                    if capture.editedAt == nil {
                        Button("Re-read", systemImage: "text.viewfinder") {
                            CaptureStore.reprocess(capture, in: ctx)
                            Task { await Processor.shared.run(in: ctx); onSourceChanged() }
                        }
                    }
                }
                if capture.canBeRemoved {
                    Button("Remove", systemImage: "trash", role: .destructive) { confirmingRemove = true }
                }
            }
            .font(.caption).buttonStyle(.bordered)
            .sheet(isPresented: $editing) { CaptureEditSheet(capture: capture, onSaved: onSourceChanged) }
            .sheet(isPresented: $addingScreenshot) {
                if let item = capture.item { CaptureSheet(item: item, initialMode: .screenshot) }
            }
            .sheet(item: $pending) { p in
                ReplaceImageSheet(image: p.image) {
                    CaptureStore.replaceAsset(capture, data: p.data, ext: p.ext, in: ctx)
                    Task { await Processor.shared.run(in: ctx); onSourceChanged() }
                }
            }
            .confirmationDialog(capture.kind == .link && capture.item?.captures.contains(where: { $0.derivedFrom == capture.id }) == true
                                ? "Remove this link and the pictures read from its page?"
                                : "Remove this \(capture.kind.label.lowercased()) from the item?",
                                isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    CaptureStore.deleteCapture(capture, in: ctx)
                    onSourceChanged()
                }
            }
            .onChange(of: replacement) { _, pick in
                guard let pick else { return }
                Task {
                    // Nothing is replaced until the preview is confirmed.
                    if let data = try? await pick.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        pending = PendingImage(data: data, ext: pick.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg", image: image)
                    }
                    replacement = nil
                }
            }
        }
    }

    /// What reading the page produced, and what to do when it fell short.
    @ViewBuilder private var linkStatus: some View {
        switch capture.fetchStatus {
        case .pending:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the page…") }
                .font(.caption).foregroundStyle(.secondary)
        case .fullText:
            Label("Page read", systemImage: "doc.text.magnifyingglass").font(.caption).foregroundStyle(.secondary)
        case .metadataOnly:
            linkNote("Only the page's title and description could be read.", retry: true, screenshot: true)
        case .blocked:
            linkNote("This site needs you signed in, so only its preview could be read. A screenshot captures the rest.",
                     retry: true, screenshot: true)
        case .failed:
            linkNote(capture.fetchAttempts >= LinkReader.maxAttempts
                     ? "Couldn't reach the page after \(LinkReader.maxAttempts) tries."
                     : "Couldn't reach the page. It'll try again next time the app opens.",
                     retry: true, screenshot: true)
        case .notApplicable:
            EmptyView()
        }
    }

    private func linkNote(_ message: String, retry: Bool, screenshot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.caption).foregroundStyle(.secondary)
            HStack {
                if screenshot {
                    Button("Add a screenshot", systemImage: "camera.viewfinder") { addingScreenshot = true }
                }
                if retry {
                    Button("Read again", systemImage: "arrow.clockwise") {
                        CaptureStore.rereadLink(capture, in: ctx)
                        Task { await Processor.shared.run(in: ctx); onSourceChanged() }
                    }
                }
            }
            .font(.caption).buttonStyle(.bordered)
        }
    }

    private var originLabel: String {
        var s = capture.contentOrigin == .userAuthored ? "Your words" : "Imported text"
        if capture.editedAt != nil { s += " · corrected by you" }
        return s
    }
}

/// Edit a note, a corrected OCR text, or a link's URL. Saving bumps the source revision and
/// re-runs detection, chunking, indexing, and enrichment; the item's user-set fields are kept.
struct CaptureEditSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    let capture: Capture
    var onSaved: () -> Void = {}
    @State private var text = ""
    @State private var link = ""

    var body: some View {
        NavigationStack {
            Form {
                if capture.kind == .link {
                    Section("Link") {
                        TextField("https://…", text: $link)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Section(capture.kind == .screenshot ? "Recognized text — correct it here" : "Text") {
                    TextEditor(text: $text).frame(minHeight: 240)
                }
                Section {
                    Text("Saving re-runs detection and indexing with a new source revision, then asks whether to re-enrich. Fields you set by hand are kept.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Edit \(capture.kind.label.lowercased())")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear {
                text = capture.rawText
                link = capture.sourceURL?.absoluteString ?? ""
            }
        }
    }

    private func save() {
        var changed = false
        if capture.kind == .link, let url = URL(string: link.trimmingCharacters(in: .whitespaces)),
           url.host() != nil, url != capture.sourceURL {
            CaptureStore.updateLink(capture, url: url)   // the fetch will rewrite the text
            changed = true
        } else if text != capture.rawText {
            CaptureStore.updateText(capture, text)
            changed = true
        }
        if changed {
            CaptureStore.reprocess(capture, in: ctx)
            Task { await Processor.shared.run(in: ctx); onSaved() }
        }
        dismiss()
    }
}

/// Preview and confirm before an image is replaced.
struct ReplaceImageSheet: View {
    let image: UIImage
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxHeight: 380).clipShape(.rect(cornerRadius: 12))
                Text("Replace the current image with this one? Its text will be recognized again.")
                    .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Replace image") { onConfirm(); dismiss() }
                    .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding()
            .navigationTitle("Replace image")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Full-screen, pinch and double-tap to zoom.
struct ImageViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let fit = min(geo.size.width / max(image.size.width, 1), geo.size.height / max(image.size.height, 1))
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * fit * scale, height: image.size.height * fit * scale)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .gesture(MagnifyGesture()
                    .onChanged { scale = max(1, min(5, lastScale * $0.magnification)) }
                    .onEnded { _ in lastScale = scale })
                .onTapGesture(count: 2) {
                    withAnimation { scale = scale > 1 ? 1 : 2.5; lastScale = scale }
                }
            }
            .background(.black)
            .ignoresSafeArea()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct FieldChip: View {
    let field: DetectedField

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(field.kind.rawValue).font(.caption2).foregroundStyle(.secondary)
            Text(field.text).font(.caption).lineLimit(1)
            if let d = field.proposedDate {
                Text(d, format: .dateTime.day().month().year()).font(.caption2)
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}
