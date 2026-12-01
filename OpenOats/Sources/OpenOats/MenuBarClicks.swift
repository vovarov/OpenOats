import AppKit

/// One click on the menu bar icon starts or stops recording; a right-click or ⌥-click opens the usual panel.
/// SwiftUI's MenuBarExtra has no click hook, so this takes over its status item button's action and forwards the
/// panel clicks to SwiftUI's own action. If the button can't be found or has no action, the icon keeps its default
/// behaviour (the panel), which is safe.
@MainActor
enum MenuBarClicks {
    private static var forwardTarget: AnyObject?
    private static var forwardAction: Selector?
    private static let handler = Handler()

    /// Called shortly after launch, once SwiftUI has made the status item.
    static func install(attempt: Int = 0) {
        guard let button = statusButton() else {
            if attempt < 10 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { install(attempt: attempt + 1) } }
            else { note("not found; clicks open the panel") }
            return
        }
        guard let action = button.action, button.target !== handler else {
            return note("no action (target \(String(describing: button.target))); clicks open the panel")
        }
        forwardTarget = button.target
        forwardAction = action
        button.target = handler
        button.action = #selector(Handler.click(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        note("click records; forwarding \(NSStringFromSelector(action)) to \(String(describing: forwardTarget.map { type(of: $0) }))")
    }

    /// What happened, for `defaults read com.openoats.app v2.menuBarClicks`.
    private static func note(_ text: String) {
        AppModel.shared.settings.defaults.set(text, forKey: "v2.menuBarClicks")
    }

    private static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBar") {
            if let button = find(in: window.contentView) { return button }
        }
        return nil
    }

    private static func find(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for sub in view.subviews { if let button = find(in: sub) { return button } }
        return nil
    }

    fileprivate static func openPanel(_ sender: Any?) {
        guard let action = forwardAction else { return }
        NSApp.sendAction(action, to: forwardTarget, from: sender)
    }

    @MainActor final class Handler: NSObject {
        @objc func click(_ sender: Any?) {
            do {
                let event = NSApp.currentEvent
                let menuOnly = event?.type == .rightMouseUp || event?.modifierFlags.contains(.option) == true
                    || event?.modifierFlags.contains(.control) == true
                // A plain click starts recording when idle; either way the panel opens, so you see the recording (and
                // its Stop button) or why it couldn't start. Stopping is a deliberate click on Stop, never a stray one.
                if !menuOnly, AppModel.shared.recorder == nil {
                    // A Call on: record it, so the recording stops when the Call ends.
                    if let call = AppModel.shared.calls.last { AppModel.shared.record(call) } else { AppModel.shared.start() }
                }
                MenuBarClicks.openPanel(sender)
            }
        }
    }
}
