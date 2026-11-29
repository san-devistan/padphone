import Testing
import PadphoneCore

struct PadphoneProtocolTests {
    @Test func bonjourServiceTypeIsValidUDPServiceType() {
        let parts = PadphoneProtocol.bonjourServiceType.split(separator: ".")
        #expect(parts.count == 2)
        #expect(parts[1] == "_udp")

        // DNS-SD service names are "_" plus 1 to 15 characters.
        let name = parts[0]
        #expect(name.hasPrefix("_"))
        #expect((2...16).contains(name.count))
    }
}
