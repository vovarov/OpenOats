import AppKit
import OatsCore
import SwiftUI
import UserNotifications

@main
struct OpenOatsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    init() {
        // A UI-test copy launched without its isolation (e.g. by LaunchServices) must never reach the real settings or Keychain.
        if Bundle.main.bundleIdentifier == "com.openoats.ui-smoke", ProcessInfo.processInfo.environment["OATS_DEFAULTS_SUITE"] == nil { exit(0) }
        // A new menu bar icon goes to the far left of the icons; on a MacBook with a notch and a full menu bar that is
        // behind the notch, so the icon never shows. Start it near the right edge instead (⌘-drag still moves it).
        let position = "NSStatusItem Preferred Position Item-0"
        if UserDefaults.standard.object(forKey: position) == nil { UserDefaults.standard.set(260.0, forKey: position) }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            MenuBarLabel(recording: model.recorder != nil, startedAt: model.startedAt)
        }
        .menuBarExtraStyle(.window)
        Window("Cashew", id: AppActions.mainWindowID) {
            MeetingsWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 760)
        Window("Welcome to Cashew", id: OnboardingView.windowID) { OnboardingView(model: .shared) }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
        Settings { SettingsView(model: .shared) }
    }
}

/// Window actions captured from SwiftUI, so the hotkey and notification clicks can use them too.
@MainActor
enum AppActions {
    static let mainWindowID = "main"
    static var openMainWindow: () -> Void = {}
    static var openSettings: () -> Void = {}
}

/// The status item icon. Its environment is the first one SwiftUI builds, so it captures the window actions.
struct MenuBarLabel: View {
    let recording: Bool
    var startedAt: Date? = nil
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: Self.icon(recording: recording))
            // While recording: "REC 12:34", as on the brand board. Monochrome like every menu bar label.
            if recording, let startedAt {
                Text("REC ") + Text(startedAt, style: .timer).monospacedDigit()
            }
        }
        .accessibilityLabel(recording ? "Cashew, recording" : "Cashew")
            .onAppear {
                AppActions.openMainWindow = { [openWindow] in
                    Dock.show()
                    openWindow(id: AppActions.mainWindowID)
                }
                AppActions.openSettings = { [openSettings] in
                    Dock.show()
                    openSettings()
                }
                if !AppModel.shared.onboarded {
                    Dock.show()
                    openWindow(id: OnboardingView.windowID)
                }
            }
    }
}

extension MenuBarLabel {
    /// A template glyph of the logo: two concentric rings. While recording the inner ring fills to a dot,
    /// so the state reads by shape as well as weight.
    static func icon(recording: Bool) -> NSImage {
        // The Cashew C with its record dot, as a template so it follows the menu bar's colour. 16 pt tall.
        if let mark = CashewMark.image("cashew-mark-black-512") {
            let height: CGFloat = 16, width = height * mark.size.width / max(mark.size.height, 1)
            let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
                mark.draw(in: rect)
                return true
            }
            image.isTemplate = true
            return image
        }
        // Fallback when the bundle has no mark (e.g. `swift run`): a ring with a dot.
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let outer = NSBezierPath(ovalIn: NSRect(x: 2.25, y: 1.25, width: 13.5, height: 13.5))
            outer.lineWidth = 1.5
            outer.stroke()
            NSBezierPath(ovalIn: NSRect(x: 5.5, y: 4.5, width: 7, height: 7)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Before any `openoats://start`: recovery must not close a Meeting that is being recorded.
    @MainActor func applicationWillFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN) // writing keys to a Processing child that already exited
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            CallPrompt.register()
        }
        AppModel.shared.launch()
    }

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        Dock.follow()
        HotkeyMonitor.register(Hotkey.saved)
        HotkeyMonitor.register(Hotkey.dictation, for: .dictation)
        Updater.shared.start()
        MenuBarClicks.install()
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stopProcessingChild()
        LiveSession.shared.stop()
        _ = try? AppModel.shared.recorder?.stop()
    }

    /// Opening the app again (Finder, Spotlight) shows the window.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppActions.openMainWindow()
        return false
    }

    /// `openoats://start` and `openoats://stop`, as in 1.x (Shortcuts, Raycast, scripts).
    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "openoats" {
            if url.host == "start" { AppModel.shared.start() } else if url.host == "stop" { AppModel.shared.stop() }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    /// A click opens the window, with the notification's Meeting selected. A click on a Call prompt records the Call.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        if let call = (response.notification.request.content.userInfo["call"] as? String).flatMap(CallApp.named) {
            let ignore = response.actionIdentifier == CallPrompt.ignoreAction
            return await MainActor.run { ignore ? AppModel.shared.ignore(call) : AppModel.shared.record(call) }
        }
        let meeting = response.notification.request.content.userInfo["meeting"] as? String
        await MainActor.run {
            if let meeting { AppModel.shared.selection = meeting }
            AppActions.openMainWindow()
        }
    }
}

enum Notifier {
    static func post(_ title: String, _ body: String = "", meeting: String? = nil) {
        guard Bundle.main.bundleIdentifier != nil else { return print("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let meeting { content.userInfo = ["meeting": meeting] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// The "Record this meeting?" notification, one per Call. Clicking it (or Record) records; it is withdrawn when
/// the Call ends or a recording starts, so a stale prompt can't start one.
enum CallPrompt {
    static let recordAction = "call.record"
    static let ignoreAction = "call.ignore"

    /// A category per Call app, so the second action can name it.
    static func register() {
        UNUserNotificationCenter.current().setNotificationCategories(Set(CallApp.known.map { app in
            UNNotificationCategory(identifier: "call.\(app.id)", actions: [
                UNNotificationAction(identifier: recordAction, title: "Record"),
                UNNotificationAction(identifier: ignoreAction, title: "Don't Ask for \(app.name)"),
            ], intentIdentifiers: [])
        }))
    }

    /// Shows the call-detected window; the notification is the fallback when the window can't show (no bundle).
    @MainActor static func post(_ call: CallApp) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        CallPromptPanel.shared.show(call)
    }

    static func postNotification(_ call: CallApp) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Record this meeting?"
        content.body = "\(call.name) is on a call. Click to record it."
        content.categoryIdentifier = "call.\(call.id)"
        content.userInfo = ["call": call.id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "call.\(call.id)", content: content, trigger: nil))
    }

    @MainActor static func withdraw(_ calls: [CallApp]) {
        guard Bundle.main.bundleIdentifier != nil, !calls.isEmpty else { return }
        CallPromptPanel.shared.hide(calls)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: calls.map { "call.\($0.id)" })
    }
}

/// No Dock icon unless a window (meeting window, Settings, updater) is open.
@MainActor
enum Dock {
    static func follow() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { refresh() } }
            }
        }
    }

    static func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func refresh() {
        let open = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
