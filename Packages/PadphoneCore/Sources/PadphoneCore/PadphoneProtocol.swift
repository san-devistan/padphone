/// Identity of the phone-to-Mac wire protocol (`WireMessage`) and of the links that carry it.
public enum PadphoneProtocol {
    public static let version: UInt8 = 1

    /// Byte 0 of every datagram is this magic in the high nibble and the version in the low one.
    public static let magic: UInt8 = 0xB0

    /// Must match `NSBonjourServices` in Config/Info.plist.
    public static let bonjourServiceType = "_padphone._udp"

    /// The TCP port the phone listens on, on its loopback interface, for the Mac to reach through usbmuxd and the cable.
    public static let usbPort: UInt16 = 52_301

    /// The phone's Bluetooth LE service: it sends its messages as notifications of `bluetoothUplink`, and the Mac writes
    /// its own, without response, to `bluetoothDownlink`. One message per value, never fragmented.
    public static let bluetoothService = "8FD7A12E-8172-4006-8A5B-04301B62DA24"
    public static let bluetoothUplink = "007D4769-03C6-48C4-A599-8FA89A889CF3"
    public static let bluetoothDownlink = "2D37C891-3E53-4F93-9EC0-9A58FF3175B9"
}
