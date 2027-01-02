//
// Vespertine: owns one configured, optionally hogged, running output device.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import CVespertineRT
import AVFAudio
import CoreAudio
import Foundation
import os

let log = Logger(subsystem: "org.szeremeta.vespertine.player", category: "audio")

/// The format the device actually ended up in (read back, not assumed).
public struct AppliedFormat: Sendable, Hashable {
    public var sampleRate: Double
    public var physicalBitDepth: Int
    public var physicalIsInteger: Bool
    public var virtualChannels: Int
    public var exclusive: Bool
    public var bufferFrames: Int
    /// Channels of the stream Vespertine sends, by speaker ("L", "R", "C", "LFE", "Ls", "Rs"…).
    public var channelNames: [String] = []
    /// The device's configured speaker layout, when it has one.
    public var speakerNames: [String] = []
    /// Separate hardware streams the channels are spread across (aggregates, some interfaces).
    public var streamCount: Int = 1
    /// Integer mode in effect: the device takes 32-bit integers directly (non-mixable), no float step.
    public var integerMode = false
    /// Every output stream's physical format was read back. When one couldn't be, the depth and integer flag above
    /// come from the streams that could be read, or from the plan, and the path isn't marked bit-perfect.
    public var physicalFormatKnown = true
    /// A speaker group: each member DAC as read back from the member (the aggregate's own streams are not trusted for this),
    /// in the group's order. Empty for a single output.
    public var members: [MemberApplied] = []
}

/// Keep the notice on the HAL thread. Only the playback worker reads the format.
final class CarrierWatch: @unchecked Sendable {
    let gate: OpaquePointer
    let device: AudioObjectID
    let streams: [AudioStreamID]
    let frames: UInt32
    private var installed: [(AudioObjectID, AudioObjectPropertyAddress)] = []

    init(device: AudioObjectID, streams: [AudioStreamID], frames: UInt32) throws {
        let refused = CoreAudioError(kAudioDeviceUnsupportedFormatError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        guard frames > 0, !streams.isEmpty, let gate = nrt_carrier_claim() else { throw refused }
        self.gate = gate
        self.device = device
        self.streams = streams
        self.frames = frames
        let addresses = [(device, AudioObjectPropertyAddress.global(kAudioDevicePropertyNominalSampleRate)),
                         (device, .global(kAudioDevicePropertyBufferFrameSize)),
                         (device, .global(kAudioDevicePropertyHogMode)),
                         (device, .output(kAudioDevicePropertyStreams))]
            + streams.flatMap { [($0, AudioObjectPropertyAddress.global(kAudioStreamPropertyPhysicalFormat)),
                                 ($0, AudioObjectPropertyAddress.global(kAudioStreamPropertyVirtualFormat))] }
        for (object, address) in addresses {
            var property = address
            guard AudioObjectAddPropertyListener(object, &property, nrt_carrier_changed, UnsafeMutableRawPointer(gate)) == noErr
            else { throw refused }
            installed.append((object, address))
        }
    }

    deinit {
        for (object, address) in installed {
            var property = address
            AudioObjectRemovePropertyListener(object, &property, nrt_carrier_changed, UnsafeMutableRawPointer(gate))
        }
        nrt_carrier_release(gate)
    }

    var ready: Bool { nrt_carrier_ready(gate) }

    func verify(_ matches: () -> Bool) -> Bool {
        let generation = nrt_carrier_generation(gate)
        guard DeviceQuery.outputStreams(device) == streams,
              (try? HAL.get(device, .global(kAudioDevicePropertyBufferFrameSize), initial: UInt32(0))) == frames,
              matches() else { return false }
        // A notice during readback still wins.
        nrt_carrier_confirm(gate, generation)
        return ready
    }
}

final class OutputSession: @unchecked Sendable {
    let deviceID: AudioObjectID
    let ring: OpaquePointer
    let context: OpaquePointer
    let applied: AppliedFormat
    let plan: OutputPlan
    /// Layout the decoded stream is converted to: the standard bed for Spatial Audio, the device's
    /// speaker layout for discrete multichannel output, nil for mono/stereo.
    let decodedLayout: AVAudioChannelLayout?
    /// Apple's spatial mixer, run on the I/O thread (Spatial Audio plans only).
    private(set) var spatial: SpatialRenderer?
    private var ioProcID: AudioDeviceIOProcID?
    private var swappedWords = false
    private var watch: CarrierWatch?
    /// Tests: what stands in for the device (see `init(simulating:rate:)`).
    private(set) var simulated: SimulatedOutput?
    private(set) var isRunning = false
    /// The measured room filters the context was last given (`PlaybackEngine.applyGain`), so they're only loaded,
    /// resampled and transformed again when they or the stream change.
    var roomFilterKey = ""
    /// What the device still holds after the I/O proc's last buffer: its latency, safety offset and stream latency.
    /// A few milliseconds on a USB DAC; hundreds on Bluetooth and AirPlay, whose end of the last song was cut off
    /// when the device was stopped as soon as the ring ran dry.
    let latencyFrames: Int
    /// Set by Core Audio when the device's rate or a stream's format changes; read by `formatChanged()`.
    private let formatNotice = OSAllocatedUnfairLock(initialState: false)
    private var formatListeners: [PropertyListener] = []
    /// A speaker group: its aggregate and held members. nil for a single output.
    private(set) var groupResources: GroupSessionResources?
    /// Packed as Dolby TrueHD ("Keep speakers in place"): the carrier this session's PCM feeds, and its place in it. The ring
    /// and render context are the usual ones (the engine's gain, equalizer, room correction and fades apply as ever); the
    /// carrier's worker renders them instead of an I/O proc.
    private(set) var carrier: TrueHDCarrier?
    private(set) var packer: TrueHDCarrier.Attachment?
    private static let formatQueue = DispatchQueue(label: "org.szeremeta.vespertine.format-changes")

    /// Multichannel routing: the source's own speakers for Spatial Audio (the standard bed when it doesn't
    /// name them), the device's speaker layout for discrete output (placed by position), nil for mono/stereo.
    static func routeLayout(plan: OutputPlan, speakers: AVAudioChannelLayout?) -> AVAudioChannelLayout? {
        if plan.spatial != .off {
            return plan.spatialBed.flatMap { AVAudioChannelLayout(layoutTag: $0) } ?? ChannelLayouts.layout(channels: plan.channels)
        }
        guard plan.channels > 2 else { return nil }
        // An encoded stream's words on eight channels: no speakers, and nothing may reorder them (the decoder's own layout).
        if plan.encodedFormatID != nil { return AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(plan.channels)) }
        if let labels = plan.routeLabels, labels.count == plan.channels, let layout = ChannelLayouts.layout(labels: labels) { return layout }
        return speakers.flatMap { Int($0.channelCount) == plan.channels && $0.hasSpeakerPositions ? $0 : nil }
            ?? ChannelLayouts.layout(channels: plan.channels)
    }

    /// The converter from a decoder's output to the ring, as playback sets it up for `plan`.
    static func converter(from input: AVAudioFormat, to output: AVAudioFormat, plan: OutputPlan) -> AVAudioConverter? {
        // Folded to stereo or mono by layout, a multichannel file with no speaker names came out as silence: it is given the
        // speakers of WAV order for its count (L R C LFE Ls Rs for six, WAVE_FORMAT_EXTENSIBLE's default), as the
        // multichannel paths below already take it. The samples handed in are the same; only their names change.
        let input = output.channelCount <= 2 ? namedForFold(input) : input
        guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = .max
        converter.downmix = true
        converter.dither = false
        // A discrete output: each channel to its own output, unmixed. Matched by layout instead, the converter drops
        // speakers the output layout lacks, mixes a side pair onto a back pair at -3 dB, lowers the whole mix when it
        // folds one in, and plays a file with no speaker names as silence. Above 8 channels (no standard order, so no
        // route labels) the outputs are plain numbered channels: each source channel goes to its own, in the file's order.
        let discrete = plan.routeLabels != nil || (output.channelCount > 2 && output.channelLayout?.hasSpeakerPositions != true)
        if discrete, plan.spatial == .off, input.channelCount == output.channelCount, let outputs = output.channelLayout?.channelLabels {
            converter.downmix = false
            converter.channelMap = ChannelLayouts.discreteMap(source: ChannelLayouts.speakerLabels(input.channelLayout), outputs: outputs)
                .map { NSNumber(value: $0) }
        } else if let map = speakerMap(from: input, to: output, plan: plan) {
            // A configured speaker setup with a speaker for every channel: the same, each on its own speaker. Matched by
            // layout, the converter put a WAV 7.1's back pair on the side speakers and its side pair, mixed, on the back ones.
            converter.downmix = false
            converter.channelMap = map.map { NSNumber(value: $0) }
        } else if plan.spatial == .off, plan.routeLabels == nil, input.channelCount > 2, output.channelCount > 2,
                  output.channelLayout?.hasSpeakerPositions == true, sourceSpeakers(input) == nil {
            // No speaker names and no order known for the count (9, 11, 13 channels…): the outputs in order, never silence.
            converter.downmix = false
            converter.channelMap = (0..<Int(output.channelCount)).map { NSNumber(value: $0 < Int(input.channelCount) ? $0 : -1) }
        }
        return converter
    }

