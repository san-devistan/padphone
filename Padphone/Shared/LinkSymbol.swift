import PadphoneCore

extension LinkKind {
    /// The SF Symbol shown for the link, on the phone's status pill and in the Mac's menu.
    var symbol: String {
        switch self {
        case .usb: "cable.connector"
        case .wifi: "wifi"
        case .p2p: "point.3.connected.trianglepath.dotted"
        case .bluetooth: "dot.radiowaves.right"
        }
    }
}
