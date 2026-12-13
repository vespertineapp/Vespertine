//
// Vespertine Remote: the Mac app's pieces, sized for a finger: the signal badge with its verdict mark, the thin brass
// slider, the brass and the quiet button, the small uppercase label and the line of facts over a title.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import UIKit
import VespertineRemoteClient
import VespertineRemoteProtocol

// MARK: - Letter spacing

extension Locale {
    /// Whether the interface language's script can take letter spacing and fixed-width letters. Arabic letters join and
    /// Indic and Thai letters stack into clusters, so spacing them apart breaks the words; those languages get neither.
    nonisolated static let spacesLetters: Bool = spacesLetters(language: Bundle.main.preferredLocalizations.first ?? "en")

    nonisolated static func spacesLetters(language identifier: String) -> Bool {
        let language = Locale(identifier: identifier).language.languageCode?.identifier ?? "en"
        return !["ar", "fa", "ur", "hi", "mr", "bn", "pa", "gu", "ta", "te", "kn", "ml", "th"].contains(language)
    }
}

extension View {
    /// Tracking for labels and badges, where the interface language allows it.
    func letterSpacing(_ amount: CGFloat) -> some View { tracking(Locale.spacesLetters ? amount : 0) }
}

// MARK: - Badge

/// What a badge says about the signal, as the Mac's status badge does: untouched (brass, a filled dot), converted
/// (copper, a ring), or a plain fact. Never colour alone: the mark's shape says it too.
nonisolated enum BadgeKind: Equatable, Sendable {
    case neutral, perfect, converted
    /// Brass without a verdict mark: a fact worth a second look (hi-res, a speed away from normal).
    case highlighted

    /// The badge for what reaches the output: untouched or converted.
    static func verdict(bitPerfect: Bool) -> BadgeKind { bitPerfect ? .perfect : .converted }
}

/// A small rectangular badge saying one thing ("BIT-PERFECT", "FLAC · 24/96"), in the Mac app's shape.
struct Badge: View {
    let text: String
    var kind: BadgeKind = .neutral

    var body: some View {
        HStack(spacing: 5) {
            switch kind {
            case .perfect:
                Circle().fill(Palette.brassHi).frame(width: 6, height: 6).shadow(color: Palette.brass.opacity(0.8), radius: 3)
                    .accessibilityHidden(true)
            case .converted:
                Circle().strokeBorder(Palette.copper, lineWidth: 1.5).frame(width: 7, height: 7).accessibilityHidden(true)
            case .neutral, .highlighted:
                EmptyView()
            }
            Text(text)
                .font(.signal(.caption2).weight(.semibold))
                .letterSpacing(0.6)
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(border, lineWidth: 1))
    }

    private var foreground: Color {
        switch kind {
        case .perfect, .highlighted: Palette.brassHi
        case .converted: Palette.copper
        case .neutral: Palette.text2
        }
    }

    private var background: Color {
        switch kind {
        case .perfect, .highlighted: Palette.brass.opacity(0.10)
        case .converted: Palette.copper.opacity(0.08)
        case .neutral: .clear
        }
    }

    private var border: Color {
        switch kind {
        case .perfect, .highlighted: Palette.brass.opacity(0.40)
        case .converted: Palette.copper.opacity(0.45)
        case .neutral: Palette.hairlineStrong
        }
    }
}

// MARK: - Status dot

/// How something stands, as the small dot beside the Mac's output line says it: in use (brass, lit), ready and idle
/// (a quiet dot), or in trouble (a copper ring). Never colour alone: in use is larger and lit, trouble is a ring.
nonisolated enum Standing: Equatable, Sendable {
    case inUse, ready, trouble

    /// An output in the Play On list: the one the music plays on, one that could take it, or one that can't now.
    static func output(ready: Bool, checked: Bool) -> Standing { !ready ? .trouble : checked ? .inUse : .ready }
    /// Something that is reached over the network (a Mac, a share): answering or not.
    static func connection(answers: Bool) -> Standing { answers ? .inUse : .trouble }
}

struct StatusDot: View {
    let standing: Standing