    /// `format` as it is when its channels name their speakers (or it has two or fewer), else the same samples with the
    /// speakers of WAV order for the count; as it is where there is no such order. The standard layout's tag is used where
    /// it lists those speakers (3 to 6 channels), so a 5.1 with no names folds exactly as one with them.
    ///
    /// A file that names its rear heights as WAVE's top back pair (a 7.1.4 WAV) has them named as Core Audio's rear heights:
    /// Apple's fold gives the top back pair nothing, and mixes the rear heights in. Only where the file names no rear heights of
    /// its own, so no two channels share a name.
    static func namedForFold(_ format: AVAudioFormat) -> AVAudioFormat {
        let channels = Int(format.channelCount)
        if let named = ChannelLayouts.speakerLabels(format.channelLayout) {
            let rear: [AudioChannelLabel: AudioChannelLabel] = [kAudioChannelLabel_TopBackLeft: kAudioChannelLabel_LeftTopRear,
                                                                kAudioChannelLabel_TopBackRight: kAudioChannelLabel_RightTopRear]
            guard named.contains(where: { rear[$0] != nil }), !named.contains(where: { rear.values.contains($0) }),
                  let layout = ChannelLayouts.layout(labels: named.map { rear[$0] ?? $0 }) else { return format }
            return AVAudioFormat(streamDescription: format.streamDescription, channelLayout: layout) ?? format
        }
        guard channels > 2, let labels = ChannelLayouts.wavOrderLabels(channels: channels) else { return format }
        let standard = ChannelLayouts.layout(channels: channels).flatMap { $0.channelLabels == labels ? $0 : nil }
        guard let layout = standard ?? ChannelLayouts.layout(labels: labels) else { return format }
        return AVAudioFormat(streamDescription: format.streamDescription, channelLayout: layout) ?? format
    }

    /// The speakers of a multichannel decoder's output: its own, else WAV order for the count (as the discrete path takes them).
    static func sourceSpeakers(_ format: AVAudioFormat) -> [AudioChannelLabel]? {
        ChannelLayouts.speakerLabels(format.channelLayout) ?? ChannelLayouts.wavOrderLabels(channels: Int(format.channelCount))
    }

    /// The unmixed channel map onto a configured speaker setup (`ChannelLayouts.speakerMap`); nil when it doesn't apply.
    static func speakerMap(from input: AVAudioFormat, to output: AVAudioFormat, plan: OutputPlan) -> [Int]? {
        guard plan.spatial == .off, plan.routeLabels == nil, input.channelCount > 2, output.channelCount > 2,
              let layout = output.channelLayout, layout.hasSpeakerPositions, let source = sourceSpeakers(input) else { return nil }
        return ChannelLayouts.speakerMap(source: source, outputs: layout.channelLabels)
    }

    /// A file that has to be folded onto a configured speaker setup (7.1 into a 5.1 room, 7.1.4 into 7.1): each channel on
    /// its own speaker untouched, the others on the nearest ones at -3 dB (a centre split equal-power between L and R).
    /// Apple's converter, matching by layout, played a file with no speaker names as silence, a 5.1.2 into 5.1 as silence,
    /// and dropped speakers it had no place for. Channels with no names are taken in WAV order (`sourceSpeakers`).
    static func speakerFold(from input: AVAudioFormat, to layout: AVAudioChannelLayout?, plan: OutputPlan) -> BedRouter? {
        // PCM only: DoP and bitstream words are copied, never mixed.
        guard plan.mode == .pcm, plan.spatial == .off, plan.routeLabels == nil, input.channelCount > 2,
              let layout, layout.channelCount > 2, layout.hasSpeakerPositions, let source = sourceSpeakers(input),
              ChannelLayouts.speakerMap(source: source, outputs: layout.channelLabels) == nil else { return nil }
        return BedRouter(source: source, bed: ChannelLayouts.normalizedSurrounds(layout.channelLabels), foldGain: Float(0.5.squareRoot()))
    }

    /// Configures the device for `plan` and prepares (but does not start) I/O.
    /// Ring size in frames: about 30 s of audio, so a network share that stalls for many seconds (a busy
    /// server's disks) is never heard, within a memory budget (fewer seconds for many channels at high
    /// rates), and never less than 5 s. A power of two, as the ring requires.
    static func ringFrames(rate: Double, channels: Int, seconds: Double = 30, budgetBytes: Int = 96 << 20) -> UInt32 {
        let perSecond = max(rate, 44_100)
        let budgetFrames = budgetBytes / (max(1, channels) * MemoryLayout<Float>.size)
        var frames = 1
        while frames * 2 <= min(Int(perSecond * seconds), budgetFrames) { frames *= 2 }
        while Double(frames) < perSecond * 5 { frames *= 2 }
        return UInt32(frames)
    }

