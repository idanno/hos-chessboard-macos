import Foundation
import CoreBluetooth

/// ChessUp's BLE game-position interface. This reads the board's own game
/// state; it does not turn its occupancy sensors into piece recognition.
/// No game reset, settings, move-injection, or LED commands are sent.
final class ChessUpTransport: NSObject, BoardTransport, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onConnection: ((Bool, String) -> Void)?
    var onPosition: ((BoardPosition) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?
    let supportsSquareLEDs = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var candidates: [UUID: CBPeripheral] = [:]
    private var decoder = ChessUpDecoder()
    private var running = false
    private var connected = false
    private var subscribed = false
    private var phaseTimer: Timer?
    private var pollTimer: Timer?
    private var retryTimer: Timer?
    private var pendingQueryAt: Date?
    private var refreshAfterQuery = false
    private var lastPositionAt: Date?
    private var subscriptionAt: Date?
    private var writes: [Data] = []
    private var writing = false
    private var writeStartedAt: Date?

    func start() {
        precondition(Thread.isMainThread)
        guard !running else { return }
        running = true
        announce("Starting ChessUp Bluetooth…")
        createCentral()
    }

    func stop() {
        precondition(Thread.isMainThread)
        running = false
        tearDown()
        announce("ChessUp disconnected.")
    }

    func reconnect() {
        stop()
        start()
    }

    // ChessUp has no verified general square-lighting API. Screen guidance
    // remains available; never send HOS LED bytes to this device.
    func clearLEDs() {}
    func flash(indices: [Int]) {}

    private func createCentral() {
        guard running else { return }
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func tearDown() {
        phaseTimer?.invalidate(); phaseTimer = nil
        pollTimer?.invalidate(); pollTimer = nil
        retryTimer?.invalidate(); retryTimer = nil
        central?.stopScan()
        peripheral?.delegate = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.delegate = nil
        central = nil
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        candidates.removeAll()
        decoder.reset()
        subscribed = false
        pendingQueryAt = nil
        refreshAfterQuery = false
        lastPositionAt = nil
        subscriptionAt = nil
        writes.removeAll()
        writing = false
        writeStartedAt = nil
    }

    private func announce(_ message: String) {
        connected = false
        onConnection?(false, message)
    }

    private func fail(_ message: String, retry: Bool = true) {
        tearDown()
        announce(message)
        onError?(message)
        guard running, retry else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.createCentral()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard running, central === self.central else { return }
        switch central.state {
        case .poweredOn:
            beginScan()
        case .poweredOff:
            clearSession()
            announce("Turn on Bluetooth to connect ChessUp.")
        case .unauthorized:
            clearSession()
            #if os(iOS)
            announce("Allow Bluetooth for HOS Board in Settings → Privacy & Security → Bluetooth.")
            #else
            announce("Allow Bluetooth for HOS Board in System Settings → Privacy & Security → Bluetooth.")
            #endif
        case .unsupported:
            clearSession()
            #if os(iOS)
            announce("This device does not support Bluetooth Low Energy.")
            #else
            announce("This Mac does not support Bluetooth Low Energy.")
            #endif
        case .resetting, .unknown:
            clearSession()
            announce("Waiting for Bluetooth…")
        @unknown default:
            clearSession()
            announce("Bluetooth is unavailable.")
        }
    }

    /// Keep the manager alive on power/permission changes so macOS can notify
    /// us when Bluetooth becomes available again.
    private func clearSession() {
        phaseTimer?.invalidate(); phaseTimer = nil
        pollTimer?.invalidate(); pollTimer = nil
        central?.stopScan()
        peripheral?.delegate = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        candidates.removeAll()
        decoder.reset()
        subscribed = false
        pendingQueryAt = nil
        refreshAfterQuery = false
        lastPositionAt = nil
        subscriptionAt = nil
        writes.removeAll()
        writing = false
        writeStartedAt = nil
    }

    private func beginScan() {
        guard running, let central, central.state == .poweredOn, peripheral == nil else { return }
        phaseTimer?.invalidate()
        candidates.removeAll()
        announce("Looking for ChessUp over Bluetooth. Turn the board on and close other board apps.")
        // Some firmware advertises the name without the UART service UUID.
        // A matching name AND the discovered service/characteristics are
        // required before sending any protocol bytes.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        phaseTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            self?.finishScan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard running, central === self.central, self.peripheral == nil else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard name.lowercased().hasPrefix("chessup") else { return }
        candidates[peripheral.identifier] = peripheral
    }

    private func finishScan() {
        guard running, let central, central.state == .poweredOn, peripheral == nil else { return }
        central.stopScan()
        guard candidates.count == 1, let board = candidates.values.first else {
            announce(candidates.isEmpty
                     ? "No ChessUp found. Turn it on, disconnect other board apps, then use Reconnect."
                     : "Several ChessUp boards are nearby. Turn off the others, then use Reconnect.")
            // Rescan without continuously asking macOS for permission or
            // choosing an arbitrary board when more than one is present.
            phaseTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
                self?.beginScan()
            }
            return
        }
        peripheral = board
        candidates.removeAll()
        board.delegate = self
        announce("Connecting to \(board.name ?? "ChessUp")…")
        central.connect(board)
        setPhaseTimeout("ChessUp did not finish connecting. Close other board apps and try again.")
    }

    private func setPhaseTimeout(_ message: String) {
        phaseTimer?.invalidate()
        phaseTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            self?.fail(message)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard running, central === self.central, peripheral === self.peripheral else { return }
        announce("Reading ChessUp Bluetooth services…")
        peripheral.discoverServices([CBUUID(string: ChessUpProtocol.serviceUUID)])
        setPhaseTimeout("ChessUp did not expose its board service.")
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard running, central === self.central, peripheral === self.peripheral else { return }
        fail("Could not connect to ChessUp: \(error?.localizedDescription ?? "connection failed").")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard running, central === self.central, peripheral === self.peripheral else { return }
        fail("ChessUp disconnected. Looking for the board again…")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard running, peripheral === self.peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: {
            $0.uuid == CBUUID(string: ChessUpProtocol.serviceUUID)
        }) else {
            fail("This ChessUp did not expose the supported Bluetooth board service.", retry: false)
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: ChessUpProtocol.writeUUID),
                                            CBUUID(string: ChessUpProtocol.notifyUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard running, peripheral === self.peripheral else { return }
        let write = service.characteristics?.first { $0.uuid == CBUUID(string: ChessUpProtocol.writeUUID) }
        let notify = service.characteristics?.first { $0.uuid == CBUUID(string: ChessUpProtocol.notifyUUID) }
        guard error == nil, let write, let notify, write.properties.contains(.write),
              notify.properties.contains(.notify) || notify.properties.contains(.indicate) else {
            fail("This ChessUp does not provide the expected board-data characteristics.", retry: false)
            return
        }
        writeCharacteristic = write
        notifyCharacteristic = notify
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard running, peripheral === self.peripheral, characteristic === notifyCharacteristic else { return }
        guard error == nil, characteristic.isNotifying else {
            fail("Could not subscribe to ChessUp board updates.")
            return
        }
        guard !subscribed else { return }
        phaseTimer?.invalidate(); phaseTimer = nil
        subscribed = true
        subscriptionAt = Date()
        announce("ChessUp linked. Waiting for its game position…")
        requestPosition()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    private func poll() {
        guard subscribed else { return }
        let now = Date()
        if let start = writeStartedAt, now.timeIntervalSince(start) > 5 {
            fail("ChessUp stopped acknowledging Bluetooth requests.")
            return
        }
        if let last = lastPositionAt ?? subscriptionAt, now.timeIntervalSince(last) > 8 {
            fail("ChessUp is linked but is not reporting a game position. Start a local game on the board, then reconnect.", retry: false)
            return
        }
        if let sent = pendingQueryAt {
            guard now.timeIntervalSince(sent) > 3 else { return }
            decoder.reset()
            pendingQueryAt = nil
            onInvalidReport?()
        }
        requestPosition()
    }

    private func requestPosition() {
        guard subscribed, pendingQueryAt == nil else { return }
        pendingQueryAt = Date()
        enqueue(ChessUpProtocol.positionRequest)
    }

    private func enqueue(_ data: Data, priority: Bool = false) {
        guard subscribed else { return }
        guard writes.count < 16 else {
            fail("ChessUp is sending updates faster than Bluetooth can acknowledge them.")
            return
        }
        if priority { writes.insert(data, at: 0) } else { writes.append(data) }
        writeNext()
    }

    private func writeNext() {
        guard !writing, let peripheral, let writeCharacteristic, !writes.isEmpty else { return }
        let data = writes.removeFirst()
        writing = true
        writeStartedAt = Date()
        peripheral.writeValue(data, for: writeCharacteristic, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard running, peripheral === self.peripheral, characteristic === writeCharacteristic else { return }
        guard error == nil else {
            fail("Could not read ChessUp: \(error!.localizedDescription)")
            return
        }
        writing = false
        writeStartedAt = nil
        writeNext()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard running, peripheral === self.peripheral, characteristic === notifyCharacteristic else { return }
        guard error == nil, let data = characteristic.value else {
            decoder.reset()
            onInvalidReport?()
            onError?("A ChessUp Bluetooth reading failed. Waiting for a fresh position.")
            return
        }
        for event in decoder.receive(data) {
            guard running, subscribed, peripheral === self.peripheral,
                  characteristic === notifyCharacteristic else { return }
            switch event {
            case .position(let position):
                pendingQueryAt = nil
                lastPositionAt = Date()
                if !connected {
                    connected = true
                    onConnection?(true, "\(peripheral.name ?? "ChessUp") connected over Bluetooth.")
                }
                guard running, subscribed, peripheral === self.peripheral else { return }
                onPosition?(position)
                if refreshAfterQuery {
                    refreshAfterQuery = false
                    requestPosition()
                }
            case .requestPosition:
                // A move can arrive while an older position is in flight.
                // Fetch again after that reply, rather than lose the update.
                if pendingQueryAt != nil { refreshAfterQuery = true }
                else { requestPosition() }
            case .ack(let data):
                enqueue(data, priority: true)
            case .invalid(let message):
                onInvalidReport?()
                onError?(message)
            }
        }
    }
}
