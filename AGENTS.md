# Padphone

An iPhone app that turns the phone into a game controller for a Mac, plus a Mac menu-bar companion that exposes each phone as a virtual HID game controller (Switch Pro Controller identity, CoreHID `HIDVirtualDevice`). Phones talk to the Mac over the local network (UDP plus Bonjour `_padphone._udp`). No backend.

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

## Signing

- Automatic signing, team `QMWC7QVJ59`, bundle ID `com.leocombaret.padphone`, iOS 26 / macOS 26.
- Entitlements are selected per SDK through `CODE_SIGN_ENTITLEMENTS[sdk=...]`. macOS: App Sandbox, network client and server, and `com.apple.developer.hid.virtual.device` (restricted).
- The restricted HID entitlement forces a Mac development provisioning profile, so this Mac must be registered on the team.
