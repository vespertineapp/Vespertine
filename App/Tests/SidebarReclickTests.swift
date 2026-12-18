//
// Vespertine: clicking the sidebar item you are already in (#592) goes back to that section's top level, like Finder.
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
          arguments: [SidebarItem.albums, .artists, .genres, .recentlyAdded, .source(1)])
    func popsToTopLevel(item: SidebarItem) throws {
        let model = try model()
        model.sidebar = item
        model.path = [.artist("The Vesper Quartet"), .album("Downstairs")]
        model.clickedSidebar(item)
        #expect(model.sidebar == item)
        #expect(model.path.isEmpty)
    }

    @Test("Clicking a different section leaves the page alone: choosing it is the selection's job")
    func otherSectionKeepsPath() throws {
        let model = try model()
        model.sidebar = .albums
        model.path = [.album("Downstairs")]
        model.clickedSidebar(.artists)
        #expect(model.path == [.album("Downstairs")])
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
