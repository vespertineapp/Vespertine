//
// Vespertine: TIDAL (unofficial, beta). Honest marks. A TIDAL badge never promises more than this listener will get: not above
// the quality they chose, nor above what their sign-in allows. An album that is only a Dolby Atmos mix has no tier badge (TIDAL's
// tier there describes the lossy mix, not the stereo version that may play), and an Atmos album says when it plays in stereo
// here. The Dolby Atmos switch starts on and is kept. Nothing here reaches a network.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineAudio
import VespertineLibrary
import VespertineStreaming
import VespertineTidal
@testable import Vespertine

@Suite("TIDAL: honest Atmos and hi-res marks") @MainActor
struct TidalAtmosAppTests {
    @Test("A tier badge is what TIDAL lists, never above the listener's quality or the sign-in's limit")
    func tierBadgeCapped() {
        #expect(TidalBadges.tier(.max, ceiling: .max, limit: nil) == .max)
        #expect(TidalBadges.tier(.max, ceiling: .lossless, limit: nil) == .lossless)
        #expect(TidalBadges.tier(.max, ceiling: .high, limit: nil) == .high)
        #expect(TidalBadges.tier(.max, ceiling: .max, limit: .lossless) == .lossless)
        #expect(TidalBadges.tier(.lossless, ceiling: .max, limit: nil) == .lossless)
        #expect(TidalBadges.tier(.max, ceiling: nil, limit: nil) == .max)
    }

    @Test("An album that is only a Dolby Atmos mix has no tier badge; one with a stereo version keeps it")
    func atmosOnlyAlbum() {
        #expect(TidalBadges.tier(.high, ceiling: .max, limit: nil, atmosOnly: true) == nil)
        let fossora = TidalCatalogueAlbum(id: "1", title: "Fossora (Dolby Atmos)", quality: .high, hasAtmos: true, atmosOnly: true)
        #expect(TidalBadges.albumLine(fossora, ceiling: .max, limit: nil, immersive: true) == ["DOLBY ATMOS"])
        let both = TidalCatalogueAlbum(id: "2", title: "Demo", quality: .max, hasAtmos: true, atmosOnly: false)
        #expect(TidalBadges.albumLine(both, ceiling: .lossless, limit: nil, immersive: true) == ["LOSSLESS", "DOLBY ATMOS"])
        let stereo = TidalCatalogueAlbum(id: "3", title: "Rumours", quality: .max)
        #expect(TidalBadges.albumLine(stereo, ceiling: .max, limit: nil, immersive: true) == ["MAX"])
    }

    @Test("With Dolby Atmos off, an Atmos album says it plays in stereo here")
    func atmosOffSaysStereo() {
        let fossora = TidalCatalogueAlbum(id: "1", title: "Fossora (Dolby Atmos)", quality: .high, hasAtmos: true, atmosOnly: true)
        #expect(TidalBadges.albumLine(fossora, ceiling: .max, limit: nil, immersive: false) == ["Dolby Atmos album, plays in stereo here"])
    }

    @Test("TIDAL's Atmos-only albums are read as such from what TIDAL lists")
    func atmosOnlyRead() throws {
        let json = #"{"id": 247844429, "title": "Fossora (Dolby Atmos)", "audioQuality": "LOW", "audioModes": ["DOLBY_ATMOS"], "mediaMetadata": {"tags": ["DOLBY_ATMOS"]}}"#
        let album = try JSONDecoder().decode(TidalAlbum.self, from: Data(json.utf8)).catalogue
        #expect(album.hasAtmos && album.atmosOnly)
        let mixed = #"{"id": 2, "title": "Demo", "audioQuality": "LOSSLESS", "audioModes": ["STEREO", "DOLBY_ATMOS"], "mediaMetadata": {"tags": ["LOSSLESS", "HIRES_LOSSLESS", "DOLBY_ATMOS"]}}"#
        let both = try JSONDecoder().decode(TidalAlbum.self, from: Data(mixed.utf8)).catalogue
        #expect(both.hasAtmos && !both.atmosOnly && both.quality == .max)
    }

    @Test("The Dolby Atmos switch starts on, and the listener's choice is kept")
    func atmosSwitchKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "tidal-atmos-app-\(UUID().uuidString)"))
        StreamingModel.registerDefaults(defaults)
        #expect(defaults.bool(forKey: StreamingCore.immersiveKey(Tidal.providerID)))
        defaults.set(false, forKey: StreamingCore.immersiveKey(Tidal.providerID))
        #expect(!defaults.bool(forKey: StreamingCore.immersiveKey(Tidal.providerID)))
    }

    @Test("Now Playing marks a protected Atmos stream as Dolby Atmos, and its stereo version by what arrived")
    func nowPlayingMark() {
        let track = StreamedSong(id: "247844430", title: "Atopos", album: "Fossora (Dolby Atmos)", albumId: "247844429", duration: 60, suffix: "flac")
            .transientTrack(provider: Tidal.providerID, account: "acct", sourceID: 7)
        var atmos = StreamDelivery(service: Tidal.name, quality: .max, asked: .max, codec: "E-AC-3 JOC", sampleRate: 48_000, isAtmos: true,
                                   fileExtension: "m3u8")
        atmos.protected = true
        #expect(FormatMark.nowPlaying(track, delivered: atmos) == FormatMark.of(codec: "Dolby Atmos", lossless: false, dsd: false, sampleRate: 48_000, bitDepth: nil))
        var stereo = StreamDelivery(service: Tidal.name, quality: .max, asked: .max, codec: "FLAC", bitDepth: 24, sampleRate: 96_000, fileExtension: "flac")
        stereo.atmosMix = .off
        #expect(FormatMark.nowPlaying(track, delivered: stereo) == FormatMark.of(codec: "FLAC", lossless: true, dsd: false, sampleRate: 96_000, bitDepth: 24))
    }
}
