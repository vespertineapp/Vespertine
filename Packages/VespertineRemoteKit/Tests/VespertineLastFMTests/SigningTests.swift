//
// Vespertine: the MD5 and the api_sig of a Last.fm call, against values made by an independent MD5.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VespertineLastFM

@Suite struct SigningTests {
    /// RFC 1321's test suite (appendix A.5), and Python's hashlib for the long inputs.
    @Test(arguments: [
        ("", "d41d8cd98f00b204e9800998ecf8427e"),
        ("a", "0cc175b9c0f1b6a831c399e269772661"),
        ("abc", "900150983cd24fb0d6963f7d28e17f72"),
        ("message digest", "f96b697d7cb7938d525a2f31aaf161d0"),
        ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
        ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57edf4a22be3c955ac49da2e2107b67a"),
    ])
    func md5MatchesTheReferenceVectors(input: String, digest: String) {
        #expect(MD5.hex(input) == digest)
    }

    @Test func md5HandlesEveryPaddingBoundary() {
        // 55, 56, 63, 64 and 65 bytes straddle the block and the length field. Values from hashlib.
        let expected = [55: "ef1772b6dff9a122358552954ad0df65", 56: "3b0c8ac703f828b04c6c197006d17218", 63: "b06521f39153d618550606be297466d5",
                        64: "014842d480b571495a4a0363793f7367", 65: "c743a45e0d2e6a95cb859adae0248435"]
        for (length, digest) in expected { #expect(MD5.hex(String(repeating: "a", count: length)) == digest, "length \(length)") }
    }

    @Test func theSignatureIsMD5OfSortedNameValuePairsThenTheSecret() {
        let parameters = ["method": "auth.getSession", "token": String(repeating: "y", count: 32),
                          "api_key": String(repeating: "x", count: 32), "format": "json"]
        #expect(LastFMSignature.signature(for: parameters, secret: "mysecret") == "d4f94b24bc9e457092b2a6a1db3e74d4")
        #expect(LastFMSignature.signature(for: ["method": "auth.getToken", "api_key": "k"], secret: "s") == "fcb68e4c03131d77e8851e889687a441")
    }

    @Test func formatAndCallbackAreNotSigned() {
        let base = ["method": "auth.getToken", "api_key": "k"]
        let plain = LastFMSignature.signature(for: base, secret: "s")
        #expect(LastFMSignature.signature(for: base.merging(["format": "json", "callback": "cb"]) { $1 }, secret: "s") == plain)
    }

    @Test func batchNamesSortAsBytesAndUnicodeIsSignedAsUTF8() {
        let parameters = ["artist[0]": "Björk", "track[0]": "Jóga", "timestamp[0]": "1700000000", "artist[10]": "A", "track[10]": "B",
                          "timestamp[10]": "1700000010", "method": "track.scrobble", "api_key": "k", "sk": "sess"]
        #expect(LastFMSignature.signature(for: parameters, secret: "sec") == "0da40070855772c6e0883cf49c012342")
    }

    @Test func aRealRequestCarriesTheSignatureOfItsOwnParameters() throws {
        let api = LastFMAPI(config: testConfig, transport: MockLastFM())
        let request = api.request(method: "track.love", ["artist": "Sigur Rós", "track": "Hoppípolla"], session: "sk1")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            fields[String(parts[0])] = String(parts[1]).removingPercentEncoding
        }
        #expect(fields["format"] == "json" && fields["sk"] == "sk1" && fields["api_key"] == "key123")
        #expect(fields["artist"] == "Sigur Rós")
        var signed = fields
        signed["format"] = nil
        let claimed = try #require(signed["api_sig"])
        signed["api_sig"] = nil
        #expect(claimed == LastFMSignature.signature(for: signed, secret: "secret456"))
        #expect(request.httpMethod == "POST" && !body.contains("secret456"))
    }

    @Test func formEncodingEscapesWhatWouldBreakAForm() {
        #expect(LastFMAPI.formEncoded(["a": "x&y=z+ w", "b[0]": "é"]) == "a=x%26y%3Dz%2B%20w&b%5B0%5D=%C3%A9")
    }

    @Test func placeholderAndMissingKeysMeanNoLastFM() {
        #expect(LastFMConfig.fromBuild(apiKey: nil, secret: "s") == nil)
        #expect(LastFMConfig.fromBuild(apiKey: "", secret: "s") == nil)
        #expect(LastFMConfig.fromBuild(apiKey: "$(LASTFM_API_KEY)", secret: "$(LASTFM_API_SECRET)") == nil)
        #expect(LastFMConfig.fromBuild(apiKey: "YOUR_API_KEY", secret: "YOUR_SHARED_SECRET") == nil)
        #expect(LastFMConfig.fromBuild(apiKey: "abc", secret: "def") == LastFMConfig(apiKey: "abc", secret: "def"))
    }
}
