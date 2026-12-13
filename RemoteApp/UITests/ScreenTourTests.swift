// Every screen, opened once: its main pieces are there, and a picture of it is kept with the test results.
// Run serially, on an explicitly selected simulator. No network or real pairing required.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
import XCTest

/// The app's screens on the demo library (and the made-up pairing), one test each. A test fails when the screen doesn't
/// open or has lost a piece it is known by. With VT_SHOTS set to a folder, each picture is also written there.
@MainActor
final class ScreenTourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() async throws { app?.terminate() }

    // MARK: The tabs

    func testHome() {
        demo("home")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("home-recently-added").waitForExistence(timeout: 10), "the newest albums are on a shelf")
        XCTAssertTrue(element("home-favorites").exists)
        XCTAssertTrue(element("home-album").exists)
        XCTAssertTrue(element("mini-player").exists)
        if pad {
            for place in ["home", "nowPlaying", "queue", "search", "library", "output", "sources"] { XCTAssertTrue(element("sidebar-" + place).exists, "no \(place) in the sidebar") }
        } else {
            for name in ["Home", "Library", "Search", "Sources"] { XCTAssertTrue(app.tabBars.buttons[name].exists, "no \(name) tab") }
        }
        keep("home")
        // A shelf's title opens the whole list.
        element("home-recently-added-all").tap()
        XCTAssertTrue(app.navigationBars["Recently Added"].waitForExistence(timeout: 5))
    }

    func testLibrary() {
        demo("library")
        // A phone lists the library's pages; an iPad has them in its sidebar, beside the albums.
        XCTAssertTrue(element(pad ? "albums-grid" : "library-root").waitForExistence(timeout: 15))
        for place in ["library", "artists", "songs", "genres", "recentlyAdded", "favorites", "playlists"] {
            XCTAssertTrue(element((pad ? "sidebar-" : "library-") + place).exists, "no \(place) row")
        }
        keep("library")
    }

    func testSearch() {
        demo("search")
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.searchFields.firstMatch.exists)
        XCTAssertTrue(element("search-results").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Harbor Lights'")).firstMatch.waitForExistence(timeout: 10))
        keep("search")
    }

    func testSources() {
        demo("sources")
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("sources-add-share").exists)
        XCTAssertTrue(element("sources-add-folder").exists)
        keep("sources")
    }

    // MARK: The player

    func testPlayer() {
        demo("nowPlaying")
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 15))
        // On an iPad the player is a page of the sidebar: nothing to close, and the queue is the page beside it.
        for id in (pad ? [] : ["player-close", "queue-button"]) + ["play-on", "player-more", "now-playing-art", "player-artist", "player-album"] {
            XCTAssertTrue(element(id).exists, "no \(id)")
        }
        for name in ["Shuffle", "Previous", "Next", "Repeat"] { XCTAssertTrue(app.buttons[name].exists, "no \(name)") }
        XCTAssertTrue(app.sliders["Position"].exists)
        keep("player")
        // The artist's name leads to the artist's albums, in the Library, with the player put away.
        element("player-artist").tap()
        XCTAssertTrue(app.navigationBars["Marisol Vance"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("mini-player").waitForExistence(timeout: 5), "the mini player stays under a page opened from the player")
        keep("player-artist")
    }

    func testPlayerWithTheRecord() {
        demo("nowPlaying", vinyl: true)
        let art = element("now-playing-art")
        XCTAssertTrue(art.waitForExistence(timeout: 15))
        XCTAssertEqual(art.label, "Record")
        keep("player-record")
    }

    func testQueue() {
        demo("queue")
        if pad {
            // A page of its own, with the mini player under it.
            XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 15))
            XCTAssertTrue(element("queue-row").waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Clear"].exists)
            XCTAssertTrue(element("mini-player").exists)
        } else {
            // In the cover's place, with the song and the transport still under it.
            XCTAssertTrue(element("queue-panel").waitForExistence(timeout: 15))
            XCTAssertTrue(element("queue-row").waitForExistence(timeout: 5))
            XCTAssertTrue(element("queue-clear").exists)
            XCTAssertTrue(element("player-artist").exists)
            XCTAssertFalse(element("now-playing-art").exists)
        }
        keep("queue")
    }

    func testLyrics() {
        demo("lyrics")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hold the line'")).firstMatch.waitForExistence(timeout: 15))
        keep("lyrics")
    }

    func testPlaybackControls() {
        demo("playback")
        XCTAssertTrue(element("playback").waitForExistence(timeout: 15))
        XCTAssertTrue(app.navigationBars["Playback"].exists)
        keep("playback")
    }

    func testPlayOn() {
        demo("output")
        XCTAssertTrue(app.navigationBars["Play On"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("output-this-device").exists)
        keep("play-on")
    }

    // MARK: The library's pages

    func testAlbums() {
        demo("albums")
        XCTAssertTrue(element("albums-grid").waitForExistence(timeout: 15))
        keep("albums")
    }

    func testCoverFlow() {
        demo("coverFlow")
        XCTAssertTrue(element("cover-flow-play").waitForExistence(timeout: 15))
        keep("cover-flow")
    }

    func testAlbum() {
        demo("album")
        XCTAssertTrue(element("album-page").waitForExistence(timeout: 15))
        let facts = element("album-facts")
        XCTAssertTrue(facts.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor { facts.label.localizedCaseInsensitiveContains("8 songs") }, "the facts say how many songs: \(facts.label)")
        XCTAssertTrue(element("album-play").exists)
        XCTAssertTrue(element("album-shuffle").exists)
        // An album's page is a page pushed over the list of albums: the mini player and the demo's notice stay.
        XCTAssertTrue(element("mini-player").exists, "the mini player left when an album opened")
        XCTAssertTrue(app.buttons["Leave Demo"].exists, "the demo's notice left when an album opened")
        // The song in the player is the marked row.
        let playing = app.buttons.matching(identifier: "song-row").matching(NSPredicate(format: "label CONTAINS 'Harbor Lights'")).firstMatch
        element("album-page").swipeUp()
        XCTAssertTrue(playing.waitForExistence(timeout: 5))
        XCTAssertTrue(playing.isSelected, "the playing song's row is marked")
        keep("album")
    }

    func testArtists() {
        demo("artists")
        XCTAssertTrue(element("artists-list").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Anselm Roth'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(countLine(), "18 artists", "under the title, how many there are")
        keep("artists")
    }

    func testSongs() {
        demo("songs")
        XCTAssertTrue(element("songs-list").waitForExistence(timeout: 15))
        XCTAssertTrue(element("song-row").waitForExistence(timeout: 10))
        XCTAssertTrue(element("song-sort").exists)
        XCTAssertEqual(countLine(), "103 songs")
        XCTAssertFalse(app.searchFields.firstMatch.exists, "the search field belongs to the Search tab, not to a page of the Library")
        keep("songs")
    }

    func testGenres() {
        demo("genres")
        XCTAssertTrue(element("genres-grid").waitForExistence(timeout: 15))
        XCTAssertEqual(countLine(), "8 genres")
        keep("genres")
    }

    func testRecentlyAdded() {
        demo("recentlyAdded")
        XCTAssertTrue(app.navigationBars["Recently Added"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("albums-grid").waitForExistence(timeout: 10))
        keep("recently-added")
    }

    func testPlaylists() {
        demo("playlists")
        XCTAssertTrue(element("playlists-list").waitForExistence(timeout: 15))
        XCTAssertTrue(element("count-line").waitForExistence(timeout: 10), "under the title, how many playlists there are")
        keep("playlists")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Late Night'")).firstMatch.tap()
        XCTAssertTrue(element("playlist-play").waitForExistence(timeout: 10))
        keep("playlist")
    }

    func testFavorites() {
        demo("favorites")
        XCTAssertTrue(app.buttons["list-play"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["list-shuffle"].exists)
        XCTAssertEqual(countLine(), "20 songs")
        keep("favorites")
    }

    func testKeptMusic() {
        // The demo keeps nothing by itself: this launch gives it an album kept whole and a playlist part fetched.
        app.launchArguments = ["-VTDemo", "YES", "-VTKeptSample", "YES", "-VTScreen", "kept", "-VTVinyl", "NO", "-playsOnThisDevice", "NO"]
        app.launch()
        XCTAssertTrue(element("kept-lists").waitForExistence(timeout: 15))
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Low Tide Lanterns'")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10), "the kept album is listed")
        XCTAssertFalse(element("kept-empty").exists)
        XCTAssertTrue(app.staticTexts["In Use"].exists, "the page says how much room kept music takes")
        keep("kept")
        // The album's page has the header an album's page has, and Play and Shuffle.
        album.tap()
        XCTAssertTrue(element("kept-page").waitForExistence(timeout: 10))
        XCTAssertTrue(element("kept-facts").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["kept-play"].exists)
        XCTAssertTrue(app.buttons["kept-shuffle"].exists)
        keep("kept-album")
        // Back (on an iPad the bar's first button is the sidebar's).
        let back = app.navigationBars.buttons["BackButton"]
        (back.exists ? back : app.navigationBars.buttons.firstMatch).tap()
        // The playlist is part of the way there, and says how far.
        let playlist = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Late Night'")).firstMatch
        XCTAssertTrue(playlist.waitForExistence(timeout: 10))
        playlist.tap()
        XCTAssertTrue(element("kept-page").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] '9 of 14 songs'")).firstMatch.waitForExistence(timeout: 5),
                      "a playlist still being fetched says how many of its songs are here")
        keep("kept-playlist")
    }

    // MARK: Before a library is open, and trouble

    func testStartScreenSettingsAndConnection() {
        app.launchArguments = ["-VTSamplePairing", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["Living Room iMac"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("add-share").exists)
        keep("start")
        app.terminate()
        app.launchArguments = ["-VTSamplePairing", "YES", "-VTScreen", "settings"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        keep("settings")
        // What stands under a group of switches is read whole: its second paragraph too.
        for words in ["To hear a particular version", "Fetching goes on for a while"] {
            let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
            for _ in 0..<6 where !text.exists { app.swipeUp() }
            XCTAssertTrue(text.exists, "Settings doesn't say “\(words)…”")
        }
        keep("settings-lower")
        app.terminate()
        app.launchArguments = ["-VTSamplePairing", "YES", "-VTScreen", "connection"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 15))
        keep("connection")
        app.terminate()
        app.launchArguments = ["-VTSamplePairing", "YES", "-VTScreen", "addShare"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Add a Share"].waitForExistence(timeout: 15))
        keep("add-share")
    }

    func testSetupSteps() {
        // The steps that list no Macs: the pairing step shows whatever Mac is on the network of the machine that runs this.
        for step in ["welcome", "music", "output", "sound", "extras", "done"] {
            app.launchArguments = ["-VTSetup", step, "-VTSetupSource", "mac"]
            app.launch()
            XCTAssertTrue(app.buttons.firstMatch.waitForExistence(timeout: 15), "setup's \(step) step didn't open")
            keep("setup-" + step)
            app.terminate()
        }
    }

    func testAMacAndAShareThatDontAnswer() {
        app.launchArguments = ["-VTUnreachable", "YES", "-VTScreen", "library"]
        app.launch()
        // The banner says what is wrong in one line, with one button.
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(pad ? "sidebar-library" : "library-root").exists)
        keep("unreachable")
    }

    // MARK: Helpers

    /// An iPad's wide window: the sidebar, where a phone has tabs and the player over them.
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func demo(_ screen: String, vinyl: Bool = false) {
        // The demo plays on its pretend Mac whatever an earlier run left chosen, so no test makes a sound.
        app.launchArguments = ["-VTDemo", "YES", "-VTPlay", "YES", "-VTScreen", screen, "-VTVinyl", vinyl ? "YES" : "NO", "-playsOnThisDevice", "NO"]
        // Albums as a grid, whatever the Cover Flow test left chosen (a launch to Cover Flow says so itself).
        if screen != "coverFlow" { app.launchArguments += ["-albumsLayout", "grid"] }
        app.launch()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The small line under a list's title, once it is there.
    private func countLine() -> String? {
        let line = element("count-line")
        return line.waitForExistence(timeout: 10) ? line.label : nil
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    /// Keeps a picture of the screen with the test results; with VT_SHOTS set, in that folder too.
    private func keep(_ name: String) {
        // Let a sheet or a pushed page come to rest.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["VT_SHOTS"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }
}
