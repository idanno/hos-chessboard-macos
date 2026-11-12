#if os(iOS) && HOS_USB_DRIVER
import Foundation

/// Native iPad connection to the bundled USBDriverKit driver. All callbacks
/// reach the main thread; discovery, user-client calls and LED pacing stay off it.
final class HOSUSBTransport: BoardTransport {
    var onConnection: ((Bool, String) -> Void)?
    var onPosition: ((BoardPosition) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?
    let supportsSquareLEDs = true
    private let queue = DispatchQueue(label: "com.merchant.hosboard.usb-client", qos: .userInitiated)
    private let worker = USBWorker()
    private var generation: UInt64 = 0
    private var running = false

    private enum Event {
        case connection(Bool, String), position(BoardPosition), invalid, error(String)
    }

    func start() {
        precondition(Thread.isMainThread)
        guard !running else { return }
        running = true
        generation &+= 1
        let token = generation
        onConnection?(false, "Looking for the HOS USB board…")
        queue.async { [worker, queue, weak self] in
            worker.start(on: queue) { [weak self] event in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.running, self.generation == token else { return }
                    switch event {
                    case let .connection(connected, status): self.onConnection?(connected, status)
                    case let .position(position): self.onPosition?(position)
                    case .invalid: self.onInvalidReport?()
                    case let .error(message): self.onError?(message)
                    }
                }
            }
        }
    }

    func stop() {
        precondition(Thread.isMainThread)
        running = false
        generation &+= 1
        queue.async { [worker] in worker.stop() }
        onConnection?(false, "HOS USB disconnected.")
    }
    func reconnect() { stop(); start() }
    func clearLEDs() {
        precondition(Thread.isMainThread)
        queue.async { [worker] in worker.flash([]) }
    }
    func flash(indices: [Int]) {
        precondition(Thread.isMainThread)
        guard indices.allSatisfy({ (0..<64).contains($0) }) else {
            onError?("Choose valid board squares to flash.")
            return
        }
        queue.async { [worker] in worker.flash(Array(Set(indices)).sorted()) }
    }

    deinit { queue.async { [worker] in worker.stop() } }

    /// Confined to the serial USB queue, including all timer callbacks.
    private final class USBWorker {
        private var connection: io_connect_t = 0
        private var registryID: UInt64 = 0
        private var timer: DispatchSourceTimer?
        private var queue: DispatchQueue?
        private var emit: ((Event) -> Void)?
        private var lastReport: HOSUSBReport?
        private var connected = false
        private var lastStatus = ""
        private var lastError = ""
        private var nextDiscovery: TimeInterval = 0
        private var lastWrite: TimeInterval = -.infinity
        private var ledGeneration: UInt64 = 0
        private var ledWork: DispatchWorkItem?

        func start(on queue: DispatchQueue, emit: @escaping (Event) -> Void) {
            stop()
            self.queue = queue
            self.emit = emit
            nextDiscovery = 0
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
        }
        func stop() {
            timer?.setEventHandler {}
            timer?.cancel()
            timer = nil
            close()
            emit = nil
            queue = nil
            lastStatus = ""
            lastError = ""
        }

        private func announce(_ isConnected: Bool, _ message: String) {
            guard connected != isConnected || lastStatus != message else { return }
            connected = isConnected
            lastStatus = message
            emit?(.connection(isConnected, message))
        }
        private func error(_ message: String, _ result: IOReturn) {
            let description = "\(message) (\(String(format: "0x%08X", UInt32(bitPattern: result))))."
            guard description != lastError else { return }
            lastError = description
            emit?(.error(description))
        }

        private func discover() {
            var iterator: io_iterator_t = 0
            let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("HOSUSBDriver"), &iterator)
            guard result == KERN_SUCCESS else {
                close()
                announce(false, "Could not discover the HOS USB driver.")
                error("USB driver discovery failed", result)
                return
            }
            defer { IOObjectRelease(iterator) }
            var services: [io_service_t] = []
            while true {
                let service = IOIteratorNext(iterator)
                guard service != 0 else { break }
                services.append(service)
            }
            defer { services.forEach { IOObjectRelease($0) } }
            guard services.count == 1, let service = services.first else {
                close()
                announce(false, services.isEmpty
                    ? "Connect the HOS board by USB and enable HOS USB in Settings → General → Drivers."
                    : "Multiple HOS boards detected. Connect only one board.")
                return
            }
            var identifier: UInt64 = 0
            let identityResult = IORegistryEntryGetRegistryEntryID(service, &identifier)
            guard identityResult == KERN_SUCCESS else { close(); return }
            if connection != 0 && registryID == identifier { return }
            close()
            var opened: io_connect_t = 0
            let openResult = IOServiceOpen(service, mach_task_self_, 0, &opened)
            guard openResult == KERN_SUCCESS else {
                announce(false, "Could not open HOS USB. Enable the driver in Settings and close other board apps.")
                error("USB driver access failed", openResult)
                return
            }
            connection = opened
            registryID = identifier
            lastReport = nil
            lastError = ""
            // Display mode starts with dark LEDs, including after a reconnect.
            _ = write(186)
        }

