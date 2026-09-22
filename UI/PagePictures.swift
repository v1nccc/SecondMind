//
//  PagePictures.swift
//  SecondMind
//
//  The pictures read from a link's page — every one kept, so they can be checked. Shown as a strip
//  on the link, opening a gallery to swipe through them with the text read from each.
//

import SwiftUI
import SwiftData

extension Capture {
    /// Pictures read from this link's page, in the order the page listed them.
    var pagePictures: [Capture] {
        (item?.captures ?? [])
            .filter { $0.derivedFrom == id && !$0.isDeleted }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    var isReading: Bool { processingStatus == .pending || processingStatus == .processing }
    var hasText: Bool { !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct PagePictures: View {
    let link: Capture
    @State private var opened: UUID?

    var body: some View {
        let pictures = link.pagePictures
        if !pictures.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(pictures.count == 1 ? "1 picture from the page" : "\(pictures.count) pictures from the page")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pictures.enumerated()), id: \.element.id) { position, picture in
                            Button { opened = picture.id } label: { PictureThumb(capture: picture) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Picture \(position + 1) of \(pictures.count), \(picture.hasText ? "has text" : "no text")")
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
                if let opened { PictureGallery(link: link, start: opened) }
            }
        }
    }
}

private struct PictureThumb: View {
    let capture: Capture

    var body: some View {
        Group {
            if let file = capture.assetFilename {
                ThumbnailView(filename: file, maxPixel: 260)
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(alignment: .bottomTrailing) {
            if capture.isReading {
                ProgressView().controlSize(.mini).padding(5)
            } else if capture.hasText {
                Image(systemName: "text.viewfinder")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                    .padding(4)
            }
        }
    }
}

/// Swipe through the page's pictures; each shows the text read from it. Tap a picture to zoom.
struct PictureGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var ctx
    let link: Capture
    @State private var selection: UUID?
    @State private var confirmingRemove = false

    init(link: Capture, start: UUID) {
        self.link = link
        _selection = State(initialValue: start)
    }

    var body: some View {
        let pictures = link.pagePictures
        let position = pictures.firstIndex { $0.id == selection } ?? 0
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(pictures) { picture in
                    GalleryPage(capture: picture).tag(picture.id as UUID?)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color.black)
            .navigationTitle(pictures.isEmpty ? "" : "\(position + 1) of \(pictures.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Remove", systemImage: "trash", role: .destructive) { confirmingRemove = true }
                        .disabled(pictures.isEmpty)
                }
            }
            .confirmationDialog("Remove this picture from the item?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(from: pictures, at: position) }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func remove(from pictures: [Capture], at position: Int) {
        guard pictures.indices.contains(position) else { return }
        let remaining = pictures.enumerated().filter { $0.offset != position }.map(\.element)
        CaptureStore.deleteCapture(pictures[position], in: ctx)
        if remaining.isEmpty {
            dismiss()
        } else {
            selection = remaining[min(position, remaining.count - 1)].id
        }
    }
}

private struct GalleryPage: View {
    let capture: Capture
    @State private var image: UIImage?
    @State private var zoomed: UIImage?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let file = capture.assetFilename {
                                zoomed = UIImage(contentsOfFile: AppGroup.assets.appending(path: file).path())
                            }
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Opens the picture to zoom")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            recognizedText
        }
        .task(id: capture.assetFilename) {
            if let file = capture.assetFilename { image = await Thumbnail.load(file, maxPixel: 2048) }
        }
        .fullScreenCover(isPresented: Binding(get: { zoomed != nil }, set: { if !$0 { zoomed = nil } })) {
            if let zoomed { ImageViewer(image: zoomed) }
        }
    }

    @ViewBuilder private var recognizedText: some View {
        VStack(alignment: .leading, spacing: 6) {
            if capture.isReading {
                Label("Reading the text in this picture…", systemImage: "text.viewfinder")
            } else if capture.hasText {
                Text("Text in this picture").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    Text(capture.rawText)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } else {
                Text("No text in this picture").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.11))
    }
}
