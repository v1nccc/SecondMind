//
//  AFMProbeView.swift
//  SecondMind
//
//  Build-step-1 probe: which on-device model this phone has, whether it can see
//  images, what OCR languages Vision offers, and how the same photo is described
//  with and without the OCR tool. Not part of the product flow.
//

import SwiftUI
import PhotosUI
import FoundationModels
import Vision // also pulls in OCRTool via the _Vision_FoundationModels cross-import overlay

private let instructions = "You describe photos plainly and concretely."
private let question = "Describe this image in 2-3 sentences."

struct Run: Identifiable {
    let id = UUID()
    let model: String
    var note: String
    var text = ""
    var seconds = 0.0
    var tokens = 0
}

@available(iOS 27, *)
struct AFMProbeView: View {
    @State private var pick: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var runs: [Run] = []
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    GroupBox("Device") {
                        VStack(alignment: .leading, spacing: 4) {
                            let m = SystemLanguageModel.default
                            Text("AFM: \(m.variant.displayName), \(String(describing: m.availability))")
                            Text("AFM languages: \(m.supportedLanguages.map(\.minimalIdentifier).sorted().joined(separator: " "))")
                            Text("OCR languages: \(RecognizeDocumentsRequest().supportedRecognitionLanguages.map(\.minimalIdentifier).joined(separator: " "))")
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PhotosPicker(selection: $pick, matching: .images) {
                        if let image {
                            Image(uiImage: image)
                                .resizable().scaledToFit().frame(maxHeight: 260)
                                .clipShape(.rect(cornerRadius: 12))
                        } else {
                            ContentUnavailableView("Pick a photo", systemImage: "photo.badge.plus")
                        }
                    }
                    .buttonStyle(.plain)

                    ForEach(runs) { run in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(run.text.isEmpty ? "…" : run.text)
                                if run.seconds > 0 {
                                    Text("\(run.seconds, format: .number.precision(.fractionLength(2)))s · \(run.tokens) tokens")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text("\(run.model) — \(run.note)")
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Device probe")
            .overlay { if busy { ProgressView().controlSize(.large) } }
            .task(id: pick) { await load() }
        }
    }

    private func load() async {
        guard let pick,
              let data = try? await pick.loadTransferable(type: Data.self),
              let ui = UIImage(data: data) else { return }
        image = ui

        let ext = pick.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let url = FileManager.default.temporaryDirectory.appending(path: "afm-input.\(ext)")
        guard (try? data.write(to: url)) != nil else { return }

        busy = true
        defer { busy = false }

        let onDevice = SystemLanguageModel.default
        // let cloud = PrivateCloudComputeLanguageModel()

        runs = [
            Run(model: "On-device", note: describe(onDevice.variant.displayName, onDevice.availability, onDevice.capabilities)),
            Run(model: "On-device + OCRTool", note: "same model, can call Vision OCR"),
            Run(model: "Vision OCR", note: "raw text, no LLM"),
            // Run(model: "Private Cloud Compute", note: describe("server", cloud.availability, cloud.capabilities)),
        ]

        if onDevice.isAvailable {
            await fill(0, model: onDevice, imageURL: url)
            #if targetEnvironment(simulator)
            runs[1].text = "OCRTool is device-only (overlay missing from the simulator SDK)"
            #else
            await fill(1, model: onDevice, imageURL: url, tools: [OCRTool()])
            #endif
        }
        await ocr(2, imageURL: url)
        // if cloud.isAvailable { await fill(3, model: cloud, imageURL: url) }
    }

    private func fill(_ i: Int, model: some LanguageModel, imageURL: URL, tools: [any Tool] = []) async {
        let start = Date()
        do {
            let session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
            let response = try await session.respond {
                Attachment(imageURL: imageURL).label("photo")
                question
            }
            runs[i].text = response.content
            runs[i].tokens = response.usage.totalTokenCount
        } catch {
            runs[i].text = "⚠️ \(error.localizedDescription)"
        }
        runs[i].seconds = Date().timeIntervalSince(start)
    }

    /// Plain Vision text recognition — no language model involved.
    private func ocr(_ i: Int, imageURL: URL) async {
        let start = Date()
        do {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            let lines = try await request.perform(on: imageURL)
                .compactMap { $0.topCandidates(1).first?.string }
            runs[i].text = lines.isEmpty ? "no text found" : lines.joined(separator: "\n")
        } catch {
            runs[i].text = "⚠️ \(error.localizedDescription)"
        }
        runs[i].seconds = Date().timeIntervalSince(start)
    }
}

/// Reads back which model you actually got, and whether it can see images at all.
@available(iOS 27, *)
private func describe(_ name: String, _ availability: some Equatable, _ caps: LanguageModelCapabilities) -> String {
    let vision = caps.contains(.vision) ? "vision" : "no vision"
    return "\(name), \(availability), \(vision)"
}
