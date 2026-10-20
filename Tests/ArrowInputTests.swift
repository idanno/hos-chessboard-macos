import AppKit

@main struct ArrowInputTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }

    /// AppKit may leave an unshown window's number at zero. Preserve the real
    /// synthetic event's coordinates/type/modifiers, supplying only its window
    /// association so tests do not have to order a window onto the user's screen.
    final class WindowEvent: NSEvent {
        let native: NSEvent
        let testWindow: NSWindow

        init(_ native: NSEvent, window: NSWindow) {
            self.native = native
            self.testWindow = window
            super.init()
        }

        required init?(coder: NSCoder) { nil }
        override var window: NSWindow? { testWindow }
        override var windowNumber: Int { native.windowNumber }
        override var type: NSEvent.EventType { native.type }
        override var locationInWindow: NSPoint { native.locationInWindow }
        override var modifierFlags: NSEvent.ModifierFlags { native.modifierFlags }
    }

    /// An unshown test window supplies coordinate conversion and guard identity.
    /// Events go straight to handle(); none are posted to the application.
    final class Harness {
        let window: NSWindow
        let view = BoardArrowInput.ArrowEventView(frame: NSRect(x: 0, y: 0, width: 436, height: 436))
        var previews: [BoardArrow?] = []
        var commits: [BoardArrow?] = []
        var flipped = false
        private var eventNumber = 0

        init() {
            window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            configure()
        }

        func configure(flipped: Bool = false, enabled: Bool = true,
                       contextID: String = "position-1", resetToken: Int = 0) {
            self.flipped = flipped
            view.configure(cell: 50, flipped: flipped, enabled: enabled,
                           contextID: contextID, resetToken: resetToken,
                           preview: { [weak self] in self?.previews.append($0) },
                           commit: { [weak self] in self?.commits.append($0) })
        }

        func clearResults() {
            previews.removeAll()
            commits.removeAll()
        }

        func event(_ type: NSEvent.EventType, point: CGPoint,
                   modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            eventNumber += 1
            let native = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                           modifierFlags: modifiers, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: eventNumber, clickCount: 1,
                                           pressure: type == .rightMouseUp ? 0 : 1)!
            return native.window === window ? native : WindowEvent(native, window: window)
        }

        func event(_ type: NSEvent.EventType, square: Int,
                   modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            event(type, point: BoardArrow.center(of: square, cell: 50, flipped: flipped)!, modifiers: modifiers)
        }

        @discardableResult
        func send(_ type: NSEvent.EventType, square: Int,
                  modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
            view.handle(event(type, square: square, modifiers: modifiers))
        }

        func close() {
            view.stopMonitoring()
            window.close()
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let h = Harness()
        defer { h.close() }
        check(!h.window.isVisible, "Event tests never show a window")
        check(h.view.visibleRect.contains(CGPoint(x: 200, y: 200)), "Unshown test view provides usable local coordinates")
        check(h.view.hitTest(CGPoint(x: 200, y: 200)) == nil, "Annotation overlay does not intercept board hit testing")

        let green = BoardArrow(from: 12, to: 28, color: .green)
        check(h.send(.rightMouseDown, square: 12) == nil, "Right down on the board starts a drag")
        check(h.previews.count == 1 && h.previews[0] == nil, "Starting a drag clears an earlier preview")
        check(h.send(.rightMouseDragged, square: 28, modifiers: [.shift]) == nil, "Right drag is captured")
        check(h.previews.last! == green, "Green is selected at mouse-down even if Shift changes during the drag")
        check(h.send(.rightMouseUp, square: 28) == nil, "Right release completes the drag")
        check(h.commits == [green], "A completed right drag commits the expected green arrow")
        let noStart = h.event(.rightMouseUp, square: 36)
        check(h.view.handle(noStart) === noStart && h.commits.count == 1, "Release without a new drag cannot commit twice")

        h.clearResults()
        let red = BoardArrow(from: 6, to: 21, color: .red)
        h.send(.rightMouseDown, square: 6, modifiers: [.shift])
        h.send(.rightMouseDragged, square: 21)
        h.send(.rightMouseUp, square: 21)
        check(h.previews.last! == red && h.commits == [red], "Shift at mouse-down produces red after Shift is released")

        h.clearResults()
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let event = h.event(type, square: 12)
            check(h.view.handle(event) === event, "Left-button events retain their normal board behavior")
        }
        check(h.previews.isEmpty && h.commits.isEmpty, "Left-button input does not change annotations")

        h.configure(flipped: true)
        let flippedArrow = BoardArrow(from: 56, to: 7, color: .green)
        h.send(.rightMouseDown, square: 56)
        h.send(.rightMouseDragged, square: 7)
        h.send(.rightMouseUp, square: 7)
        check(h.commits == [flippedArrow], "Flipped native pointer coordinates map to the correct chess squares")

        h.configure()
        h.clearResults()
        h.send(.rightMouseDown, square: 12)
        h.send(.rightMouseDragged, square: 12)
        h.send(.rightMouseUp, square: 12)
        check(h.previews.count == 2 && h.previews.allSatisfy { $0 == nil }, "Same-square dragging has no preview")
        check(h.commits.count == 1 && h.commits[0] == nil, "A plain right-click creates no arrow")

        h.clearResults()
        h.send(.rightMouseDown, square: 12)
        h.send(.rightMouseDragged, square: 28)
        let outside = CGPoint(x: 0, y: 100)
        check(h.view.handle(h.event(.rightMouseDragged, point: outside)) == nil, "An active drag leaving the board remains captured")
        check(h.previews.last! == nil, "Leaving the board removes the transient arrow")
        check(h.view.handle(h.event(.rightMouseUp, point: outside)) == nil, "An outside release terminates the active drag")
        check(h.commits.count == 1 && h.commits[0] == nil, "Releasing outside cancels the arrow")
        let returned = h.event(.rightMouseDragged, square: 28)
        check(h.view.handle(returned) === returned, "Returning after an outside release cannot revive the drag")

        h.clearResults()
        for point in [CGPoint(x: 21, y: 100), CGPoint(x: 100, y: 6),
                      CGPoint(x: 422, y: 100), CGPoint(x: 100, y: 407), CGPoint(x: -1, y: 100)] {
            let event = h.event(.rightMouseDown, point: point)
            check(h.view.handle(event) === event, "Drags must begin inside a board square")
        }
        let entered = h.event(.rightMouseDragged, square: 12)
        check(h.view.handle(entered) === entered && h.previews.isEmpty && h.commits.isEmpty,
              "Dragging into the board from labels or outside cannot start an arrow")

        h.configure(enabled: false)
        for type: NSEvent.EventType in [.rightMouseDown, .rightMouseDragged, .rightMouseUp] {
            let event = h.event(type, square: 12)
            check(h.view.handle(event) === event, "Disabled modes preserve right-button events")
        }
        check(h.previews.isEmpty && h.commits.isEmpty, "Disabled modes have no annotation effects")

        // SwiftUI can update the view during a drag. An ordinary refresh keeps
        // it alive; position, clear-button, orientation, and mode changes end it.
        h.configure()
        h.send(.rightMouseDown, square: 12)
        h.configure()
        h.send(.rightMouseUp, square: 28)
        check(h.commits == [green], "Updating unchanged configuration preserves an active drag")
        for change in 0..<4 {
            h.configure()
            h.clearResults()
            h.send(.rightMouseDown, square: 12)
            h.send(.rightMouseDragged, square: 28)
            switch change {
            case 0: h.configure(contextID: "position-2")
            case 1: h.configure(resetToken: 1)
            case 2: h.configure(flipped: true)
            default:
                h.configure(enabled: false)
                h.configure()
            }
            let drag = h.event(.rightMouseDragged, square: 36)
            let release = h.event(.rightMouseUp, square: 36)
            check(h.view.handle(drag) === drag && h.view.handle(release) === release,
                  "Configuration change \(change) cancels native drag capture")
            check(h.commits.isEmpty, "Configuration change \(change) cannot resurrect a stale arrow")
        }

        h.configure()
        h.clearResults()
        h.send(.rightMouseDown, square: 12)
        h.send(.rightMouseDragged, square: 28)
        h.view.isHidden = true
        let hiddenRelease = h.event(.rightMouseUp, square: 28)
        check(h.view.handle(hiddenRelease) === hiddenRelease, "Hidden views do not capture mouse input")
        check(h.commits.isEmpty && h.previews.last! == nil, "Hiding the view cancels its pending arrow")
        h.view.isHidden = false
        h.clearResults()
        let other = Harness()
        defer { other.close() }
        h.send(.rightMouseDown, square: 12)
        h.send(.rightMouseDragged, square: 28)
        let foreign = other.event(.rightMouseUp, square: 28)
        check(h.view.handle(foreign) === foreign, "Another window's mouse event is passed through")
        check(h.commits.isEmpty && h.previews.last! == nil, "Switching windows cancels the active arrow")
        let originalRelease = h.event(.rightMouseUp, square: 28)
        check(h.view.handle(originalRelease) === originalRelease, "Returning to the original window cannot revive a canceled drag")

        h.send(.rightMouseDown, square: 12)
        h.send(.rightMouseDragged, square: 28)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: app)
        let inactiveRelease = h.event(.rightMouseUp, square: 28)
        check(h.view.handle(inactiveRelease) === inactiveRelease && h.commits.isEmpty && h.previews.last! == nil,
              "Application deactivation cancels the active arrow and preview")

        h.send(.rightMouseDown, square: 12)
        h.view.stopMonitoring()
        let detachedRelease = h.event(.rightMouseUp, square: 28)
        check(h.view.handle(detachedRelease) === detachedRelease && h.commits.isEmpty,
              "Stopping monitoring clears a pending drag")
        check(!h.window.isVisible, "Native event tests leave the test window unshown")
        print("Board arrow input tests passed: \(checks) checks")
    }
}
