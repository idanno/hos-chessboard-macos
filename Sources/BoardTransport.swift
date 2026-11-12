import Foundation

enum BoardSource: String, CaseIterable, Identifiable {
    case hos
    case chessUp

    /// Direct USB on iPad requires the separately signed USBDriverKit build.
    static var availableSources: [BoardSource] {
        #if os(macOS) || HOS_USB_DRIVER
        return allCases
        #else
        return [.chessUp]
        #endif
    }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hos: return "HOS USB"
        case .chessUp: return "ChessUp Bluetooth"
        }
    }
}

/// Each transport delivers the same a1...h8 piece codes, on the main thread.
protocol BoardTransport: AnyObject {
    var onConnection: ((Bool, String) -> Void)? { get set }
    var onPosition: ((BoardPosition) -> Void)? { get set }
    var onInvalidReport: (() -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var supportsSquareLEDs: Bool { get }
    func start()
    func stop()
    func reconnect()
    func clearLEDs()
    func flash(indices: [Int])
}

/// Preserves the calibrated HOS protocol and all of its USB/LED lifecycle behavior.
#if os(macOS)
final class HOSBoardTransport: BoardTransport {
    var onConnection: ((Bool, String) -> Void)?
    var onPosition: ((BoardPosition) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?
    let supportsSquareLEDs = true
    private let hid = HIDTransport()

    init() {
        hid.onConnection = { [weak self] connected, message in
            self?.onConnection?(connected, message)
        }
        hid.onError = { [weak self] message in self?.onError?(message) }
        hid.onInvalidReport = { [weak self] in self?.onInvalidReport?() }
        hid.onReport = { [weak self] report in
            guard let self, report.first != 0xff else { return }
            guard let position = BoardPosition(report: report) else {
                self.onInvalidReport?()
                self.onError?("An unrecognized board report arrived. Waiting for a valid reading.")
                return
            }
            self.onPosition?(position)
        }
    }

    func start() { hid.start() }
    func stop() { hid.stop() }
    func reconnect() { hid.reconnect() }
    func clearLEDs() { hid.clearLEDs() }
    func flash(indices: [Int]) { hid.flash(indices: indices) }
}
#endif

/// Opens only the selected board type. Old callbacks cannot modify the next
/// connection, even if a platform callback was queued before the old board stopped.
final class BoardTransportCoordinator: BoardTransport {
    var onConnection: ((Bool, String) -> Void)?
    var onPosition: ((BoardPosition) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?
    private(set) var source: BoardSource
    var supportsSquareLEDs: Bool { active?.supportsSquareLEDs ?? (source == .hos) }
    private let factory: (BoardSource) -> BoardTransport
    // In particular, HOS may still be completing a paced LED-clear/close. Reusing
    // its adapter lets that transport's closing guard delay a subsequent open.
    private var adapters: [BoardSource: BoardTransport] = [:]
    private var active: BoardTransport?
    private var running = false
    private var connected = false
    private var generation: UInt64 = 0

    init(source: BoardSource = .hos, factory: @escaping (BoardSource) -> BoardTransport) {
        self.source = source
        self.factory = factory
    }

    func select(_ source: BoardSource) {
        precondition(Thread.isMainThread)
        guard source != self.source else { return }
        self.source = source
        closeCurrent(message: "Looking for \(source.label)…")
        if running { openCurrent() }
    }

    func start() {
        precondition(Thread.isMainThread)
        guard !running else { return }
        running = true
        openCurrent()
    }

    func stop() {
        precondition(Thread.isMainThread)
        running = false
        closeCurrent(message: "Board connection stopped.")
    }

    func reconnect() {
        precondition(Thread.isMainThread)
        closeCurrent(message: "Reconnecting to \(source.label)…")
        running = true
        openCurrent()
    }

    func clearLEDs() {
        precondition(Thread.isMainThread)
        guard supportsSquareLEDs else { return }
        active?.clearLEDs()
    }

    func flash(indices: [Int]) {
        precondition(Thread.isMainThread)
        guard connected, supportsSquareLEDs else { return }
        active?.flash(indices: indices)
    }

    private func openCurrent() {
        generation &+= 1
        let token = generation
        let transport: BoardTransport
        if let existing = adapters[source] {
            transport = existing
        } else {
            transport = factory(source)
            adapters[source] = transport
        }
        active = transport
        transport.onConnection = { [weak self] connected, message in
            guard let self, self.running, self.generation == token else { return }
            self.connected = connected
            self.onConnection?(connected, message)
        }
        transport.onPosition = { [weak self] position in
            guard let self, self.running, self.connected, self.generation == token else { return }
            self.onPosition?(position)
        }
        transport.onInvalidReport = { [weak self] in
            guard let self, self.running, self.connected, self.generation == token else { return }
            self.onInvalidReport?()
        }
        transport.onError = { [weak self] message in
            guard let self, self.running, self.generation == token else { return }
            self.onError?(message)
        }
        transport.start()
    }

    private func closeCurrent(message: String) {
        generation &+= 1
        let old = active
        active = nil
        connected = false
        old?.onConnection = nil
        old?.onPosition = nil
        old?.onInvalidReport = nil
        old?.onError = nil
        if old?.supportsSquareLEDs == true { old?.clearLEDs() }
        old?.stop()
        // A new source must always pass through disconnected state so that
        // recording/playback discard pending moves and physical snapshots.
        onConnection?(false, message)
    }
}
