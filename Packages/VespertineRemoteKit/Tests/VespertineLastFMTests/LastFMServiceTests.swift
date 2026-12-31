//
// Vespertine: the Last.fm account and queue: the sign-in, what is sent, the batches, the retries, the error codes and what
// survives a relaunch.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VespertineLastFM

private func play(_ title: String, at timestamp: Int = 1_799_990_000) -> LastFMPlay {
    LastFMPlay(track: song(title), timestamp: timestamp)
}

@Suite struct LastFMSignInTests {
    @Test func theDesktopFlowGetsATokenThenASessionAndKeepsTheSession() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"tok-1"}"#), .json(#"{"session":{"name":"alex","key":"sk-new","subscriber":0}}"#))
        let url = try await rig.service.beginSignIn()
        #expect(url.absoluteString == "https://www.last.fm/api/auth/?api_key=key123&token=tok-1")
        #expect(await rig.service.status.account == .awaitingApproval)
        let result = await rig.service.completeSignIn()
        #expect(result == .connected(user: "alex"))
        #expect(rig.credentials.current == LastFMSession(key: "sk-new", user: "alex"))
        #expect(await rig.service.status.account == .connected(user: "alex"))
        let calls = rig.mock.calls
        #expect(calls.map(\.method) == ["auth.getToken", "auth.getSession"])
        #expect(calls[1].fields["token"] == "tok-1" && calls[1].fields["api_sig"]?.count == 32)
        #expect(calls[0].fields["sk"] == nil)
    }

    @Test func notApprovedYetKeepsTheTokenAndAsksAgain() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"tok-1"}"#), MockLastFM.error(14, "Unauthorized Token"), .json(#"{"session":{"name":"alex","key":"k"}}"#))
        _ = try await rig.service.beginSignIn()
        #expect(await rig.service.completeSignIn() == .notApprovedYet)
        #expect(await rig.service.status.account == .awaitingApproval)
        #expect(await rig.service.completeSignIn() == .connected(user: "alex"))
        #expect(rig.mock.calls.last?.fields["token"] == "tok-1")
    }

    @Test func awaitingApprovalPollsUntilTheListenerApproves() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"t"}"#), MockLastFM.error(14), MockLastFM.error(14), .json(#"{"session":{"name":"alex","key":"k"}}"#))
        _ = try await rig.service.beginSignIn()
        #expect(await rig.service.awaitApproval(interval: 0) == .connected(user: "alex"))
        #expect(rig.mock.calls("auth.getSession").count == 3)
    }

    @Test func anExpiredTokenEndsTheAttempt() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"t"}"#), MockLastFM.error(15, "Token has expired"))
        _ = try await rig.service.beginSignIn()
        #expect(await rig.service.completeSignIn() == .failed)
        #expect(await rig.service.status.account == .signedOut)
    }

    @Test func aTokenNeverApprovedGivesUpAtTheTimeout() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"t"}"#))
        rig.mock.alwaysAnswer(MockLastFM.error(14))
        _ = try await rig.service.beginSignIn()
        let clock = rig.clock
        // The wait between asks moves the clock, as it would in real time.
        let service = LastFMService(config: testConfig, transport: rig.mock, credentials: rig.credentials, queueURL: uniqueQueueURL(),
                                    now: { clock.now }, sleep: { clock.advance($0) }, autoRetry: false)
        rig.mock.enqueue(.json(#"{"token":"t2"}"#))
        _ = try await service.beginSignIn()
        #expect(await service.awaitApproval(interval: 100, timeout: 1000) == .failed)
        #expect(await service.status.account == .signedOut)
    }

    @Test func aKeychainThatRefusesTheSessionDoesNotLeaveYouHalfSignedIn() async throws {
        let rig = makeRig(session: nil)
        rig.credentials.refuses = true
        rig.mock.enqueue(.json(#"{"token":"t"}"#), .json(#"{"session":{"name":"alex","key":"k"}}"#))
        _ = try await rig.service.beginSignIn()
        #expect(await rig.service.completeSignIn() == .failed)
        #expect(await rig.service.status.account == .signedOut)
    }

    @Test func aSessionFromTheKeychainIsConnectedAtLaunch() async {
        let rig = makeRig()
        #expect(await rig.service.status.account == .connected(user: "alex"))
    }

    @Test func signingOutForgetsTheSessionAndThePlaysWaiting() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("A"))
        #expect(await rig.service.status.queued == 1)
        await rig.service.signOut()
        #expect(rig.credentials.current == nil)
        let status = await rig.service.status
        #expect(status.account == .signedOut && status.queued == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.queueURL.path))
    }

    @Test func playsQueuedForAnotherAccountAreNotSentToThisOne() async throws {
        let url = uniqueQueueURL()
        let first = makeRig(session: LastFMSession(key: "k1", user: "alex"), queueURL: url)
        first.mock.alwaysAnswer(.failure)
        await first.service.add(play("Mine"))
        let second = makeRig(session: nil, queueURL: url)
        second.mock.enqueue(.json(#"{"token":"t"}"#), .json(#"{"session":{"name":"sam","key":"k2"}}"#))
        _ = try await second.service.beginSignIn()
        _ = await second.service.completeSignIn()
        #expect(await second.service.status.queued == 0)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(second.mock.calls("track.scrobble").isEmpty)
    }
}

@Suite struct LastFMSendingTests {
    @Test func nowPlayingCarriesEverythingKnownAboutTheSong() async throws {
        let rig = makeRig()
        await rig.service.nowPlaying(song())
        let call = try #require(rig.mock.calls("track.updateNowPlaying").first)
        #expect(call.fields["artist"] == "Artist" && call.fields["track"] == "Song" && call.fields["album"] == "Album")
        #expect(call.fields["albumArtist"] == "Album Artist" && call.fields["trackNumber"] == "3" && call.fields["duration"] == "200")
        #expect(call.fields["mbid"] == "b1a9c0e9-d987-4042-ae91-78d6a3267d69" && call.fields["sk"] == "sk-abc")
        #expect(call.fields["timestamp"] == nil)
    }

    @Test func whatIsNotKnownIsLeftOutNotSentEmpty() async throws {
        let rig = makeRig()
        await rig.service.nowPlaying(LastFMTrack(artist: "A", title: "T", album: "", albumArtist: nil, trackNumber: 0, duration: nil, mbid: ""))
        let call = try #require(rig.mock.calls.first)
        #expect(Set(call.fields.keys) == ["artist", "track", "method", "api_key", "api_sig", "sk", "format"])
    }

    @Test func aPlayIsSentWithItsStartTimeAndMarkedAsChosen() async throws {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.scrobbled(1))
        await rig.service.add(play("Song", at: 1_799_999_000))
        let call = try #require(rig.mock.calls("track.scrobble").first)
        #expect(call.fields["artist[0]"] == "Artist" && call.fields["track[0]"] == "Song" && call.fields["timestamp[0]"] == "1799999000")
        #expect(call.fields["chosenByUser[0]"] == "1" && call.fields["duration[0]"] == "200" && call.fields["trackNumber[0]"] == "3")
        #expect(call.fields["albumArtist[0]"] == "Album Artist" && call.fields["mbid[0]"] != nil)
        let status = await rig.service.status
        #expect(status.queued == 0 && status.sent == 1)
    }

    @Test func aLongQueueGoesInBatchesOfFiftyOldestFirst() async throws {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        for index in 0..<120 { await rig.service.add(play("S\(index)", at: 1_799_000_000 + index)) }
        #expect(await rig.service.status.queued == 120)
        // Back online: the first call answers for all 50 plays it carried, and so on.
        let online = MockLastFM()
        online.enqueue(MockLastFM.scrobbled(50), MockLastFM.scrobbled(50), MockLastFM.scrobbled(20))
        let again = makeRig(queueURL: rig.queueURL, mock: online, clock: rig.clock)
        await again.service.resume()
        let calls = online.calls("track.scrobble")
        #expect(calls.count == 3)
        #expect(calls.map { $0.fields.keys.filter { $0.hasPrefix("artist[") }.count } == [50, 50, 20])
        #expect(calls[0].fields["track[0]"] == "S0" && calls[0].fields["track[49]"] == "S49" && calls[2].fields["track[19]"] == "S119")
        let status = await again.service.status
        #expect(status.queued == 0 && status.sent == 120)
    }

    @Test func theQueueSurvivesARelaunch() async throws {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("Kept", at: 1_799_995_000))
        let file = try Data(contentsOf: rig.queueURL)
        #expect(String(decoding: file, as: UTF8.self).contains("Kept"))
        let online = MockLastFM()
        online.enqueue(MockLastFM.scrobbled(1))
        let relaunched = makeRig(queueURL: rig.queueURL, mock: online, clock: rig.clock)
        #expect(await relaunched.service.status.queued == 1)
        await relaunched.service.resume()
        #expect(online.calls("track.scrobble").first?.fields["track[0]"] == "Kept")
        #expect(await relaunched.service.status.queued == 0)
        let remaining = (try? Data(contentsOf: rig.queueURL))?.count ?? 0
        #expect(remaining < file.count)
    }

    @Test func anUnreadableQueueFileIsSetAsideNotErased() async throws {
        let url = uniqueQueueURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let rig = makeRig(queueURL: url)
        #expect(await rig.service.status.queued == 0)
        #expect(FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("unreadable.json").path))
        #expect(rig.log.all.contains { $0.contains("couldn't be read") })
    }

    @Test func ignoredScrobblesAreLoggedAndNotRetried() async throws {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.scrobbled(2, ignored: [1: 2]))
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("Good"))
        // The first add already sent "Good" alone with the scripted answer for two: queue two plays together instead.
        let rig2 = makeRig()
        rig2.mock.alwaysAnswer(.failure)
        await rig2.service.add(play("Good", at: 1_799_990_000))
        await rig2.service.add(play("Bad", at: 1_799_990_100))
        rig2.mock.enqueue(MockLastFM.scrobbled(2, ignored: [1: 2]))
        rig2.clock.advance(7200)
        await rig2.service.flush()
        let status = await rig2.service.status
        #expect(status.queued == 0 && status.ignored == 1 && status.sent == 1)
        #expect(rig2.log.all.contains { $0.contains("Last.fm ignored") && $0.contains("Bad") && $0.contains("code 2") })
    }

    @Test func aPlayOlderThanFourteenDaysIsLetGoOfAndLogged() async throws {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("Old", at: 1_800_000_000 - 15 * 86400))
        await rig.service.add(play("Fresh", at: 1_800_000_000 - 100))
        rig.mock.alwaysAnswer(MockLastFM.scrobbled(1))
        rig.clock.advance(7200)
        await rig.service.flush()
        let sent = rig.mock.calls("track.scrobble").last
        #expect(sent?.fields["track[0]"] == "Fresh" && sent?.fields["track[1]"] == nil)
        #expect(rig.log.all.contains { $0.contains("Old") && $0.contains("14 days") })
    }

    @Test func nothingIsQueuedOrSentWhenSignedOut() async {
        let rig = makeRig(session: nil)
        await rig.service.add(play("A"))
        await rig.service.nowPlaying(song())
        let status = await rig.service.status
        #expect(rig.mock.calls.isEmpty && status.queued == 0)
    }

    @Test func loveAndUnloveUseTheirOwnMethods() async throws {
        let rig = makeRig()
        #expect(await rig.service.love(song(), loved: true))
        #expect(await rig.service.love(song(), loved: false))
        #expect(rig.mock.calls.map(\.method) == ["track.love", "track.unlove"])
        #expect(rig.mock.calls[0].fields["artist"] == "Artist" && rig.mock.calls[0].fields["track"] == "Song")
        rig.mock.enqueue(.failure)
        #expect(await rig.service.love(song(), loved: true) == false)
    }

    @Test func aSingleScrobbleAnswerIsReadAsAnObjectAndAListAlike() {
        let plays = [play("A")]
        let one = ##"{"scrobbles":{"scrobble":{"ignoredMessage":{"code":"3","#text":"too old"}},"@attr":{"accepted":0,"ignored":1}}}"##
        let json = try! JSONSerialization.jsonObject(with: Data(one.utf8)) as! [String: Any]
        let result = LastFMAPI.scrobbleResult(json, for: plays)
        #expect(result.accepted == 0 && result.ignored.map(\.code) == [3] && result.ignored.first?.message == "too old")
    }
}