    /// `group`: `deviceID` is the group's private aggregate, whose members are already configured (and held, if exclusive) by
    /// `group`. The aggregate itself is never held (it has no hog property), integer mode does not apply, and the format is
    /// the members' own, read back from them. On success the session owns `group`; on a throw the caller still does.
    /// `leavingFormatAlone`: a Bluetooth link (`OutputDevice.isBluetoothLink`). Its rate and formats are macOS's and the headset's:
    /// nothing is set on it (a request for another rate is refused while a microphone is open, which is what kept 1.1.1 from ever
    /// starting), and it is never held. The plan was made for the rate it is at; when it has moved since, this throws and the engine
    /// plans again for the rate it is at now.
    init(deviceID: AudioObjectID, plan: OutputPlan, exclusive: Bool, group: GroupSessionResources? = nil,
         leavingFormatAlone: Bool = false) throws {
        self.deviceID = deviceID
        self.plan = plan
        if let pack = plan.packed {
            // Packed TrueHD: the device is held, set to its TrueHD format and fed by the carrier (kept from the last song when
            // it is running there already). Never for a group or a Bluetooth link: the planner only packs for HDMI.
            let refused = CoreAudioError(kAudioDeviceUnsupportedFormatError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
            guard group == nil, !leavingFormatAlone else { throw refused }
            let carrier = try TrueHDCarrier.carrier(on: deviceID, pack: pack, rate: plan.deviceSampleRate)
            let rate = plan.deviceSampleRate
            let allocated = nrt_ring_create(Self.ringFrames(rate: rate, channels: plan.channels), UInt32(plan.channels))
            guard let ring = allocated, let ctx = nrt_context_create(ring, 4096) else {
                if let allocated { nrt_ring_destroy(allocated) }
                carrier.shutdown(restore: true) { DeviceControl.releaseHog(deviceID) }
                throw CoreAudioError(-1, String(localized: "allocate ring buffer", comment: "Followed by “failed: <error code>”."))
            }
            let layout = Self.routeLayout(plan: plan, speakers: nil)
            let scale = rate / pack.carrierRate
            self.ring = ring
            self.context = ctx
            self.carrier = carrier
            decodedLayout = layout
            latencyFrames = Int(Double(carrier.latencyFrames) * scale)
            applied = AppliedFormat(sampleRate: rate, physicalBitDepth: 24, physicalIsInteger: true, virtualChannels: plan.channels,
                                    exclusive: true, bufferFrames: max(1, Int(Double(carrier.bufferFrames) * scale)),
                                    channelNames: layout?.shortNames ?? (plan.channels == 1 ? ["M"] : ["L", "R"]),
                                    speakerNames: [], streamCount: 1, integerMode: false, physicalFormatKnown: true)
            if plan.channels > 2, let labels = layout?.channelLabels, labels.count == plan.channels { applyTapMix(ctx, labels: labels) }
            packer = carrier.attach(ring: ring, context: ctx, rate: rate, channels: pack.channels)
            return
        }
        // A packed carrier left running on the device by the last song stops before anything else is set up on it.
        if group == nil { TrueHDCarrier.release(deviceID: deviceID, restore: false) }

        let hogged = exclusive && group == nil && !leavingFormatAlone ? DeviceControl.acquireHog(deviceID) : false
        if (plan.isPassthrough || plan.encodedFormatID != nil), !hogged {
            throw CoreAudioError(kAudioHardwareIllegalOperationError,
                                 plan.mode == .dop ? String(localized: "DoP requires exclusive, bit-transparent output")
                                                   : String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        // Every later failure, including allocation and I/O setup, unwinds a partially changed link before giving it up.
        var ready = false
        defer {
            if hogged, !ready {
                DeviceControl.restoreLinearPCM(deviceID)
                DeviceControl.releaseHog(deviceID)
            }
        }
        if exclusive, !hogged, group == nil, !leavingFormatAlone {
            log.notice("Exclusive access unavailable (another process holds the device); continuing shared")
        }
        if leavingFormatAlone {
            let current = (try? HAL.get(deviceID, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))) ?? 0
            guard abs(current - plan.deviceSampleRate) < 0.5 else {
                throw CoreAudioError(kAudioDeviceUnsupportedFormatError,
                                     String(localized: "keep the Bluetooth link at \(Int(plan.deviceSampleRate.rounded())) Hz (it moved to \(Int(current.rounded())) Hz)",
                                            comment: "Followed by “failed: <error code>”."))
            }
        } else {
            try DeviceControl.apply(plan: plan, to: deviceID, held: hogged)
        }

        let streams = DeviceQuery.outputStreams(deviceID)
        let physicals = streams.compactMap { try? HAL.get($0, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription()) }
        // An encoded format's rate is the stream's (768 kHz for Dolby TrueHD), which the device's nominal rate may not show.
        let rate = plan.encodedFormatID != nil ? (physicals.first?.mSampleRate ?? 0)
            : (try? HAL.get(deviceID, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))) ?? plan.deviceSampleRate
        // Integer mode needs the device to ourselves and a non-mixable Int32 virtual format.
        let integerMode = group == nil && plan.integerSamples && hogged && plan.mode == .pcm && DeviceControl.setIntegerFormat(on: deviceID, plan: plan, rate: rate)
        let virtuals = streams.compactMap { try? HAL.get($0, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) }
        let physical = Self.routeFormat(physicals, virtuals: virtuals, channels: plan.deviceChannels)
        var physicalFormatKnown = !streams.isEmpty && physicals.count == streams.count
        var physicalDepth = Int(physical?.mBitsPerChannel ?? UInt32(plan.physicalBitDepth))
        var physicalInteger = (physical?.mFormatFlags ?? kAudioFormatFlagIsSignedInteger) & kAudioFormatFlagIsSignedInteger != 0
        var memberFormats: [MemberApplied] = []
        var groupExclusive = hogged
        if let group {
            // The members decide, not the aggregate's streams (they show the aggregate's rate even for a member that resamples).
            let readback = group.readBack()
            if let wrong = GroupApplied.memberNotAt(rate, readback) {
                // Plain English for now, like the rest of the group's words (SpeakerGroup.swift); the catalog comes with the screens.
                let name = group.group.members.first { $0.deviceUID == wrong }?.name ?? wrong
                throw CoreAudioError(kAudioDeviceUnsupportedFormatError, "keep \(name) at \(SampleRate.format(plan.deviceSampleRate)) kHz")
            }
            memberFormats = GroupApplied.members(group: group.group, plan: group.aggregate.plan, readback: readback)
            let summary = GroupApplied.summary(memberFormats)
            physicalFormatKnown = physicalFormatKnown && summary.physicalFormatKnown
            physicalDepth = summary.physicalBitDepth
            physicalInteger = summary.physicalIsInteger
            groupExclusive = summary.exclusive
        }
        let bufferFrames = (try? HAL.get(deviceID, .global(kAudioDevicePropertyBufferFrameSize), initial: UInt32(512))) ?? 512
        let deviceLatency = (try? HAL.get(deviceID, .output(kAudioDevicePropertyLatency), initial: UInt32(0))) ?? 0
        let safetyOffset = (try? HAL.get(deviceID, .output(kAudioDevicePropertySafetyOffset), initial: UInt32(0))) ?? 0
        let streamLatency = streams.compactMap { try? HAL.get($0, .global(kAudioStreamPropertyLatency), initial: UInt32(0)) }.max() ?? 0
        latencyFrames = Int(deviceLatency) + Int(safetyOffset) + Int(streamLatency)
        let totalChannels = virtuals.reduce(0) { $0 + Int($1.mChannelsPerFrame) }

        if let encoded = plan.encodedFormatID {
            // The words are written as they are: one stream, held, in that format, 16-bit words, at the plan's rate.
            guard hogged, streams.count == 1, let physical, let virtual = virtuals.first,
                  Self.carries(encoded, physical: physical, virtual: virtual, rate: plan.deviceSampleRate, channels: plan.deviceChannels) else {
                throw CoreAudioError(DeviceControl.switchTimedOut,
                                     String(localized: "Bitstream requires exclusive, bit-transparent output"))
            }
            if physicalDepth == 0 { physicalDepth = Int(virtual.mBitsPerChannel) }
        }
        let floatStreams = plan.encodedFormatID != nil || !virtuals.isEmpty && virtuals.count == streams.count
            && virtuals.allSatisfy { Self.renders(into: $0, rate: rate, integer: integerMode) }
        guard floatStreams, totalChannels >= plan.deviceChannels, rate.isFinite, rate > 0, rate <= 3_072_000,
              abs(rate - plan.deviceSampleRate) < 0.5 else {
            throw CoreAudioError(DeviceControl.switchTimedOut,
                                 totalChannels < plan.deviceChannels
                                    ? String(localized: "open \(plan.deviceChannels) channels (the device offers \(totalChannels))", comment: "Followed by “failed: <error code>”.")
                                    : String(localized: "set the device to Float32 at \(SampleRate.format(plan.deviceSampleRate)) kHz", comment: "Followed by “failed: <error code>”."))
        }
        if plan.isPassthrough, plan.encodedFormatID == nil,
           !Self.pcmCarrier(plan, physicals: physicals, virtuals: virtuals, rate: rate) {
            throw CoreAudioError(DeviceControl.switchTimedOut,
                                 plan.mode == .dop ? String(localized: "DoP requires exclusive, bit-transparent output")
                                                    : String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }

        let speakers = DeviceQuery.speakerLayout(deviceID)
        // The device can change between enumeration and opening the streams.
        // Let the engine replan before a sample reaches the wrong speaker.
        if group == nil, let expected = plan.destinationLabels, speakers?.channelLabels != expected {
            throw CoreAudioError(kAudioHardwareIllegalOperationError, "Speaker layout changed during setup")
        }
        let routeLayout = Self.routeLayout(plan: plan, speakers: speakers)
        applied = AppliedFormat(
            sampleRate: rate,
            physicalBitDepth: physicalDepth,
            physicalIsInteger: physicalInteger,
            virtualChannels: totalChannels,
            exclusive: groupExclusive,
            bufferFrames: Int(bufferFrames),
            channelNames: routeLayout?.shortNames ?? (plan.channels == 1 ? ["M"] : ["L", "R"]),
            speakerNames: speakers.flatMap { $0.hasSpeakerPositions ? $0.shortNames : nil } ?? [],
            streamCount: streams.count,
            integerMode: integerMode,
            physicalFormatKnown: physicalFormatKnown,
            members: memberFormats)

        if plan.isPassthrough {
            watch = try CarrierWatch(device: deviceID, streams: streams, frames: bufferFrames)
        }
        guard let ring = nrt_ring_create(Self.ringFrames(rate: rate, channels: plan.channels), UInt32(plan.channels)) else {
            throw CoreAudioError(-1, String(localized: "allocate ring buffer", comment: "Followed by “failed: <error code>”."))
        }
        guard let ctx = nrt_context_create(ring, max(bufferFrames * 2, 4096)) else {
            nrt_ring_destroy(ring)
            throw CoreAudioError(-1, String(localized: "allocate render context", comment: "Followed by “failed: <error code>”."))
        }
        self.ring = ring
        self.context = ctx
        self.groupResources = group
        if let watch { nrt_context_guard_carrier(ctx, watch.gate, bufferFrames) }
        nrt_context_set_passthrough(ctx, plan.isPassthrough)
        nrt_context_set_dop(ctx, plan.mode == .dop)
        nrt_context_set_integer(ctx, integerMode)
        nrt_context_set_unscaled(ctx, plan.sixteenBit == .requested)
        if plan.encodedFormatID != nil {
            swappedWords = (virtuals.first?.mFormatFlags ?? 0) & kAudioFormatFlagIsBigEndian != 0
            nrt_context_set_words16(ctx, true, swappedWords)
        }

        // Multichannel routing.
        decodedLayout = routeLayout
        if plan.channels > 2, let labels = routeLayout?.channelLabels, labels.count == plan.channels { applyTapMix(ctx, labels: labels) }
        if plan.spatial != .off {
            let bed = routeLayout
            do {
                guard let bed else { throw SpatialError.unavailable(-1, "layout") }
                let renderer = try SpatialRenderer(inputLayout: bed, channels: plan.channels, sampleRate: rate,
                                                   maxFrames: max(bufferFrames * 2, 4096), mode: plan.spatial)
                guard renderer.attach(to: ctx) else { throw SpatialError.unavailable(-1, "attach") }
                spatial = renderer
            } catch {
                nrt_context_destroy(ctx)
                nrt_ring_destroy(ring)
                throw error
            }
        }

        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcID(deviceID, nrt_device_ioproc, UnsafeMutableRawPointer(ctx), &procID)
        guard status == noErr, let procID else {
            nrt_context_destroy(ctx)
            nrt_ring_destroy(ring)
            throw CoreAudioError(status, "AudioDeviceCreateIOProcID")
        }
        ioProcID = procID
        // Playback reads nothing from the device's inputs, so a device that has some (an audio interface, a loopback) is not
        // run as a microphone while music plays. Not fatal when refused: the I/O proc plays all the same.
        let inputStatus = IOProcStreamUsage.turnInputOff(device: deviceID, procID: procID)
        if inputStatus != noErr { log.notice("The device's inputs stay on for playback: \(CoreAudioError(inputStatus, "set I/O proc stream usage"))") }

        if watch != nil {
            ready = true
            return
        }
        // Installed once the device is configured; late notices of our own changes read back as no change.
        let notice: @Sendable () -> Void = { [formatNotice] in formatNotice.withLock { (noticed: inout Bool) in noticed = true } }
        var addresses = [(deviceID, AudioObjectPropertyAddress.global(kAudioDevicePropertyNominalSampleRate))]
            + streams.flatMap { [($0, AudioObjectPropertyAddress.global(kAudioStreamPropertyPhysicalFormat)),
                                 ($0, AudioObjectPropertyAddress.global(kAudioStreamPropertyVirtualFormat))] }
        if hogged { addresses.append((deviceID, .global(kAudioDevicePropertyHogMode))) }
        if group == nil, plan.mode == .pcm, plan.spatial == .off, plan.channels > 2 {
            addresses.append((deviceID, .output(kAudioDevicePropertyPreferredChannelLayout)))
        }
        // A group's members are watched too: a member changed by another app is what the aggregate hides.
        for member in group?.members.members ?? [] {
            addresses.append((member.deviceID, .global(kAudioDevicePropertyNominalSampleRate)))
            for stream in DeviceQuery.outputStreams(member.deviceID) { addresses.append((stream, .global(kAudioStreamPropertyPhysicalFormat))) }
        }
        formatListeners = addresses.compactMap { (watched: (AudioObjectID, AudioObjectPropertyAddress)) -> PropertyListener? in
            PropertyListener(watched.0, watched.1, queue: Self.formatQueue, notice)
        }
        ready = true
    }

    /// Tests: a packed session on a simulated carrier (`TrueHDCarrier(simulating:)`), as the device init sets one up.
    init(simulatingPacked plan: OutputPlan, carrier: TrueHDCarrier) throws {
        guard let pack = plan.packed else { throw TrueHDPackError.unsupported }
        deviceID = 0
        self.plan = plan
        let rate = plan.deviceSampleRate
        guard let ring = nrt_ring_create(Self.ringFrames(rate: rate, channels: plan.channels), UInt32(plan.channels)),
              let ctx = nrt_context_create(ring, 4096) else { throw CoreAudioError(-1, "allocate ring buffer") }
        self.ring = ring
        self.context = ctx
        self.carrier = carrier
        let layout = Self.routeLayout(plan: plan, speakers: nil)
        decodedLayout = layout
        latencyFrames = 0
        applied = AppliedFormat(sampleRate: rate, physicalBitDepth: 24, physicalIsInteger: true, virtualChannels: plan.channels,
                                exclusive: true, bufferFrames: max(1, carrier.bufferFrames * Int(rate) / Int(pack.carrierRate)),
                                channelNames: layout?.shortNames ?? (plan.channels == 1 ? ["M"] : ["L", "R"]),
                                speakerNames: [], streamCount: 1, integerMode: false)
        packer = carrier.attach(ring: ring, context: ctx, rate: rate, channels: pack.channels)
    }

    /// Tests: a session with no device behind it. Its ring and render context are the real ones, driven by `SimulatedOutput`
    /// while it is started, so what the engine does to them (mute, fade, flush, start, stop) is what a device would get.
    init(simulating plan: OutputPlan, rate: Double, bufferFrames: Int = 480, readback: AppliedFormat? = nil) throws {
        deviceID = 0
        self.plan = plan
        guard let ring = nrt_ring_create(Self.ringFrames(rate: rate, channels: plan.channels), UInt32(plan.channels)),
              let ctx = nrt_context_create(ring, UInt32(max(bufferFrames * 2, 4096))) else {
            throw CoreAudioError(-1, "allocate ring buffer")
        }
        self.ring = ring
        self.context = ctx
        applied = readback ?? AppliedFormat(sampleRate: rate, physicalBitDepth: 32, physicalIsInteger: false, virtualChannels: plan.deviceChannels,
                                exclusive: true, bufferFrames: bufferFrames, channelNames: plan.channels == 1 ? ["M"] : ["L", "R"],
                                speakerNames: [], streamCount: 1, integerMode: false)
        decodedLayout = readback == nil ? nil : Self.routeLayout(plan: plan, speakers: nil)
        latencyFrames = 0
        // As the real session sets them: a DoP plan's silence is idle frames behind the markers, never zeros.
        nrt_context_set_passthrough(ctx, plan.isPassthrough)
        nrt_context_set_dop(ctx, plan.mode == .dop)
        nrt_context_set_integer(ctx, applied.integerMode)
        nrt_context_set_unscaled(ctx, plan.sixteenBit == .requested)
        simulated = SimulatedOutput(context: ctx, channels: readback?.virtualChannels ?? plan.channels, rate: rate, bufferFrames: bufferFrames)
    }

    /// Whether the device has left the format this session set up under it: another app, Audio MIDI Setup or an
    /// AirPods microphone switch changed its rate, a stream's physical format (the bit depth the signal path names)
    /// or the format the I/O proc is handed. The I/O proc would go on sending samples made for the old rate, so the
    /// song plays too fast or too slow while the signal path still names the old format. Reads the device only after
    /// Core Audio said something changed or when rechecking a receiver before reuse.
    func formatChanged(recheck: Bool = false) -> Bool {
        if let carrier {
            guard carrier.isAlive else { return true }
            return (recheck || carrier.needsReadback) && !carrier.stillCarries()
        }
        if let simulated { return applied.exclusive && simulated.lostExclusive.withLock { $0 } }
        let noticed = formatNotice.withLock { noticed in defer { noticed = false }; return noticed }
        guard noticed || watch?.ready == false || recheck && applied.exclusive else { return false }
        if let watch { return !watch.verify { !readbackChanged() } }
        return readbackChanged()
    }

    private func readbackChanged() -> Bool {
        if applied.exclusive, groupResources == nil, DeviceControl.hogOwner(deviceID) != getpid() { return true }
        if groupResources == nil, plan.mode == .pcm, plan.spatial == .off, plan.channels > 2 {
            // A stereo preference on a wider interface leaves the discrete route unchanged.
            let current = DeviceQuery.speakerLayout(deviceID).flatMap {
                $0.channelCount > 2 && $0.hasSpeakerPositions ? $0.channelLabels : nil
            }
            if current != plan.destinationLabels { return true }
        }
        let streams = DeviceQuery.outputStreams(deviceID)
        let physicals = streams.compactMap { try? HAL.get($0, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription()) }
        if let encoded = plan.encodedFormatID {
            // An encoded format: still that format, as it was set up (anything else would be written wrongly).
            let virtual = streams.first.flatMap { try? HAL.get($0, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) }
            guard streams.count == 1, let physical = physicals.first, let virtual else { return true }
            return swappedWords != (virtual.mFormatFlags & kAudioFormatFlagIsBigEndian != 0)
                || !Self.carries(encoded, physical: physical, virtual: virtual, rate: applied.sampleRate, channels: plan.deviceChannels)
        }
        let rate = (try? HAL.get(deviceID, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))) ?? 0
        if abs(rate - applied.sampleRate) >= 0.5 { return true }
        if let group = groupResources {
            // The aggregate's streams say nothing about the depth of a member: compare each member with its own readback.
            let now = GroupApplied.members(group: group.group, plan: group.aggregate.plan, readback: group.readBack())
            if GroupApplied.changed(from: applied.members, to: now) { return true }
        }
        let virtuals = streams.compactMap { try? HAL.get($0, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) }
        if groupResources == nil {
            let known = !streams.isEmpty && physicals.count == streams.count
            if known != applied.physicalFormatKnown { return true }
            if let physical = Self.routeFormat(physicals, virtuals: virtuals, channels: plan.deviceChannels),
               Int(physical.mBitsPerChannel) != applied.physicalBitDepth { return true }
        }
        // Same rate and depth can still hide a switch between Float32 and Int32, or a different channel count,
        // either of which the render context would write wrongly.
        if virtuals.count != applied.streamCount
            || virtuals.reduce(0, { $0 + Int($1.mChannelsPerFrame) }) != applied.virtualChannels { return true }
        if plan.isPassthrough, !Self.pcmCarrier(plan, physicals: physicals, virtuals: virtuals, rate: rate) { return true }
        return !virtuals.allSatisfy { Self.renders(into: $0, rate: rate, integer: applied.integerMode) }
    }

    /// A compressed file format or a PCM stream at the carrier rate is insufficient.
    /// Require an explicit, fixed-width AC-4 link on both sides of the HAL.
    static func ac4Words(_ f: AudioStreamBasicDescription) -> Bool {
        f.mFormatID == DolbyAC4.formatID && f.mChannelsPerFrame == 2 && f.mBitsPerChannel == 16
            && f.mBytesPerFrame == 4 && f.mFramesPerPacket == 1 && f.mBytesPerPacket == 4
            && f.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsFloat) == 0
    }