    var body: some View {
        Group {
            switch standing {
            case .inUse: Circle().fill(Palette.brassHi).shadow(color: Palette.brass.opacity(0.8), radius: 3)
            case .ready: Circle().fill(Palette.text3).padding(1)
            case .trouble: Circle().strokeBorder(Palette.copper, lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
        // The words beside it say the same.
        .accessibilityHidden(true)
    }
}

// MARK: - Labels

/// A small uppercase label over a group of things ("RECENTLY ADDED", "SIGNAL PATH"), as on the Mac.
struct SectionLabel: View {
    let text: String

    /// Words of the app's own, in the interface language.
    init(_ words: LocalizedStringResource) { text = String(localized: words) }
    /// A name that is no word of the app's (a device's, a Mac's).
    init(verbatim text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text.localizedUppercase)
            .font(.caption.weight(.semibold))
            .letterSpacing(0.9)
            .foregroundStyle(Palette.text3)
            // A list would set its headers in its own case and size; the label is already as it should be. Read as it
            // is written, not letter by letter as capitals can be.
            .textCase(nil)
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("section-label")
    }
}

extension Section where Parent == SectionLabel, Content: View, Footer == EmptyView {
    /// A group of rows under the small uppercase label, as the Mac heads its groups.
    init(label: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionLabel(label) })
    }
}

/// A line of facts over a title ("ALBUM · 2021 · 8 SONGS · 34 MIN"): uppercase, in the signal face, joined by dots.
struct Overline: View {
    let facts: [String]
    /// From the leading edge (beside a cover) rather than centred (under one).
    var leading = false

    /// The facts as one line; empty ones are left out.
    nonisolated static func line(_ facts: [String]) -> String {
        facts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        Text(SignalWording.wrapsAfterDots(Self.line(facts).localizedUppercase))
            .font(.signal(.caption2).weight(.medium))
            .letterSpacing(0.8)
            .foregroundStyle(Palette.brass)
            .multilineTextAlignment(leading ? .leading : .center)
            // Read as it is written, not letter by letter as capitals can be.
            .accessibilityLabel(Text(verbatim: Self.line(facts)))
    }
}

// MARK: - The song that is playing

/// Which row of a list is the song in the player.
nonisolated enum NowPlayingMark {
    /// Whether `track` is the song loaded in the player, playing or paused: the same song, or one of its copies (a
    /// list shows a song the library has twice as one row).
    static func isCurrent(_ track: TrackSummary, current: TrackSummary?) -> Bool {
        guard let playing = current?.id else { return false }
        if track.id == playing { return true }
        return track.copies?.contains { $0.id == playing } ?? false
    }
}

extension NowPlayingMark {
    @MainActor static func isPlaying(_ track: TrackSummary, in session: RemoteSession) -> Bool {
        isCurrent(track, current: session.shownPlayer?.nowPlaying?.track)
    }
}

/// Three small brass bars for the song that is playing: they move while it plays and rest while it is paused (and
/// with Reduce Motion on).
struct PlayingBars: View {
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A bar's height, 0…1, at a moment: each bar on its own slow wave, never at rest together.
    nonisolated static func height(bar: Int, at time: Double) -> Double {
        let speeds = [2.9, 3.7, 2.3], phases = [0.0, 1.3, 2.6]
        return 0.35 + 0.65 * abs(sin(time * speeds[bar % 3] + phases[bar % 3]))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !moving || reduceMotion)) { context in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { bar in
                    let height = moving && !reduceMotion ? Self.height(bar: bar, at: context.date.timeIntervalSinceReferenceDate) : [0.5, 0.9, 0.65][bar]
                    Capsule().fill(Palette.brassHi).frame(width: 3, height: 14 * height)
                }
            }
            .frame(width: 13, height: 14, alignment: .bottom)
        }
        // The row says it is the chosen one; the bars are its picture.
        .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// The filled brass button, for a screen's one main action (Play).
struct BrassButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(hex: 0x1A140A))
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(Palette.brassGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5).blendMode(.overlay))
            .shadow(color: Palette.brass.opacity(isEnabled ? 0.22 : 0), radius: 10, y: 4)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .saturation(isEnabled ? 1 : 0.2)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

