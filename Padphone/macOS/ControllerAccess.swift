import Foundation
import IOKit.hid

/// Whether macOS lets Padphone create virtual HID devices. macOS 26 asks for Accessibility (what
/// `kIOHIDRequestTypePostEvent` checks and prompts for). macOS 27 asks for a manual grant under System & App Protection
/// Override, with no prompt, and the check may not see it: a device that gets created settles the question.
enum ControllerAccess {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    static var isGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypePostEvent) == kIOHIDAccessTypeGranted
    }

    static var isMacOS27OrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    /// What to turn on, for the running macOS.
    static var instruction: String {
        isMacOS27OrLater
            ? "Turn on Padphone in System Settings › Privacy & Security › System & App Protection Override › Override System Protections, then reconnect the phone."
            : "Turn on Padphone in System Settings › Privacy & Security › Accessibility, then reconnect the phone."
    }

    /// Shows macOS 26's Accessibility prompt; macOS 27 has none.
    static func request() {
        guard !isMacOS27OrLater else { return }
        _ = IOHIDRequestAccess(kIOHIDRequestTypePostEvent)
    }
}