@Suite struct LastFMErrorHandlingTests {
    @Test(arguments: [(9, LastFMError.Action.signOut), (8, .retry), (11, .retry), (16, .retry), (29, .backOff), (14, .notApprovedYet),
                      (4, .tokenGone), (15, .tokenGone), (10, .applicationRejected), (13, .applicationRejected),
                      (26, .applicationRejected), (33, .applicationRejected), (6, .rejected), (7, .rejected), (2, .rejected)])
    func eachCodeHasItsAction(code: Int, action: LastFMError.Action) {
        #expect(LastFMError.api(code: code, message: "").action == action)
        #expect(LastFMError.network("offline").action == .retry)
    }

    @Test func invalidSessionSignsOutAndKeepsThePlaysForTheSameAccount() async throws {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.error(9, "Invalid session key"))
        await rig.service.add(play("Waits"))
        #expect(rig.credentials.current == nil)
        let status = await rig.service.status
        #expect(status.account == .signedOut && status.problem == .sessionExpired && status.queued == 1)
        #expect(rig.log.all.contains { $0.contains("error 9") })
        // And while signed out nothing more goes out.
        await rig.service.flush()
        #expect(rig.mock.calls.count == 1)
    }

    @Test func invalidSessionOnNowPlayingSignsOutToo() async {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.error(9))
        await rig.service.nowPlaying(song())
        let status = await rig.service.status
        #expect(status.problem == .sessionExpired && rig.credentials.current == nil)
    }

    @Test(arguments: [11, 16, 8])
    func temporaryErrorsKeepTheQueueAndRetryAfterAWait(code: Int) async {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.error(code))
        await rig.service.add(play("A"))
        var status = await rig.service.status
        #expect(status.queued == 1 && status.problem == .unreachable && status.account == .connected(user: "alex"))
        #expect(status.retryAt == rig.clock.now.addingTimeInterval(30))
        // Too soon: no call goes out. After the wait: it does, and the queue empties.
        await rig.service.flush()
        #expect(rig.mock.calls.count == 1)
        rig.clock.advance(31)
        rig.mock.enqueue(MockLastFM.scrobbled(1))
        await rig.service.flush()
        status = await rig.service.status
        #expect(rig.mock.calls.count == 2 && status.queued == 0 && status.problem == nil && status.retryAt == nil)
    }

    @Test func noNetworkRetriesWithAGrowingWait() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("A"))
        var waits: [TimeInterval] = []
        for _ in 0..<9 {
            let retryAt = await rig.service.status.retryAt!
            waits.append(retryAt.timeIntervalSince(rig.clock.now))
            rig.clock.advance(retryAt.timeIntervalSince(rig.clock.now))
            await rig.service.flush()
        }
        #expect(waits == [30, 60, 120, 240, 480, 960, 1920, 3600, 3600])
        #expect(await rig.service.status.queued == 1)
    }

    @Test func tooManyCallsBacksOffForMinutes() async {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.error(29, "Rate Limit Exceded"))
        await rig.service.add(play("A"))
        let status = await rig.service.status
        #expect(status.problem == .rateLimited && status.queued == 1)
        #expect(status.retryAt == rig.clock.now.addingTimeInterval(300))
    }

    @Test func aRejectedApplicationKeepsEverythingAndWaitsAnHour() async {
        let rig = makeRig()
        rig.mock.enqueue(MockLastFM.error(26, "Suspended API key"))
        await rig.service.add(play("A"))
        let status = await rig.service.status
        #expect(status.problem == .applicationRejected && status.queued == 1 && status.retryAt == rig.clock.now.addingTimeInterval(3600))
        #expect(status.account == .connected(user: "alex"))
    }

    @Test func aMethodThatNeedsProLosesNoListensAndWaitsAnHour() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("A", at: 1_799_990_000))
        await rig.service.add(play("B", at: 1_799_990_100))
        // Last.fm answers every call with 33 from now on.
        rig.mock.alwaysAnswer(MockLastFM.error(33, "This method requires a Last.fm Pro subscription"))
        rig.clock.advance(7200)
        let before = rig.mock.calls.count
        await rig.service.flush()
        let status = await rig.service.status
        // One call, not one per play, and both plays kept for later.
        #expect(rig.mock.calls.count == before + 1)
        #expect(status.queued == 2 && status.ignored == 0 && status.problem == .applicationRejected)
        #expect(status.retryAt == rig.clock.now.addingTimeInterval(3600) && status.account == .connected(user: "alex"))
        #expect(!rig.log.all.contains { $0.contains("Dropped") })
    }

    @Test func aMethodThatNeedsProIsNotCalledABadKeyAtSignIn() async throws {
        let rig = makeRig(session: nil)
        rig.mock.enqueue(.json(#"{"token":"t"}"#), MockLastFM.error(33, "This method requires a Last.fm Pro subscription"))
        _ = try await rig.service.beginSignIn()
        #expect(await rig.service.completeSignIn() == .failed)
        #expect(!LastFMKeyCheck(.api(code: 33, message: "")).isKeyProblem)
    }

    @Test func aBatchTheServiceRefusesIsSplitSoOneBadPlayCannotBlockTheOthers() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("Good1", at: 1_799_990_000))
        await rig.service.add(play("Bad", at: 1_799_990_100))
        await rig.service.add(play("Good2", at: 1_799_990_200))
        rig.mock.enqueue(
            MockLastFM.error(6, "Invalid parameters"),  // the batch of three
            MockLastFM.scrobbled(1),                    // Good1 alone
            MockLastFM.error(6, "Invalid parameters"),  // Bad alone
            MockLastFM.scrobbled(1))                    // Good2 alone
        rig.clock.advance(7200)
        await rig.service.flush()
        let status = await rig.service.status
        #expect(status.queued == 0 && status.sent == 2 && status.ignored == 1)
        #expect(rig.log.all.contains { $0.contains("Dropped") && $0.contains("Bad") })
    }

    @Test func aFailureInTheMiddleOfManyBatchesKeepsTheRest() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        for index in 0..<75 { await rig.service.add(play("S\(index)", at: 1_799_000_000 + index)) }
        rig.mock.enqueue(MockLastFM.scrobbled(50), MockLastFM.error(16))
        rig.clock.advance(7200)
        await rig.service.flush()
        let status = await rig.service.status
        #expect(status.queued == 25 && status.problem == .unreachable)
    }

    @Test func aSuccessAfterFailuresStartsTheWaitOver() async {
        let rig = makeRig()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("A"))
        rig.clock.advance(31)
        await rig.service.flush()
        #expect(await rig.service.status.retryAt == rig.clock.now.addingTimeInterval(60))
        rig.mock.enqueue(MockLastFM.scrobbled(1))
        rig.clock.advance(61)
        await rig.service.flush()
        rig.mock.alwaysAnswer(.failure)
        await rig.service.add(play("B"))
        #expect(await rig.service.status.retryAt == rig.clock.now.addingTimeInterval(30))
    }

    @Test func statusChangesAreReported() async {
        let rig = makeRig()
        let seen = Log()
        await rig.service.observe { seen.add("\($0.queued)") }
        rig.mock.enqueue(.failure)
        await rig.service.add(play("A"))
        #expect(seen.all.first == "0" && seen.all.contains("1"))
    }
}