        private func poll() {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextDiscovery {
                nextDiscovery = now + 1
                discover()
            }
            guard connection != 0 else { return }
            var data = Data(count: HOSUSBReport.byteCount)
            var length = data.count
            let result = data.withUnsafeMutableBytes { buffer in
                IOConnectCallStructMethod(connection, 0, nil, 0, buffer.baseAddress, &length)
            }
            guard result == KERN_SUCCESS else {
                close()
                announce(false, "HOS USB disconnected. Waiting for the board…")
                error("Could not read the USB board", result)
                return
            }
            guard length == HOSUSBReport.byteCount, let report = HOSUSBReport(data: data) else {
                close()
                announce(false, "The HOS USB driver is incompatible. Update the app and driver together.")
                return
            }
            guard report.connected else {
                close()
                announce(false, "HOS USB disconnected. Waiting for the board…")
                return
            }
            guard report.status == 0 else {
                emit?(.invalid)
                // A new user client asks the driver to clear an endpoint stall
                // and resume interrupt reads. Rediscovery is paced by the timer.
                close()
                announce(false, "HOS USB read interrupted. Reconnecting…")
                error("The USB driver could not read the board", IOReturn(bitPattern: report.status))
                return
            }
            announce(true, "HOS USB connected — listening for piece changes.")
            // USB errors may invalidate the snapshot without advancing its
            // position sequence. Never let that leave a stale valid board.
            guard lastReport != report else { return }
            lastReport = report
            if report.outputStatus != 0 {
                error("The USB driver could not update HOS LEDs", IOReturn(bitPattern: report.outputStatus))
            }
            guard report.valid,
                  let position = BoardPosition(report: report.bytes) else {
                emit?(.invalid)
                return
            }
            if report.outputStatus == 0 { lastError = "" }
            emit?(.position(position))
        }

        private func cancelLEDs() {
            ledGeneration &+= 1
            ledWork?.cancel()
            ledWork = nil
        }
        private func write(_ command: UInt64) -> Bool {
            guard connection != 0 else { return false }
            // This delay is on the I/O queue, never the UI thread. It also
            // guarantees a final clear is paced before closing the user client.
            let delay = lastWrite + 0.06 - ProcessInfo.processInfo.systemUptime
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            var value = command
            var result = IOConnectCallScalarMethod(connection, 1, &value, 1, nil, nil)
            // The extension may still be completing its initial LED clear or
            // a previous asynchronous SET_REPORT. Retry only its explicit busy
            // response, with a bounded wait on this background queue.
            for _ in 0..<4 where result == HOSUSBClientBusy {
                Thread.sleep(forTimeInterval: 0.06)
                result = IOConnectCallScalarMethod(connection, 1, &value, 1, nil, nil)
            }
            lastWrite = ProcessInfo.processInfo.systemUptime
            if result != KERN_SUCCESS { error("Could not update HOS LEDs", result) }
            return result == KERN_SUCCESS
        }
        func flash(_ squares: [Int]) {
            cancelLEDs()
            guard write(186), !squares.isEmpty else { return }
            schedulePulse(squares, offset: 0, token: ledGeneration, after: 0.06)
        }
        private func schedulePulse(_ squares: [Int], offset: Int, token: UInt64, after delay: TimeInterval) {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.ledGeneration == token, self.connection != 0 else { return }
                guard self.write(UInt64(100 + squares[offset])) else { _ = self.write(186); return }
                let clear = DispatchWorkItem { [weak self] in
                    guard let self, self.ledGeneration == token, self.connection != 0 else { return }
                    guard self.write(186) else { return }
                    self.schedulePulse(squares, offset: (offset + 1) % squares.count, token: token, after: 0.15)
                }
                self.ledWork = clear
                self.queue?.asyncAfter(deadline: .now() + 0.35, execute: clear)
            }
            ledWork = work
            queue?.asyncAfter(deadline: .now() + delay, execute: work)
        }
        private func close() {
            cancelLEDs()
            let hadConnection = connection != 0
            if connection != 0 {
                _ = write(186)
                IOServiceClose(connection)
            }
            connection = 0
            registryID = 0
            lastReport = nil
            if hadConnection { announce(false, "HOS USB disconnected. Waiting for the board…") }
        }
    }
}
#endif
