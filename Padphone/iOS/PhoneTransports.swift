import CoreBluetooth
import Foundation
import Network
import os
import PadphoneCore

/// One way to the Mac, as `PhoneLink` drives it: whole `WireMessage`s in and out. Each runs on the link's queue and calls
/// back there: `onReceive` with each message's bytes, `onChange` when it comes up or goes down.
nonisolated protocol PhoneTransport: AnyObject {
    var kind: LinkKind { get }
    /// Connected; whether the Mac answers on it is for the link's probes to tell.
    var isUp: Bool { get }
    /// The longest message it carries in one piece; nil when any fits.
    var maxMessageBytes: Int? { get }
    func start()
    func stop()
    func send(_ message: [UInt8])
    /// A ping from the Mac, stamped with its uptime: for `LinkMeter`.
    func stamped(_ token: UInt64, at now: Double)
    /// A pong to the phone's ping sent at `token`: for `LinkMeter`.
    func answered(_ token: UInt64, at now: Double)
}

nonisolated extension PhoneTransport {
    func stamped(_ token: UInt64, at now: Double) {}
    func answered(_ token: UInt64, at now: Double) {}
}

nonisolated struct TransportCallbacks {
    let onReceive: ([UInt8]) -> Void
    let onChange: () -> Void
}

// MARK: - Wi-Fi and peer-to-peer Wi-Fi

/// UDP to the Mac's Bonjour service: one datagram per message.
nonisolated final class UDPTransport: PhoneTransport, @unchecked Sendable {
    let kind: LinkKind
    private(set) var isUp = false
    var maxMessageBytes: Int? { nil }

    private let endpoint: NWEndpoint
    private let parameters: NWParameters
    private let queue: DispatchQueue
    private let callbacks: TransportCallbacks
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Link")
    private var connection: NWConnection?
    private var isStopped = false
    private var meter = LinkMeter()
    private var meterTimer: DispatchSourceTimer?

    /// Router Wi-Fi: no peer-to-peer (AWDL makes it jittery) and no cellular. A local Mac (the Simulator's own) is reached
    /// over loopback: its Bonjour name also resolves to the host's other interfaces, VM bridges among them, which need
    /// not reach it. Interactive voice is the lowest-latency service class.
    static func wifi(_ endpoint: NWEndpoint, local: Bool, queue: DispatchQueue, callbacks: TransportCallbacks) -> UDPTransport {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = false
        parameters.prohibitedInterfaceTypes = [.cellular]
        if local { parameters.requiredInterfaceType = .loopback }
        parameters.serviceClass = .interactiveVoice
        return UDPTransport(kind: .wifi, endpoint: endpoint, parameters: parameters, queue: queue, callbacks: callbacks)
    }

    /// Peer-to-peer Wi-Fi: the same service, reached over the AWDL interface it was found on.
    static func peerToPeer(_ endpoint: NWEndpoint, interface: NWInterface, queue: DispatchQueue,
                           callbacks: TransportCallbacks) -> UDPTransport {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        parameters.requiredInterface = interface
        parameters.serviceClass = .interactiveVoice
        return UDPTransport(kind: .p2p, endpoint: endpoint, parameters: parameters, queue: queue, callbacks: callbacks)
    }

    private init(kind: LinkKind, endpoint: NWEndpoint, parameters: NWParameters, queue: DispatchQueue, callbacks: TransportCallbacks) {
        self.kind = kind
        self.endpoint = endpoint
        self.parameters = parameters
        self.queue = queue
        self.callbacks = callbacks
    }

    func start() {
        isStopped = false
        connect()
        if LinkMeter.isOn { startMeter() }
    }

    func stop() {
        isStopped = true
        meterTimer?.cancel()
        meterTimer = nil
        connection?.cancel()
        connection = nil
        setUp(false)
    }

    func send(_ message: [UInt8]) {
        guard let connection else { return }
        guard meterTimer != nil else {
            connection.send(content: Data(message), completion: .idempotent)
            return
        }
        let sentAt = ProcessInfo.processInfo.systemUptime
        meter.didSend()
        connection.send(content: Data(message), completion: .contentProcessed { [weak self] _ in
            self?.meter.didComplete(after: ProcessInfo.processInfo.systemUptime - sentAt)
        })
    }

    func stamped(_ token: UInt64, at now: Double) {
        meter.stamped(token, at: now)
    }

    func answered(_ token: UInt64, at now: Double) {
        meter.answered(token, at: now)
    }

    private func startMeter() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let path = connection.map(LinkMeter.path) ?? "no connection"
            log.notice("\(self.kind.rawValue, privacy: .public) meter: \(self.meter.line(), privacy: .public); \(path, privacy: .public)")
        }
        timer.resume()
        meterTimer = timer
    }

    private func connect() {
        let connection = NWConnection(to: endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                log.notice("\(self.kind.rawValue, privacy: .public): connected, \(LinkMeter.path(of: connection), privacy: .public)")
                setUp(true)
                receive(on: connection)
            case let .waiting(error):
                log.notice("\(self.kind.rawValue, privacy: .public): waiting: \(String(describing: error), privacy: .public)")   // it retries by itself
                setUp(false)
            case let .failed(error):
                log.error("\(self.kind.rawValue, privacy: .public): failed: \(String(describing: error), privacy: .public)")
                setUp(false)
                self.connection = nil
                queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, !isStopped, self.connection == nil else { return }
                    connect()
                }
            default:
                break
            }
        }
        connection.pathUpdateHandler = { [weak self, weak connection] _ in
            guard let self, let connection, connection === self.connection else { return }
            log.notice("\(self.kind.rawValue, privacy: .public): path \(LinkMeter.path(of: connection), privacy: .public)")
        }
        self.connection = connection
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, connection === self.connection else { return }
            if let data, !data.isEmpty {
                meter.didReceive()
                callbacks.onReceive([UInt8](data))
            }
            if error == nil { receive(on: connection) }
        }
    }

    private func setUp(_ up: Bool) {
        guard up != isUp else { return }
        isUp = up
        callbacks.onChange()
    }
}

