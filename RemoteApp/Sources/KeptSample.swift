//
// Vespertine Remote: made-up kept music for the demo (debug builds, `-VTKeptSample YES`), so the pages of what is kept
// on this device can be opened, tested and photographed without a Mac to fetch from. An album kept whole and a
// playlist part of the way there. The song files are placeholders: nothing in them plays.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

#if DEBUG
import Foundation
import VespertinePhonePlayer
import VespertineRemoteClient
import VespertineRemoteProtocol

nonisolated enum KeptSample {
    /// What the kept folder's index holds, as `KeptStore` reads it.
    private struct Index: Encodable {
        var lists: [KeptList]
        var songs: [String: Record]
    }

    private struct Record: Encodable {
        var name: String
        var descriptor: StreamDescriptor
    }

    /// Writes a kept folder holding `lists`, with the songs in `here` already fetched.
    static func write(_ lists: [KeptList], here: Set<Int64>, to directory: URL) throws {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var songs: [String: Record] = [:]
        for track in lists.flatMap(\.tracks) {
            guard let id = track.id, here.contains(id), songs[String(id)] == nil else { continue }
            let name = "\(id)-sample.flac"
            try Data("fLaC".utf8).write(to: directory.appendingPathComponent(name))
            let format = StreamFormat(codec: "FLAC", container: "flac", sampleRate: 96_000, bitDepth: 24, channels: 2, channelLabels: nil, lossless: true)
            // About what a 24/96 FLAC takes: 300 kB a second.
            let descriptor = StreamDescriptor(stream: 1, kind: .original, byteSize: Int64(track.duration * 300_000), format: format, frames: nil,
                                              tag: "sample-\(id)", chunkSize: 65_536, reduced: nil)
            songs[String(id)] = Record(name: name, descriptor: descriptor)
        }
        try RemoteProtocol.encoder().encode(Index(lists: lists, songs: songs)).write(to: directory.appendingPathComponent("index.json"))
    }

    /// The demo's first album, whole, and its first playlist with two songs in three fetched.
    @MainActor static func lists(from session: RemoteSession) async -> (lists: [KeptList], here: Set<Int64>) {
        var lists: [KeptList] = []
        var here = Set<Int64>()
        if case .albums(let albums, _) = await session.send(.albums(offset: 0, limit: 1)), let album = albums.first,
           case .tracks(let tracks) = await session.send(.albumTracks(key: album.key)) {
            lists.append(KeptList(id: KeptList.albumID(album.key), kind: .album, reference: album.key, title: album.title, subtitle: album.artist,
                                  artworkKey: album.artworkKey, tracks: tracks, smaller: false))
            here.formUnion(tracks.compactMap(\.id))
        }
        if case .playlists(let playlists) = await session.send(.playlists), let playlist = playlists.first,
           case .tracks(let tracks) = await PlaylistPages.load(id: playlist.id, ask: { await session.send($0) }) {
            lists.append(KeptList(id: KeptList.playlistID(playlist.id), kind: .playlist, reference: String(playlist.id), title: playlist.name, subtitle: "",
                                  artworkKey: nil, tracks: tracks, smaller: false))
            here.formUnion(tracks.prefix(tracks.count * 2 / 3).compactMap(\.id))
        }
        return (lists, here)
    }

    /// Gives the demo its kept music. True when it is there.
    @MainActor static func install(for session: RemoteSession) async -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KeptSample", isDirectory: true)
        let sample = await lists(from: session)
        guard !sample.lists.isEmpty, (try? write(sample.lists, here: sample.here, to: directory)) != nil,
              let store = try? KeptStore(directory: directory) else { return false }
        KeptShelf.shared.installSample(store, serverID: session.pairing.serverID)
        return true
    }
}
#endif