/// The quiet bordered button, for the action beside the main one (Shuffle).
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(configuration.isPressed ? Palette.text.opacity(0.12) : Palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

extension ButtonStyle where Self == BrassButtonStyle {
    static var brass: BrassButtonStyle { BrassButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

/// Play and Shuffle, side by side or one over the other: the brass button and the quiet one, the same wherever a
/// list of songs can be played.
struct PlayShuffleButtons: View {
    /// One over the other (beside a cover on an iPad, and at the accessibility text sizes).
    var stacked = false
    var playID = "list-play"
    var shuffleID = "list-shuffle"
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Button(action: play) {
                Label("Play", systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity)
            }
            .buttonStyle(.brass)
            .accessibilityIdentifier(playID)
            Button(action: shuffle) {
                Label("Shuffle", systemImage: "shuffle").lineLimit(1).frame(maxWidth: .infinity)
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier(shuffleID)
        }
    }
}

// MARK: - Slider

/// Where a slider's knob is and what a drag makes of it. The knob's centre travels between half a knob in from each
/// end, so it never hangs over the track's ends.
nonisolated enum SliderTravel {
    /// 0…1 for `value` in `range` (0 for an empty range or a value that isn't a number).
    static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0, value.isFinite else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    /// The knob's centre for a fraction, in a track `width` wide.
    static func centre(fraction: Double, width: CGFloat, knob: CGFloat) -> CGFloat {
        let travel = max(0, width - knob)
        return knob / 2 + travel * CGFloat(min(1, max(0, fraction)))
    }

    /// The value after dragging `translation` points from where the drag began at `start`. A drag moves the value by
    /// how far the finger went, wherever on the track it began: a touch never makes the value jump.
    static func value(start: Double, translation: CGFloat, width: CGFloat, knob: CGFloat, in range: ClosedRange<Double>, step: Double? = nil) -> Double {
        let travel = max(1, width - knob)
        let span = range.upperBound - range.lowerBound
        var value = start + Double(translation / travel) * span
        if let step, step > 0 { value = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

/// The Mac's thin brass slider with a round knob, with room for a finger: a drag anywhere on it moves the knob by as
/// much as the finger moved. VoiceOver and UI tests get an ordinary slider.
struct BrassSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double? = nil
    var tint: Color = Palette.brass
    var onEditingChanged: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false
    @State private var start: Double?

    private static let knob: CGFloat = 14

    init(value: Binding<Double>, in range: ClosedRange<Double> = 0...1, step: Double? = nil, tint: Color = Palette.brass,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        _value = value
        self.range = range
        self.step = step
        self.tint = tint
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let centre = SliderTravel.centre(fraction: SliderTravel.fraction(of: value, in: range), width: width, knob: Self.knob)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.text.opacity(0.14)).frame(height: 4)
                Capsule().fill(tint).frame(width: max(0, centre), height: 4)
                Circle()
                    .fill(Palette.brassHi)
                    .overlay(Circle().strokeBorder(Palette.brassLo.opacity(0.5), lineWidth: 0.5))
                    .frame(width: Self.knob, height: Self.knob)
                    .overlay(Circle().stroke(Palette.brass.opacity(dragging ? 0.28 : 0), lineWidth: 8))
                    .scaleEffect(dragging ? 1.35 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: centre - Self.knob / 2)
                    .animation(reduceMotion ? nil : .spring(duration: 0.25), value: dragging)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if start == nil {
                        start = value
                        dragging = true
                        onEditingChanged(true)
                    }
                    value = SliderTravel.value(start: start ?? value, translation: drag.translation.width, width: width, knob: Self.knob, in: range, step: step)
                }
                .onEnded { _ in
                    start = nil
                    dragging = false
                    onEditingChanged(false)
                })
        }
        .frame(height: 36)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            if let step {
                Slider(value: $value, in: range, step: step, onEditingChanged: onEditingChanged)
            } else {
                Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
            }
        }
    }
}

// MARK: - Titles

enum TitleFaces {
    /// New York for a screen's title, large and small, as the Mac sets the names of its pages. Set once, as the first
    /// screen is made and not before: asked for while the app is still starting (from the app's own `init`), UIKit
    /// settled on the system's blue for the whole app instead of the brass accent colour.
    static let installed: Void = install()

    private static func install() {
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: serif(.largeTitle, weight: .semibold)]
        bar.titleTextAttributes = [.font: serif(.headline, weight: .semibold)]
    }

    /// The serif face at a text style's size, for the text size in use when it is asked for.
    static func serif(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style)
        let weighted = base.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        let descriptor = weighted.withDesign(.serif) ?? weighted
        return UIFont(descriptor: descriptor, size: 0)
    }
}
