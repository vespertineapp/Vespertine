// Vespertine: covers in song lists. Songs, Favorites, playlists and search show each song's cover beside its title (View ›
// Covers in Song Lists, on by default); an album's own page doesn't, every song there has the album's. The pictures are made
// small off the main thread and kept, so scrolling a long list decodes each cover once and never a full-size one.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import VespertineLibrary
@testable import Vespertine

@Suite("Covers in song lists and album grids") @MainActor
struct SongListCoversTests {
    private func defaults() -> UserDefaults {
        let name = "SongListCoversTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SongListCovers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A plain JPEG, square unless a width is given.
    private func jpeg(side: Int, width: Int? = nil) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width ?? side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.5, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width ?? side, height: side))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test("On by default, and the choice is kept")
    func settingKept() {
        let defaults = defaults()
        let settings = AppSettings(defaults: defaults, dataDirectory: FileManager.default.temporaryDirectory)
        #expect(settings.songListCovers)
        settings.songListCovers = false
        #expect(!AppSettings(defaults: defaults, dataDirectory: FileManager.default.temporaryDirectory).songListCovers)
    }

    @Test("Songs, Favorites, playlists and search show covers; an album's page and the switch turned off don't")
    func whichTables() {
        for kind in [TrackTableKind.songs, .favorites, .playlist, .search] {
            #expect(TrackTable.showsCovers(setting: true, kind: kind, showAlbum: true), "\(kind)")
            #expect(!TrackTable.showsCovers(setting: false, kind: kind, showAlbum: true), "\(kind)")
        }
        #expect(!TrackTable.showsCovers(setting: true, kind: .album, showAlbum: false))
        #expect(!TrackTable.showsCovers(setting: true, kind: .playlist, showAlbum: false))
    }

    @Test("A row's cover is made small (for a Retina screen) from the store's smallest file, and kept")
    func thumbnailSmallAndKept() async throws {
        let store = ArtworkStore(directory: try directory())
        let key = try #require(store.store(try jpeg(side: 1400)))
        let cache = ArtworkCache()
        cache.store = store
        let request = CoverRequest(key, side: RowCover.side, scale: 2)
        #expect(cache.cachedCover(request) == nil)
        let picture = try #require(await cache.cover(request))
        let pixels = Int(RowCover.side * 2)
        #expect(max(picture.width, picture.height) <= pixels)
        #expect(max(picture.width, picture.height) >= pixels / 2)
        // Kept: the next row with this cover (an album's songs side by side) is drawn at once, from the same picture.
        let again = try #require(cache.cachedCover(request))
        #expect(again === picture)
    }

    @Test("Rows asking for one cover together read it once")
    func oneReadForManyRows() async throws {
        let store = ArtworkStore(directory: try directory())
        let key = try #require(store.store(try jpeg(side: 900)))
        let cache = ArtworkCache()
        cache.store = store
        let request = CoverRequest(key, side: RowCover.side, scale: 2)
        async let a = cache.cover(request)
        async let b = cache.cover(request)
        async let c = cache.cover(request)
        let pictures = await [a, b, c].compactMap { $0 }
        #expect(pictures.count == 3)
        #expect(pictures.allSatisfy { $0 === pictures[0] })
        #expect(cache.coverReads == 1)
    }

    @Test("Neighbouring grid widths that round to the same point can need different pixels")
    func fractionalCards() async throws {
        let store = ArtworkStore(directory: try directory())
        let key = try #require(store.store(try jpeg(side: 900)))
        let cache = ArtworkCache()
        cache.store = store
        let first = try #require(await cache.cover(.init(key, side: 180.5, scale: 2)))
        let second = try #require(await cache.cover(.init(key, side: 181, scale: 2)))
        #expect(first.width == 361)
        #expect(second.width == 362)
        #expect(cache.coverReads == 2)
    }

    @Test("A grid cover uses the display scale, shares a matching decoded picture and keeps wide scans sharp")
    func albumCovers() async throws {
        let store = ArtworkStore(directory: try directory())
        let cache = ArtworkCache()
        cache.store = store
        let key = try #require(store.store(try jpeg(side: 1200)))
        let standard = CoverRequest(key, side: 184, scale: 1)
        let retina = CoverRequest(key, side: 184, scale: 2)
        let small = try #require(await cache.cover(standard))
        let large = try #require(await cache.cover(retina))
        #expect(small.width == 184)
        #expect(large.width == 368)
        #expect(cache.cachedCover(.init(key, side: 92, scale: 2)) === small)
        #expect(cache.cachedCover(retina) === large)
        #expect(cache.cached(key, size: 600) == nil)
        #expect(cache.coverReads == 2)

        let wide = try #require(store.store(try jpeg(side: 800, width: 1200)))
        let scan = try #require(await cache.cover(.init(wide, side: 184, scale: 2)))
        #expect(scan.height >= 368)
        #expect(scan.width <= 600)
    }

    @Test("An album card draws the decoded cover on its first frame at both display scales")
    func cardFirstFrame() async throws {
        let cache = ArtworkCache.shared
        for scale: CGFloat in [1, 2] {
            let key = cache.keepInMemory(try #require(NSImage(data: try jpeg(side: 600))))
            let request = CoverRequest(key, side: AlbumCover.gridSide, scale: scale)
            let picture = try #require(await cache.cover(request))
            func render(_ side: CGFloat) throws -> CGImage {
                let view = AlbumCover(key: key).frame(width: side, height: side).environment(\.displayScale, scale)
                let renderer = ImageRenderer(content: view)
                renderer.scale = scale
                return try #require(renderer.cgImage)
            }
            // Compare to the actual decoded JPEG. Colour conversion can change the original fill values.
            func sample(_ image: CGImage) throws -> NSColor {
                let bitmap = NSBitmapImageRep(cgImage: image)
                return try #require(bitmap.colorAt(x: image.width / 4, y: image.height / 4)?.usingColorSpace(.sRGB))
            }
            let expected = try sample(picture)
            for side: CGFloat in [174, 184] {
                let image = try render(side)
                #expect(image.width == Int(side * scale))
                let shown = try sample(image)
                #expect(abs(shown.redComponent - expected.redComponent) < 0.02)
                #expect(abs(shown.blueComponent - expected.blueComponent) < 0.02)
            }
        }
    }

    @Test("No cover, or a cover whose files are gone: nothing, and no error")
    func noCover() async throws {
        let cache = ArtworkCache()
        cache.store = ArtworkStore(directory: try directory())
        #expect(await cache.cover(.init("0123456789abcdef01234567", side: RowCover.side, scale: 2)) == nil)
    }

    @Test("A cover held in memory only (a TIDAL catalogue song) is made small too")
    func memoryCover() async throws {
        let cache = ArtworkCache()
        let image = try #require(NSImage(data: try jpeg(side: 640)))
        let key = cache.keepInMemory(image)
        let picture = try #require(await cache.cover(.init(key, side: RowCover.side, scale: 2)))
        #expect(max(picture.width, picture.height) <= Int(RowCover.side * 2))
    }
}
