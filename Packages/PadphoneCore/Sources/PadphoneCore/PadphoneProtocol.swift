/// Identity of the phone-to-Mac wire protocol.
public enum PadphoneProtocol {
    public static let version: UInt8 = 1

    /// Must match `NSBonjourServices` in Config/Info.plist.
    public static let bonjourServiceType = "_padphone._udp"
}
