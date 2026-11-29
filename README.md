# Padphone

**Turn your iPhone into a game controller for your Mac.**

Padphone is two apps: an iPhone app with touch controls, motion and haptics, and a
small Mac menu-bar app. The Mac app shows each connected phone to macOS as a real
game controller, so games that support controllers just work, and an extra friend
can join with their phone.

## Features

- **Full controller layout:** two analog sticks, D-pad, A/B/X/Y, L/R, ZL/ZR, −/+,
  Home and Capture, with real multi-touch and finger sliding between buttons.
- **Motion controls:** the phone's gyroscope and accelerometer drive the
  controller's motion sensors.
- **Rumble on the phone:** game rumble plays on the iPhone's Taptic Engine, plus an
  optional light tap on every button press.
- **Several phones at once:** one controller per phone, each with its own player
  number shown on screen.
- **Low latency:** about 7 ms round trip over home Wi-Fi, 125 updates per second.
- **Private by design:** no accounts, no servers, no analytics. Everything stays on
  your local network. See [PRIVACY.md](PRIVACY.md).
- **Approval:** a new phone must be allowed once on the Mac before it can play.

## How it works

```
iPhone app ──(Wi-Fi / Bluetooth / USB)──▶ Mac menu-bar app ──▶ virtual game controller (CoreHID)
 touch, gyro                               one per phone            seen by macOS and games
 haptics ◀──────────── rumble, player number ◀──────────────────────┘
```

The Mac app creates the controller with Apple's CoreHID `HIDVirtualDevice`. It uses
the report format of a widely supported controller (the Switch Pro Controller layout)
so Apple's GameController framework, SDL and existing games recognize it without
changes.

## Requirements

- iPhone with iOS 26 or later.
- Mac with macOS 26 or later, on the same network as the phone (or Bluetooth / USB).

## Get it

- **iPhone:** TestFlight beta, link coming soon.
- **Mac:** build it from source for now (below). A notarized download will follow.

### Mac permission

macOS only lets an app create virtual controllers after you allow it once:

- **macOS 26:** System Settings › Privacy & Security › **Accessibility** › turn on Padphone.
- **macOS 27:** System Settings › Privacy & Security › **System & App Protection
  Override** › **+** › Padphone › **Override System Protections**.

The Padphone menu shows whether the permission is missing and opens the right pane.

## Build from source

Requirements: Xcode 27, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an Apple
Developer account (paid) with the **HID Virtual Device (development)** capability enabled
on your App ID. Change the bundle ID and team in `project.yml` first.

```sh
make generate      # create Padphone.xcodeproj from project.yml
make test          # PadphoneCore unit tests
make build-mac     # signed Mac app
make build-ios-sim # iPhone app for the Simulator
```

Project layout and conventions for contributors are in [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE). Some test code is ported from
[nxnative](https://github.com/seedds/nxnative) (MIT); see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Padphone is not affiliated with, endorsed by, or sponsored by Apple or Nintendo.
Nintendo Switch and Pro Controller are trademarks of Nintendo.
