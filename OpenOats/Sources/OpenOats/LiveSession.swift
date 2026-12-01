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
    /// Per track, the phrase still being spoken (from the child's partial lines).
    @Published private(set) var partials: [String: LiveLine] = [:]
    /// "Topics so far" from the Notes backend while recording (nil until the first update, or without a backend).
    @Published private(set) var topics: String?
    @Published private(set) var topicsUpdating = false
    private var topicsTimer: Timer?
    private var linesAtTopics = 0
    private var topicsAt = Date.distantPast

    /// Live topics need a Notes backend (an AI key in Settings → AI).
    var hasSummarizer: Bool { AppModel.shared.settings.load().notes.type != .none }
    /// True while the child runs (it keeps going briefly after Stop to finish the last pieces).
    @Published private(set) var running = false
    private var process: Process?

    /// Lines to show: echoes of Them on your mic removed, by time.
    var shown: [LiveLine] { lines.withPartials(Array(partials.values)) }

    /// A final line joins the transcript and ends its track's partial; a partial replaces the previous one
    /// (an empty partial clears it).
    func receive(_ incoming: [LiveLine]) {
        for line in incoming {
            if line.partial == true {
                partials[line.track] = line.text.isEmpty ? nil : line
            } else {
                lines.append(line)
                partials[line.track] = nil
            }
        }
    }

    func start(_ folder: MeetingFolder) {
        stop()
        meetingID = folder.id
        lines = []
        partials = [:]
        topics = nil
        linesAtTopics = 0
        topicsAt = .distantPast
        topicsTimer?.invalidate()
        topicsTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in LiveSession.shared.updateTopicsIfDue() }
        }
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
                LiveSession.shared.receive(parsed)
            }
        }
        process.terminationHandler = { _ in
            Task { @MainActor in
                guard LiveSession.shared.meetingID == id else { return }
                LiveSession.shared.running = false
                LiveSession.shared.partials = [:]
            }
        }
        do {
            try process.run()
            self.process = process
            running = true
        } catch {
            meetingID = nil
        }
    }

    /// Asks the Notes backend for the topics so far: first once a few lines are in, then every couple of minutes when the
    /// meeting has moved on. Stops with the recording.
    func updateTopicsIfDue() {
        guard let id = meetingID, AppModel.shared.recorder?.folder.id == id else {
            topicsTimer?.invalidate()
            topicsTimer = nil
            return
        }
        let finals = lines.withoutEchoes
        let store = AppModel.shared.settings
        guard !topicsUpdating, finals.count >= LiveTopics.firstAfterLines,
              topics == nil || (Date().timeIntervalSince(topicsAt) >= LiveTopics.interval
                                && finals.count - linesAtTopics >= LiveTopics.minimumNewLines),
              let backend = store.notesBackend(store.load().notes) else { return }
        topicsUpdating = true
        linesAtTopics = finals.count
        topicsAt = Date()
        let transcript = LiveTopics.transcript(finals)
        Task {
            let reply = try? await backend.complete(system: LiveTopics.prompt, user: transcript)
            await MainActor.run {
                guard LiveSession.shared.meetingID == id else { return }
                LiveSession.shared.topicsUpdating = false
                if let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { LiveSession.shared.topics = text }
            }
        }
    }

    /// Ends the child now (a new recording, or quitting). After a normal Stop it ends by itself.
    func stop() {
        topicsTimer?.invalidate()
        topicsTimer = nil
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
