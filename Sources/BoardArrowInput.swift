import SwiftUI
import AppKit

/// Observes secondary-button drags without covering the board's left-button
/// gestures or accessibility actions.
struct BoardArrowInput: NSViewRepresentable {
    let cell: CGFloat
    let flipped: Bool
    let enabled: Bool
    let contextID: String
    let resetToken: Int
    let preview: (BoardArrow?) -> Void
    let commit: (BoardArrow?) -> Void

    func makeNSView(context: Context) -> ArrowEventView { ArrowEventView() }

    func updateNSView(_ view: ArrowEventView, context: Context) {
        view.configure(cell: cell, flipped: flipped, enabled: enabled,
                       contextID: contextID, resetToken: resetToken,
                       preview: preview, commit: commit)
    }

    static func dismantleNSView(_ view: ArrowEventView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class ArrowEventView: NSView {
        private var monitor: Any?
        private var inactiveObserver: NSObjectProtocol?
        private var cell: CGFloat = 0
        private var boardFlipped = false
        private var enabled = false
        private var contextID = ""
        private var resetToken = 0
        private var startSquare: Int?
        private var color = BoardArrowColor.green
        private var preview: (BoardArrow?) -> Void = { _ in }
        private var commit: (BoardArrow?) -> Void = { _ in }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(cell: CGFloat, flipped: Bool, enabled: Bool,
                       contextID: String, resetToken: Int,
                       preview: @escaping (BoardArrow?) -> Void,
                       commit: @escaping (BoardArrow?) -> Void) {
            if boardFlipped != flipped || self.contextID != contextID ||
                self.resetToken != resetToken || !enabled {
                // SwiftUI clears the preview together with its position/reset
                // state; never mutate a binding during updateNSView.
                startSquare = nil
            }
            self.cell = cell
            self.boardFlipped = flipped
            self.enabled = enabled
            self.contextID = contextID
            self.resetToken = resetToken
            self.preview = preview
            self.commit = commit
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseDragged, .rightMouseUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            inactiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.startSquare = nil
                self.preview(nil)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver); self.inactiveObserver = nil }
            startSquare = nil
        }

        /// Kept separate from monitor installation so native event routing can
        /// be verified without sending mouse input to a user's window.
        func handle(_ event: NSEvent) -> NSEvent? {
            guard [.rightMouseDown, .rightMouseDragged, .rightMouseUp].contains(event.type) else { return event }
            guard enabled, let window, event.window === window,
                  window.attachedSheet == nil, NSApp.modalWindow == nil,
                  !isHiddenOrHasHiddenAncestor else {
                if startSquare != nil { startSquare = nil; preview(nil) }
                return event
            }
            let point = convert(event.locationInWindow, from: nil)
            let square = visibleRect.contains(point) ? BoardInput.square(
                at: point, origin: CGPoint(x: BoardInput.rankLabelWidth, y: BoardInput.boardTopPadding),
                cell: cell, flipped: boardFlipped
            ) : nil
            switch event.type {
            case .rightMouseDown:
                guard let square else { return event }
                startSquare = square
                color = event.modifierFlags.contains(.shift) ? .red : .green
                preview(nil)
            case .rightMouseDragged, .rightMouseUp:
                guard let startSquare else { return event }
                let arrow = square.flatMap { $0 == startSquare ? nil : BoardArrow(from: startSquare, to: $0, color: color) }
                if event.type == .rightMouseUp {
                    self.startSquare = nil
                    commit(arrow)
                } else { preview(arrow) }
            default: return event
            }
            return nil
        }

        deinit { stopMonitoring() }
    }
}