    /// The I/O proc can swap the byte order of packed words, but cannot repack or mix a carrier.
    /// Some drivers omit the physical bit depth or stride. The virtual layout is what we write.
    static func encodedWords(_ f: AudioStreamBasicDescription, id: UInt32, channels: Int, physical: Bool = false) -> Bool {
        if id == DolbyAC4.formatID { return channels == 2 && ac4Words(f) }
        return f.mFormatID == id && Int(f.mChannelsPerFrame) == channels
            && (f.mBitsPerChannel == 16 || physical && f.mBitsPerChannel == 0)
            && (Int(f.mBytesPerFrame) == 2 * channels || physical && f.mBytesPerFrame == 0)
            && f.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsFloat) == 0
    }

    static func carries(_ id: UInt32, physical: AudioStreamBasicDescription, virtual: AudioStreamBasicDescription, rate: Double, channels: Int) -> Bool {
        abs(physical.mSampleRate - rate) < 0.5 && abs(virtual.mSampleRate - rate) < 0.5
            && encodedWords(physical, id: id, channels: channels, physical: true)
            && encodedWords(virtual, id: id, channels: channels)
    }

    /// The IOProc reads one native Float32 per sample. A planar stream has one channel per buffer.
    static func carrierFloat(_ f: AudioStreamBasicDescription) -> Bool {
        let columns = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? Int(f.mChannelsPerFrame) : 1
        return f.mFormatID == kAudioFormatLinearPCM && f.mBitsPerChannel == 32 && f.mChannelsPerFrame > 0
            && f.mFormatFlags & (kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsFloat) == kAudioFormatFlagIsFloat
            && Int(f.mBytesPerFrame) == 4 * columns
    }

    /// Valid bits may be padded (e.g. 24 in 32), but cannot exceed their container.
    static func integerCarrier(_ f: AudioStreamBasicDescription, minimum: UInt32) -> Bool {
        let columns = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 ? f.mChannelsPerFrame : 1
        return f.mFormatID == kAudioFormatLinearPCM && f.mChannelsPerFrame > 0 && f.mBitsPerChannel >= minimum
            && f.mFormatFlags & (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsFloat) == kAudioFormatFlagIsSignedInteger
            && UInt64(f.mBytesPerFrame) * 8 >= UInt64(f.mBitsPerChannel) * UInt64(columns)
    }

    /// The shallowest stream carrying any of the routed channels limits the signal path.
    /// Extra pairs get silence. A missing readback must never shift a later stream into its place.
    static func routeFormat(_ physicals: [AudioStreamBasicDescription], virtuals: [AudioStreamBasicDescription],
                            channels: Int) -> AudioStreamBasicDescription? {
        guard physicals.count == virtuals.count else { return nil }
        var remaining = channels
        var result: AudioStreamBasicDescription?
        for (physical, virtual) in zip(physicals, virtuals) where remaining > 0 {
            if physical.mBitsPerChannel < (result?.mBitsPerChannel ?? .max) { result = physical }
            remaining -= Int(virtual.mChannelsPerFrame)
        }
        return remaining <= 0 ? result : nil
    }

    /// Float32 delivery to an integer PCM link. Legacy IEC bursts need exactly one stereo stream.
    /// DoP may span several streams, but every used channel has to survive the physical format.
    static func pcmCarrier(_ plan: OutputPlan, physicals: [AudioStreamBasicDescription], virtuals: [AudioStreamBasicDescription], rate: Double) -> Bool {
        guard plan.isPassthrough, plan.encodedFormatID == nil, abs(rate - plan.deviceSampleRate) < 0.5,
              physicals.count == virtuals.count else { return false }
        if plan.mode == .bitstream {
            guard physicals.count == 1, physicals[0].mChannelsPerFrame == 2, plan.deviceChannels == 2,
                  Int(physicals[0].mBitsPerChannel) == plan.physicalBitDepth else { return false }
        }
        var remaining = plan.deviceChannels
        for (physical, virtual) in zip(physicals, virtuals) where remaining > 0 {
            guard integerCarrier(physical, minimum: plan.mode == .dop ? 24 : 16),
                  abs(physical.mSampleRate - plan.deviceSampleRate) < 0.5, physical.mChannelsPerFrame == virtual.mChannelsPerFrame,
                  carrierFloat(virtual), abs(virtual.mSampleRate - plan.deviceSampleRate) < 0.5 else { return false }
            remaining -= Int(physical.mChannelsPerFrame)
        }
        return remaining <= 0
    }

    /// Whether the render context can write `virtual` as set up: 32-bit linear PCM at `rate`, float, or
    /// packed signed integers in integer mode.
    static func renders(into virtual: AudioStreamBasicDescription, rate: Double, integer: Bool) -> Bool {
        virtual.mFormatID == kAudioFormatLinearPCM && virtual.mBitsPerChannel == 32 && abs(virtual.mSampleRate - rate) < 0.5
            && (integer ? virtual.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && virtual.mFormatFlags & kAudioFormatFlagIsFloat == 0
                            && virtual.mBytesPerFrame == 4 * virtual.mChannelsPerFrame
                        : virtual.mFormatFlags & kAudioFormatFlagIsFloat != 0)
    }

    // A stereo render on a wider device may gain speakers without a stream change.
    func watchSpeakerLayout(_ changed: @escaping @Sendable () -> Void) {
        if let listener = PropertyListener(deviceID, .output(kAudioDevicePropertyPreferredChannelLayout),
                                           queue: Self.formatQueue, changed) {
            formatListeners.append(listener)
        }
    }

    /// The display on a port can change without removing the Core Audio device or changing its current format.
    func watchReceiverFormats(_ changed: @escaping @Sendable () -> Void) {
        for stream in DeviceQuery.outputStreams(deviceID) {
            if let listener = PropertyListener(stream, .global(kAudioStreamPropertyAvailablePhysicalFormats), queue: Self.formatQueue, changed) {
                formatListeners.append(listener)
            }
        }
    }

    private func unwatchFormats() {
        for listener in formatListeners { listener.cancel() }
        formatListeners = []
    }

    func start() throws {
        if let packer {
            guard carrier?.stillCarries() == true else { throw CoreAudioError(kAudioHardwareNotRunningError, "TrueHD carrier") }
            packer.start(); isRunning = true; return
        }
        if let simulated, !isRunning { simulated.start(); isRunning = true; return }
        guard !isRunning, let ioProcID else { return }
        // Priming the decoder can outlast a change of owner or stream format.
        if plan.isPassthrough, formatChanged(recheck: true) {
            throw CoreAudioError(kAudioHardwareIllegalOperationError,
                                 plan.mode == .dop ? String(localized: "DoP requires exclusive, bit-transparent output")
                                                   : String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        try check(AudioDeviceStart(deviceID, ioProcID), "AudioDeviceStart")
        isRunning = true
    }

    /// DSD over PCM: a DAC stays in DSD only while every frame carries the DoP marker. While muted, holding for data or
    /// run dry, the I/O proc sends DSD silence behind the markers (see `nrt_context_set_dop`), so a DoP output keeps
    /// running through pauses, seeks and skips: stopping it makes the DAC drop out of DSD and lock again with a pop.
    var isDoP: Bool { plan.mode == .dop }
    /// Kept running through a pause (muted): DoP, so the DAC stays in DSD, and packed TrueHD, whose carrier never stops.
    var keepsRunning: Bool { isDoP || packer != nil }

    func stop() {
        // Packed: the session stops feeding the carrier; the carrier goes on with silence (the receiver stays locked).
        if let packer { packer.stop(); isRunning = false; return }
        if let simulated, isRunning { simulated.stop(); isRunning = false; return }
        guard isRunning, let ioProcID else { return }
        // DoP: the last frames the DAC gets are DSD silence, not a cut in the middle of the music.
        if isDoP { idleOut() }
        AudioDeviceStop(deviceID, ioProcID)
        isRunning = false
    }

    /// Mutes and waits a few I/O cycles, so idle frames reach the device before it stops.
    private func idleOut() {
        nrt_context_set_muted(context, true)
        let seconds = Self.idleOutSeconds(bufferFrames: applied.bufferFrames, sampleRate: applied.sampleRate)
        if seconds > 0 { usleep(useconds_t(seconds * 1_000_000)) }
    }

    /// Three I/O buffers (one being played, one queued, one more), at most 50 ms.
    static func idleOutSeconds(bufferFrames: Int, sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        return min(0.05, Double(max(bufferFrames, 1) * 3) / sampleRate)
    }

    /// How long a flush waits for the I/O proc to drop what's buffered before stopping the device instead.
    static let discardWait: TimeInterval = 0.25

    /// Discards buffered audio (seeks, skips). A DoP output that's running keeps running, muted: the I/O proc drops what's
    /// buffered on its next cycle and sends DSD silence until playback is unmuted, so the DAC stays locked in DSD.
    /// Anything else stops the device, as does a DoP output whose I/O proc doesn't get to it in time.
    func flush() {
        // Packed: what was rendered into the carrier plays out (at most its short lead); the ring and room history start over.
        if let packer { packer.flush(); isRunning = false; return }
        if isRunning, isDoP {
            nrt_context_set_muted(context, true)
            let target = nrt_context_discard(context)
            let deadline = Date().addingTimeInterval(Self.discardWait)
            while totalRead < target, Date() < deadline { usleep(1_000) }
            if totalRead >= target { return }
            log.notice("The DoP output didn't drop its buffer in time; stopping it")
        }
        stop()
        nrt_context_cancel_discard(context)
        nrt_ring_reset(ring)
        nrt_context_reset_history(context)   // room correction's delays and filters start the next position from silence
    }

    /// `restoreFormat` false: the next session configures the same device straight away (it keeps the hold).
    /// `idle`: the engine is letting the device go (a long pause, a stop, the end of the queue), not handing it to the
    /// next song's session.
    func invalidate(releaseHog: Bool, restoreFormat: Bool = true, idle: Bool = false) {
        unwatchFormats()
        if let packer, let carrier {
            // Kept for the next session (a song at another rate or channel count) unless the output is being let go.
            self.packer = nil
            carrier.detach(packer, release: releaseHog || restoreFormat || idle, releaseHog: releaseHog)
            isRunning = false
            nrt_context_destroy(context)
            nrt_ring_destroy(ring)
            return
        }
        stop()
        simulated?.shutdown()
        if let ioProcID { AudioDeviceDestroyIOProcID(deviceID, ioProcID) }
        ioProcID = nil
        nrt_context_destroy(context)
        nrt_ring_destroy(ring)
        if simulated != nil { return }
        if let group = groupResources {
            // A group: the aggregate goes (a new rate gets a new one) and the members are freed, or kept held for the next
            // session. There is no device format of its own to put back, and no hog on the aggregate.
            groupResources = nil
            // Held on only when the caller says the next session takes them over (not when a member has gone: that lets go).
            group.release(keepHolding: !releaseHog && !restoreFormat)
            return
        }
        // A lost hold can mean a different client or even a new DAC now owns this ID.
        guard !applied.exclusive || DeviceControl.hogOwner(deviceID) == getpid() else { return }
        // Leave the device on an ordinary (mixable Float32) format for whoever uses it next, and at its full depth after
        // "Match 16-bit sources": other apps' audio would otherwise be cut to 16 bits.
        // An encoded format (Dolby TrueHD) whenever the output is let go or left idle: on it, nothing else can play. A session
        // that follows at once sets the format it needs itself, PCM included (one change of the HDMI link, not two).
        if plan.encodedFormatID != nil, restoreFormat || releaseHog || idle { DeviceControl.restoreLinearPCM(deviceID) }
        if applied.exclusive, applied.integerMode || plan.sixteenBit == .requested, restoreFormat, simulated == nil {
            try? DeviceControl.apply(plan: OutputPlan(mode: .pcm, deviceSampleRate: applied.sampleRate,
                decodedSampleRate: applied.sampleRate, physicalBitDepth: plan.sixteenBit == .requested ? 32 : applied.physicalBitDepth,
                channels: plan.deviceChannels, dsdConvertedToPCM: false, reason: ""), to: deviceID)
        }
        // DoP's carrier rate (176.4 kHz and up for DSD64) is no music rate: a DAC let go at it shows it, and whatever
        // plays next is resampled to it. Put back the rate it had before Vespertine changed it, while still held.
        if idle, releaseHog, plan.mode == .dop, applied.exclusive, let rate = DeviceRestore.originalRate(deviceID),
           abs(rate - applied.sampleRate) >= 0.5 {
            try? DeviceControl.setNominalRate(rate, on: deviceID)
        }
        if releaseHog, applied.exclusive { DeviceControl.releaseHog(deviceID) }
    }

    /// Packed: what is written and not yet heard, the carrier's lead included, so a drain waits until the receiver has it all.
    var readableFrames: Int {
        guard packer != nil else { return Int(nrt_ring_readable(ring)) }
        let written = totalWritten
        return Int(written - min(totalRead, written))
    }
    var writableFrames: Int { Int(nrt_ring_writable(ring)) }
    var totalWritten: UInt64 { nrt_ring_total_written(ring) }
    /// The ring position heard: what the I/O proc has read, or for packed TrueHD, what the carrier has sent of it.
    var totalRead: UInt64 { packer?.heardRead ?? nrt_ring_total_read(ring) }

    /// Packed TrueHD: frames the render context (and so its meters and taps) runs ahead of what is heard. 0 otherwise.
    var renderLead: Int {
        guard packer != nil else { return 0 }
        let rendered = nrt_ring_total_read(ring)
        return Int(rendered - min(totalRead, rendered))
    }

    /// Readings of the meters not yet heard (packed TrueHD), by when they were taken.
    private var delayedPeaks: [(at: TimeInterval, peaks: [Float])] = []

    /// The peak of each of the first `channels` channels since the last call. Packed TrueHD: the readings are held back by
    /// `renderLead`, so the meters move with what is heard, not with what the carrier's worker rendered ahead of it.
    func takePeaks(channels: Int) -> [Float] {
        let now = (0..<channels).map { nrt_context_take_peak(context, UInt32($0)) }
        guard packer != nil else { return now }
        let clock = ProcessInfo.processInfo.systemUptime
        delayedPeaks.append((clock, now))
        let lead = Double(renderLead) / applied.sampleRate
        var out = [Float](repeating: 0, count: channels)
        while let first = delayedPeaks.first, first.at <= clock - lead {
            for c in 0..<min(channels, first.peaks.count) { out[c] = max(out[c], first.peaks[c]) }
            delayedPeaks.removeFirst()
        }
        if delayedPeaks.count > 64 { delayedPeaks.removeFirst(delayedPeaks.count - 64) }
        return out
    }
}

/// Stateless device operations.
public enum DeviceControl {
    // MARK: Exclusive access

    public static func hogOwner(_ device: AudioObjectID) -> pid_t {
        (try? HAL.get(device, .global(kAudioDevicePropertyHogMode), initial: pid_t(-1))) ?? -1
    }

    /// Takes exclusive (hog) access. Returns true when this process owns the device.
    @discardableResult
    static func acquireHog(_ device: AudioObjectID) -> Bool {
        let me = getpid()
        let owner = hogOwner(device)
        if owner == me { return true }
        if owner != -1 { return false }
        try? HAL.set(device, .global(kAudioDevicePropertyHogMode), me)
        return hogOwner(device) == me
    }

    static func releaseHog(_ device: AudioObjectID) {
        guard hogOwner(device) == getpid() else { return }
        try? HAL.set(device, .global(kAudioDevicePropertyHogMode), pid_t(-1))
    }

    // MARK: Format

    /// The physical format to ask for at `rate`: linear PCM with at least `channels` channels, integer before float, the
    /// song's word length (`bitDepth`) before any other, then the deepest; the current channel count, mixable. Nil: none fits.
    /// `exactChannels`: bitstream. Its words go out on two channels, and an HDMI receiver reads an IEC 61937 burst
    /// (Dolby, DTS) only from a two-channel signal: sent inside an eight-channel link left over from a surround song, it was
    /// taken as PCM and played as hiss. Refuse any wider link.
    /// `narrowOnRateChange`: stereo or mono to an HDMI receiver. PCM keeps the width it finds so that songs at the same rate
    /// don't renegotiate the link (a receiver takes a second or two to lock, and on some links each new lock can start the
    /// channels in another order). When the rate changes the link renegotiates anyway: then stereo goes out on two channels,
    /// not inside the eight a surround song left, so the receiver treats it as stereo and its stereo modes apply. Songs at the
    /// same rate keep the eight-channel link: narrowing there would add a renegotiation of its own.
    static func bestPhysicalFormat(_ available: [AudioStreamRangedDescription], rate: Double, channels: Int, bitDepth: Int,
                                   current: AudioStreamBasicDescription?, exactChannels: Bool = false,
                                   narrowOnRateChange: Bool = false) -> AudioStreamBasicDescription? {
        let candidates = available.filter {
            $0.mFormat.mFormatID == kAudioFormatLinearPCM
                && rate >= $0.mSampleRateRange.mMinimum - 0.5 && rate <= $0.mSampleRateRange.mMaximum + 0.5
                && $0.mFormat.mChannelsPerFrame >= channels
                && (!exactChannels || ($0.mFormat.mChannelsPerFrame == channels
                    && OutputSession.integerCarrier($0.mFormat, minimum: 16)))
        }
        let renegotiates = current.map {
            abs($0.mSampleRate - rate) >= 0.5 || $0.mFormatID != kAudioFormatLinearPCM || Int($0.mBitsPerChannel) != bitDepth
        } ?? true
        let wantedChannels = exactChannels || (narrowOnRateChange && renegotiates) ? UInt32(max(channels, 0))
            : max(current?.mChannelsPerFrame ?? 0, UInt32(max(channels, 0)))
        func score(_ r: AudioStreamRangedDescription) -> Int {
            var s = 0
            if r.mFormat.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 { s += 1000 }
            if Int(r.mFormat.mBitsPerChannel) == bitDepth { s += 500 }
            s += Int(r.mFormat.mBitsPerChannel)
            if r.mFormat.mChannelsPerFrame == wantedChannels { s += 200 }
            if r.mFormat.mFormatFlags & kAudioFormatFlagIsNonMixable == 0 { s += 50 } // we render Float32 through the mixer-less HAL path
            return s
        }
        guard var best = candidates.max(by: { score($0) < score($1) })?.mFormat else { return nil }
        best.mSampleRate = rate
        return best
    }

    static func isSameFormat(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
        a.mFormatID == b.mFormatID && a.mSampleRate == b.mSampleRate && a.mBitsPerChannel == b.mBitsPerChannel && a.mFormatFlags == b.mFormatFlags
            && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBytesPerFrame == b.mBytesPerFrame
    }

    // An accepted request with no matching readback is inconclusive. A slow switch
    // must not become a permanent format refusal. Share the polling budget across
    // the attempts, restoration and PCM fallback of one synchronous open.
    static let switchTimedOut = OSStatus(ETIMEDOUT)
    @TaskLocal static var switchDeadline: TimeInterval = .infinity

    static func waitForFormat(now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                              sleep: (useconds_t) -> Void = { usleep($0) }, matches: () -> Bool) throws {
        let deadline = min(now() + 2, switchDeadline)
        while !matches() {
            guard now() < deadline else {
                throw CoreAudioError(switchTimedOut, String(localized: "Bitstream requires exclusive, bit-transparent output"))
            }
            sleep(10_000)
        }
        sleep(settleMicroseconds)
    }

    /// A depth preference is best effort for music. Passthrough needs the actual
    /// integer carrier, so let its caller distinguish a refusal from a timeout.
    static func applyBestPhysicalFormat(stream: AudioStreamID, rate: Double, channels: Int, bitDepth: Int, exactChannels: Bool = false,
                                        narrowOnRateChange: Bool = false, required: Bool = false) throws {
        let current = try? HAL.get(stream, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription())
        guard let best = bestPhysicalFormat(DeviceQuery.physicalFormats(stream), rate: rate, channels: channels, bitDepth: bitDepth, current: current,
                                            exactChannels: exactChannels, narrowOnRateChange: narrowOnRateChange),
              !(current.map { isSameFormat($0, best) } ?? false) else { return }
        do {
            try HAL.set(stream, .global(kAudioStreamPropertyPhysicalFormat), best)
            try waitForFormat {
                guard let now = try? HAL.get(stream, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription()) else { return false }
                return now.mFormatID == kAudioFormatLinearPCM && now.mBitsPerChannel == best.mBitsPerChannel
                    && (!exactChannels || now.mChannelsPerFrame == best.mChannelsPerFrame) && abs(now.mSampleRate - rate) < 0.5
            }
        } catch {
            if required { throw error }
            log.error("physical format change failed: \(String(describing: error))")
        }
    }

    /// The format to ask for to put a stream in the encoded format `id`: the device's own description of it with
    /// `channels` channels, at `rate`. Nil: the stream doesn't offer it.
    static func encodedFormat(_ available: [AudioStreamRangedDescription], id: UInt32, rate: Double, channels: Int) -> AudioStreamBasicDescription? {
        guard var format = available.first(where: {
            OutputSession.encodedWords($0.mFormat, id: id, channels: channels, physical: true)
                && rate >= $0.mSampleRateRange.mMinimum - 0.5 && rate <= $0.mSampleRateRange.mMaximum + 0.5
        })?.mFormat else { return nil }
        format.mSampleRate = rate
        return format
    }

    /// Sets a single-stream device to an encoded format (Dolby TrueHD in MAT frames) and waits for the hardware to report
    /// it. Thrown, not logged: nothing but that format may be written the words.
    /// `trueHDRate`: the rate of the TrueHD stream to come. When the device is still on TrueHD from a stream the receiver
    /// can't follow with this one (`TrueHDUnits.isQuadRate`), the link goes through linear PCM once so the receiver starts afresh.
    static func applyEncodedFormat(_ id: UInt32, device: AudioObjectID, stream: AudioStreamID?, rate: Double, channels: Int,
                                   trueHDRate: Double? = nil) throws {
        func refused() -> CoreAudioError {
            log.error("encoded format \(id, privacy: .public) at \(rate, privacy: .public) Hz on \(channels, privacy: .public) channels: not offered, or not taken")
            return CoreAudioError(kAudioDeviceUnsupportedFormatError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        guard hogOwner(device) == getpid() else {
            throw CoreAudioError(kAudioHardwareIllegalOperationError, String(localized: "Bitstream requires exclusive, bit-transparent output"))
        }
        guard let stream else { throw CoreAudioError(switchTimedOut, String(localized: "Bitstream requires exclusive, bit-transparent output")) }
        let available = try HAL.getArray(stream, .global(kAudioStreamPropertyAvailablePhysicalFormats), of: AudioStreamRangedDescription.self)
        guard let format = encodedFormat(available, id: id, rate: rate, channels: channels) else { throw refused() }
        func current() -> AudioStreamBasicDescription? {
            try? HAL.get(stream, .global(kAudioStreamPropertyPhysicalFormat), initial: AudioStreamBasicDescription())
        }
        func took() -> Bool {
            current().map { OutputSession.encodedWords($0, id: id, channels: channels, physical: true) && abs($0.mSampleRate - rate) < 0.5 } ?? false
        }
        let quad = trueHDRate.map(TrueHDUnits.isQuadRate) ?? false
        let before = lastQuadRate.withLock { $0.updateValue(quad, forKey: device) }
        // The carrier's rate may change too (705.6 to 768 kHz): the receiver holds on to the old stream just the same.
        let fresh = current()?.mFormatID == id && needsFreshLink(from: before, to: quad)
        if took(), !fresh { return }   // kept from the previous song
        if fresh {
            restoreLinearPCM(device)
            playSilence(on: device, seconds: 0.6)
            log.notice("link set up again before a 176.4 or 192 kHz TrueHD stream")
        }
        try HAL.set(stream, .global(kAudioStreamPropertyPhysicalFormat), format)
        try waitForFormat(matches: took)
    }

    /// Runs a held device on digital silence for a moment. HDMI sends a new format only once the device runs in it: a
    /// format set and changed back while it is stopped never reaches the receiver. A quarter of a second was too
    /// short for a Pioneer SC-81 still locking on to the song before (3 of 18 jumps missed it); half a second never was.
    private static func playSilence(on device: AudioObjectID, seconds: Double) {
        var id: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&id, device, nil) { _, _, _, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }
        guard status == noErr, let id else { return }
        defer { AudioDeviceDestroyIOProcID(device, id) }
        guard AudioDeviceStart(device, id) == noErr else { return }
        usleep(useconds_t(seconds * 1_000_000))
        AudioDeviceStop(device, id)
        settle()
    }

    /// Whether the last encoded stream sent to each device was a TrueHD one at four times the base rate.
    private static let lastQuadRate = OSAllocatedUnfairLock(initialState: [AudioObjectID: Bool]())

    /// The device is already on TrueHD: whether the receiver needs the link set up again. Not known (nil): it does.
    static func needsFreshLink(from before: Bool?, to quad: Bool) -> Bool { quad && before != true }

    /// Puts a single-stream device left in an encoded format back on linear PCM: the format it had before Vespertine
    /// changed it when that is known, else its best two-channel one at 48 kHz.
    static func restoreLinearPCM(_ device: AudioObjectID) {
        let streams = DeviceQuery.outputStreams(device)
        guard streams.count == 1, let stream = streams.first, hogOwner(device) == getpid() else { return }
        let io = DeviceRestore.StreamFormatIO.hal(stream)
        guard io.read(kAudioStreamPropertyPhysicalFormat)?.mFormatID != kAudioFormatLinearPCM else { return }
        if let original = DeviceRestore.original(device), original.physical?.mFormatID == kAudioFormatLinearPCM {
            DeviceRestore.putBack(physical: original.physical, virtual: original.virtual, io: io)
            if io.read(kAudioStreamPropertyPhysicalFormat)?.mFormatID == kAudioFormatLinearPCM { return }
        }
        try? applyBestPhysicalFormat(stream: stream, rate: 48_000, channels: 2, bitDepth: 24)
    }

    static func physicalRequest(_ plan: OutputPlan, transport: UInt32, held: Bool) -> (bits: Int, narrow: Bool) {
        let receiver = transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort
        // The engine requests 16 bits before taking the device. If the hold failed, use full depth and keep the width.
        let bits = !held && plan.sixteenBit == .requested ? 32 : plan.physicalBitDepth
        return (bits, held && receiver && plan.mode == .pcm && plan.deviceChannels <= 2)
    }

    /// Switches the device's nominal rate (and, for single-stream devices, the physical format) to
    /// match `plan`. Multi-stream devices (aggregates, many interfaces and receivers) keep each
    /// stream's channel layout; channels are spread across the streams in order.
    static func apply(plan: OutputPlan, to device: AudioObjectID, held: Bool = false) throws {
        DeviceRestore.remember(device)
        let rate = plan.deviceSampleRate
        let streams = DeviceQuery.outputStreams(device)
        if let encoded = plan.encodedFormatID {
            if encoded == DolbyAC4.formatID {
                let transport = try HAL.get(device, .global(kAudioDevicePropertyTransportType), initial: UInt32(0))
                guard transport == kAudioDeviceTransportTypeHDMI else {
                    throw CoreAudioError(kAudioDeviceUnsupportedFormatError,
                                         String(localized: "Bitstream requires exclusive, bit-transparent output"))
                }
            }
            try applyEncodedFormat(encoded, device: device, stream: streams.count == 1 ? streams.first : nil, rate: rate, channels: plan.deviceChannels,
                                   trueHDRate: plan.trueHDRate)
            return
        }
        if streams.count == 1, let stream = streams.first {
            // Stereo and mono PCM to an HDMI or DisplayPort receiver: two channels when the link renegotiates anyway.
            let transport = (try? HAL.get(device, .global(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0
            let request = physicalRequest(plan, transport: transport, held: held)
            try applyBestPhysicalFormat(stream: stream, rate: rate, channels: plan.deviceChannels, bitDepth: request.bits,
                                        exactChannels: plan.mode == .bitstream, narrowOnRateChange: request.narrow, required: plan.isPassthrough)
        }

        try setNominalRate(rate, on: device)

        // The IOProc writes Float32; make sure every stream's virtual format is Float32 at the new rate.
        let single = streams.count == 1
        for stream in streams {
            guard let virtual = try? HAL.get(stream, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription()) else { continue }
            func usable(_ format: AudioStreamBasicDescription) -> Bool {
                if plan.isPassthrough {
                    return OutputSession.carrierFloat(format) && (plan.mode != .bitstream || format.mChannelsPerFrame == 2)
                }
                return format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
            }
            if usable(virtual), !plan.isPassthrough || abs(virtual.mSampleRate - rate) < 0.5 { continue }
            let available = try HAL.getArray(stream, .global(kAudioStreamPropertyAvailableVirtualFormats), of: AudioStreamRangedDescription.self)
            if var float = available.first(where: {
                usable($0.mFormat)
                    && rate >= $0.mSampleRateRange.mMinimum - 0.5 && rate <= $0.mSampleRateRange.mMaximum + 0.5
                    && (!single || $0.mFormat.mChannelsPerFrame >= plan.deviceChannels)
                    && $0.mFormat.mChannelsPerFrame == (single ? $0.mFormat.mChannelsPerFrame : virtual.mChannelsPerFrame)
            })?.mFormat {
                float.mSampleRate = rate
                try HAL.set(stream, .global(kAudioStreamPropertyVirtualFormat), float)
                settle()
            } else {
                throw CoreAudioError(kAudioDeviceUnsupportedFormatError,
                                     String(localized: "set a Float32 format at \(SampleRate.format(rate)) kHz", comment: "Followed by “failed: <error code>”."))
            }
        }
    }

    /// Switches a single-stream device to non-mixable 32-bit integer (integer mode). Only possible while
    /// hogged. Devices take it through the physical format (the virtual format follows); setting only the
    /// virtual format is accepted but ignored by some (e.g. USB Audio Class DACs). Returns whether it took.
    static func setIntegerFormat(on device: AudioObjectID, plan: OutputPlan, rate: Double) -> Bool {
        let streams = DeviceQuery.outputStreams(device)
        guard streams.count == 1, let stream = streams.first else { return false }
        func isInteger32NonMixable(_ f: AudioStreamBasicDescription) -> Bool {
            f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
                && f.mFormatFlags & kAudioFormatFlagIsNonMixable != 0 && f.mFormatFlags & kAudioFormatFlagIsFloat == 0
                && f.mBitsPerChannel == 32 && f.mBytesPerFrame == 4 * f.mChannelsPerFrame
        }
        func current() -> AudioStreamBasicDescription? {
            try? HAL.get(stream, .global(kAudioStreamPropertyVirtualFormat), initial: AudioStreamBasicDescription())
        }
        func took() -> Bool { current().map { isInteger32NonMixable($0) && abs($0.mSampleRate - rate) < 0.5 } ?? false }
        if took() { return true }   // kept from the previous song
        func matching(_ list: [AudioStreamRangedDescription]) -> AudioStreamBasicDescription? {
            guard var f = list.first(where: {
                isInteger32NonMixable($0.mFormat) && Int($0.mFormat.mChannelsPerFrame) >= plan.deviceChannels
                    && rate >= $0.mSampleRateRange.mMinimum - 0.5 && rate <= $0.mSampleRateRange.mMaximum + 0.5
            })?.mFormat else { return nil }
            f.mSampleRate = rate
            return f
        }
        let physical = matching(DeviceQuery.physicalFormats(stream))
        let virtual = matching((try? HAL.getArray(stream, .global(kAudioStreamPropertyAvailableVirtualFormats), of: AudioStreamRangedDescription.self)) ?? [])
        for (selector, format) in [(kAudioStreamPropertyPhysicalFormat, physical), (kAudioStreamPropertyVirtualFormat, virtual)] {
            guard let format, (try? HAL.set(stream, .global(selector), format)) != nil else { continue }
            // Format changes are asynchronous: wait (bounded) for the device to report it.
            let deadline = min(ProcessInfo.processInfo.systemUptime + 1.5, switchDeadline)
            while ProcessInfo.processInfo.systemUptime < deadline { if took() { settle(); return true }; usleep(10_000) }
        }
        return took()
    }

    static func setNominalRate(_ rate: Double, on device: AudioObjectID) throws {
        let current = try HAL.get(device, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))
        if abs(current - rate) < 0.5 { return }
        try HAL.set(device, .global(kAudioDevicePropertyNominalSampleRate), Float64(rate))
        try waitForRate(rate) {
            try? HAL.get(device, .global(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))
        }
    }

    /// A driver can echo the request before the clock locks. Confirm the rate after settling,
    /// including a final poll at the deadline for a device that takes the full three seconds.
    static func waitForRate(_ rate: Double, now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                            sleep: (useconds_t) -> Void = { usleep($0) }, read: () -> Double?) throws {
        let deadline = min(now() + 3, switchDeadline)
        func matches() -> Bool { read().map { abs($0 - rate) < 0.5 } ?? false }
        while true {
            if matches() {
                sleep(settleMicroseconds)
                if matches() { return }
            }
            if now() >= deadline { break }
            sleep(10_000)
        }
        throw CoreAudioError(switchTimedOut,
                             String(localized: "device did not switch to \(Int(rate.rounded())) Hz", comment: "Followed by “failed: <error code>”."))
    }

    /// A format or rate change reads back before macOS has finished telling this process about it (it pauses and
    /// resumes the device's I/O around each one). Starting the next change, or the device, while that is still going
    /// on is how the device ended up paused for good; a short pause lets each change finish first.
    static func settle() { usleep(settleMicroseconds) }
    private static let settleMicroseconds: useconds_t = 60_000

    // MARK: Hardware volume

    static func channelLevels(_ device: AudioObjectID, elements: [UInt32]) -> [Float]? {
        guard !elements.isEmpty else { return nil }
        return try? elements.map {
            try HAL.get(device, .output(kAudioDevicePropertyVolumeScalar, element: $0), initial: Float32(0))
        }
    }

    public static func hardwareVolume(_ device: AudioObjectID) -> Float? {
        guard let values = channelLevels(device, elements: DeviceQuery.volumeElements(device)) else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }

    @discardableResult
    public static func setHardwareVolume(_ device: AudioObjectID, _ value: Float) -> Bool {
        let elements = DeviceQuery.volumeElements(device)
        return setLevels(device, elements: elements, levels: Array(repeating: value, count: elements.count))
    }

    static func setLevels(_ device: AudioObjectID, elements: [UInt32], levels: [Float],
                          write: (AudioObjectID, UInt32, Float) throws -> Void = {
                              try HAL.set($0, .output(kAudioDevicePropertyVolumeScalar, element: $1), $2)
                          }) -> Bool {
        guard !elements.isEmpty, elements.count == levels.count else { return false }
        var complete = true
        // A failed channel must not prevent the remaining speakers from being muted.
        for (element, level) in zip(elements, levels) {
            do { try write(device, element, max(0, min(1, level))) }
            catch { complete = false }
        }
        return complete
    }

    /// One output watch, called on its serial device queue. A slider move discards the old balance.
    public final class VolumeWriter: Sendable {
        private let saved = Locked<[UInt32: Float]>([:])

        public init() {}

        public func discardRestore() {
            saved.withLock { $0.removeAll() }
        }

        func levels(_ value: Float, restoring: Bool, step: VolumeControls.Action? = nil, elements: [UInt32], current: [Float]?) -> [Float] {
            saved.withLock { previous in
                if !previous.isEmpty, Set(previous.keys) != Set(elements) { previous.removeAll() }
                if let step, elements.count > 1, value > 0, !restoring {
                    guard let current, current.count == elements.count else { return [] }
                    // A step down to zero kept the balance for the first step back up.
                    let silent = !current.contains(where: { $0 > 0 })
                    if silent, step == .down { return current }
                    let basis = silent ? elements.map { previous[$0] ?? 0 } : current
                    let mean = basis.reduce(0, +) / Float(basis.count)
                    guard mean > 0, let peak = basis.max() else { return current }
                    let scale = min(value / mean, 1 / peak)
                    // The knob may have moved while this key was queued.
                    let factor = silent ? scale : (step == .down ? min(1, scale) : max(1, scale))
                    previous.removeAll()
                    return basis.map { $0 * factor }
                }
                if value == 0 {
                    if let current, current.contains(where: { $0 > 0 }) {
                        previous = Dictionary(uniqueKeysWithValues: zip(elements, current))
                    }
                } else {
                    defer { previous.removeAll() }
                    if restoring {
                        // A quick unmute can overtake a mute still waiting in the queue.
                        if let current, previous.isEmpty || current.contains(where: { $0 > 0 }) { return current }
                        return elements.map { previous[$0] ?? 0 }
                    }
                }
                return Array(repeating: value, count: elements.count)
            }
        }

        public func set(_ device: AudioObjectID, _ value: Float, restoring: Bool, step: VolumeControls.Action? = nil) -> Bool {
            let elements = DeviceQuery.volumeElements(device)
            let current = value == 0 || restoring || step != nil && elements.count > 1 ? channelLevels(device, elements: elements) : nil
            let next = levels(value, restoring: restoring, step: step, elements: elements, current: current)
            return setLevels(device, elements: elements, levels: next)
        }
    }

    // MARK: The Mac's sound output

    /// The device macOS sends system sound to, and applies volume keys / headphone controls to.
    public static func systemOutputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// Makes `device` the Mac's sound output (what choosing it in Control Center does).
    @discardableResult
    public static func setSystemOutputDevice(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = device
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }

    /// Whether any other process is currently sending audio to `device` (shared mode mixes it in).
    public static func otherProcessesPlaying(to device: AudioObjectID) -> Bool {
        let me = getpid()
        let processes = (try? HAL.getArray(AudioObjectID(kAudioObjectSystemObject),
                                           .global(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self)) ?? []
        for process in processes {
            guard let pid = try? HAL.get(process, .global(kAudioProcessPropertyPID), initial: pid_t(0)), pid != me,
                  (try? HAL.get(process, .global(kAudioProcessPropertyIsRunningOutput), initial: UInt32(0))) == 1 else { continue }
            let devices = (try? HAL.getArray(process, .output(kAudioProcessPropertyDevices), of: AudioObjectID.self)) ?? []
            if devices.contains(device) { return true }
        }
        return false
    }

    public static func hardwareVolumeDecibels(_ device: AudioObjectID) -> Float? {
        guard let element = DeviceQuery.volumeElements(device).first else { return nil }
        return try? HAL.get(device, .output(kAudioDevicePropertyVolumeDecibels, element: element), initial: Float32(0))
    }
}

/// How the spectrum and visualizer taps fold a bed to left and right, by speaker: the front pair as it is, the centre and
/// every speaker on a side at -3 dB (the centre on both), the LFE at -6 dB on both, heights and the rest not at all.
func tapMix(labels: [AudioChannelLabel]) -> (left: [Float], right: [Float]) {
    let k = Float(0.5.squareRoot())
    var left = [Float](repeating: 0, count: labels.count), right = left
    for (c, label) in labels.enumerated() {
        switch ChannelLayouts.canonical(label) {
        case kAudioChannelLabel_Left: left[c] = 1
        case kAudioChannelLabel_Right: right[c] = 1
        case kAudioChannelLabel_Center: left[c] = k; right[c] = k
        case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2, kAudioChannelLabel_LFE3: left[c] = 0.5; right[c] = 0.5
        case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RearSurroundLeft,
             kAudioChannelLabel_LeftCenter, kAudioChannelLabel_LeftWide: left[c] = k
        case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect, kAudioChannelLabel_RearSurroundRight,
             kAudioChannelLabel_RightCenter, kAudioChannelLabel_RightWide: right[c] = k
        case kAudioChannelLabel_CenterSurround: left[c] = 0.5; right[c] = 0.5
        default: break
        }
    }
    return (left, right)
}

/// Tells `context`'s taps the order of the bed it plays (see `tapMix`).
func applyTapMix(_ context: OpaquePointer, labels: [AudioChannelLabel]) {
    guard labels.count > 2, labels.count <= Int(NRT_METER_CHANNELS) else { return }
    let mix = tapMix(labels: labels)
    nrt_context_set_tap_mix(context, mix.left, mix.right, UInt32(labels.count))
}
