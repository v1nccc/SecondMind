//
//  Thumbnail.swift
//  SecondMind
//
//  Screenshot thumbnails, downsampled once off the main thread and cached. Browse shows dozens
//  of tiles; decoding full-size screenshots for each would cost hundreds of megabytes, so tiles
//  never touch the originals.
//

import SwiftUI
import ImageIO

nonisolated enum Thumbnail {
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400   // NSCache is thread-safe and also evicts under memory pressure
        return cache
    }()

    @concurrent
    static func load(_ filename: String, maxPixel: Int = 360) async -> UIImage? {
        let key = "\(filename)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let url = AppGroup.assets.appending(path: filename)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // respect orientation
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Fills whatever frame it's given, cropping to fit.
struct ThumbnailView: View {
    let filename: String
    var maxPixel = 360
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .task(id: filename) { image = await Thumbnail.load(filename, maxPixel: maxPixel) }
            .accessibilityHidden(true)
    }
}

extension Item {
    /// The first screenshot saved to this item, if any — its face on a tile.
    var previewAsset: String? {
        captures.sorted { $0.capturedAt < $1.capturedAt }
            .first { $0.kind == .screenshot && $0.assetFilename != nil }?
            .assetFilename
    }
}

/// An item's thumbnail, or its type's symbol when it has no image.
struct ItemThumb: View {
    let item: Item
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let asset = item.previewAsset {
                ThumbnailView(filename: asset, maxPixel: Int(size * 3))
            } else {
                ZStack {
                    item.type.tint.opacity(0.15)
                    Image(systemName: item.type.symbol).foregroundStyle(item.type.tint)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
    }
}
