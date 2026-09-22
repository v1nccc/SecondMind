//
//  CaptureSheet.swift
//  SecondMind
//
//  In-app capture: a note, a pasted link, or screenshots — plus an optional note of
//  your own about a link or image (your context; enrichment reads it as yours).
//  No filing (plan claim 2). With `item` set it attaches to that Item instead.
//

import SwiftUI
import SwiftData
import PhotosUI

struct CaptureSheet: View {
    enum Mode: String, CaseIterable { case note = "Note", link = "Link", screenshot = "Screenshots" }

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    let item: Item?

    @State private var mode: Mode

    init(item: Item? = nil, initialMode: Mode = .note) {
        self.item = item
        _mode = State(initialValue: initialMode)
    }
    @State private var text = ""
    @State private var link = ""
    @State private var context = ""
    @State private var starred = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var previews: [UIImage] = []
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)

                switch mode {
                case .note:
                    TextEditor(text: $text).frame(minHeight: 160)
                case .link:
                    TextField("https://…", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                case .screenshot:
                    PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .images) {
                        Label(picks.isEmpty ? "Choose screenshots" : "Change selection", systemImage: "photo.on.rectangle")
                    }
                    if !previews.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(previews.enumerated()), id: \.offset) { _, image in
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 8))
                                }
                            }
                        }
                        Text("\(previews.count) image\(previews.count == 1 ? "" : "s") — they'll share one item. Nothing is saved until you tap Save.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !picks.isEmpty {
                        ProgressView("Loading…")
                    }
                }

                Section {
                    Toggle(isOn: $starred) {
                        Label("Star this", systemImage: starred ? "star.fill" : "star")
                    }
                    .tint(.yellow)
                }

                if mode != .note {
                    Section {
                        TextField("Add a note about this — optional", text: $context, axis: .vertical).lineLimit(1...4)
                    } footer: {
                        Text("Your own words: why you saved it, what to do with it. Mention a deadline (“apply by 30 Sept”) and it's set as confirmed. Enrichment reads this as your context, not as part of the source.")
                    }
                }

                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(item == nil ? "Capture" : "Add to this item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(!canSave || saving)
                }
            }
            .task(id: picks) { await loadPreviews() }
        }
    }

    private var canSave: Bool {
        switch mode {
        case .note: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .link: URL(string: link)?.host() != nil
        case .screenshot: !picks.isEmpty
        }
    }

    private func loadPreviews() async {
        previews = []
        for pick in picks {
            if let data = try? await pick.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                previews.append(image)
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            var target = item
            switch mode {
            case .note:
                let c = CaptureStore.addText(text, origin: .userAuthored, to: item, in: ctx)
                target = target ?? c.item
            case .link:
                guard let url = URL(string: link) else { return }
                let c = CaptureStore.addLink(url, to: item, in: ctx)
                target = target ?? c.item
            case .screenshot:
                // Several images become several captures on one item — the first creates it.
                for pick in picks {
                    guard let data = try await pick.loadTransferable(type: Data.self) else { continue }
                    let ext = pick.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let c = try CaptureStore.addScreenshot(data, ext: ext, to: target, in: ctx)
                    target = target ?? c.item
                }
                guard target != nil else { error = "Couldn't load those images."; return }
            }
            let note = context.trimmingCharacters(in: .whitespacesAndNewlines)
            if mode != .note, !note.isEmpty, let target {
                CaptureStore.addText(note, origin: .userAuthored, to: target, in: ctx)
            }
            if starred, let target, !target.isStarred { target.toggleStar() }
            try ctx.save()
            dismiss()
            await Processor.shared.run(in: ctx)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
