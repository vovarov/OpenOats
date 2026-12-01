@preconcurrency import AVFoundation
import AppKit
import ApplicationServices
import OatsCore
import SwiftUI

/// Dictation: hold the hotkey and speak, or tap it to start and tap again to stop. The mic is captured in memory only;
/// on stop an `oats dictate` child transcribes it on-device and exits, and the text is pasted into the focused app.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()

    enum Phase: Equatable { case idle, listening, transcribing }
    @Published private(set) var phase = Phase.idle

    /// A press held longer than this is push-to-talk (release stops); a shorter tap toggles.
    private static let holdThreshold: TimeInterval = 0.35
    private var pressedAt: Date?
    private var toggled = false
    private var capture: MicBuffer?
    private lazy var indicator = DictationIndicator(dictation: self)

    func keyDown() {
        switch phase {
        case .idle: start()
        case .listening where toggled: stop() // second tap ends a tapped dictation
        default: break
        }
    }

    func keyUp() {
        guard phase == .listening, let pressedAt else { return }
        if Date().timeIntervalSince(pressedAt) >= Self.holdThreshold { stop() } else { toggled = true }
    }

    private func start() {
        guard AppModel.shared.recorder == nil else {
            return Notifier.post("Dictation is off while recording", "Stop the Meeting recording to dictate.")
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        }
        do {
            let capture = MicBuffer()
            try capture.start()
            self.capture = capture
        } catch {
            return Notifier.post("Couldn't start dictation", error.localizedDescription)
        }
        pressedAt = Date()
        toggled = false
        phase = .listening
        indicator.show()
    }

    private func stop() {
        guard phase == .listening, let capture else { return }
        let pcm = capture.stop()
        self.capture = nil
        pressedAt = nil
        phase = .transcribing
        let language = Self.language()
        Task {
            let text = await Self.transcribe(pcm, language: language)
            phase = .idle
            indicator.hide()
            if let text, !text.isEmpty { Paster.paste(text) }
        }
    }

    /// The menu's Context language when one is picked, else the global language (Parakeet detects ru/en on its own).
    private static func language() -> String? {
        let s = AppModel.shared.settings.load()
        return s.context(id: AppModel.shared.chosenContext)?.language ?? s.language
    }

    /// Runs `oats dictate` with the PCM on stdin and returns its stdout. Not an app child (`OATS_APP_CHILD`): that one
    /// reads API keys from stdin.
    private static func transcribe(_ pcm: Data, language: String?) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("oats")
                process.arguments = ["dictate"] + (language.map { ["--language", $0] } ?? [])
                var env = ProcessInfo.processInfo.environment
                env["OATS_APP_CHILD"] = nil
                process.environment = env
                let input = Pipe(), output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return done.resume(returning: nil) }
                try? input.fileHandleForWriting.write(contentsOf: pcm)
                try? input.fileHandleForWriting.close()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                done.resume(returning: process.terminationStatus == 0 ? text : nil)
            }
        }
    }
}

/// The default input device, converted to 16 kHz mono Int16 and kept in memory.
final class MicBuffer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var data = Data()

    func start() throws {
        let input = engine.inputNode
        let hardware = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: hardware, to: target) else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "No usable microphone input."])
        }
        input.installTap(onBus: 0, bufferSize: 4_096, format: hardware) { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / hardware.sampleRate) + 32
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData else { return }
            let bytes = Data(bytes: samples[0], count: Int(out.frameLength) * 2)
            self.lock.withLock { self.data.append(bytes) }
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops the mic and returns everything captured.
    func stop() -> Data {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return lock.withLock { data }
    }
}

/// Puts text into the focused app: on the clipboard, then ⌘V, then the clipboard as it was. Needs Accessibility to
/// send ⌘V; without it the text stays on the clipboard and macOS is asked once.
enum Paster {
    /// macOS's Accessibility prompt is shown at most once per launch; after that an untrusted paste just copies.
    @MainActor private static var asked = false

    @MainActor static func paste(_ text: String) {
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item in
            item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
        } ?? []
        board.clearContents()
        board.setString(text, forType: .string)
        let prompt = ["AXTrustedCheckOptionPrompt": !asked] as CFDictionary // kAXTrustedCheckOptionPrompt
        asked = true
        guard AXIsProcessTrustedWithOptions(prompt) else {
            return Notifier.post("Dictation copied to the clipboard — press ⌘V",
                                 "To paste automatically, allow Cashew in Privacy & Security > Accessibility.")
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(9)
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        // Give the target app time to read the clipboard before putting the old contents back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard board.string(forType: .string) == text else { return } // the user copied something meanwhile
            board.clearContents()
            board.writeObjects(saved.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            })
        }
    }
}

/// Where the text cursor is, through Accessibility: the focused element's caret bounds, or the element's frame when the
/// app doesn't report a caret. nil when nothing editable is focused. In Cocoa screen coordinates (origin bottom-left).
enum FocusedInput {
    private static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    static func caretRect() -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        guard let element: AXUIElement = attribute(system, "AXFocusedUIElement") else { return nil }
        if let range: AXValue = attribute(element, "AXSelectedTextRange") {
            var bounds: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForRange" as CFString, range, &bounds) == .success,
               let value = bounds, CFGetTypeID(value) == AXValueGetTypeID() {
                var rect = CGRect.zero
                if AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.height > 0 { return cocoa(rect) }
            }
        }
        guard let role: String = attribute(element, "AXRole"), editableRoles.contains(role),
              let position: AXValue = attribute(element, "AXPosition"), let size: AXValue = attribute(element, "AXSize") else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position, .cgPoint, &point)
        AXValueGetValue(size, .cgSize, &extent)
        // A tall text area: put the pill at its top-left rather than below the whole box.
        return cocoa(CGRect(origin: point, size: CGSize(width: extent.width, height: min(extent.height, 24))))
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        return value as? T
    }

    /// Accessibility rects are top-left based on the primary screen; AppKit's are bottom-left.
    private static func cocoa(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A small floating pill near the text cursor (or at the top of the screen) while dictating. Never takes focus, so the paste lands where you were.
@MainActor
final class DictationIndicator {
    private let panel: NSPanel

    init(dictation: Dictation) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 190, height: 40),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: DictationPill(dictation: dictation))
    }

    /// Next to the text cursor of the focused input, so you see where the text will go; at the top of the screen when
    /// no input is focused (or Accessibility isn't allowed yet).
    func show() {
        let size = panel.frame.size
        if let caret = FocusedInput.caretRect(), let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret) }) {
            let visible = screen.visibleFrame
            var origin = NSPoint(x: caret.minX, y: caret.minY - size.height - 6) // just below the caret
            if origin.y < visible.minY { origin.y = caret.maxY + 6 } // no room below: above it
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
            panel.setFrameOrigin(origin)
        } else if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 12))
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

private struct DictationPill: View {
    @ObservedObject var dictation: Dictation

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(dictation.phase == .listening ? Color.red : Color.orange).frame(width: 8, height: 8)
            Text(dictation.phase == .listening ? "Listening…" : "Transcribing…").font(.system(size: 13, weight: .medium))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: Capsule())
    }
}
