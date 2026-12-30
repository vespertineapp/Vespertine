// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// BS.2088-2 CHNA records, restricted to a single complete BS.2094-2 common
/// DirectSpeakers pack. No object, matrix, alternative programme or XML evaluation.
enum CHNASpeakerMap {
    private static let speakers: [Int: SpeakerRole] = [
        1: .frontLeft, 2: .frontRight, 3: .center, 4: .lfe, 5: .sideLeft, 6: .sideRight,
        9: .backCenter, 10: .sideLeft, 11: .sideRight, 28: .backLeft, 29: .backRight,
        13: .topFrontLeft, 15: .topFrontRight, 16: .topBackLeft, 18: .topBackRight,
        19: .topMiddleLeft, 20: .topMiddleRight, 34: .topFrontLeft, 35: .topFrontRight,
        30: .topBackLeft, 31: .topBackRight
    ]
    private static let packs: [Int: Set<Int>] = [
        0x02: [1, 2], 0x0a: [1, 2, 3], 0x0b: [1, 2, 3, 9],
        0x0c: [1, 2, 3, 5, 6], 0x03: [1, 2, 3, 4, 5, 6], 0x0d: [1, 2, 3, 4, 5, 6, 9],
        0x1b: [1, 2, 3, 10, 11, 28, 29], 0x0f: [1, 2, 3, 4, 10, 11, 28, 29],
        0x1c: [1, 2, 3, 5, 6, 13, 15], 0x04: [1, 2, 3, 4, 5, 6, 13, 15],
        0x1d: [1, 2, 3, 5, 6, 19, 20], 0x13: [1, 2, 3, 4, 5, 6, 19, 20],
        0x16: [1, 2, 3, 4, 10, 11, 28, 29, 19, 20],
        0x1e: [1, 2, 3, 5, 6, 13, 15, 16, 18], 0x05: [1, 2, 3, 4, 5, 6, 13, 15, 16, 18],
        0x1f: [1, 2, 3, 10, 11, 28, 29, 34, 35, 30, 31],
        0x17: [1, 2, 3, 4, 10, 11, 28, 29, 34, 35, 30, 31],
        0x20: [1, 2, 5, 6, 13, 15, 16, 18]
    ]

    static func roles(_ map: Data, channels: Int) -> [SpeakerRole]? {
        func word(_ i: Int) -> Int { Int(map[i]) | (Int(map[i + 1]) << 8) }
        func ascii(_ i: Int, _ n: Int) -> String {
            String(decoding: map[i..<(i + n)], as: UTF8.self)
        }
        func hex(_ i: Int, _ n: Int) -> Int? {
            guard map[i..<(i + n)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            else { return nil }
            return Int(ascii(i, n), radix: 16)
        }
        guard (2...12).contains(channels), map.count >= 4 + channels * 40,
              (map.count - 4).isMultiple(of: 40), word(0) == channels, word(2) == channels,
              map.dropFirst(4 + channels * 40).allSatisfy({ $0 == 0 }) else { return nil }
        var ids = [Int](repeating: 0, count: channels)
        var uids = Set<Int>()
        var pack: Int?
        for i in 0..<channels {
            let p = 4 + 40 * i
            let track = word(p) - 1
            guard ids.indices.contains(track), ids[track] == 0,
                  ascii(p + 2, 4) == "ATU_", let uid = hex(p + 6, 8), uid != 0, uids.insert(uid).inserted,
                  (ascii(p + 14, 7) == "AC_0001" && ascii(p + 25, 3) == "_00")
                    || (ascii(p + 14, 7) == "AT_0001" && ascii(p + 25, 3) == "_01"),
                  let id = hex(p + 21, 4), speakers[id] != nil,
                  ascii(p + 28, 7) == "AP_0001", let code = hex(p + 35, 4),
                  pack == nil || pack == code, map[p + 39] == 0 else { return nil }
            ids[track] = id
            pack = code
        }
        guard let pack, let required = packs[pack], required.count == channels, Set(ids) == required else { return nil }
        return ids.compactMap { speakers[$0] }
    }
}
