// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "VespertineReceiver",
    platforms: [.macOS(.v14)],
    products: [.library(name: "VespertineReceiver", targets: ["VespertineReceiver"])],
    targets: [
        .target(name: "VespertineReceiver"),
        .testTarget(name: "VespertineReceiverTests", dependencies: ["VespertineReceiver"]),
    ],
    swiftLanguageModes: [.v6]
)
