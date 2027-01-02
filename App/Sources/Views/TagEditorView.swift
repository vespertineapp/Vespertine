//
// Vespertine: rich metadata editing (single and batch), MusicBrainz lookup, smart playlist rules.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import VespertineAudio
import VespertineLibrary
import GRDB
import SwiftUI
import UniformTypeIdentifiers

/// The inspector removes the editor when another tab opens. Keep unfinished drafts in
/// recency order, keyed by the whole selection so a batch never becomes a single-song edit.
final class TagEditorDrafts {
    private var recent: [(ids: Set<Int64>, draft: TagEditorDraft)] = []
    private(set) var pruning: Task<Void, Never>?

    func draft(for ids: Set<Int64>) -> TagEditorDraft {
        recent.removeAll { !$0.draft.hasEdits && !$0.draft.saving }
        let draft: TagEditorDraft
        if let index = recent.firstIndex(where: { $0.ids == ids }) {
            draft = recent.remove(at: index).draft
        } else {
            draft = TagEditorDraft()
        }
        recent.append((ids, draft))
        // A save still owns its draft until the write finishes.
        while recent.count > 20, let oldest = recent.dropLast().firstIndex(where: { !$0.draft.saving }) {
            recent.remove(at: oldest)
        }
        return draft
    }

    /// These songs have edits that aren't saved yet, or a save still running.
    func isPending(for ids: Set<Int64>) -> Bool {
        recent.contains { $0.ids == ids && ($0.draft.hasEdits || $0.draft.saving) }
    }

    func prune(in database: LibraryDatabase) {
        pruning?.cancel()
        let selections = recent.map(\.ids)
        guard !selections.isEmpty else { return }
        pruning = Task { [weak self] in
            // Query IDs only, including hidden sources. Chunk large selections for SQLite.
            let deleted = try? await database.writer.read { db in
                let ids = Array(selections.reduce(into: Set<Int64>()) { $0.formUnion($1) })
                var missing = Set(ids)
                for start in stride(from: 0, to: ids.count, by: 900) {
                    try Task.checkCancellation()
                    let chunk = ids[start..<min(start + 900, ids.count)]
                    missing.subtract(try Track.filter(keys: chunk).select(Column("id"), as: Int64.self).fetchAll(db))
                }
                return missing
            }
            guard !Task.isCancelled, let deleted, !deleted.isEmpty else { return }
            self?.recent.removeAll { !$0.ids.isDisjoint(with: deleted) }
        }
    }
}

@Observable
final class TagEditorDraft {
    private(set) var values: [TagField: String] = [:]
    private var loaded: [TagField: String] = [:]
    private enum Original: Equatable {
        case shared(String)
        case mixed([Int64: String])
    }
    private var originals: [TagField: Original] = [:]
    var edited: Set<TagField> { Set(originals.keys) }
    var custom: [TagEditorView.CustomTag] = []
    private var loadedCustom: [TagEditorView.CustomTag] = []
    var artwork: TagEdit.ArtworkChange?
    private var artworkKeys: [Int64: String] = [:]
    var saving = false
    var status: String?

    // Preserve a partially typed row, but not an accidental tap on "+".
    var hasEdits: Bool {
        !edited.isEmpty || artwork != nil || custom.contains { row in
            (!row.key.isEmpty || !row.value.isEmpty) && !loadedCustom.contains(row)
        }
    }

    var canSave: Bool {
        !edited.isEmpty || artwork != nil || custom.contains { $0.value != ($0.original ?? "") && !$0.key.isEmpty }
    }

    func set(_ field: TagField, to value: String, tracks: [Track] = []) {
        values[field] = value
        if loaded[field] == value {
            originals[field] = nil
        } else if originals[field] == nil {
            originals[field] = Self.original(field, shared: loaded, tracks: tracks)
        }
    }

    private static func original(_ field: TagField, shared: [TagField: String], tracks: [Track]) -> Original {
        if let value = shared[field] { return .shared(value) }
        // Two different batches of values can both display as "Mixed".
        var result: [Int64: String] = [:]
        for track in tracks {
            if let id = track.id { result[id] = field.value(in: track) ?? "" }
        }
        return .mixed(result)
    }

    func clearEdits() {
        originals = [:]
        artwork = nil
        custom = loadedCustom
    }

    func discard() {
        clearEdits()
        values = loaded
        status = nil
    }

    func refresh(shared: [TagField: String], rows: [TagEditorView.CustomTag],
                 tracks: [Track] = [], artworkKeys: [Int64: String] = [:]) {
        for (field, baseline) in originals {
            if values[field] == shared[field] || baseline != Self.original(field, shared: shared, tracks: tracks) {
                originals[field] = nil
            }
        }
        loaded = shared
        for field in TagField.allCases where originals[field] == nil { values[field] = shared[field] }
        if self.artworkKeys != artworkKeys { artwork = nil }
        self.artworkKeys = artworkKeys
        refreshCustom(rows)
    }

