// swift-tools-version: 6.2
//
// Vespertine: a surround and hi-res music player for macOS.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import PackageDescription
import Foundation

// Only an adjacent checkout with the Stageweft API enables the source build.
// Shipped binaries remain self-contained. Numeric tables stay outside the app.
let stageweftPath = "../../../ac4-decoder"
let hasStageweft = FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().appendingPathComponent(stageweftPath + "/include/cac4.h").path)
let stageweftPackage: [Package.Dependency] = hasStageweft ? [.package(path: stageweftPath)] : []
// The decoder also supports its old Swift import name. Alias that shim
// here so the binary target can keep its original name and module map.
let stageweftProduct: [Target.Dependency] = hasStageweft ? [
    .product(name: "Stageweft", package: "ac4-decoder"),
    .product(name: "VespertineAC4", package: "ac4-decoder",
             moduleAliases: ["VespertineAC4": "StageweftCompatibility"]),
] : []

let package = Package(
    name: "VespertineKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VespertineAudio", targets: ["VespertineAudio"]),
        .library(name: "VespertineLibrary", targets: ["VespertineLibrary"]),
        .library(name: "VespertineVisualizer", targets: ["VespertineVisualizer"]),
        .library(name: "VespertineUPnP", targets: ["VespertineUPnP"]),
        .library(name: "VespertineAirPlay", targets: ["VespertineAirPlay"]),
        .library(name: "VespertineStreaming", targets: ["VespertineStreaming"]),
        .library(name: "VespertineOpenSubsonic", targets: ["VespertineOpenSubsonic"]),
        .library(name: "VespertineTidal", targets: ["VespertineTidal"]),
    ],
    dependencies: stageweftPackage + [
        .package(url: "https://github.com/sbooth/SFBAudioEngine", exact: "0.14.0"),
        // TagLib itself (the copy SFBAudioEngine already builds), for the property map its writer doesn't use.
        .package(url: "https://github.com/sbooth/CXXTagLib", from: "2.3.2"),
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.11.0"),
        .package(path: "../VespertineAnalysis"),
        // Speaker layouts and Spatial Audio beds, shared with the iPhone player (VespertineChannels).
        .package(path: "../VespertineRemoteKit"),
        // The iPhone's decoders for APE, WavPack, Ogg Vorbis and Opus: only the tests use them here, to hold them to the
        // Mac's own decoding of the same files.
        .package(path: "../VespertineDecoders"),
    ],
    targets: [
        // Real-time pieces (ring buffer, IOProc, meters) in plain C so the render
        // thread never touches the Swift runtime, locks or the allocator.
        .target(
            name: "CVespertineRT",
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]
        ),
        // MacinDecode AC-4 channel PCM (scripts/build-ac4-decoder.sh).
        .binaryTarget(name: "VespertineAC4", path: "Vendor/VespertineAC4.xcframework"),
        // Additional codecs and containers (scripts/build-dts-decoder.sh).
        .binaryTarget(name: "FFmpegDCA", path: "Vendor/FFmpegDCA.xcframework"),
        .target(name: "CVespertineDTS", dependencies: ["FFmpegDCA", "VespertineAC4"]),
        // libwavpack with DSD support, prefixed so it can't meet the WavPack inside SFBAudioEngine, which leaves DSD out
        // (scripts/build-wavpack-dsd.sh).
        .binaryTarget(name: "WavPackDSD", path: "Vendor/WavPackDSD.xcframework"),
        .target(name: "CVespertineWavPack", dependencies: ["WavPackDSD"]),
        // Decoder calls with C++/Objective-C exceptions caught (a damaged file must not crash the app).
        // Also the input source that lets a decoder read a share file while it is still being copied (see NetworkPlaybackCache).
        .target(name: "CVespertineGuard",
                dependencies: [.product(name: "SFBAudioEngine", package: "SFBAudioEngine")],
                linkerSettings: [.linkedFramework("AVFAudio"), .linkedLibrary("c++")]),
        // Every value of multi-valued tags (several artists, genres, MusicBrainz IDs), which SFBAudioEngine's writer cuts to one.
        .target(name: "CVespertineTags", dependencies: [.product(name: "taglib", package: "CXXTagLib")]),
        .target(
            name: "VespertineAudio",
            dependencies: stageweftProduct + [
                "CVespertineRT",
                "CVespertineDTS",
                "CVespertineGuard",
                .product(name: "SFBAudioEngine", package: "SFBAudioEngine"),
                "CVespertineWavPack",
                .product(name: "VespertineAnalysisCore", package: "VespertineAnalysis"),
                .product(name: "VespertineChannels", package: "VespertineRemoteKit"),
            ],
            // The known-DoP-DAC list (dop-dacs.json), read by DoPDACList.bundled.
            resources: [.copy("Resources/dop-dacs.json")],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("Accelerate"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(
            name: "VespertineLibrary",
            dependencies: [
                "VespertineAudio",
                "CVespertineTags",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "SFBAudioEngine", package: "SFBAudioEngine"),
            ],
            linkerSettings: [.linkedFramework("NetFS")]
        ),
        // Network renderers (UPnP AV / OpenHome): discovery, control, and the HTTP server they pull the music from.
        .target(
            name: "VespertineUPnP",
            dependencies: ["VespertineAudio", .product(name: "SFBAudioEngine", package: "SFBAudioEngine")]
        ),
        // AirPlay 1 (RAOP) receivers: Bonjour discovery, the RTSP/RTP session, ALAC encoding and the engine-shaped playback.
        .target(
            name: "VespertineAirPlay",
            dependencies: ["VespertineAudio", "VespertineUPnP"],
            linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("Security"), .linkedFramework("Network"),
                            .linkedFramework("SystemConfiguration")]
        ),
        // Music servers and services: what a provider is, and the rules every one is held to (docs/STREAMING.md).
        .target(
            name: "VespertineStreaming",
            dependencies: ["VespertineAudio", "VespertineLibrary"],
            linkerSettings: [.linkedFramework("Security")]
        ),
        // The OpenSubsonic provider: the listener's own server (Navidrome, Gonic, Airsonic and the like).
        .target(name: "VespertineOpenSubsonic", dependencies: ["VespertineStreaming", "VespertineAudio", "VespertineLibrary"]),
        // TIDAL (unofficial, beta): the listener's own TIDAL subscription through the streaming core. Mac only: the phone app's
        // licence exception can't take it. Its client credentials come from a git-ignored resource of a release build or from
        // the listener's own file, never from the repository (docs/STREAMING.md, rule 2).
        .target(name: "VespertineTidal", dependencies: ["VespertineStreaming", "VespertineAudio", "VespertineLibrary"],
                linkerSettings: [.linkedFramework("Security")]),
        // The visualizer window's analysis (FFT, bands, beats) and Metal renderer. Reads a copy of the samples only.
        .target(
            name: "VespertineVisualizer",
            linkerSettings: [.linkedFramework("Accelerate"), .linkedFramework("Metal"), .linkedFramework("MetalKit")]
        ),
        // Renders the visualizer offline from a decoded file, frame by frame (screenshots, recordings, timing).
        .executableTarget(name: "vespertine-visualize", dependencies: ["VespertineVisualizer"]),
        // Renders the album stage (the 3D ways of browsing albums) offline, to a PNG (screenshots, timing).
        .executableTarget(name: "vespertine-stage", dependencies: ["VespertineVisualizer"]),
        // Generates a demo library of original, synthesized music with artwork (for development and screenshots).
        .executableTarget(
            name: "vespertine-demo",
            dependencies: [
                "VespertineLibrary",
                .product(name: "SFBAudioEngine", package: "SFBAudioEngine"),
            ]
        ),
        // Hardware verification: drives the real engine against a device and reads back what Core Audio did.
        .executableTarget(name: "vespertine-probe", dependencies: ["VespertineAudio", "VespertineGroupProbe", "VespertineUPnP"]),
        // Phase 0 of multi-DAC "speaker groups": the probe's group-info / group-play / group-skew commands. Not a product, so
        // nothing links it into the app; only vespertine-probe and its tests use it.
        .target(name: "VespertineGroupProbe", dependencies: ["VespertineAudio"]),
        // Library operations from the command line (find music, import, enrich), with the same code the app uses.
        .executableTarget(name: "vespertine-library", dependencies: ["VespertineLibrary"]),
        // Synthetic test media both test targets build (SACD images, DST frames, DSDIFF files).
        .target(name: "VespertineTestSupport", path: "Tests/VespertineTestSupport"),
        .testTarget(name: "VespertineAudioTests", dependencies: ["VespertineAudio", "CVespertineRT", "CVespertineGuard", "VespertineTestSupport", "VespertineLibrary",
                                                                 .product(name: "SFBAudioEngine", package: "SFBAudioEngine"),
                                                                 .product(name: "VespertineDecoders", package: "VespertineDecoders"),
                                                                 .product(name: "VespertineShare", package: "VespertineRemoteKit")],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "VespertineGroupProbeTests", dependencies: ["VespertineGroupProbe", "VespertineAudio"], resources: [.copy("Fixtures")]),
        .testTarget(name: "VespertineUPnPTests", dependencies: ["VespertineUPnP", "VespertineAudio",
                                                               .product(name: "SFBAudioEngine", package: "SFBAudioEngine")],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "VespertineAirPlayTests", dependencies: ["VespertineAirPlay", "VespertineUPnP", "VespertineAudio",
                                                                  .product(name: "SFBAudioEngine", package: "SFBAudioEngine")]),
        .testTarget(name: "VespertineStreamingTests", dependencies: ["VespertineStreaming", "VespertineLibrary", "VespertineAudio"]),
        // The fake server the provider is tested against is the UPnP target's small HTTP server, on 127.0.0.1.
        .testTarget(name: "VespertineOpenSubsonicTests", dependencies: ["VespertineOpenSubsonic", "VespertineStreaming", "VespertineLibrary",
                                                                        "VespertineAudio", "VespertineUPnP"]),
        // TIDAL's tests run against a fake TIDAL on 127.0.0.1 (the UPnP target's HTTP server) and synthetic DASH fixtures
        // (docs/fixtures/make-tidal-dash-fixtures.sh); never against tidal.com.
        .testTarget(name: "VespertineTidalTests", dependencies: ["VespertineTidal", "VespertineStreaming", "VespertineLibrary", "VespertineAudio",
                                                                "VespertineUPnP", .product(name: "SFBAudioEngine", package: "SFBAudioEngine")],
                    resources: [.copy("Fixtures")]),
        .testTarget(name: "VespertineVisualizerTests", dependencies: ["VespertineVisualizer"]),
        .testTarget(name: "VespertineLibraryTests", dependencies: ["VespertineLibrary", "CVespertineTags", "VespertineTestSupport"]),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
