// Vespertine: unencrypted, linear MLP titles in DVD-Audio images and AUDIO_TS folders.
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension DVDVideoVolume {
    /// Folder tracks refer to their small ATS IFO. The AOBs can be many gigabytes.
    package static func audioSet(_ url: URL) -> Int? {
        let name = url.lastPathComponent.uppercased()
        guard name.count == 12, name.hasPrefix("ATS_"), name.hasSuffix("_0.IFO"),
              let set = Int(name.dropFirst(4).prefix(2)), (1...99).contains(set) else { return nil }
        return set
    }

    package static func groupedAudioParts(_ url: URL) -> Set<URL> {
        guard let set = audioSet(url), let volume = try? openAudioFolder(url), !volume.audioTitles().isEmpty else { return [] }
        return Set(volume.audioObjects(set).map(\.url))
    }

    static func openAudioFolder(_ url: URL) throws -> DVDVideoVolume {
        guard let set = audioSet(url) else { throw DVDVideoError.notDVDVideo }
        let folder = url.deletingLastPathComponent()
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        var files: [String: [Extent]] = [:]
        for file in items {
            let name = file.lastPathComponent.uppercased()
            guard name.hasPrefix(String(format: "ATS_%02d_", set)), name.hasSuffix(".AOB") || name.hasSuffix(".IFO"),
                  let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize, size > 0 else { continue }
            files[name] = [Extent(url: file, offset: 0, length: UInt64(size))]
        }
        return DVDVideoVolume(url: url, isImage: false, files: files, hasDVDAudio: true)
    }

    /// A single AOB may contain the end of one mix and the start of a different
    /// sample rate and layout. ATS title sector pointers are relative to part one.
    func audioTitles() -> [DVDStreamRef] {
        var result: [DVDStreamRef] = []
        for set in 1...99 where files[String(format: "ATS_%02d_1.AOB", set)] != nil {
            let spans = audioObjects(set)
            let sectors = spans.reduce(0) { $0 + Int($1.length / 2048) }
            guard sectors > 0 else { continue }
            let name = String(format: "ATS_%02d_0.IFO", set)
            if let data = try? contents(of: name, limit: 1 << 20), let ranges = Self.linearTitles(data, sectors: sectors) {
                result += ranges.map { DVDStreamRef(audioTitleSet: set, sectors: $0) }
            } else if isImage {
                // Some images carry only the media. Folder scans can fall back to the individual files.
                result.append(DVDStreamRef(audioTitleSet: set, sectors: 0...(sectors - 1)))
            }
        }
        return result
    }

    /// The title index and cell pointers are big endian. Verify each table against the declared
    /// byte extent before using it and reject sector addresses outside this set.
    static func linearTitles(_ data: [UInt8], sectors: Int) -> [ClosedRange<Int>]? {
        guard data.count >= 2056, data.starts(with: "DVDAUDIO-ATS".utf8) else { return nil }
        func word(_ i: Int) -> Int { Int(data[i]) << 8 | Int(data[i + 1]) }
        func long(_ i: Int) -> Int { word(i) << 16 | word(i + 2) }
        let count = word(2048), end = 2049 + long(2052)
        guard (1...99).contains(count), end <= data.count, 2056 + count * 8 <= end else { return nil }
        var ranges: [ClosedRange<Int>] = []
        for index in 0..<count {
            let title = 2048 + long(2060 + index * 8)
            guard title >= 2056 + count * 8, title + 16 <= end else { return nil }
            let cells = Int(data[title + 3]), table = title + word(title + 12)
            guard cells > 0, table >= title + 16, table + cells * 12 <= end else { return nil }
            // Track entries with a fresh clock must open independently. FFmpeg
            // otherwise reports only the final program's duration and seeks into
            // the wrong mix. Keep seamless cells together across AOB boundaries.
            let tracks = Int(data[title + 2]), times = title + word(title + 10)
            var restart = Set<Int>()
            if tracks > 0 {
                guard times >= title + 16, times + tracks * 20 <= table else { return nil }
                for track in 0..<tracks {
                    let at = times + track * 20
                    let cell = Int(data[at + 4]) - 1
                    guard (0..<cells).contains(cell) else { return nil }
                    if cell > 0, data[at] & 0x40 != 0 { restart.insert(cell) }
                }
            }
            var start = long(table + 4)
            var last = start - 1
            for cell in 0..<cells {
                let p = table + 12 * cell
                let first = long(p + 4), final = long(p + 8)
                guard first == last + 1, first <= final, final < sectors else { return nil }
                if restart.contains(cell) {
                    if !ranges.contains(start...last) { ranges.append(start...last) }
                    start = first
                }
                last = final
            }
            // A short repeated cell can be referenced again by a navigation title.
            if ranges.contains(where: { $0.contains(start) && $0.contains(last) }) { continue }
            ranges.append(start...last)
        }
        return ranges
    }

    func objects(for ref: DVDStreamRef) -> [Extent] {
        guard ref.isAudioTitle, ref.firstSector >= 0, ref.firstSector <= ref.lastSector, ref.lastSector <= Int(UInt32.max) else { return [] }
        var cursor = 0
        var spans: [Extent] = []
        let wanted = ref.firstSector..<(ref.lastSector + 1)
        for part in audioObjects(ref.titleSet) {
            let end = cursor + Int(part.length / 2048)
            let portion = wanted.clamped(to: cursor..<end)
            if !portion.isEmpty {
                spans.append(Extent(url: part.url, offset: part.offset + UInt64(portion.lowerBound - cursor) * 2048,
                                    length: UInt64(portion.count) * 2048))
            }
            cursor = end
        }
        return cursor > ref.lastSector ? spans : []
    }
}