    private func refreshCustom(_ rows: [TagEditorView.CustomTag]) {
        // Match by key, including a newly typed key that another editor has since added.
        let previous = Dictionary(uniqueKeysWithValues: loadedCustom.map { ($0.key, $0) })
        let rows = rows.map { row in
            var row = row
            if let old = previous[row.key] { row.id = old.id }
            return row
        }
        var merged = rows
        for row in custom where !loadedCustom.contains(row) && (!row.key.isEmpty || !row.value.isEmpty) {
            let original = loadedCustom.first { $0.id == row.id }
            let key = row.key.uppercased()
            let before = previous[key]
            let now = rows.first { $0.key == key }
            guard before?.original == now?.original, before?.mixed == now?.mixed else { continue }
            if let original {
                guard let index = rows.firstIndex(where: { $0.key == original.key }),
                      rows[index].original == original.original, rows[index].mixed == original.mixed else { continue }
                merged[index] = row
            } else {
                merged.append(row)
            }
        }
        loadedCustom = rows
        custom = merged
    }
}

struct TagEditorView: View {
    @Environment(AppModel.self) private var model

    @State private var editor = TagEditor()
    @State private var showArtworkPicker = false
    @FocusState private var typing: Bool
    private var tracks: [Track] { editor.tracks }
    private var draft: TagEditorDraft { editor.draft }
    private var mixed: Set<TagField> { editor.mixed.subtracting(draft.edited) }

    nonisolated struct CustomTag: Identifiable, Hashable, Sendable {
        var id = UUID()
        var key: String
        var value: String
        var original: String?
        var mixed: [Int64: String]?
    }

    private static let mainFields: [TagField] = [.title, .artist, .album, .albumArtist, .composer, .genre, .releaseDate, .label]
    private static let sortFields: [TagField] = [.titleSort, .artistSort, .albumSort, .albumArtistSort]

