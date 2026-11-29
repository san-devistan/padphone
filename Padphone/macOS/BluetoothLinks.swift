import CoreBluetooth
import Foundation
import os
import PadphoneCore

/// Phones over Bluetooth LE: the Mac is the central. It scans for Padphone's service while asked to, connects to each
/// phone found, subscribes to its uplink (one notification per message) and writes to its downlink without response.
/// A message too long for one write, or a full write queue, is dropped: never fragmented.
nonisolated final class BluetoothLinks: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private final class Phone {
        let peripheral: CBPeripheral
        var downlink: CBCharacteristic?
        var link: Int?

        init(_ peripheral: CBPeripheral) {
            self.peripheral = peripheral
        }
    }

    private let queue: DispatchQueue
    private weak var server: PadphoneServer?
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Bluetooth")
    private let serviceID = CBUUID(string: PadphoneProtocol.bluetoothService)
    private let uplinkID = CBUUID(string: PadphoneProtocol.bluetoothUplink)
    private let downlinkID = CBUUID(string: PadphoneProtocol.bluetoothDownlink)

    // Confined to `queue`.
    private var central: CBCentralManager?
    private var wantsScan = false
    private var phones: [UUID: Phone] = [:]
    private var dropped = 0

    init(queue: DispatchQueue, server: PadphoneServer) {
        self.queue = queue
        self.server = server
    }

    /// Created on the first scan: creating it asks the user for Bluetooth access.
    func setScanning(_ on: Bool) {
        wantsScan = on
        if on, central == nil { central = CBCentralManager(delegate: self, queue: queue) }
        updateScan()
    }

    func stop() {
        wantsScan = false
        updateScan()
        for phone in phones.values { central?.cancelPeripheralConnection(phone.peripheral) }
    }

    private func updateScan() {
        guard let central, central.state == .poweredOn else { return }
        if wantsScan, !central.isScanning {
            central.scanForPeripherals(withServices: [serviceID])
            log.notice("scanning")
        } else if !wantsScan, central.isScanning {
            central.stopScan()
            log.notice("not scanning")
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log.notice("state \(central.state.rawValue) (5 is on), authorization \(CBManager.authorization.rawValue) (3 is allowed)")
        guard central.state == .poweredOn else {
            for phone in phones.values { lose(phone) }
            phones = [:]
            return
        }
        updateScan()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard phones[peripheral.identifier] == nil else { return }
        log.notice("found \(peripheral.identifier, privacy: .public) at \(rssi.intValue) dBm; connecting")
        phones[peripheral.identifier] = Phone(peripheral)
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log.error("connection failed: \(String(describing: error), privacy: .public)")
        phones[peripheral.identifier] = nil
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log.notice("disconnected: \(String(describing: error), privacy: .public)")
        if let phone = phones.removeValue(forKey: peripheral.identifier) { lose(phone) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([uplinkID, downlinkID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let characteristics = service.characteristics ?? []
        guard let phone = phones[peripheral.identifier], let uplink = characteristics.first(where: { $0.uuid == uplinkID }),
              let downlink = characteristics.first(where: { $0.uuid == downlinkID }) else {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        phone.downlink = downlink
        peripheral.setNotifyValue(true, for: uplink)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let phone = phones[peripheral.identifier], phone.link == nil, characteristic.isNotifying,
              let downlink = phone.downlink, let server else { return }
        let maxWrite = peripheral.maximumWriteValueLength(for: .withoutResponse)
        phone.link = server.open(.bluetooth, send: { [weak self, weak peripheral] bytes in
            guard let self, let peripheral else { return }
            guard bytes.count <= maxWrite, peripheral.canSendWriteWithoutResponse else {
                dropped += 1
                if dropped == 1 || dropped % 100 == 0 { log.notice("\(self.dropped) writes dropped so far") }
                return
            }
            peripheral.writeValue(Data(bytes), for: downlink, type: .withoutResponse)
        }, close: { [weak self, weak peripheral] in
            guard let self, let peripheral else { return }
            central?.cancelPeripheralConnection(peripheral)
        })
        log.notice("linked \(peripheral.identifier, privacy: .public) as link \(phone.link ?? 0); \(maxWrite) bytes a write")
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == uplinkID, let link = phones[peripheral.identifier]?.link, let value = characteristic.value,
              !value.isEmpty else { return }
        server?.received([UInt8](value), on: link)
    }

    private func lose(_ phone: Phone) {
        if let link = phone.link { server?.closed(link) }
        phone.link = nil
    }
}
