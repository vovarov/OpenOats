import Foundation
import OatsCore

/// The live transcript of the Meeting being recorded: runs an `oats live` child for it and collects its lines.
/// The child exits by itself once the recording stops and the last pieces are transcribed; the lines stay on show
/// until the Meeting file replaces them.
@MainActor
final class LiveSession: ObservableObject {
    static let shared = LiveSession()

    @Published private(set) var meetingID: String?
    @Published private(set) var lines: [LiveLine] = []
    /// True while the child runs (it keeps going briefly after Stop to finish the last pieces).
    @Published private(set) var running = false
    private var process: Process?

    /// Lines to show: echoes of Them on your mic removed, by time.
    var shown: [LiveLine] { lines.withoutEchoes }

    func start(_ folder: MeetingFolder) {
        stop()
        meetingID = folder.id
        lines = []
        let process = Process()
        process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("oats")
        process.arguments = ["live", folder.id]
        var env = ProcessInfo.processInfo.environment
        env["OATS_APP_CHILD"] = nil // that mode reads API keys from stdin; this child needs none
        process.environment = env
        process.qualityOfService = .userInitiated
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let id = folder.id
        let buffer = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return handle.readabilityHandler = nil }
            let parsed = buffer.append(chunk)
            guard !parsed.isEmpty else { return }
            Task { @MainActor in
                guard LiveSession.shared.meetingID == id else { return }
                LiveSession.shared.lines += parsed
            }
        }
        process.terminationHandler = { _ in
            Task { @MainActor in if LiveSession.shared.meetingID == id { LiveSession.shared.running = false } }
        }
        do {
            try process.run()
            self.process = process
            running = true
        } catch {
            meetingID = nil
        }
    }

    /// Ends the child now (a new recording, or quitting). After a normal Stop it ends by itself.
    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        running = false
    }
}

/// Bytes from the child's stdout until a full line arrives. Used only on the pipe's handler queue.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()

    func append(_ chunk: Data) -> [LiveLine] {
        data.append(chunk)
        var lines: [LiveLine] = []
        while let newline = data.firstIndex(of: 0x0A) {
            let line = data[data.startIndex..<newline]
            data.removeSubrange(data.startIndex...newline)
            if let decoded = try? JSONDecoder().decode(LiveLine.self, from: line) { lines.append(decoded) }
        }
        return lines
    }
}