    var body: some View {
        let ids = model.detailsTrackIDs
        VStack(spacing: 0) {
            if tracks.isEmpty || editor.loadedIDs != ids {
                Text("Select one or more tracks to view and edit their tags.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.text3).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.playingDetailsOverride != nil || (!model.selectedTrackIDs.isEmpty && ids != model.selectedTrackIDs) {
                            HStack(spacing: 6) {
                                if ids == model.player.current?.track.id.map({ [$0] }) {
                                    Text("Playing song").foregroundStyle(Palette.text2)
                                    Text(verbatim: "·").foregroundStyle(Palette.text3)
                                }
                                Button("Show Selection") { model.showSelection() }
                                    .buttonStyle(.plain).foregroundStyle(Palette.brass)
                            }
                            .font(Typeface.ui(11.5)).padding(.bottom, 8)
                        }
                        header
                        musicBrainzRow.padding(.vertical, 14)
                        ForEach(Self.mainFields, id: \.self) { field($0) }
                        pairRow("Track", .trackNumber, .trackTotal)
                        pairRow("Disc", .discNumber, .discTotal)
                        DisclosureGroup("More") {
                            VStack(spacing: 0) {
                                field(.grouping)
                                field(.comment)
                                field(.isrc)
                                field(.bpm)
                                ForEach(Self.sortFields, id: \.self) { field($0) }
                                field(.musicBrainzReleaseID)
                                field(.musicBrainzRecordingID)
                            }
                            .padding(.top, 8)
                        }
                        .font(Typeface.ui(12)).foregroundStyle(Palette.text2)
                        .padding(.vertical, 6)
                        if tracks.count == 1 { lyrics }
                        customTags
                        technical
                    }
                    .padding(20)
                }
                .scrollContentBackground(.hidden)
                .disabled(draft.saving)
                footer
            }
        }
        .onChange(of: typing || showArtworkPicker) { _, editing in model.editingDetails = editing }
        .onDisappear { model.editingDetails = false }
        // Cheap to compare on every update, unlike the sorted list of a large selection.
        .task(id: [ids.hashValue, ids.count, model.library.revision]) { await editor.load(in: model) }
        .fileImporter(isPresented: $showArtworkPicker, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result, let data = try? Data(contentsOf: url) { draft.artwork = .replace(data) }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 14) {
            artworkWell
            VStack(alignment: .leading, spacing: 3) {
                (tracks.count == 1 ? Text(tracks[0].title) : Text("\(tracks.count) tracks selected"))
                    .font(Typeface.mono(11)).foregroundStyle(Palette.text).lineLimit(2)
                Text(formatLine).font(Typeface.ui(11.5)).foregroundStyle(Palette.text2)
                if !mixed.isEmpty { Text("Mixed values shown in italics").font(Typeface.ui(11.5)).foregroundStyle(Palette.text3) }
                HStack(spacing: 6) {
                    Button("Choose…") { showArtworkPicker = true }.buttonStyle(QuietButtonStyle(compact: true))
                    Button("Remove") { draft.artwork = .remove }.buttonStyle(QuietButtonStyle(compact: true))
                }
                .padding(.top, 4)
            }
        }
    }

    private var artworkWell: some View {
        ZStack {
            switch draft.artwork {
            case .replace(let data):
                if let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                }
            case .remove:
                Palette.surface.overlay(Image(systemName: "photo").foregroundStyle(Palette.text3))
            case nil:
                ArtworkView(key: commonArtworkKey, size: 160, cornerRadius: 5)
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(draft.artwork == nil ? Palette.hairlineStrong : Palette.brass, lineWidth: 1))
        .dropDestination(for: Data.self) { items, _ in
            guard let data = items.first, NSImage(data: data) != nil else { return false }
            draft.artwork = .replace(data)
            return true
        }
        .help("Drop an image to replace the front cover")
    }

    private var musicBrainzRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                (tracks.first?.musicBrainzReleaseID != nil ? Text("Linked to MusicBrainz") : Text("Look up on MusicBrainz"))
                    .font(Typeface.ui(12)).foregroundStyle(Palette.text)
                Text("Correct tags and fetch cover art from the open music database")
                    .font(Typeface.ui(11)).foregroundStyle(Palette.text3)
            }
            Spacer()
            Button(tracks.first?.musicBrainzReleaseID != nil ? String(localized: "Review") : String(localized: "Search")) { model.lookupTracks = tracks }
                .buttonStyle(QuietButtonStyle(compact: true))
        }
        .padding(10)
        .background(Palette.brass.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.brass.opacity(0.22)))
    }

    private func field(_ f: TagField) -> some View {
        HStack(spacing: 10) {
            Text(f.label).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3).frame(width: 92, alignment: .trailing)
                .accessibilityHidden(true)
            input(f)
        }
        .padding(.bottom, 7)
    }

    private func pairRow(_ label: LocalizedStringKey, _ a: TagField, _ b: TagField) -> some View {
        HStack(spacing: 10) {
            Text(label).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3).frame(width: 92, alignment: .trailing)
                .accessibilityHidden(true)
            input(a)
            Text("of", comment: "Between two numbers in the tag editor: Track 3 of 12").font(Typeface.ui(11.5)).foregroundStyle(Palette.text3).fixedSize().accessibilityHidden(true)
            input(b)
        }
        .padding(.bottom, 7)
    }

    private func input(_ f: TagField) -> some View {
        let isMixed = mixed.contains(f)
        let mixedNote = String(localized: "Mixed", comment: "Placeholder: the selected tracks have different values for this tag")
        return TextField("", text: Binding(
            get: { draft.values[f] ?? "" },
            set: { editor.set(f, to: $0) }))
            .focused($typing)
            .textFieldStyle(.plain)
            .font(Typeface.ui(12.5))
            .foregroundStyle(Palette.text)
            // Drawn here rather than as the field's placeholder, so a long translation in a narrow field (Track and
            // Disc numbers) shrinks to fit instead of being cut off. A mixed field is empty until you type.
            .overlay(alignment: .leading) {
                if isMixed {
                    Text(mixedNote).font(Typeface.ui(12.5).italic()).foregroundStyle(Palette.text3)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(draft.edited.contains(f) ? Palette.brass.opacity(0.6) : Palette.hairline))
            .accessibilityLabel(f.label)   // "Track Total" for the second of "Track … of …"
            .accessibilityHint(isMixed ? mixedNote : "")
    }

    private var lyrics: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: String(localized: "Lyrics"))
            TextEditor(text: Binding(get: { draft.values[.lyrics] ?? "" }, set: { editor.set(.lyrics, to: $0) }))
                .focused($typing)
                .font(Typeface.ui(12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 80, maxHeight: 180)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(draft.edited.contains(.lyrics) ? Palette.brass.opacity(0.6) : Palette.hairline))
                .accessibilityLabel("Lyrics")
        }
        .padding(.top, 10)
    }

    private var customTags: some View {
        @Bindable var draft = editor.draft
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: String(localized: "Custom tags"))
                Spacer()
                Button { draft.custom.append(CustomTag(key: "", value: "", original: nil)) } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain).foregroundStyle(Palette.text2)
                    .accessibilityLabel("Add custom tag")
            }
            // The key column is at least as wide as the longest key (up to about half the row), so keys such as
            // MUSICBRAINZ_ALBUMARTISTID aren't cut off; short keys keep the even split.
            let longestKey = draft.custom.map(\.key).max { $0.count < $1.count } ?? ""
            ForEach($draft.custom) { $tag in
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        Text(verbatim: longestKey).font(Typeface.mono(11)).hidden().fixedSize()
                            .padding(.horizontal, 4)
                            .frame(maxWidth: 190, alignment: .leading)
                        Text("KEY").font(Typeface.mono(11)).hidden().fixedSize()
                        TextField("KEY", text: $tag.key).focused($typing).font(Typeface.mono(11))
                    }
                    Text("=").foregroundStyle(Palette.text3)
                    TextField("value", text: $tag.value).focused($typing).font(Typeface.mono(11))
                    Button { tag.value = ""; tag.key = tag.key.isEmpty ? "" : tag.key } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Palette.text3).help("Clear value (removes the tag on save)")
                        .accessibilityLabel("Clear value")
                }
                .textFieldStyle(.plain)
                .padding(.horizontal, 8).frame(height: 26)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.top, 14)
    }

    private var technical: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: String(localized: "File", comment: "Section header: technical details of the file"))
            if tracks.count == 1, let t = tracks.first {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    row("Format", t.formatSummary)
                    row("Channels", "\(t.channels)")
                    row("Duration", t.duration.clock)
                    if let b = t.bitrate { row("Bitrate", String(localized: "\(Int(b)) kbps")) }
                    row("Size", t.fileSize.byteString)
                    if let g = t.rgTrackGain { row("ReplayGain", replayGainLine(track: g, album: t.rgAlbumGain)) }
                    if let area = t.sacdArea {
                        row("SACD", area == .stereo ? String(localized: "Stereo area of a disc image; edits stay in the library")
                                                    : String(localized: "Multichannel area of a disc image; edits stay in the library"))
                    }
                    else if t.dvdStream != nil {
                        row("DVD", String(localized: "DVD-Video LPCM track; edits stay in the library"))
                    }
                    else if t.cueStartFrame != nil { row("CUE", String(localized: "Virtual track; edits stay in the library")) }
                    row("Plays", t.playCount.formatted())
                }
                Text(model.library.displayPath(t.filePath)).font(Typeface.mono(10)).foregroundStyle(Palette.text3).textSelection(.enabled).lineLimit(3)
            } else {
                Text("\(tracks.count) files · \(tracks.reduce(Int64(0)) { $0 + $1.fileSize }.byteString)")
                    .font(Typeface.mono(11)).foregroundStyle(Palette.text2)
            }
        }
        .padding(.top, 16)
    }

    /// "track +1.23 dB · album −0.45 dB", in the user's number format.
    private func replayGainLine(track: Double, album: Double?) -> String {
        let style: FloatingPointFormatStyle<Double> = .number.precision(.fractionLength(2)).sign(strategy: .always())
        let trackGain = track.formatted(style)
        guard let album else { return String(localized: "track \(trackGain) dB", comment: "ReplayGain track gain") }
        return String(localized: "track \(trackGain) dB · album \(album.formatted(style)) dB", comment: "ReplayGain track and album gain")
    }

    private func row(_ k: LocalizedStringKey, _ v: String) -> some View {
        GridRow {
            Text(k).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3)
            Text(v).font(Typeface.mono(11)).foregroundStyle(Palette.text2)
        }
    }

    private var footer: some View {
        // The note sits beside the buttons when it fits on one line, and above them when it doesn't (most languages).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                footerText.lineLimit(1)
                Spacer()
                footerButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                footerText.fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Spacer()
                    footerButtons
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .overlay(alignment: .top) { Hairline() }
    }

    private var footerText: some View {
        Text(draft.status ?? footerNote).font(Typeface.ui(11)).foregroundStyle(Palette.text3)
    }

    @ViewBuilder private var footerButtons: some View {
        Button("Revert") { editor.revert(in: model) }.buttonStyle(QuietButtonStyle(compact: true)).disabled(draft.saving).fixedSize()
            .help(draft.hasEdits ? String(localized: "Discard unsaved changes") : String(localized: "Restore the tags from before the last save"))
        Button(draft.saving ? String(localized: "Saving…") : String(localized: "Save")) { editor.save(in: model) }.buttonStyle(BrassButtonStyle()).disabled(!draft.canSave || draft.saving).fixedSize()
            .keyboardShortcut("s", modifiers: .command)
    }

    // MARK: Logic

    private var formatLine: String {
        let formats = Set(tracks.map(\.formatSummary))
        return formats.count == 1 ? formats.first! : String(localized: "\(formats.count) formats")
    }

    private var commonArtworkKey: String? {
        let keys = Set(tracks.map(\.artworkKey))
        return keys.count == 1 ? keys.first! : tracks.first?.artworkKey
    }

    private var footerNote: String {
        let files = Set(tracks.filter { $0.cueStartFrame == nil }.map(\.filePath)).count
        if editor.readOnlyFiles { return String(localized: "Read-only location · saved in Vespertine's library; the files aren't changed") }
        // Only CUE or disc-image tracks selected: their tags live in the library alone, so no file is written.
        if files == 0 { return String(localized: "Saved in Vespertine's library; the files aren't changed") }
        let kind = Self.tagFormat(codec: Set(tracks.map(\.codec)).first ?? "")
        return String(localized: "Writes \(kind) to \(files) files · backup retained for undo", comment: "First value: the tag format, e.g. ID3v2 tags")
    }

    /// The kind of tags a file of `codec` holds, as the footer names it.
    nonisolated static func tagFormat(codec: String) -> String {
        switch codec {
        case "FLAC", "Vorbis", "Opus": String(localized: "Vorbis comments")
        case "MP3", "AIFF", "WAV", "DSF": String(localized: "ID3v2 tags")
        // xHE-AAC: an MP4 file like any AAC one (the name apart is for network players).
        case "ALAC", "AAC", "xHE-AAC": String(localized: "MP4 atoms")
        case "APE", "WavPack", "Musepack": String(localized: "APEv2 tags")
        default: String(localized: "tags", comment: "Generic name for the metadata written to a file, as in: Writes tags to 3 files")
        }
    }
}

