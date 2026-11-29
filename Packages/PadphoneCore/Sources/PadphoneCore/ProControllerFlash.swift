/// The parts of a Pro Controller's SPI flash that hosts read with subcommand 0x10 (spi_flash_notes.md). Everything
/// else reads as erased flash, 0xFF: no serial number, no user stick or motion calibration (their magic 0xB2 0xA1 is absent).
public enum ProControllerFlash {
    /// The longest read the controller answers (bluetooth_hid_subcommands_notes.md, "Subcommand 0x10").
    public static let maxReadLength = 0x1D

    public static func read(address: UInt32, length: Int) -> [UInt8] {
        (0..<min(length, maxReadLength)).map { byte(at: address &+ UInt32($0)) }
    }

    static func byte(at address: UInt32) -> UInt8 {
        for (start, bytes) in regions where address >= start && address < start + UInt32(bytes.count) {
            return bytes[Int(address - start)]
        }
        return 0xFF
    }

    static let regions: [(UInt32, [UInt8])] = [
        (0x6012, [0x03, 0xA0]),        // Device type: Pro Controller; then a byte that is always 0xA0
        (0x601B, [0x01]),              // Colors at 0x6050 are used
        (0x6020, imuFactoryCalibration),
        (0x603D, leftStickCalibration + rightStickCalibration),
        (0x6050, [0x32, 0x32, 0x32,    // Body
                  0xFF, 0xFF, 0xFF,    // Buttons
                  0x32, 0x32, 0x32,    // Left grip
                  0x32, 0x32, 0x32]),  // Right grip
        (0x6080, [0x50, 0xFD, 0x00, 0x00, 0xC6, 0x0F] // 6-axis horizontal offsets: the Pro Controller's defaults
            + stickParameters + stickParameters),     // Stick device parameters 1 and 2
    ]

    /// Accel origin, accel coefficient, gyro origin, gyro coefficient: three int16 LE each (the gyro's: ProController.gyroCoefficient).
    static let imuFactoryCalibration: [UInt8] =
        [0, 0, 0].flatMap { ProController.le16($0) }
        + [0x4000, 0x4000, 0x4000].flatMap { ProController.le16(Int16($0)) }
        + [0, 0, 0].flatMap { ProController.le16($0) }
        + [Int16](repeating: Int16(ProController.gyroCoefficient), count: 3).flatMap { ProController.le16($0) }

    /// The left stick's 9 bytes are max above center, center, min below center; the right stick's are center, below, above.
    static let leftStickCalibration = reach + center + reach
    static let rightStickCalibration = center + reach + reach
    private static let center = ProController.pack12(ProController.stickCenter, ProController.stickCenter)
    private static let reach = ProController.pack12(ProController.stickReach, ProController.stickReach)

    /// A Pro Controller's values, dead zone 0x096 (about 10%) among them. GameController applies that dead zone, and with this
    /// block erased its sticks stay at 0 (measured on macOS 26.7.3).
    static let stickParameters: [UInt8] = [0x0F, 0x30, 0x61, 0x96, 0x30, 0xF3, 0xD4, 0x14, 0x54, 0x41, 0x15, 0x54, 0xC7, 0x79, 0x9C, 0x33, 0x36, 0x63]
}
