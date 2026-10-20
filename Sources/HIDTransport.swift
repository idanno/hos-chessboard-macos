import Foundation
import IOKit.hid

/// All public methods and callbacks run on the main thread.
final class HIDTransport {
    var onConnection: ((Bool, String) -> Void)?
    var onReport: (([UInt8]) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?

    private let mode = CFRunLoopMode.commonModes.rawValue
    private var manager: IOHIDManager?
    private var candidates = Set<IOHIDDevice>()
    private var connection: Connection?
    private var running = false
    private var closing = false
    private var ledGeneration: UInt64 = 0
    private var ledWork: DispatchWorkItem?

    // The callback's context and report buffer stay alive through unschedule/close.
    private final class Connection {
        let device: IOHIDDevice
        let buffer: UnsafeMutablePointer<UInt8>
        let capacity: Int
        weak var owner: HIDTransport?
        var mayHaveLitLEDs = false
        var lastWrite: TimeInterval = -.infinity

        init(device: IOHIDDevice, capacity: Int, owner: HIDTransport) {
            self.device = device
            self.capacity = capacity
            self.owner = owner
            buffer = .allocate(capacity: capacity)
            buffer.initialize(repeating: 0, count: capacity)
        }

        func write(_ command: UInt8) -> IOReturn {
            var byte = command
            // Even a failed write might have reached the board.
            if command != 186 { mayHaveLitLEDs = true }
            let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, &byte, 1)
            lastWrite = ProcessInfo.processInfo.systemUptime
            if command == 186 && result == kIOReturnSuccess { mayHaveLitLEDs = false }
            return result
        }

        var writeDelay: TimeInterval {
            max(0, lastWrite + 0.06 - ProcessInfo.processInfo.systemUptime)
        }

        deinit {
            buffer.deinitialize(count: capacity)
            buffer.deallocate()
        }
    }