/// A pane owns its loaded tracks. Drafts and in-flight saves survive the pane being replaced.
@Observable
final class TagEditor {
    private(set) var tracks: [Track] = []
    private(set) var loadedIDs: Set<Int64>?
    private(set) var draft = TagEditorDraft()
    private(set) var mixed: Set<TagField> = []
    private(set) var readOnlyFiles = false

    func set(_ field: TagField, to value: String) {
        draft.set(field, to: value, tracks: tracks)
    }

    func load(in model: AppModel) async {
        let ids = model.detailsTrackIDs
        guard let loaded = await Self.latestSummary(ids, in: model.library), ids == model.detailsTrackIDs else { return }
        tracks = loaded.tracks
        if tracks.isEmpty, ids != model.selectedTrackIDs { model.showSelection() }
        if ids != loadedIDs {
            loadedIDs = ids
            draft = model.library.tagEditorDrafts.draft(for: ids)
            checkWritable(in: model)
        }
        loaded.refresh(draft)
        mixed = Set(TagField.allCases).subtracting(loaded.shared.keys)
    }

    /// A selection's songs in disc and track order, the value of each tag they all share (a tag missing from the map
    /// differs between them), and their custom tag rows.
    private nonisolated struct Summary: Sendable {
        var tracks: [Track]
        var shared: [TagField: String]
        var custom: [TagEditorView.CustomTag]
        var artworkKeys: [Int64: String]

        @MainActor func refresh(_ draft: TagEditorDraft) {
            draft.refresh(shared: shared, rows: custom, tracks: tracks, artworkKeys: artworkKeys)
        }
    }

