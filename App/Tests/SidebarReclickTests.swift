//
// Vespertine: sidebar clicks select a section (#602) or go back to its top level (#592).
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Testing
import VespertineLibrary
@testable import Vespertine

@Suite("Sidebar re-click", .serialized) @MainActor
struct SidebarReclickTests {
    private func model() throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vespertine-app-reclick-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try AppModel(dataDirectory: root)
    }

    @Test("Clicking the section you are in pops back to its top level",
          arguments: [SidebarItem.albums, .artists, .genres, .recentlyAdded, .playlist(1), .source(1), .folder(1, "/Music")])
    func popsToTopLevel(item: SidebarItem) throws {
        let model = try model()
        model.sidebar = item
        model.path = [.artist("The Vesper Quartet"), .album("Downstairs")]
        model.clickedSidebar(item)
        #expect(model.sidebar == item)
        #expect(model.path.isEmpty)
    }

    @Test("Clicking a different section opens it at its top level",
          arguments: [SidebarItem.artists, .playlist(1), .source(1), .folder(1, "/Music")])
    func switchesSection(item: SidebarItem) throws {
        let model = try model()
        model.sidebar = .albums
        model.path = [.album("Downstairs")]
        model.clickedSidebar(item)
        #expect(model.sidebar == item)
        #expect(model.path.isEmpty)
    }

    @Test("Clicking the top level does nothing")
    func topLevelStays() throws {
        let model = try model()
        model.sidebar = .genres
        model.clickedSidebar(.genres)
        #expect(model.sidebar == .genres)
        #expect(model.path.isEmpty)
    }
}
