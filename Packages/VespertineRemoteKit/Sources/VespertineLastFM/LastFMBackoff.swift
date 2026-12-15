//
// Vespertine: how long to wait before sending again after a failure.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation

public enum LastFMBackoff {
    /// After `failures` failures in a row (1 for the first): 30 s, 1 min, 2 min… up to an hour. Too many calls (29) and an
    /// application the service turned away start at 5 minutes and 1 hour.
    public static func delay(failures: Int, action: LastFMError.Action = .retry) -> TimeInterval {
        let steps = max(0, failures - 1)
        switch action {
        case .backOff: return min(300 * pow(2, Double(steps)), 3600)
        case .applicationRejected: return 3600
        default: return min(30 * pow(2, Double(min(steps, 10))), 3600)
        }
    }
}