    // A rescan or another save can finish while the database read is in flight.
    private static func latestSummary(_ ids: Set<Int64>, in library: LibraryStore) async -> Summary? {
        while !Task.isCancelled {
            let revision = library.revision
            let result = await summary(ids, in: library.database)
            if Task.isCancelled { return nil }
            if revision == library.revision { return result }
        }
        return nil
    }

    // Off the main thread: ⌘A on a whole library selects thousands of songs.
    @concurrent private nonisolated static func summary(_ ids: Set<Int64>, in database: LibraryDatabase) async -> Summary {
        let tracks = ((try? database.tracks(ids: Array(ids))) ?? [])
            .sorted { ($0.discNumber ?? 0, $0.trackNumber ?? 0) < ($1.discNumber ?? 0, $1.trackNumber ?? 0) }
        var shared: [TagField: String] = [:]
        if let first = tracks.first {
            for f in TagField.allCases {
                let value = f.value(in: first) ?? ""
                if tracks.allSatisfy({ (f.value(in: $0) ?? "") == value }) { shared[f] = value }
            }
        }
        var artworkKeys: [Int64: String] = [:]
        for track in tracks {
            if let id = track.id { artworkKeys[id] = track.artworkKey }
        }
        return Summary(tracks: tracks, shared: shared, custom: customTagRows(tracks), artworkKeys: artworkKeys)
    }

