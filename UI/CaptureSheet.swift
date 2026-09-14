//
//  CaptureSheet.swift
//  SecondMind
//
//  In-app capture: a note, a pasted link, or a screenshot. No filing (plan claim 2).
//  With `item` set it attaches to that Item instead of creating one.
//

import SwiftUI
import SwiftData
import PhotosUI

struct CaptureSheet: View {
    enum Mode: String, CaseIterable { case note = "Note", link = "Link", screenshot = "Screenshot" }

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    var item: Item? = nil

    @State private var mode: Mode = .note
    @State private var text = ""
    @State private var link = ""
    @State private var pick: PhotosPickerItem?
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
                    PhotosPicker(selection: $pick, matching: .images) {
                        Label(pick == nil ? "Choose screenshot" : "Screenshot chosen", systemImage: "photo")
                    }
                }

                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(item == nil ? "Capture" : "Attach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(!canSave)
                }
            }
        }
    }

    private var canSave: Bool {
        switch mode {
        case .note: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .link: URL(string: link)?.host() != nil
        case .screenshot: pick != nil
        }
    }

    private func save() async {
        do {
            switch mode {
            case .note:
                CaptureStore.addText(text, origin: .userAuthored, to: item, in: ctx)
            case .link:
                guard let url = URL(string: link) else { return }
                CaptureStore.addLink(url, to: item, in: ctx)
            case .screenshot:
                guard let pick, let data = try await pick.loadTransferable(type: Data.self) else {
                    error = "Couldn't load that image."
                    return
                }
                let ext = pick.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                try CaptureStore.addScreenshot(data, ext: ext, to: item, in: ctx)
            }
            try ctx.save()
            dismiss()
            await Processor.shared.run(in: ctx)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