    func start() {
        precondition(Thread.isMainThread)
        guard !running else { return }
        running = true
        // Independent devices prevent the manager from opening/scheduling all matches.
        let manager = IOHIDManagerCreate(kCFAllocatorDefault,
                                        IOHIDManagerOptions.independentDevices.rawValue)
        self.manager = manager
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: 0x0925, kIOHIDProductIDKey: 0x1010,
            kIOHIDPrimaryUsagePageKey: 0xff00, kIOHIDPrimaryUsageKey: 0xff01
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context else { return }
            let owner = Unmanaged<HIDTransport>.fromOpaque(context).takeUnretainedValue()
            guard owner.running else { return }
            guard result == kIOReturnSuccess else {
                owner.reportError("Could not discover the board", result)
                return
            }
            owner.candidates.insert(device)
            if let manager = owner.manager,
               let all = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
                owner.candidates.formUnion(all)
            }
            owner.reconcile()
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let owner = Unmanaged<HIDTransport>.fromOpaque(context).takeUnretainedValue()
            guard owner.running else { return }
            owner.candidates.remove(device)
            if owner.connection?.device == device { owner.closeConnection(clear: false) }
            owner.reconcile()
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), mode)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            stop()
            reportError("Could not start USB board discovery", result)
            return
        }
        candidates = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        reconcile()
    }

    func reconnect() {
        precondition(Thread.isMainThread)
        stop()
        start()
    }

    func stop() {
        precondition(Thread.isMainThread)
        running = false
        cancelLEDWork()
        closeConnection(clear: true)
        if let manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), mode)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        candidates.removeAll()
        onConnection?(false, "Board connection stopped.")
    }

    func clearLEDs() {
        precondition(Thread.isMainThread)
        cancelLEDWork()
        guard connection != nil else { return }
        enqueue(186, generation: ledGeneration)
    }

    /// Repeat single-square pulses until replaced or cleared. Alternating squares
    /// avoids relying on unverified simultaneous-LED behavior on the board.
    func flash(indices: [Int]) {
        precondition(Thread.isMainThread)
        guard !indices.isEmpty else {
            clearLEDs()
            return
        }
        guard indices.allSatisfy({ (0..<64).contains($0) }) else {
            onError?("Choose valid board squares to flash.")
            return
        }
        guard connection != nil else {
            onError?("Connect one HOS board before flashing squares.")
            return
        }
        let squares = Array(Set(indices)).sorted()
        cancelLEDWork()
        let generation = ledGeneration
        enqueue(186, generation: generation) { [weak self] in
            self?.flashSquare(squares, offset: 0, generation: generation)
        }
    }

    private func flashSquare(_ indices: [Int], offset: Int, generation: UInt64,
                             after delay: TimeInterval = 0) {
        enqueue(UInt8(100 + indices[offset]), generation: generation, after: delay) { [weak self] in
            self?.enqueue(186, generation: generation, after: 0.35) { [weak self] in
                self?.flashSquare(indices, offset: (offset + 1) % indices.count,
                                  generation: generation, after: 0.15)
            }
        }
    }

    private func reconcile() {
        guard running, !closing else { return }
        guard candidates.count == 1, let device = candidates.first else {
            closeConnection(clear: !candidates.isEmpty)
            onConnection?(false, candidates.isEmpty
                ? "No HOS board connected. Plug in the USB board."
                : "Multiple HOS boards detected. Connect only one board to continue.")
            return
        }
        if connection?.device == device { return }
        closeConnection(clear: false)
        let capacity = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString)
                        as? NSNumber)?.intValue ?? 32
        guard (32...4096).contains(capacity) else {
            onConnection?(false, "The board has an unsupported input report size.")
            onError?("Unexpected USB report buffer size: \(capacity) bytes.")
            return
        }
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            onConnection?(false, "Could not open the HOS board. Try Reconnect.")
            reportError("Could not open the board; close other board utilities and try again", result)
            return
        }
        let current = Connection(device: device, capacity: capacity, owner: self)
        connection = current
        // A previous process may have left a light on. Clear before announcing
        // the connection so Display mode starts dark and later writes are paced.
        current.mayHaveLitLEDs = true
        let clearResult = current.write(186)
        if clearResult != kIOReturnSuccess {
            reportError("Could not clear the LEDs on connection", clearResult)
        }
        IOHIDDeviceRegisterInputReportCallback(device, current.buffer, capacity,
            { context, result, _, _, reportID, report, length in
                guard let context else { return }
                let current = Unmanaged<Connection>.fromOpaque(context).takeUnretainedValue()
                guard let owner = current.owner, owner.connection === current else { return }
                guard result == kIOReturnSuccess else {
                    owner.onInvalidReport?()
                    owner.reportError("Could not read a board report", result)
                    return
                }
                guard reportID == 0, length >= 0, length <= current.capacity else {
                    owner.onInvalidReport?()
                    owner.onError?("Unexpected USB report ID \(reportID) or length \(length).")
                    return
                }
                let bytes = Array(UnsafeBufferPointer(start: report, count: length))
                owner.onReport?(bytes)
            }, Unmanaged.passUnretained(current).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), mode)
        onConnection?(true, "HOS board connected — listening for piece changes.")
    }

    private func cancelLEDWork() {
        ledGeneration &+= 1
        ledWork?.cancel()
        ledWork = nil
    }

    private func enqueue(_ byte: UInt8, generation: UInt64, after delay: TimeInterval = 0,
                         completion: (() -> Void)? = nil) {
        guard generation == ledGeneration, let current = connection else { return }
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.connection === current,
                  generation == self.ledGeneration else { return }
            self.ledWork = nil
            let result = current.write(byte)
            guard result == kIOReturnSuccess else {
                self.reportError(byte == 186 ? "Could not clear the LEDs" : "Could not light the square", result)
                // Preserve the deadline/spacing and try clearing an uncertain lighting write.
                if byte != 186 { self.enqueue(186, generation: generation) }
                return
            }
            completion?()
        }
        ledWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, current.writeDelay), execute: work)
    }

    private func closeConnection(clear: Bool) {
        guard let current = connection else { return }
        cancelLEDWork()
        connection = nil
        current.owner = nil
        IOHIDDeviceRegisterInputReportCallback(current.device, current.buffer, current.capacity, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(current.device, CFRunLoopGetMain(), mode)
        let finish: () -> Void = { [weak self, current] in
            if clear && current.mayHaveLitLEDs { _ = current.write(186) }
            IOHIDDeviceClose(current.device, IOOptionBits(kIOHIDOptionsTypeNone))
            self?.closing = false
            self?.reconcile()
        }
        if clear && current.mayHaveLitLEDs && current.writeDelay > 0 {
            closing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + current.writeDelay, execute: finish)
        } else {
            // Synchronous teardown must not recursively reconcile midway through a caller.
            if clear && current.mayHaveLitLEDs { _ = current.write(186) }
            IOHIDDeviceClose(current.device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    private func reportError(_ message: String, _ result: IOReturn) {
        onError?("\(message) (\(String(format: "0x%08X", UInt32(bitPattern: result)))).")
    }

    deinit {
        onConnection = nil
        onReport = nil
        onInvalidReport = nil
        onError = nil
        guard Thread.isMainThread else {
            // The transport is main-thread confined. An off-main teardown must
            // not touch the main run loop; detaching the manager is enough,
            // and open devices are released with the process.
            if let manager {
                IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
                IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
                IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            return
        }
        stop()
    }
}