    /// One file answers for the lot: they share a source, and each check is a round trip on a share. A share added
    /// read-only needs no check; otherwise the file is asked on a GCD thread, and one that doesn't answer in time
    /// (a dead share) counts as read-only.
    private func checkWritable(in model: AppModel) {
        guard let first = tracks.first(where: { $0.cueStartFrame == nil }) else { readOnlyFiles = false; return }
        if first.sourceId.map(TagWriter.readOnlyShares(model.library.sources).contains) == true { readOnlyFiles = true; return }
        readOnlyFiles = false
        let url = first.fileURL, selection = loadedIDs
        Task {
            let writable = await NetworkVolume.blocking(timeout: 5, otherwise: false) { TagWriter.isWritable(url) }
            guard loadedIDs == selection else { return }
            readOnlyFiles = !writable
        }
    }

    private nonisolated static func customTagRows(_ tracks: [Track]) -> [TagEditorView.CustomTag] {
        let keys = Set(tracks.flatMap { $0.extraTags.keys }).subtracting(["LABEL", "ORGANIZATION", "PUBLISHER"]).sorted()
        return keys.map { key in
            let values = Set(tracks.map { $0.extraTags[key] ?? "" })
            if values.count == 1 {
                return TagEditorView.CustomTag(key: key, value: values.first!, original: values.first)
            }
            var mixed: [Int64: String] = [:]
            for track in tracks {
                if let id = track.id { mixed[id] = track.extraTags[key] }
            }
            return TagEditorView.CustomTag(key: key, value: "", original: nil, mixed: mixed)
        }
    }

    @discardableResult
    func save(in model: AppModel) -> Task<Void, Never>? {
        guard let ids = loadedIDs, ids == model.detailsTrackIDs, draft.canSave, !draft.saving else { return nil }
        // Keep the target fixed, even if another pane opens before the database answers.
        let draft = self.draft
        draft.saving = true
        return Task {
            defer { draft.saving = false }
            guard let latest = await Self.latestSummary(ids, in: model.library), latest.tracks.count == ids.count else { return }
            latest.refresh(draft)
            guard draft.canSave else { return }
            var fields: [TagField: String?] = [:]
            for f in draft.edited { fields.updateValue(draft.values[f].flatMap { $0.isEmpty ? nil : $0 }, forKey: f) }
            var customEdits: [String: String?] = [:]
            for tag in draft.custom where !tag.key.isEmpty && tag.value != (tag.original ?? "") {
                customEdits.updateValue(tag.value.isEmpty ? nil : tag.value, forKey: tag.key)
            }
            let edit = TagEdit(fields: fields, custom: customEdits, artwork: draft.artwork)
            let result = await model.library.apply(edit, to: latest.tracks)
            if let result {
                // Only CUE or disc-image tracks: no file was written, so "Saved 0 files" would say nothing true.
                var parts: [String] = result.written == 0 && result.databaseOnly > 0 ? [] : [String(localized: "Saved \(result.written) files")]
                if result.databaseOnly > 0 { parts.append(String(localized: "\(result.databaseOnly) CUE tracks in library")) }
                if !result.failures.isEmpty { parts.append(String(localized: "\(result.failures.count) failed: \(result.failures[0].message)")) }
                draft.status = parts.joined(separator: " · ")
            }
            // Saved: the reload the save brings shows what was written. A failure keeps the draft to try again.
            if let result, result.failures.isEmpty { draft.clearEdits() }
        }
    }

    @discardableResult
    func revert(in model: AppModel) -> Task<Void, Never>? {
        guard loadedIDs == model.detailsTrackIDs, !draft.saving else { return nil }
        if draft.hasEdits {
            // Discard immediately even if the pane closes before the fresh values arrive.
            let discarded = draft
            discarded.discard()
            return Task {
                guard self.draft === discarded, loadedIDs == model.detailsTrackIDs else { return }
                await load(in: model)
            }
        }
        let targets = tracks
        let draft = self.draft
        return Task {
            let restored = await model.library.revert(targets)
            draft.status = String(localized: "Restored previous tags for \(restored) tracks")
        }
    }
}

// MARK: - MusicBrainz

