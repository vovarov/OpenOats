import AppKit
import OatsCore
import SwiftUI

/// The "call detected" window: floats at the top right when Zoom, Meet (in a browser), Telegram, Slack or another
/// call app starts a Call, with the Context to record into and Record / Not now. Doesn't take focus from the call.
/// Gone when the Call ends, a recording starts, or you answer it.
@MainActor
final class CallPromptPanel {
    static let shared = CallPromptPanel()
    private var panel: NSPanel?
    private(set) var call: CallApp?

    func show(_ call: CallApp) {
        self.call = call
        let view = CallPromptView(call: call, model: AppModel.shared) { [weak self] in self?.hide() }
        let panel = self.panel ?? Self.makePanel()
        panel.contentView = NSHostingView(rootView: view)
        panel.setContentSize(panel.contentView!.fittingSize)
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 16, y: visible.maxY - panel.frame.height - 16))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        NSSound(named: "Tink")?.play()
    }

    func hide(_ calls: [CallApp]? = nil) {
        guard let current = call, calls?.contains(current) ?? true else { return }
        panel?.orderOut(nil)
        call = nil
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 120),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

private struct CallPromptView: View {
    let call: CallApp
    @ObservedObject var model: AppModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Theme.recording).frame(width: 8, height: 8)
                Text("\(call.name) call detected").font(.system(size: 13, weight: .semibold))
            }
            Text("Record this meeting? It's transcribed on this Mac.").font(.system(size: 12)).foregroundStyle(.secondary)
            let contexts = model.settings.load().contexts
            if !contexts.isEmpty {
                Picker("Context", selection: $model.chosenContext) {
                    Text("Auto").tag(String?.none)
                    ForEach(contexts) { Text($0.shared ? "\($0.name) · team" : $0.name).tag(String?.some($0.id)) }
                }
                .font(.system(size: 12))
            }
            HStack {
                Button("Don't ask for \(call.name)") {
                    model.ignore(call)
                    close()
                }
                .buttonStyle(.link).font(.system(size: 11))
                Spacer()
                Button("Not now") { close() }.keyboardShortcut(.cancelAction)
                Button("Record") {
                    model.record(call)
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
