// swift-tools-version: 6.0

import PackageDescription

// A stand-in for NX2Apple's controller reader (nxnative dm/host/pad_hid_mac.h): finds the virtual Pro Controller,
// runs nxnative's handshake over raw HID, decodes its reports and sends rumble; and lists what GameController sees.
// Deliberately does not depend on PadphoneCore: it reads the reports the way nxnative does, not the way we write them.
let package = Package(
    name: "ProControllerProbe",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "pro-probe", path: "Sources", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
