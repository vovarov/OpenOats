import Foundation

/// One line of the live transcript: what a track said, seconds into the Meeting. Sent by `oats live` as a JSON line.
public struct LiveLine: Codable, Sendable, Equatable, Identifiable {
    public var track: String // "mic" or "system"
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// True for the words of a phrase still being spoken: shown lighter and replaced by the next line of its track.
    public var partial: Bool?
    public var id: String { "\(track)-\(start)\(partial == true ? "-partial" : "")" }

    public init(track: String, start: TimeInterval, end: TimeInterval, text: String, partial: Bool? = nil) {
        self.track = track
        self.start = start
        self.end = end
        self.text = text
        self.partial = partial
    }

    var segment: TimedSegment { TimedSegment(start: start, end: end, text: text) }
}

/// Decides when audio that has arrived on a track is ready to transcribe live: at a pause once there are a few
/// seconds of it, so words aren't cut in half, or at the quietest moment once a long stretch has no pause.
public enum LiveChunker {
    static let rate = 16_000
    /// Wait for at least this much audio before transcribing at a pause.
    static let minimum = 3 * rate / 2
    /// Never hold more than this; cut at the quietest moment after `minimum`.
    static let maximum = 8 * rate
    static let quietWindow = 2 * rate / 5
    /// A partial (the phrase so far) is shown once this much speech is pending, and refreshed every `partialStep`.
    public static let partialMinimum = 3 * rate / 5
    public static let partialStep = rate / 2
    /// RMS below which 0.4 s counts as a pause (and a whole chunk as silence, not transcribed).
    static let silence: Float = 0.008

    /// How many samples from the start of `pending` to transcribe now, or nil to wait. `final` (the recording ended)
    /// takes whatever is left.
    public static func cut(_ pending: ArraySlice<Float>, final: Bool) -> Int? {
        let count = pending.count
        if final { return count > 0 ? count : nil }
        if count >= maximum {
            let base = pending.startIndex
            var best = maximum, quietest = Float.infinity
            for start in stride(from: minimum, through: maximum - quietWindow, by: rate / 10) {
                let level = rms(pending[(base + start)..<(base + start + quietWindow)])
                if level < quietest { (quietest, best) = (level, start + quietWindow / 2) }
            }
            return best
        }
        if count >= minimum, rms(pending.suffix(quietWindow)) < silence { return count }
        return nil
    }

    /// True for a chunk with no speech worth sending to the model (models invent words in silence).
    public static func isSilent(_ samples: ArraySlice<Float>) -> Bool { rms(samples) < silence }

    static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
}

extension Array where Element == LiveLine {
    /// The lines to show: Them as heard, You without the echoes of Them that the mic picks up on speakers, by time.
    public var withoutEchoes: [LiveLine] {
        let system = filter { $0.track == "system" }
        let heard = system.map(\.segment)
        let mic = filter { $0.track == "mic" && !TranscriptMerge.isEcho($0.segment, of: heard) }
        return (mic + system).sorted { $0.start < $1.start }
    }

    /// Final lines plus, per track, the phrase still being spoken (its latest partial), echoes removed.
    public func withPartials(_ partials: [LiveLine]) -> [LiveLine] {
        (self + partials).withoutEchoes
    }
}

/// Reads what a growing raw PCM track file (16 kHz mono Int16, as the Recorder writes it) gained since last time.
public struct PCMTail {
    public let url: URL
    public private(set) var samplesRead = 0

    public init(url: URL) { self.url = url }

    public mutating func read() -> [Float] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(samplesRead * 2))
        let data = (try? handle.readToEnd()) ?? Data()
        let count = data.count / 2
        guard count > 0 else { return [] }
        samplesRead += count
        return data.prefix(count * 2).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 }
        }
    }
}

/// "Topics so far" while a Meeting is recorded: the live transcript goes to the Notes backend every couple of minutes
/// and comes back as a short list of topics with their key points. Needs a Notes backend; nothing is sent without one.
public enum LiveTopics {
    /// First update once this much was said, then again when the meeting has moved on.
    public static let firstAfterLines = 4
    public static let interval: TimeInterval = 120
    public static let minimumNewLines = 3

    public static let prompt = """
    A meeting is in progress; below is its live transcript so far. "You" is the person who is recording; "Them" is \
    everyone else. Write the topics discussed so far, in the language of the transcript, as Markdown:
    one line per topic, `- **Topic**: the key point, decision or open question in a few words`.
    At most 7 topics, newest last. No introduction, no headings, nothing else. Don't invent facts. Transcription can \
    mishear names and numbers; keep them as heard.
    """

    /// The live lines as plain text for the backend: `[MM:SS] You: …`.
    public static func transcript(_ lines: [LiveLine]) -> String {
        lines.filter { $0.partial != true }.map { line in
            let s = Int(line.start)
            return String(format: "[%02d:%02d] ", s / 60, s % 60) + (line.track == "mic" ? "You" : "Them") + ": " + line.text
        }.joined(separator: "\n")
    }
}
