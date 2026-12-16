//
// Vespertine: the Last.fm key a listener types in: tidying it, choosing between it and the build's, and checking it with
// Last.fm (auth.getToken).
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import Testing
@testable import VespertineLastFM

private let buildConfig = LastFMConfig(apiKey: "build-key", secret: "build-secret")
private let ownConfig = LastFMConfig(apiKey: "own-key", secret: "own-secret")

@Suite struct LastFMKeyChoiceTests {
    @Test func typedTextIsTrimmedAndBothPartsAreNeeded() {
        #expect(LastFMConfig.entered(apiKey: "  abc123 \n", secret: " def456 ") == LastFMConfig(apiKey: "abc123", secret: "def456"))
        #expect(LastFMConfig.entered(apiKey: "", secret: "def456") == nil)
        #expect(LastFMConfig.entered(apiKey: "abc123", secret: "   ") == nil)
    }

    @Test func spacesInsideAKeyMeanItWasNotCopiedWhole() {
        #expect(LastFMConfig.entered(apiKey: "abc 123", secret: "def456") == nil)
        #expect(LastFMConfig.entered(apiKey: "abc123", secret: "de f456") == nil)
    }

    @Test func theListenersOwnKeyOverridesTheBuilds() {
        #expect(LastFMConfig.choose(own: ownConfig, build: buildConfig) == .init(config: ownConfig, source: .own))
        #expect(LastFMConfig.choose(own: nil, build: buildConfig) == .init(config: buildConfig, source: .build))
        #expect(LastFMConfig.choose(own: ownConfig, build: nil) == .init(config: ownConfig, source: .own))
        #expect(LastFMConfig.choose(own: nil, build: nil) == .init(config: nil, source: .none))
    }

    @Test func aKeyIsShownWithoutGivingItAllAway() {
        #expect(LastFMConfig(apiKey: "0123456789abcdef0123456789abcdef", secret: "s").maskedKey == "0123…cdef")
        #expect(LastFMConfig(apiKey: "short", secret: "s").maskedKey == "••••")
    }
}

@Suite struct LastFMKeyCheckTests {
    private func check(_ answer: MockLastFM.Answer, _ config: LastFMConfig = testConfig) async -> (LastFMKeyCheck, MockLastFM) {
        let mock = MockLastFM()
        mock.enqueue(answer)
        return (await LastFMAPI(config: config, transport: mock).checkKey(), mock)
    }

    @Test func aKeyLastFmGivesATokenForIsGood() async {
        let (result, mock) = await check(.json(#"{"token":"tok"}"#))
        #expect(result == .valid)
        let call = mock.calls[0]
        #expect(mock.calls.count == 1 && call.method == "auth.getToken")
        #expect(call.fields["api_key"] == "key123" && call.fields["api_sig"]?.count == 32)
    }

    @Test func anUnknownKeyIsSaidToBeUnknown() async {
        let (result, _) = await check(MockLastFM.error(10, "Invalid API key - You must be granted a valid key by last.fm"))
        #expect(result == .invalidKey)
    }

    @Test func aWrongSecretIsToldApartFromAWrongKey() async {
        let (result, _) = await check(MockLastFM.error(13, "Invalid method signature supplied"))
        #expect(result == .invalidSecret)
    }

    @Test func aSuspendedKeyIsSaidToBeSuspended() async {
        let (result, _) = await check(MockLastFM.error(26, "Suspended API key"))
        #expect(result == .suspended)
    }

    @Test func noAnswerIsNotTheKeysFault() async {
        let (result, _) = await check(.failure)
        #expect(result == .unreachable)
        let (busy, _) = await check(MockLastFM.error(29, "Rate limit exceeded"))
        #expect(busy == .busy)
        let (down, _) = await check(MockLastFM.error(16, "temporarily unavailable"))
        #expect(down == .unreachable)
    }

    @Test func anAnswerThatIsNotLastFmsIsNotACheckedKey() async {
        let (html, _) = await check(.json("<html>proxy login</html>", status: 200))
        #expect(html == .unreachable)
    }

    @Test func anyOtherRefusalKeepsLastFmsWords() async {
        let (result, _) = await check(MockLastFM.error(6, "odd"))
        #expect(result == .refused("Last.fm error 6: odd"))
    }
}

@Suite struct LastFMKeyChangeTests {
    @Test func stoppingAServiceStopsItSendingAndLeavesTheQueueOnDisk() async throws {
        let rig = makeRig()
        rig.mock.alwaysAnswer(MockLastFM.scrobbled(1))
        await rig.service.stop()
        await rig.service.add(LastFMPlay(track: song(), timestamp: 1_799_990_000))
        // Kept for the next service to send, not sent by this one.
        #expect(rig.mock.calls("track.scrobble").isEmpty)
        let reopened = makeRig(queueURL: rig.queueURL)
        #expect(await reopened.service.status.queued == 1)
    }
}
