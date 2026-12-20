//
// Vespertine: artwork loading with an in-memory cache.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import ImageIO
import VespertineLibrary
import VespertineVisualizer
import SwiftUI

/// Adaptive columns can differ by half a point. Share work by the actual number of pixels to draw.
struct CoverRequest: Hashable {
    let key: String
    let pixels: Int

    init(_ key: String, side: CGFloat, scale: CGFloat) {
        self.key = key
        pixels = max(1, Int((side * scale).rounded(.up)))
    }

    var id: NSString { "\(key)_\(pixels)" as NSString }
}

@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, NSImage>()
    private var colors: [String: Color] = [:]
    var store: ArtworkStore?
    /// The visualizer's decoded pictures (up to 2048 px, 8-bit sRGB) by artwork key.
    private let visualizerPictures = NSCache<NSString, CGImage>()

    /// Decoded covers for song lists and album cards. Bound the bytes too: cards cost much more than rows.
    private let covers = NSCache<NSString, CGImage>()
    private var coverLoads: [CoverRequest: Task<CGImage?, Never>] = [:]
    private(set) var coverReads = 0

    init() {
        cache.countLimit = 600
        visualizerPictures.countLimit = 8
        covers.countLimit = 2000
        covers.totalCostLimit = 96 * 1024 * 1024
    }

    /// Pictures that are never written anywhere (a song a control app sent came with one): the last few, by a key made here.
    private var memoryOnly: [(key: String, image: NSImage)] = []
    /// Enough for the covers of a TIDAL search played from its first song (`CatalogueCovers.coversPerStart`), and a few more.
    static let memoryOnlyLimit = 32

    /// Keeps `image` in memory under a new key, for as long as it is among the last few kept.
    func keepInMemory(_ image: NSImage) -> String {
        let key = "memory-\(UUID().uuidString)"
        memoryOnly.append((key, image))
        if memoryOnly.count > Self.memoryOnlyLimit { memoryOnly.removeFirst(memoryOnly.count - Self.memoryOnlyLimit) }
        return key
    }

    func cached(_ key: String, size: Int) -> NSImage? {
        cache.object(forKey: "\(key)_\(size)" as NSString) ?? memoryOnly.first { $0.key == key }?.image
    }

    func image(_ key: String, size: Int) async -> NSImage? {
        if let hit = cached(key, size: size) { return hit }
        if key.hasPrefix("memory-") { return nil }
        guard let store else { return nil }
        let url = store.url(for: key, minimumSize: size)
        let image = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: url) }.value
        if let image { cache.setObject(image, forKey: "\(key)_\(size)" as NSString) }
        return image
    }

    func cachedCover(_ request: CoverRequest) -> CGImage? { covers.object(forKey: request.id) }

    /// Rows of one album share a read. File checks, downsampling and decoding all run off the main thread.
    func cover(_ request: CoverRequest) async -> CGImage? {
        if let hit = cachedCover(request) { return hit }
        if let loading = coverLoads[request] { return await loading.value }
        let key = request.key, pixels = request.pixels
        let task: Task<CGImage?, Never>
        if key.hasPrefix("memory-") {
            guard let kept = memoryOnly.first(where: { $0.key == key })?.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            task = Task.detached(priority: .userInitiated) { Self.downsample(kept, to: pixels) }
        } else {
            guard let store else { return nil }
            task = Task.detached(priority: .userInitiated) {
                for url in store.candidateURLs(for: key, minimumSize: pixels) {
                    if let picture = Self.thumbnail(url, pixels: pixels) { return picture }
                }
                return nil
            }
        }
        coverReads += 1
        coverLoads[request] = task
        let picture = await task.value
        coverLoads[request] = nil
        if let picture { covers.setObject(picture, forKey: request.id, cost: picture.bytesPerRow * picture.height) }
        return picture
    }

    /// Covers fill a square. Size the short edge so a wide scan stays sharp after cropping, up to the
    /// 600 px artwork the cards used before. Never expand a pathological aspect ratio without a bound.
    nonisolated private static func longestSide(width: Int, height: Int, pixels: Int) -> Int {
        let ratio = Double(max(width, height)) / Double(max(1, min(width, height)))
        return Int(min(Double(max(600, pixels)), (Double(pixels) * ratio).rounded(.up)))
    }

    /// Decode now, before the first draw.
    nonisolated private static func thumbnail(_ url: URL, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? pixels
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? pixels
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide(width: width, height: height, pixels: pixels),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A cover kept in memory only.
    nonisolated private static func downsample(_ image: CGImage, to pixels: Int) -> CGImage? {
        let limit = longestSide(width: image.width, height: image.height, pixels: pixels)
        let scale = min(1, Double(limit) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The picture for the visualizer, if it is in memory.
    func cachedVisualizerPicture(_ key: String) -> CGImage? { visualizerPictures.object(forKey: key as NSString) }

    /// The picture for the visualizer: the best file stored for `key`, decoded off the main thread to something the GPU
    /// takes whatever its format, depth or size. Nil when no file of the key can be decoded (never remembered, so the next
    /// ask tries again).
    func visualizerPicture(_ key: String) async -> CGImage? {
        if let hit = cachedVisualizerPicture(key) { return hit }
        guard let store else { return nil }
        let urls = [store.url(for: key, minimumSize: VisualizerArtworkImage.maximumSide), store.originalURL(key)]
            + ArtworkStore.thumbnailSizes.reversed().map { store.thumbnailURL(key, size: $0) }
        let picture = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                if let image = VisualizerArtworkImage.load(contentsOf: url) { return image }
            }
            return nil
        }.value
        if let picture { visualizerPictures.setObject(picture, forKey: key as NSString) }
        return picture
    }

    /// Average colour of the artwork (for the ambient glow behind Now Playing).
    func averageColor(_ key: String) async -> Color? {
        if let c = colors[key] { return c }
        guard let image = await image(key, size: 160),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.interpolationQuality = .medium
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = Color(.sRGB, red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
        colors[key] = color
        return color
    }
}

struct ArtworkView: View {
    let key: String?
    var size: Int = 600
    var cornerRadius: CGFloat = 6
    var placeholderTitle: String? = nil

    @State private var image: NSImage?

    var body: some View {
        ArtworkSquare(image: image.map(Image.init(nsImage:)), cornerRadius: cornerRadius)
            .task(id: key) {
                guard let key else { image = nil; return }
                image = ArtworkCache.shared.cached(key, size: size)
                if image == nil {
                    let loaded = await ArtworkCache.shared.image(key, size: size)
                    guard !Task.isCancelled else { return }
                    image = loaded
                }
            }
    }
}

private struct ArtworkSquare: View {
    let image: Image?
    let cornerRadius: CGFloat

    var body: some View {
        // Always a square the size the layout gives it: the image fills and is cropped to it, so a
        // non-square cover (wide scans, box sets) can never widen its card or overlap its neighbours.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    image
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Palette.raised, Palette.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note")
                .font(.system(size: 28, weight: .ultraLight))
                .foregroundStyle(Palette.text3)
        }
    }
}