// MARK: - Cable

/// The cable: the phone listens on `PadphoneProtocol.usbPort` on its loopback interface, where usbmuxd brings the Mac's
/// connections (the peertalk approach). Messages are length-prefixed on the TCP stream (`StreamFrame`). A new connection
/// replaces the last: the Mac reconnects after the cable or its app comes back.
nonisolated final class USBTransport: PhoneTransport, @unchecked Sendable {
    let kind = LinkKind.usb
    private(set) var isUp = false
    var maxMessageBytes: Int? { nil }

    private let queue: DispatchQueue
    private let callbacks: TransportCallbacks
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Link")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var deframer = StreamDeframer()
    private var isStopped = false

    init(queue: DispatchQueue, callbacks: TransportCallbacks) {
        self.queue = queue
        self.callbacks = callbacks
    }

    func start() {
        isStopped = false
        listen()
    }

    func stop() {
        isStopped = true
        listener?.cancel()
        listener = nil
        drop()
    }

    func send(_ message: [UInt8]) {
        connection?.send(content: Data(StreamFrame.frame(message)), completion: .idempotent)
    }

    private func listen() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: PadphoneProtocol.usbPort)!)
        } catch {
            log.error("usb: no listener: \(String(describing: error), privacy: .public)")
            retryListen()
            return
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                log.notice("usb: listening on port \(PadphoneProtocol.usbPort)")
            case let .failed(error):
                log.error("usb: listener failed: \(String(describing: error), privacy: .public)")
                self.listener?.cancel()
                self.listener = nil
                retryListen()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func retryListen() {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !isStopped, listener == nil else { return }
            listen()
        }
    }

    private func accept(_ connection: NWConnection) {
        drop()
        log.notice("usb: the Mac connected")
        self.connection = connection
        deframer = StreamDeframer()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready:
                setUp(true)
                receive(on: connection)
            case .failed, .cancelled:
                drop()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, connection === self.connection else { return }
            if let data, !data.isEmpty {
                do {
                    for message in try deframer.append(data) { callbacks.onReceive(message) }
                } catch {
                    log.error("usb: broken stream: \(String(describing: error), privacy: .public)")
                    drop()
                    return
                }
            }
            guard !isComplete, error == nil else {
                log.notice("usb: the Mac went away")
                drop()
                return
            }
            receive(on: connection)
        }
    }

    private func drop() {
        connection?.cancel()
        connection = nil
        setUp(false)
    }

    private func setUp(_ up: Bool) {
        guard up != isUp else { return }
        isUp = up
        callbacks.onChange()
    }
}

