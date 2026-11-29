# Padphone

An iPhone app that turns the phone into a game controller for a Mac, plus a Mac menu-bar companion that exposes each phone as a virtual HID game controller (Switch Pro Controller identity, CoreHID `HIDVirtualDevice`). No backend.

Phones talk to the Mac over whichever link works best, picked automatically (`LinkPolicy`), with the same `WireMessage`s on each:

1. USB cable: the phone listens on TCP port 52301 on its loopback; the Mac reaches it through usbmuxd (peertalk approach), length-prefixed messages (`StreamFrame`).
2. Router Wi-Fi: UDP plus Bonjour `_padphone._udp`.
3. Bluetooth LE: the phone is a peripheral with Padphone's service (`PadphoneProtocol.bluetooth*`), the Mac a central.
4. Peer-to-peer Wi-Fi (AWDL): the same UDP service, the last resort (`LinkKind.isLastResort`): used only while no other link is alive, whatever its round trip. Inputs reach the Mac in a few ms, but each message to the phone waits for the phone's next AWDL window: 5 to 300 ms, about 80 on average (measured while both were also on router Wi-Fi).

Bluetooth and peer-to-peer Wi-Fi are only brought up while no cable or router Wi-Fi is healthy: AWDL makes router Wi-Fi jittery.

## Commands

Run from the repo root. Requires Xcode 27.2+ and XcodeGen (`brew install xcodegen`).

| Task | Command |
| --- | --- |
| Generate `Padphone.xcodeproj` from `project.yml` | `make generate` (`xcodegen generate`) |
| Test the core package | `make test` (purity check, then `cd Packages/PadphoneCore && swift test`) |
| Build for the iOS Simulator (no signing) | `make build-ios-sim` |
| Build the signed macOS app | `make build-mac` |

The build targets regenerate the project first. The raw build command is:

```sh
xcodebuild -project Padphone.xcodeproj -scheme Padphone -derivedDataPath build/DerivedData \
  -destination 'generic/platform=macOS' -allowProvisioningUpdates build
# iOS Simulator: -destination 'generic/platform=iOS Simulator', no -allowProvisioningUpdates
```

Products land in `build/DerivedData/Build/Products/`.

`Padphone.xcodeproj` is generated and gitignored: edit `project.yml`, never the project in Xcode. Run `make generate` after adding or removing files.

## Layout

```
project.yml              XcodeGen spec: one multiplatform target (iOS + macOS)
Config/                  Info.plist extras and per-platform entitlements
Padphone/Shared/         App entry point and views used on both platforms
Padphone/iOS/            iOS-only adapters and UI (compiled for iOS only)
Padphone/macOS/          macOS-only adapters and UI: menu bar, CoreHID (compiled for macOS only)
Packages/PadphoneCore/   Pure logic: wire protocol, controller state, HID report building
```

Platform folders are filtered per destination in `project.yml`, so each one defines its own `RootScene` and `ContentView` without `#if os(...)`.

## Architecture rule (hexagonal)

- `PadphoneCore` holds the domain logic and must not import UIKit, AppKit, SwiftUI, CoreHID, IOKit or Network. `make test` fails if it does.
- Platform code (sockets, Bonjour, CoreHID, UI) lives in the app target and calls into `PadphoneCore`. Keep it thin.
- Test logic with Swift Testing in `Packages/PadphoneCore/Tests`.

## Testing end to end

Launch arguments, for tests only:

| App | Argument | Effect |
| --- | --- | --- |
| Mac | `-padphoneAutoApprove YES` | Allows every new phone without a click |
| Mac | `-padphoneTestControllers 2 -padphoneTestIdentity clone` | Adds debug test controllers at launch |
| Mac | `-padphoneShowControllerTest YES` | Opens the Test Controllers window at launch (every controller, as GameController reads it), for recordings |
| iPhone | `-padphoneSyntheticInput YES` | Connects to the first Mac found and sends `TestPattern.first` through the network instead of touches and sensors |
| iPhone | `-padphoneOrientation landscapeLeft` | Turns the picture that way (the Simulator cannot be rotated without Simulator.app) |
| iPhone | `-padphoneLinks bluetooth` | Uses only the links named (`usb`, `wifi`, `p2p`, `bluetooth`, comma-separated) |
| Mac | `-padphoneLinks wifi,usb` | Leaves out the cable or Bluetooth when not named (UDP is always on); keeps a local run from asking for Bluetooth |
| Both | `-padphoneLinkStats YES` | Logs each UDP link's traffic once a second (`LinkMeter`): sends handed over, outstanding, one-way delay trend, round-trip spread, interfaces |

The recipe: launch the Mac app (`open build/DerivedData/Build/Products/Debug/Padphone.app --args -padphoneAutoApprove YES`), install and launch the iOS app in a booted Simulator with `-padphoneSyntheticInput YES`, then run `swift run --package-path Tools/ProControllerProbe pro-probe all --seconds 6`. Logs: `/usr/bin/log stream --predicate 'subsystem == "com.leocombaret.padphone"'` (the Mac logs RTT, input rate and loss once a second; the phone logs each rumble it receives). A Simulator reaches its own Mac over loopback: the Mac's Bonjour name also resolves to the host's VM bridges, which need not reach it. The Simulator has no cable, AWDL or Bluetooth; its cable port is the host's `127.0.0.1:52301`, so a script that connects there and relays the framed messages to the Mac app's UDP port plays the cable.

## Signing

- Automatic signing, team `QMWC7QVJ59`, bundle ID `com.leocombaret.padphone`, iOS 26 / macOS 26.
- Entitlements are selected per SDK through `CODE_SIGN_ENTITLEMENTS[sdk=...]`. macOS: `com.apple.developer.hid.virtual.device` (restricted), and no App Sandbox: the sandbox has no entitlement for usbmuxd's socket (`/var/run/usbmuxd`), which the cable link needs. The Mac app only runs on the developer's own Macs, development-signed.
- `NSBluetoothAlwaysUsageDescription` (Config/Info.plist, both platforms): the Mac asks for Bluetooth on its first scan, the iPhone when it first falls back to Bluetooth.
- The restricted HID entitlement forces a Mac development provisioning profile, so this Mac must be registered on the team.
