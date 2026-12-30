// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// oadec's synthetic Atmos scene (`authored-scene.mlp`) was encoded with Dolby Encoding Engine and has no
/// redistribution terms of its own, so it is not in this repository. `scripts/fetch-truehd-scene.sh` downloads the
/// pinned upstream file and checks its digest; `VESPERTINE_TRUEHD_SCENE` names it. Without it the object tests skip.
enum TrueHDScene {
    static let sha256 = "d782d604093578e8c73a190e37ef7a6f7a4b5b7421cfaa274f9bfd406b026061"

    static let url: URL? = {
        guard let path = ProcessInfo.processInfo.environment["VESPERTINE_TRUEHD_SCENE"], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url), data.count == 546_456 else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == sha256 ? url : nil
    }()

    static var available: Bool { url != nil }
}