struct MusicBrainzSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]

    @State private var artist = ""
    @State private var album = ""
    @State private var results: [MBReleaseSummary] = []
    @State private var selected: MBReleaseSummary.ID?
    @State private var release: MBRelease?
    @State private var cover: Data?
    @State private var useCover = true
    @State private var busy = false
    @State private var progress: Int?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MusicBrainz Lookup").font(Typeface.serif(22))
            HStack {
                TextField("Artist", text: $artist)
                TextField("Album", text: $album)
                Button("Search") { search() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .textFieldStyle(.roundedBorder)
            HStack(alignment: .top, spacing: 16) {
                List(results, selection: $selected) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(r.title).font(Typeface.ui(12.5, weight: .medium))
                            Spacer()
                            Text("\(r.score)%").font(Typeface.mono(10)).foregroundStyle(r.score > 90 ? Palette.brass : Palette.text3)
                        }
                        Text(r.artist).font(Typeface.ui(11.5)).foregroundStyle(Palette.text2)
                        Text([r.date, r.country, r.format, r.label, String(localized: "\(r.trackCount) tracks")].compactMap { $0 }.joined(separator: " · "))
                            .font(Typeface.mono(9.5)).foregroundStyle(Palette.text3)
                    }
                    .padding(.vertical, 2)
                    .tag(r.id)
                }
                .frame(width: 300)
                VStack(alignment: .leading, spacing: 8) {
                    if let release {
                        HStack(alignment: .top, spacing: 12) {
                            if let cover, let image = NSImage(data: cover) {
                                Image(nsImage: image).resizable().frame(width: 90, height: 90).clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(release.title).font(Typeface.serif(17))
                                Text(release.artist).foregroundStyle(Palette.brassHi)
                                Text([release.date, release.label, release.genre].compactMap { $0 }.joined(separator: " · "))
                                    .font(Typeface.mono(10)).foregroundStyle(Palette.text3)
                                if cover != nil { Toggle("Embed cover art", isOn: $useCover).controlSize(.small) }
                            }
                        }
                        Table(mapping(release)) {
                            TableColumn("Current") { Text($0.current).foregroundStyle(Palette.text2) }
                            TableColumn("MusicBrainz") { Text($0.proposed) }
                        }
                    } else if busy {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        (results.isEmpty ? Text("Search to find matching releases.") : Text("Choose a release to preview changes."))
                            .foregroundStyle(Palette.text3).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 380)
            }
            .frame(height: 360)
            if let error { Text(error).foregroundStyle(Palette.copper).font(Typeface.ui(11.5)) }
            HStack {
                Text("Data from MusicBrainz and the Cover Art Archive (open, community-maintained).")
                    .font(Typeface.ui(11)).foregroundStyle(Palette.text3)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                if let progress {
                    ProgressView(value: Double(progress), total: Double(max(tracks.count, 1))).frame(width: 120)
                    Text("\(progress + 1) of \(tracks.count)").font(Typeface.mono(11)).foregroundStyle(Palette.text2)
                }
                Button("Apply to \(tracks.count) Tracks") { apply() }
                    .buttonStyle(BrassButtonStyle()).disabled(release == nil || busy)
            }
        }
        .padding(22)
        .frame(width: 780)
        .background(Palette.panel)
        .onAppear {
            artist = tracks.first?.displayAlbumArtist ?? ""
            album = tracks.first?.album ?? ""
            search()
        }
        .onChange(of: selected) { _, id in if let id { load(id) } }
    }

    struct MappingRow: Identifiable {
        let id: Int
        let current: String
        let proposed: String
    }

    private func mapping(_ r: MBRelease) -> [MappingRow] {
        tracks.enumerated().map { i, t in
            let e = r.edit(for: t, index: i)
            let new = e?.fields[.title].flatMap { $0 } ?? "—"
            let number = e?.fields[.trackNumber].flatMap { $0 }.map { "\($0). " } ?? ""
            return MappingRow(id: i, current: "\(t.trackNumber.map { "\($0). " } ?? "")\(t.title)", proposed: number + new)
        }
    }

    private func search() {
        busy = true; error = nil; release = nil; selected = nil
        Task {
            do {
                results = try await MusicBrainzClient.shared.searchReleases(artist: artist, album: album)
                if let best = results.first, best.score >= 95 { selected = best.id }
            } catch { self.error = String(localized: "Search failed: \(error.localizedDescription)") }
            busy = false
        }
    }

    private func load(_ id: String) {
        busy = true; release = nil; cover = nil
        Task {
            do {
                let loaded = try await MusicBrainzClient.shared.release(id: id)
                guard selected == id else { return }
                release = loaded
                if model.settings.fetchArtworkOnline {
                    let artwork = try? await MusicBrainzClient.shared.frontCover(releaseID: id, releaseGroupID: loaded.releaseGroupID)
                    guard selected == id else { return }
                    cover = artwork
                }
            } catch {
                guard selected == id else { return }
                self.error = String(localized: "Couldn't load the release: \(error.localizedDescription)")
            }
            busy = false
        }
    }

    private func apply() {
        guard let release else { return }
        busy = true
        progress = 0
        Task {
            var failures = 0
            for (i, t) in tracks.enumerated() {
                progress = i
                guard var edit = release.edit(for: t, index: i) else { continue }
                if useCover, let cover { edit.artwork = .replace(cover) }
                if let result = await model.library.apply(edit, to: [t]) { failures += result.failures.count }
                else { failures += 1 }
            }
            busy = false
            progress = nil
            if failures == 0 { dismiss() }
            else { error = String(localized: "Could not update \(failures) tracks: \(model.library.lastError ?? String(localized: "unknown error"))") }
        }
    }
}

