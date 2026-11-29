import Darwin
import Foundation
import os
import PadphoneCore

/// Phones on a USB cable, reached through usbmuxd (the peertalk approach). One socket says Listen and hears devices come
/// and go; for each one on a cable, another says Connect to the phone's `PadphoneProtocol.usbPort` and is then a TCP
/// tunnel to its app, carrying length-prefixed messages (`StreamFrame`). Refused (the app is not running), or closed (it
/// quit), it tries again every second while the cable is in. The phone must trust this Mac.
///
/// The App Sandbox has no entitlement for usbmuxd's socket, which is why the Mac app runs without it.
nonisolated final class USBLinks: @unchecked Sendable {
    private static let retryInterval = 1.0

    /// One phone on a cable, and its tunnel when there is one.
    private final class Tunnel {
        let device: Int
        let serial: String
        var socket: UnixSocket?
        var link: Int?
        var reader = Usbmux.Reader(stopsAtResult: true)
        var deframer = StreamDeframer()

        init(device: Int, serial: String) {
            self.device = device
            self.serial = serial
        }
    }

    private let queue: DispatchQueue
    private weak var server: PadphoneServer?
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "USB")

    // Confined to `queue`.
    private var listening: UnixSocket?
    private var reader = Usbmux.Reader()
    private var tunnels: [Int: Tunnel] = [:]
    private var isStopped = false

    init(queue: DispatchQueue, server: PadphoneServer) {
        self.queue = queue
        self.server = server
    }

    func start() {
        isStopped = false
        listen()
    }

    func stop() {
        isStopped = true
        listening?.close()
        listening = nil
        for tunnel in tunnels.values { close(tunnel) }
        tunnels = [:]
    }

    private func listen() {
        reader = Usbmux.Reader()
        do {
            let socket = try UnixSocket(path: Usbmux.socketPath, queue: queue,
                                        onBytes: { [weak self] in self?.listenerBytes($0) },
                                        onClose: { [weak self] in self?.listenerClosed() })
            guard socket.write(Usbmux.listen()) else { throw POSIXError(.EPIPE) }
            listening = socket
        } catch {
            log.error("usbmuxd: \(String(describing: error), privacy: .public); trying again in 5 s")
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !isStopped, listening == nil else { return }
                listen()
            }
        }
    }

    private func listenerClosed() {
        log.notice("usbmuxd closed the listening socket")
        listening = nil
        for tunnel in tunnels.values { close(tunnel) }
        tunnels = [:]
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !isStopped, listening == nil else { return }
            listen()
        }
    }

    private func listenerBytes(_ bytes: [UInt8]) {
        let events: [Usbmux.Event]
        do {
            events = try reader.append(bytes)
        } catch {
            log.error("usbmuxd: unreadable reply: \(String(describing: error), privacy: .public)")
            listening?.close()
            listenerClosed()
            return
        }
        for event in events {
            switch event {
            case let .result(number):
                log.notice("usbmuxd: listening (result \(number))")
            case let .attached(device, serial):
                guard tunnels[device] == nil else { continue }
                log.notice("cable: device \(device) attached (\(serial, privacy: .public))")
                let tunnel = Tunnel(device: device, serial: serial)
                tunnels[device] = tunnel
                connect(tunnel)
            case let .detached(device):
                guard let tunnel = tunnels.removeValue(forKey: device) else { continue }
                log.notice("cable: device \(device) detached")
                close(tunnel)
            }
        }
    }

    private func connect(_ tunnel: Tunnel) {
        tunnel.reader = Usbmux.Reader(stopsAtResult: true)
        tunnel.deframer = StreamDeframer()
        do {
            let socket = try UnixSocket(path: Usbmux.socketPath, queue: queue,
                                        onBytes: { [weak self, weak tunnel] bytes in
                                            guard let self, let tunnel else { return }
                                            tunnelBytes(bytes, tunnel)
                                        },
                                        onClose: { [weak self, weak tunnel] in
                                            guard let self, let tunnel else { return }
                                            tunnelClosed(tunnel)
                                        })
            guard socket.write(Usbmux.connect(device: tunnel.device, port: PadphoneProtocol.usbPort)) else { throw POSIXError(.EPIPE) }
            tunnel.socket = socket
        } catch {
            log.error("cable: device \(tunnel.device): \(String(describing: error), privacy: .public)")
            retry(tunnel)
        }
    }

    private func tunnelBytes(_ bytes: [UInt8], _ tunnel: Tunnel) {
        var stream = bytes
        if tunnel.link == nil {
            let events: [Usbmux.Event]
            do {
                events = try tunnel.reader.append(bytes)
            } catch {
                log.error("cable: device \(tunnel.device): unreadable reply")
                drop(tunnel)
                return
            }
            guard case let .result(number) = events.first else { return }
            guard number == 0 else {
                // 3: nothing listens on the port (the app is not running, or not on the controller screen).
                drop(tunnel)
                return
            }
            guard let server, let socket = tunnel.socket else { return }
            tunnel.link = server.open(.usb, send: { _ = socket.write(StreamFrame.frame($0)) }, close: { socket.close() })
            log.notice("cable: device \(tunnel.device) linked as link \(tunnel.link ?? 0)")
            stream = tunnel.reader.takeRemainder()
        }
        guard let link = tunnel.link, !stream.isEmpty else { return }
        do {
            for message in try tunnel.deframer.append(stream) { server?.received(message, on: link) }
        } catch {
            log.error("cable: device \(tunnel.device): broken stream: \(String(describing: error), privacy: .public)")
            drop(tunnel)
        }
    }

    private func tunnelClosed(_ tunnel: Tunnel) {
        if tunnel.link != nil { log.notice("cable: device \(tunnel.device): the app went away") }
        drop(tunnel)
    }

    /// Closes the tunnel and tries again while the cable is in.
    private func drop(_ tunnel: Tunnel) {
        close(tunnel)
        retry(tunnel)
    }

    private func close(_ tunnel: Tunnel) {
        tunnel.socket?.close()
        tunnel.socket = nil
        if let link = tunnel.link { server?.closed(link) }
        tunnel.link = nil
    }

    private func retry(_ tunnel: Tunnel) {
        queue.asyncAfter(deadline: .now() + Self.retryInterval) { [weak self, weak tunnel] in
            guard let self, let tunnel, !isStopped, tunnels[tunnel.device] === tunnel, tunnel.socket == nil else { return }
            connect(tunnel)
        }
    }
}

/// A connected Unix domain stream socket, read on a queue. Writes block: usbmuxd reads promptly and messages are small.
nonisolated final class UnixSocket: @unchecked Sendable {
    private let fd: Int32
    private let source: DispatchSourceRead
    private let onBytes: ([UInt8]) -> Void
    private let onClose: () -> Void
    private var isClosed = false

    init(path: String, queue: DispatchQueue, onBytes: @escaping ([UInt8]) -> Void, onClose: @escaping () -> Void) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes.prefix(raw.count - 1))
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            Darwin.close(fd)
            throw error
        }
        self.fd = fd
        self.onBytes = onBytes
        self.onClose = onClose
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
    }

    /// False when the socket is closed or broke.
    func write(_ bytes: [UInt8]) -> Bool {
        guard !isClosed else { return false }
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }

    /// Closes without calling `onClose`.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        source.cancel()
    }

    private func readAvailable() {
        guard !isClosed else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            onBytes(Array(buffer[..<count]))
            return
        }
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        close()
        onClose()
    }
}
