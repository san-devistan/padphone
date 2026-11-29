/// Wire messages over a byte stream (the cable's TCP tunnel): each one prefixed by its length, u16 big-endian.
public enum StreamFrame {
    /// Longer than any message (an input with three samples is 115 bytes); a longer prefix means a broken stream.
    public static let maxLength = 1024

    public static func frame(_ message: [UInt8]) -> [UInt8] {
        precondition(!message.isEmpty && message.count <= maxLength, "message of \(message.count) bytes")
        return [UInt8(message.count >> 8), UInt8(message.count & 0xFF)] + message
    }
}

public enum StreamFrameError: Error, Equatable {
    case badLength(Int)
}

/// Cuts a byte stream back into messages, whatever the chunks it arrives in.
public struct StreamDeframer: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// The messages completed by `bytes`. After an error the stream is broken: close it.
    public mutating func append(_ bytes: some Collection<UInt8>) throws(StreamFrameError) -> [[UInt8]] {
        buffer.append(contentsOf: bytes)
        var messages: [[UInt8]] = []
        var start = 0
        while buffer.count - start >= 2 {
            let length = Int(buffer[start]) << 8 | Int(buffer[start + 1])
            guard length > 0, length <= StreamFrame.maxLength else { throw .badLength(length) }
            guard buffer.count - start - 2 >= length else { break }
            messages.append(Array(buffer[start + 2 ..< start + 2 + length]))
            start += 2 + length
        }
        buffer.removeFirst(start)
        return messages
    }
}