// MARK: - Bluetooth

/// Bluetooth LE: the phone is a peripheral with Padphone's service; the Mac connects, subscribes to the uplink, where
/// each message is one notification, and writes its own to the downlink without response. Never fragmented: inputs carry
/// as many samples as a notification fits (`maxMessageBytes`). A full transmit queue drops the message; the stream sends
/// a newer one soon.
nonisolated final class BluetoothTransport: NSObject, PhoneTransport, CBPeripheralManagerDelegate, @unchecked Sendable {
    let kind = LinkKind.bluetooth
    var isUp: Bool { central != nil }
    var maxMessageBytes: Int? { central?.maximumUpdateValueLength }

    private let queue: DispatchQueue
    private let callbacks: TransportCallbacks
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Link")
    private let serviceID = CBUUID(string: PadphoneProtocol.bluetoothService)
    private let uplink = CBMutableCharacteristic(type: CBUUID(string: PadphoneProtocol.bluetoothUplink), properties: [.notify],
                                                 value: nil, permissions: [.readable])
    private let downlink = CBMutableCharacteristic(type: CBUUID(string: PadphoneProtocol.bluetoothDownlink),
                                                   properties: [.writeWithoutResponse], value: nil, permissions: [.writeable])
    private var manager: CBPeripheralManager?
    private var central: CBCentral?
    private var dropped = 0

    init(queue: DispatchQueue, callbacks: TransportCallbacks) {
        self.queue = queue
        self.callbacks = callbacks
    }

    func start() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: queue)
    }

    func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager?.delegate = nil
        manager = nil
        setCentral(nil)
    }

    func send(_ message: [UInt8]) {
        guard let manager, let central else { return }
        guard manager.updateValue(Data(message), for: uplink, onSubscribedCentrals: [central]) else {
            dropped += 1
            if dropped == 1 || dropped % 500 == 0 { log.notice("bluetooth: queue full, \(self.dropped) messages dropped so far") }
            return
        }
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        log.notice("bluetooth: \(String(describing: manager.state.rawValue), privacy: .public) (5 is on)")
        guard manager.state == .poweredOn else {
            setCentral(nil)
            return
        }
        let service = CBMutableService(type: serviceID, primary: true)
        service.characteristics = [uplink, downlink]
        manager.removeAllServices()
        manager.add(service)
    }

    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            log.error("bluetooth: service not added: \(String(describing: error), privacy: .public)")
            return
        }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID], CBAdvertisementDataLocalNameKey: "Padphone"])
    }

    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        if let error { log.error("bluetooth: not advertising: \(String(describing: error), privacy: .public)") } else { log.notice("bluetooth: advertising") }
    }

    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == uplink.uuid else { return }
        manager.setDesiredConnectionLatency(.low, for: central)
        log.notice("bluetooth: the Mac subscribed; \(central.maximumUpdateValueLength) bytes a notification")
        setCentral(central)
    }

    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == uplink.uuid, central.identifier == self.central?.identifier else { return }
        log.notice("bluetooth: the Mac unsubscribed")
        setCentral(nil)
    }

    func peripheralManager(_ manager: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests where request.characteristic.uuid == downlink.uuid {
            if let value = request.value, !value.isEmpty { callbacks.onReceive([UInt8](value)) }
        }
    }

    private func setCentral(_ central: CBCentral?) {
        guard central?.identifier != self.central?.identifier else { return }
        self.central = central
        callbacks.onChange()
    }
}
