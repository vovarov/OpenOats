import AppKit
import OatsCore
import SwiftUI

/// The "call detected" card: a small card at the top right when Zoom, Meet (in a browser), Telegram, Slack or another
/// call app starts a Call. Start records it into the chosen Context; Not now (or 30 s without an answer) dismisses it.
/// Right-click it for "Don't ask for <app>". Never takes focus from the call; gone when the Call ends or recording starts.
@MainActor
final class CallPromptPanel {
    static let shared = CallPromptPanel()
    private var panel: NSPanel?
    private(set) var call: CallApp?
    private var timeout: Task<Void, Never>?
    static let lifetime: Duration = .seconds(30)

    func show(_ call: CallApp) {
        self.call = call
        let panel = self.panel ?? Self.makePanel()
        let host = NSHostingView(rootView: CallPromptCard(call: call, model: AppModel.shared) { [weak self] in self?.hide() })
        host.wantsLayer = true
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 12, y: visible.maxY - panel.frame.height - 12))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        self.panel = panel
        NSSound(named: "Tink")?.play()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide(_ calls: [CallApp]? = nil) {
        guard let current = call, calls?.contains(current) ?? true, let panel else { return }
        call = nil
        timeout?.cancel()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated { if self.call == nil { panel.orderOut(nil) } }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 232, height: 200),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

private struct CallPromptCard: View {
    let call: CallApp
    @ObservedObject var model: AppModel
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var contexts: [MeetingContext] { model.settings.load().contexts }
    private var contextName: String {
        guard let id = model.chosenContext, let context = contexts.first(where: { $0.id == id }) else { return "Auto" }
        return context.shared ? "\(context.name) · team" : context.name
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                AppIcon(bundleID: call.id).frame(width: 36, height: 36)
                VStack(spacing: 2) {
                    Text("\(call.name) call").font(.system(size: 15, weight: .semibold))
                    Text("Record and take notes?").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)

            if !contexts.isEmpty {
                Menu {
                    Button("Auto") { model.chosenContext = nil }
                    Divider()
                    ForEach(contexts) { context in
                        Button(context.shared ? "\(context.name) · team" : context.name) { model.chosenContext = context.id }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").font(.system(size: 10, weight: .medium))
                        Text(contextName).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(.primary.opacity(0.06)))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Which notes folder this meeting goes to")
            }

            VStack(spacing: 6) {
                Button {
                    model.record(call)
                    close()
                } label: {
                    Label("Start", systemImage: "record.circle").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 32)
                }
                .buttonStyle(CardButton(prominent: true))
                .keyboardShortcut(.defaultAction)
                Button { close() } label: {
                    Text("Not now").font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).frame(height: 30)
                }
                .buttonStyle(CardButton(prominent: false))
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
        .frame(width: 208)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .padding(12) // room for the shadow
        .contextMenu {
            Button("Don't ask for \(call.name)") {
                model.ignore(call)
                close()
            }
        }
    }
}

/// The call app's own icon (Zoom, Telegram, Slack, the browser running Meet), or a generic one.
private struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high)
        } else {
            Image(systemName: "phone.circle.fill").resizable().foregroundStyle(.secondary)
        }
    }
}

/// Full-width rounded buttons: a solid one for Start, a quiet one for Not now.
private struct CardButton: ButtonStyle {
    let prominent: Bool
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(prominent ? Color.primary.opacity(configuration.isPressed ? 0.75 : 0.9)
                                    : Color.primary.opacity(configuration.isPressed ? 0.12 : 0.06))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
