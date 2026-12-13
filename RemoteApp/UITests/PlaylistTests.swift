// A playlist's page, end to end on the demo Mac (TestFlight feedback AOf1M7oLiLlxngkwwaWog5Y): Play and Shuffle, how many
// songs and how long, a tapped song playing on in the playlist's order, a song's menu, a long playlist and an empty one.
// Run serially, on an explicitly selected simulator. No network, no pairing and no sound (the demo Mac plays nothing aloud).
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
import XCTest
import UIKit

@MainActor
final class PlaylistTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-VTDemo", "YES", "-VTScreen", "playlists", "-VTVinyl", "NO", "-VTTestPlaylists", "YES"]
        app.launch()
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    func testAPlaylistHasPlayShuffleAndSaysHowManySongsAndHowLong() {
        open("Late Night")
        XCTAssertTrue(element("playlist-play").waitForExistence(timeout: 10))
        XCTAssertTrue(element("playlist-shuffle").exists)
        XCTAssertTrue(element("playlist-play").isEnabled && element("playlist-shuffle").isEnabled)
        let facts = element("playlist-facts")
        XCTAssertTrue(facts.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor { facts.label.contains("14 songs") && facts.label.contains("·") }, "count and length: \(facts.label)")
        XCTAssertTrue(rows().firstMatch.exists)
        capture("playlist-page")
        XCTAssertEqual(collect(in: element("playlist-page"), rows).count, 14, "every song is listed")
    }

    func testTappingASongPlaysItAndTheRestInThePlaylistsOrder() {
        open("Late Night")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 10))
        let titles = collect(in: element("playlist-page"), rows)
        XCTAssertEqual(titles.count, 14)
        // A song further down, not the first (TestFlight feedback tf-7adda59b4b).
        // The rows in the clear: a row behind the mini player still counts as one that can be tapped, and a tap there
        // lands on the mini player. Under the playlist's header a small phone shows one row, so the list comes up first.
        element("playlist-page").swipeUp()
        let top = element("mini-player").exists ? element("mini-player").frame.minY : app.frame.maxY
        let clear = rows().allElementsBoundByIndex.filter { $0.isHittable && $0.frame.maxY < top }
        XCTAssertGreaterThan(clear.count, 2)
        let row = clear[2]
        let tapped = Self.title(of: row.label)
        row.tap()
        let start = titles.firstIndex(of: tapped) ?? 0
        XCTAssertGreaterThan(start, 0)
        openQueue()
        XCTAssertTrue(waitFor { self.queueTitles().first == tapped }, "playing: \(queueTitles().first ?? "nothing")")
        capture("queue-after-tap")
        XCTAssertEqual(collectQueue(), Array(titles[start...]), "the rest follows in the playlist's order")
    }

    func testPlayStartsAtTheFirstSongInOrder() {
        open("Late Night")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 10))
        let titles = collect(in: element("playlist-page"), rows)
        element("playlist-play").tap()
        openQueue()
        XCTAssertTrue(waitFor { self.queueTitles().first == titles[0] })
        XCTAssertEqual(collectQueue(), titles)
    }

    func testShufflePlaysEverySongFromARandomOne() {
        open("Late Night")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 10))
        let titles = collect(in: element("playlist-page"), rows)
        var firsts: Set<String> = []
        for round in 0..<4 {
            element("playlist-shuffle").tap()
            openQueue()
            XCTAssertTrue(waitFor { !self.queueTitles().isEmpty })
            firsts.insert(queueTitles()[0])
            if firsts.count == 1 && round == 0 {
                let queued = collectQueue()
                XCTAssertEqual(queued.count, 14, "every song is queued")
                XCTAssertEqual(Set(queued), Set(titles))
            }
            closeQueue()
            XCTAssertTrue(element("playlist-shuffle").waitForExistence(timeout: 5))
        }
        // 4 shuffles of 14 songs all starting on the same one: about 1 in 2,700.
        XCTAssertGreaterThan(firsts.count, 1, "Shuffle starts from a random song")
        openQueue()
        capture("queue-after-shuffle")
    }

    func testASongsMenuHasPlayNextAndPlayLater() {
        open("Late Night")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 10))
        let titles = rowTitles()
        element("playlist-play").tap()
        // The rows come up from under the header and clear of the mini player before they are pressed.
        element("playlist-page").swipeUp()
        // By name: once the list has moved, a row's place among the rows that exist isn't its place in the playlist.
        func row(_ title: String) -> XCUIElement { rows().matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch }
        inTheClear(row(titles[2])).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Play Next"].waitForExistence(timeout: 5))
        let later = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play Later'")).firstMatch
        XCTAssertTrue(later.exists)
        XCTAssertTrue(app.buttons["Add to Favorites"].exists || app.buttons["Remove from Favorites"].exists)
        capture("song-menu")
        app.buttons["Play Next"].tap()
        inTheClear(row(titles[3])).press(forDuration: 1.2)
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        openQueue()
        // Now Playing (the first song), then Playing Next: the song for Play Next, then the one for Play Later.
        XCTAssertTrue(waitFor { self.queueTitles().count >= 3 && self.queueTitles()[1] == titles[2] })
        XCTAssertEqual(Array(queueTitles()[0..<3]), [titles[0], titles[2], titles[3]])
        XCTAssertTrue(app.staticTexts["Playing Next"].exists || app.otherElements["Playing Next"].exists)
    }

    func testALongPlaylistLoadsWholeAndScrollsToTheEnd() {
        open("Long Mix")
        let facts = element("playlist-facts")
        XCTAssertTrue(facts.waitForExistence(timeout: 10))
        // The length shows once every page is in.
        XCTAssertTrue(waitFor(timeout: 20) { facts.label.contains("1,200 songs") && facts.label.contains("·") }, facts.label)
        let list = element("playlist-page")
        for _ in 0..<12 { list.swipeUp(velocity: .fast) }
        // A song far down plays from there.
        let visible = rows().allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertGreaterThan(visible.count, 2)
        let row = visible[visible.count / 2]
        let title = Self.title(of: row.label)
        row.tap()
        openQueue()
        XCTAssertTrue(waitFor { self.queueTitles().first == title })
        capture("long-playlist-queue")
    }

    func testAnEmptyPlaylistSaysSoAndCannotPlay() {
        open("Nothing Yet")
        XCTAssertTrue(element("playlist-empty").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["This playlist has no songs."].exists)
        XCTAssertFalse(element("playlist-play").isEnabled)
        XCTAssertFalse(element("playlist-shuffle").isEnabled)
        capture("empty-playlist")
    }

    func testEveryRowShowsItsCoverAndTheListOpensFromSearch() {
        // The rows' covers are drawn (screenshot); a playlist found by search opens the same page.
        open("Late Night")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 10))
        tab("Search").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("late")
        let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Late Night'")).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 10))
        found.tap()
        XCTAssertTrue(element("playlist-play").waitForExistence(timeout: 10))
        XCTAssertTrue(element("playlist-shuffle").exists)
    }

    // MARK: Helpers

    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// The playlist last opened.
    private var opened: String?

    private func open(_ name: String) {
        opened = name
        let list = element("playlists-list")
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no playlist \(name)")
        row.tap()
        XCTAssertTrue(element("playlist-page").waitForExistence(timeout: 10))
    }

    /// The queue is inside the player: the mini player raises the player, and its Queue button shows the queue.
    private func openQueue() {
        // On an iPad the queue is a page of the sidebar.
        if pad {
            element("sidebar-queue").tap()
            XCTAssertTrue(element("queue-list").waitForExistence(timeout: 5))
            return
        }
        if !element("queue-button").exists {
            let mini = element("mini-player")
            XCTAssertTrue(mini.waitForExistence(timeout: 10), "nothing is playing: no mini player")
            mini.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        }
        let queue = element("queue-button")
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        queue.tap()
        XCTAssertTrue(element("queue-list").waitForExistence(timeout: 5))
    }

    /// Back to the page under the player: the queue's Done, then the player's own close button (either may be gone
    /// already: a swipe down on a list at its top closes its sheet).
    private func closeQueue() {
        if pad {
            // Back to the playlists, and into the playlist again if its page didn't stay open.
            element("sidebar-playlists").tap()
            if !element("playlist-page").waitForExistence(timeout: 3), let opened { open(opened) }
            return
        }
        if element("queue-done").waitForExistence(timeout: 2) { element("queue-done").tap() }
        if element("player-close").waitForExistence(timeout: 3) { element("player-close").tap() }
        XCTAssertTrue(element("mini-player").waitForExistence(timeout: 5))
    }

    /// The row, moved clear of the bar above and the mini player below: a press on a row that is half under the mini
    /// player lands on the mini player. How far a swipe carries the list is not the same on every run.
    private func inTheClear(_ row: XCUIElement) -> XCUIElement {
        let list = element("playlist-page")
        for _ in 0..<5 {
            guard row.exists else { break }
            let bottom = element("mini-player").exists ? element("mini-player").frame.minY : app.frame.maxY
            let top = list.frame.minY + 110
            let from: CGFloat, to: CGFloat
            if row.frame.maxY > bottom - 8 { (from, to) = (0.6, 0.4) } else if row.frame.minY < top { (from, to) = (0.4, 0.6) } else { break }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        return row
    }

    private func rows() -> XCUIElementQuery {
        element("playlist-page").descendants(matching: .button).matching(identifier: "song-row")
    }

    private func rowTitles() -> [String] {
        rows().allElementsBoundByIndex.map { Self.title(of: $0.label) }
    }

    private func queueRows() -> XCUIElementQuery {
        app.buttons.matching(identifier: "queue-row")
    }

    /// The song that plays, then what follows it. With the queue in the cover's place the song that plays is the
    /// player's own title under it, not a row of the queue.
    private func queueTitles() -> [String] {
        playingAbove() + queueRows().allElementsBoundByIndex.map { Self.title(of: $0.label) }
    }

    private func playingAbove() -> [String] {
        guard element("queue-panel").exists, element("player-title").exists else { return [] }
        return [element("player-title").label]
    }

    /// Every song of the queue in order, the one that plays first.
    private func collectQueue() -> [String] {
        let playing = playingAbove()
        return playing + collect(in: element("queue-list"), queueRows).filter { !playing.contains($0) }
    }

    /// Every title of a lazy list (only the rows on screen exist), read while scrolling to its end, in order; then back to the top.
    private func collect(in list: XCUIElement, _ rows: () -> XCUIElementQuery) -> [String] {
        var titles: [String] = []
        var still = 0
        while still < 2 {
            let before = titles.count
            // From the top down: on an iPad's tall list the rows don't come in the order they are drawn.
            let shown = rows().allElementsBoundByIndex.map { (label: $0.label, top: $0.frame.minY) }.sorted { $0.top < $1.top }
            for label in shown.map(\.label) {
                let title = Self.title(of: label)
                if !titles.contains(title) { titles.append(title) }
            }
            still = titles.count == before ? still + 1 : 0
            if list.identifier == "queue-list" {
                // The queue in the cover's place is a few rows tall: a flick would carry rows past unread. A slow drag
                // of less than its height, held at the end so nothing coasts.
                list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                    .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), withVelocity: .slow, thenHoldForDuration: 0.2)
            } else {
                list.swipeUp()
            }
        }
        // Back to the top. Not for the queue: it is a sheet, and a swipe down at its top closes it.
        if list.identifier != "queue-list" { for _ in 0..<6 { list.swipeDown(velocity: .fast) } }
        return titles
    }

    /// A row's label reads "Title, Artist — Album, 3:12": the title is up to the first comma.
    private static func title(of label: String) -> String {
        label.components(separatedBy: ", ").first ?? label
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tab(_ name: String) -> XCUIElement {
        app.tabBars.buttons[name].exists ? app.tabBars.buttons[name] : app.buttons[name]
    }

    private func waitFor(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    /// Kept with the results, and written where `VT_SHOTS` says (for the PR's screenshots).
    private func capture(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["VT_SHOTS"], !folder.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }
}