/// Draw a cache hit on the first frame. During a resize keep the old resolution until the new one is
/// ready, but never carry a picture over to a different album or a reused table row.
private struct DecodedCover<Content: View>: View {
    let request: CoverRequest?
    @ViewBuilder var content: (CGImage?) -> Content
    @State private var loaded: (request: CoverRequest, picture: CGImage)?

    var body: some View {
        let picture = request.flatMap { request in
            if loaded?.request == request { return loaded?.picture }
            return ArtworkCache.shared.cachedCover(request) ?? (loaded?.request.key == request.key ? loaded?.picture : nil)
        }
        content(picture)
            .task(id: request) {
                guard let request, loaded?.request != request else { return }
                if loaded?.request.key == request.key, ArtworkCache.shared.cachedCover(request) == nil {
                    // Keep the previous image while a change in resolution settles.
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled else { return }
                let picture = await ArtworkCache.shared.cover(request)
                guard !Task.isCancelled, let picture else { return }
                loaded = (request, picture)
            }
    }
}

struct AlbumCover: View {
    // A grid card can change width when a panel opens. Decode for its largest size once
    // so the same cache entry is ready at every column count on this display.
    static let gridSide: CGFloat = 220
    let key: String?
    var decodeSide: CGFloat = Self.gridSide
    @Environment(\.displayScale) private var scale

    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                DecodedCover(request: key.map { CoverRequest($0, side: decodeSide, scale: scale) }) { picture in
                    ArtworkSquare(image: picture.map { Image(decorative: $0, scale: scale) }, cornerRadius: 6)
                }
            }
            .background(AlbumCoverShadow())
    }
}

/// Every cover has the same silhouette. Render the blur once per display scale and stretch only the
/// straight edges and centre. Keep the padding outside the card's layout and hit area.
private struct AlbumCoverShadow: View {
    @Environment(\.displayScale) private var scale
    private static let margin: CGFloat = 4 * 13   // blur and offset
    private static let corner: CGFloat = margin + 6
    private static var images: [CGFloat: Image] = [:]

    var body: some View {
        Self.image(scale: scale)
            .padding(-Self.margin)
            .allowsHitTesting(false)
    }

    private static func image(scale: CGFloat) -> Image? {
        if let cached = images[scale] { return cached }
        let side = 2 * corner + 1
        let renderer = ImageRenderer(content:
            Canvas { context, size in
                context.addFilter(.shadow(color: .black.opacity(0.45), radius: 13, y: 10, options: .shadowOnly))
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
                context.fill(RoundedRectangle(cornerRadius: 6, style: .continuous).path(in: rect), with: .color(.black))
            }
            .frame(width: side + 2 * margin, height: side + 2 * margin))
        renderer.scale = scale
        guard let picture = renderer.cgImage else { return nil }
        let cap = margin + corner
        let image = Image(decorative: picture, scale: scale)
            .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap))
        images[scale] = image
        return image
    }
}

/// A song's cover in a row of a song list.
struct RowCover: View {
    /// The side of a cover in a track table's row, in points: within the row's height, so rows stay as tall as they were.
    static let side: CGFloat = 20
    let key: String?
    var side: CGFloat = RowCover.side
    var cornerRadius: CGFloat = 3

    var body: some View {
        DecodedCover(request: key.map { CoverRequest($0, side: side, scale: 2) }) { picture in
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Palette.raised)
                if let picture {
                    Image(decorative: picture, scale: 2).resizable().interpolation(.high).scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.system(size: side * 0.45, weight: .light)).foregroundStyle(Palette.text3)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
        }
    }
}
