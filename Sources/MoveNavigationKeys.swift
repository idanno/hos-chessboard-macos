import SwiftUI
import AppKit

/// Window-scoped shortcuts that leave text editing and modal dialogs alone.
struct MoveNavigationKeys: NSViewRepresentable {
    var navigate: (Bool) -> Bool // true = forward; return true when handled

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.navigate = navigate
        return view
    }
    func updateNSView(_ view: KeyView, context: Context) { view.navigate = navigate }

    final class KeyView: NSView {
        var navigate: ((Bool) -> Bool)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window,
                      event.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !(window.firstResponder is NSTextView),
                      !(window.firstResponder is NSTextField),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      event.keyCode == 123 || event.keyCode == 124 else { return event }
                return self.navigate?(event.keyCode == 124) == true ? nil : event
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
