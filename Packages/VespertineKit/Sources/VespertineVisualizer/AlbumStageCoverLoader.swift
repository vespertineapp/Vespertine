//
// Vespertine: an album's cover for the stage, had whatever it takes: every file of its picture (and of its other
// editions' pictures) in turn, ImageIO and then AppKit to decode it (the way the 2D grid does), and the texture loader
// with its options, without them, and by hand. Any cover the grid can show, the stage shows. Each way out of the plain
// one is noted once per album in the system log, so a Mac where covers don't show tells why.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalKit
import os

/// A way an album's cover came other than the plain one (its picture's first file, decoded by ImageIO, made a texture by
/// the system's texture loader with all its options), or why it came without its picture.
public enum AlbumStageCoverFallback: String, Sendable, Hashable, CaseIterable {
    /// The album shown has no picture of its own; another edition's is used.
    case otherEdition = "another edition's picture (the album shown has none)"
    /// No file of the album's own picture decoded; another edition's picture did.
    case otherEditionFile = "another edition's picture (no file of its own decoded)"
    /// The picture's first file didn't decode; another of its files (the original or a thumbnail) did.
    case otherFile = "another file of the picture (the first didn't decode)"
    /// ImageIO couldn't decode the picture; AppKit's NSImage (the 2D grid's way) could.
    case appKitDecoder = "decoded by NSImage (ImageIO couldn't)"
    /// The texture loader refused the picture with its options (sRGB off, mipmaps, private storage); it took it with fewer.
    case plainLoader = "texture loader took it only without its options"
    /// The texture loader refused the picture however asked; its bytes were uploaded by hand.
    case uploadedByHand = "uploaded by hand (texture loader refused it)"
    /// None of the picture's files is on disk.
    case noFile = "no file of the picture is on disk: no picture"
    /// No file of the picture decodes.
    case undecodable = "no file of the picture decodes: no picture"
    /// The picture decoded but no texture could be made of it.
    case noTexture = "no texture could be made: no picture"
}

/// A cover and the ways it came other than the plain one.
public struct AlbumStageCoverResult: @unchecked Sendable {
    public let cover: AlbumStageCover
    public let fallbacks: [AlbumStageCoverFallback]
}

public enum AlbumStageCoverLoader {
    /// The longest side a picture decoded by AppKit is drawn at (it is cropped to the side asked for afterwards).
    public static let appKitMaximumSide = 1024

    public typealias Decoder = @Sendable (URL) -> CGImage?

    /// An album's cover for the stage, made off the main thread. `files`: the files of each of its pictures, one list a
    /// picture, its own first (`ArtworkStore.candidateURLs`), best file first.
    public static func cover(for item: AlbumStageItem, files: [[URL]], side: Int, spine: Bool, device: MTLDevice,
                             imageIO: Decoder = { VisualizerArtworkImage.load(contentsOf: $0) },
                             appKit: Decoder = { appKitImage(contentsOf: $0) },
                             textureLoader: AlbumStageCover.TextureLoading? = nil) -> AlbumStageCoverResult {
        var fallbacks: [AlbumStageCoverFallback] = []
        if item.artworkKeyFromOtherEdition, item.artworkKey != nil { fallbacks.append(.otherEdition) }
        var image: CGImage?
        if item.artworkKey != nil {
            let found = picture(from: files, imageIO: imageIO, appKit: appKit)
            image = found.image
            fallbacks += found.fallbacks
        }
        let made = AlbumStageCover.prepared(image: image, title: item.title, artist: item.artist, seed: item.seed, side: side,
                                            spine: spine, device: device, loader: textureLoader)
        fallbacks += made.fallbacks
        return AlbumStageCoverResult(cover: made.cover, fallbacks: fallbacks)
    }

    /// The first of `files` that decodes, by ImageIO and failing that by AppKit, and how it was had.
    static func picture(from files: [[URL]], imageIO: Decoder, appKit: Decoder)
        -> (image: CGImage?, fallbacks: [AlbumStageCoverFallback]) {
        // STUB: current behaviour (the first file, by ImageIO only).
        guard let url = files.first?.first else { return (nil, [.noFile]) }
        if let image = imageIO(url) { return (image, []) }
        return (nil, [.undecodable])
    }

    /// The picture in `url` as AppKit (NSImage, as the 2D grid shows it) reads it, drawn as 8-bit sRGB at no more than
    /// `maximumSide` on its long side. Nil when AppKit can't read it either.
    public static func appKitImage(contentsOf url: URL, maximumSide: Int = appKitMaximumSide) -> CGImage? {
        nil   // STUB: current behaviour
    }
}

/// Tells the system log, once per album, why its cover came another way than the plain one.
public final class AlbumStageCoverLog: @unchecked Sendable {
    public static let shared = AlbumStageCoverLog()
    private static let log = Logger(subsystem: "org.szeremeta.vespertine.player", category: "albumStage")
    private let lock = NSLock()
    private var told: Set<String> = []

    public init() {}

    /// Logs `fallbacks` for the album `id` (titled `title`) unless that album was logged already; returns whether it was
    /// logged now.
    @discardableResult
    public func note(_ fallbacks: [AlbumStageCoverFallback], album id: String, title: String) -> Bool {
        false   // STUB: current behaviour
    }
}
