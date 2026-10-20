import Foundation

private final class FakeBoardTransport: BoardTransport {
    var onConnection: ((Bool, String) -> Void)?
    var onPosition: ((BoardPosition) -> Void)?
    var onInvalidReport: (() -> Void)?
    var onError: ((String) -> Void)?
    let supportsSquareLEDs: Bool
    var startCount = 0
    var stopCount = 0
    var clearCount = 0
    var flashes: [[Int]] = []
    var starting: (() -> Void)?
    var stopping: (() -> Void)?

    init(leds: Bool) { supportsSquareLEDs = leds }
    func start() { startCount += 1; starting?() }
    func stop() { stopCount += 1; stopping?() }
    func reconnect() { fatalError("Coordinator must replace the connection generation.") }
    func clearLEDs() { clearCount += 1 }
    func flash(indices: [Int]) { flashes.append(indices) }
}

@main
struct BoardTransportTests {
    static var checks = 0
    static func check(_ passed: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !passed() { fatalError("FAIL: \(message)") }
    }

    static func main() {
        let hos = FakeBoardTransport(leds: true)
        let chessUp = FakeBoardTransport(leds: false)
        var created: [BoardSource] = []
        let coordinator = BoardTransportCoordinator { source in
            created.append(source)
            return source == .hos ? hos : chessUp
        }
        let position = BoardPosition(codes: Array(repeating: 0, count: 64))
        var connections: [Bool] = []
        var positions: [BoardPosition] = []
        var invalid = 0
        var errors: [String] = []
        var events: [String] = []
        coordinator.onConnection = { connected, _ in
            connections.append(connected)
            events.append(connected ? "connected" : "disconnected")
        }
        coordinator.onPosition = { positions.append($0) }
        coordinator.onInvalidReport = { invalid += 1 }
        coordinator.onError = { errors.append($0) }
        chessUp.starting = { events.append("start-chessup") }

        check(coordinator.source == .hos && coordinator.supportsSquareLEDs, "HOS remains the default")
        check(created.isEmpty, "Creating the coordinator does not open a board")
        coordinator.start()
        coordinator.start()
        check(created == [.hos] && hos.startCount == 1, "Start opens only the selected transport once")
        hos.onPosition?(position)
        coordinator.flash(indices: [12, 28])
        check(positions.isEmpty && hos.flashes.isEmpty, "Input and lights wait for connection")
        hos.onConnection?(true, "HOS connected")
        hos.onPosition?(position)
        hos.onInvalidReport?()
        hos.onError?("Read error")
        coordinator.flash(indices: [12, 28])
        check(connections == [true] && positions == [position], "Current connected board reports positions")
        check(invalid == 1 && errors == ["Read error"], "Current invalid snapshots and errors are forwarded")
        check(hos.flashes == [[12, 28]], "Verified LED commands reach the active HOS board")

        let staleConnection = hos.onConnection
        let stalePosition = hos.onPosition
        let staleInvalid = hos.onInvalidReport
        let staleError = hos.onError
        // A platform may deliver a queued callback synchronously during close.
        hos.stopping = {
            staleConnection?(true, "Late HOS connection")
            stalePosition?(position)
            staleInvalid?()
            staleError?("Late HOS error")
        }
        events = []
        coordinator.select(.chessUp)
        check(created == [.hos, .chessUp], "Selection starts the chosen board type")
        check(hos.stopCount == 1 && hos.clearCount == 1, "Selection clears and closes the previous board")
        check(events == ["disconnected", "start-chessup"], "A switch disconnects before opening the next board")
        check(hos.onConnection == nil && hos.onPosition == nil && hos.onInvalidReport == nil && hos.onError == nil,
              "Old callbacks are detached")
        check(positions.count == 1 && invalid == 1 && errors.count == 1,
              "Callbacks delivered while stopping cannot leak into the new source")
        check(!coordinator.supportsSquareLEDs, "LED availability follows the new adapter")
        chessUp.onPosition?(position)
        check(positions.count == 1, "New transport must connect before delivering positions")
        chessUp.onConnection?(true, "ChessUp connected")
        staleConnection?(false, "Old board removed")
        staleConnection?(true, "Old board returned")
        stalePosition?(position)
        staleInvalid?()
        staleError?("Late error")
        chessUp.onPosition?(position)
        check(connections == [true, false, true], "Stale connection callbacks cannot alter the new board")
        check(positions.count == 2 && invalid == 1 && errors.count == 1, "Only the selected board publishes data")
        coordinator.flash(indices: [12, 28])
        coordinator.clearLEDs()
        check(chessUp.flashes.isEmpty && chessUp.clearCount == 0, "Unsupported LED output is never sent")
        coordinator.select(.chessUp)
        check(created.count == 2 && chessUp.stopCount == 0, "Selecting the current source does not reconnect")

        let oldChessUpPosition = chessUp.onPosition
        let oldChessUpConnection = chessUp.onConnection
        coordinator.reconnect()
        check(created == [.hos, .chessUp] && chessUp.stopCount == 1 && chessUp.startCount == 2,
              "Reconnect creates a fresh callback generation while retaining transport teardown state")
        check(chessUp.clearCount == 0 && connections.last == false, "Reconnect disconnects without unverified writes")
        chessUp.onConnection?(true, "Connected again")
        oldChessUpPosition?(position)
        oldChessUpConnection?(false, "Late disconnect")
        chessUp.onPosition?(position)
        check(positions.count == 3 && connections.last == true, "Reconnect rejects callbacks from the prior connection")

        chessUp.onConnection?(false, "Disconnected")
        chessUp.onPosition?(position)
        chessUp.onInvalidReport?()
        check(positions.count == 3 && invalid == 1, "Disconnected input cannot authorize a snapshot")
        let stoppedConnection = chessUp.onConnection
        let stoppedPosition = chessUp.onPosition
        let stoppedError = chessUp.onError
        coordinator.stop()
        let countAtStop = connections.count
        stoppedConnection?(true, "Late discovery")
        stoppedPosition?(position)
        stoppedError?("Late failure")
        check(chessUp.stopCount == 2 && connections.count == countAtStop && positions.count == 3 && errors.count == 1,
              "Stop invalidates every pending callback")
        coordinator.select(.hos)
        check(created.count == 2 && coordinator.source == .hos, "Selection while stopped does not start discovery")
        coordinator.start()
        check(created == [.hos, .chessUp] && hos.startCount == 2,
              "Returning to HOS retains its adapter so a pending USB close cannot race a new adapter")
        coordinator.select(.chessUp)
        coordinator.select(.hos)
        check(created == [.hos, .chessUp] && hos.startCount == 3 && chessUp.startCount == 3,
              "Rapid changes reuse both adapters without discovering extra boards")
        let beforeCurrentPosition = positions.count
        hos.onConnection?(true, "HOS returned")
        stalePosition?(position)
        hos.onPosition?(position)
        check(positions.count == beforeCurrentPosition + 1, "Cached adapter accepts only its current callback generation")
        coordinator.stop()
        print("PASS: \(checks) board selection, connection lifecycle, stale callback, and LED capability checks")
    }
}