// MARK: - Smart playlist editor

struct SmartPlaylistEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    @State private var name = ""
    @State private var rules = SmartRules(rules: [])
    @State private var limitOn = false
    @State private var limit = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Smart Playlist").font(Typeface.serif(22))
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Text("Match", comment: "Smart playlist sentence: Match [all/any] of the following rules:")
                Picker("Match", selection: $rules.match) {
                    Text("all", comment: "Smart playlist: Match [all] of the following rules").tag(SmartRules.Match.all)
                    Text("any", comment: "Smart playlist: Match [any] of the following rules").tag(SmartRules.Match.any)
                }
                .labelsHidden().fixedSize()
                Text("of the following rules:", comment: "Smart playlist sentence: Match [all/any] of the following rules:")
            }
            ForEach($rules.rules) { $rule in
                HStack {
                    Picker("Field", selection: $rule.field) { ForEach(SmartRule.Field.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 170)
                        .onChange(of: rule.field) {
                            // Keep the comparison valid for the new field (e.g. no "contains" for a sample rate).
                            if !rule.field.operators.contains(rule.op) { rule.op = rule.field.operators[0] }
                            if rule.field == .rating { rule.value = "0" }
                            if rule.field == .verdict, FileAnalysis.Verdict(rawValue: rule.value) == nil { rule.value = FileAnalysis.Verdict.upsampled.rawValue }
                        }
                    Picker("Condition", selection: $rule.op) { ForEach(rule.field.operators, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 140)
                    if rule.field == .verdict {
                        Picker("Value", selection: $rule.value) {
                            ForEach([FileAnalysis.Verdict.genuine, .possibleLossyOrigin, .upsampled, .paddedBitDepth, .bandwidthExtended, .notApplicable], id: \.self) {
                                Text(AnalysisVerdictText.badge($0).localizedCapitalized).tag($0.rawValue)
                            }
                        }
                        .labelsHidden()
                    } else if rule.field == .rating {
                        Picker("Value", selection: $rule.value) {
                            if !(0...5).contains(where: { String($0) == rule.value }) {
                                Text(rule.value).tag(rule.value)
                            }
                            ForEach(0...5, id: \.self) { Text(String($0)).tag(String($0)) }
                        }
                        .labelsHidden()
                    } else if rule.op != .isTrue && rule.op != .isFalse {
                        TextField(rule.field.placeholder, text: $rule.value).textFieldStyle(.roundedBorder)
                    } else { Spacer() }
                    Button { rules.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                        .accessibilityLabel("Remove rule")
                }
            }
            Button { rules.rules.append(SmartRule(field: .artist, op: .contains)) } label: { Label("Add Rule", systemImage: "plus") }
                .buttonStyle(QuietButtonStyle(compact: true))
            HStack {
                Toggle(isOn: $limitOn) { Text("Limit to", comment: "Smart playlist sentence: Limit to [100] tracks, sorted by [Album]") }
                TextField("", value: $limit, format: .number).frame(width: 60).textFieldStyle(.roundedBorder).disabled(!limitOn)
                    .accessibilityLabel("Limit to")
                Text("tracks, sorted by", comment: "Smart playlist sentence: Limit to [100] tracks, sorted by [Album]")
                Picker("Sort by", selection: $rules.sort) {
                    Text("Album").tag(SmartRules.Sort.album)
                    Text("Recently Added").tag(SmartRules.Sort.recentlyAdded)
                    Text("Most Played").tag(SmartRules.Sort.mostPlayed)
                    Text("Recently Played").tag(SmartRules.Sort.recentlyPlayed)
                    Text("Random").tag(SmartRules.Sort.random)
                }
                .labelsHidden().fixedSize()
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") {
                    rules.limit = limitOn ? limit : nil
                    if name != playlist.name.libraryDisplayName { model.library.renamePlaylist(playlist, to: name) }
                    model.library.updateRules(playlist, rules)
                    dismiss()
                }
                .buttonStyle(BrassButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620)
        .background(Palette.panel)
        .onAppear {
            name = playlist.name.libraryDisplayName
            rules = playlist.smartRules ?? SmartRules(rules: [])
            limitOn = rules.limit != nil
            limit = rules.limit ?? 100
        }
    }
}
