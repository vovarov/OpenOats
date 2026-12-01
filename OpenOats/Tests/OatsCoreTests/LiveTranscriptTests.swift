import Foundation
@testable import OatsCore
import Testing

/// Live transcript pieces: when to cut new audio, reading a growing track, and hiding echoes of Them on the mic.
@Suite struct LiveTranscriptTests {
    let rate = 16_000
    func tone(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.05) * 0.3 } }
    func quiet(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * 16_000)) }

    @Test func waitsForAFewSecondsAndAPause() {
        #expect(LiveChunker.cut((tone(0.6) + quiet(0.5))[...], final: false) == nil) // under 1.5 s: too short yet
        #expect(LiveChunker.cut(tone(5)[...], final: false) == nil) // still talking
        let speech = tone(2) + quiet(0.5)
        #expect(LiveChunker.cut(speech[...], final: false) == speech.count)
    }

    @Test func longSpeechIsCutAtItsQuietestMomentAndTheRestWhenRecordingEnds() throws {
        let audio = tone(4) + quiet(0.5) + tone(4.5) // 9 s, no pause at the end
        let cut = try #require(LiveChunker.cut(audio[...], final: false))
        #expect(abs(cut - Int(4.25 * 16_000)) <= rate / 10) // inside the gap
        #expect(LiveChunker.cut(audio[cut...], final: false) == nil)
        #expect(LiveChunker.cut(audio[cut...], final: true) == audio.count - cut)
        #expect(LiveChunker.cut([][...], final: true) == nil)
    }

    @Test func silenceIsNotSentToTheModel() {
        #expect(LiveChunker.isSilent(quiet(3)[...]))
        #expect(!LiveChunker.isSilent(tone(3)[...]))
    }

    @Test func readsOnlyWhatATrackGainedSinceLastTime() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).pcm")
        defer { try? FileManager.default.removeItem(at: url) }
        func append(_ samples: [Int16]) throws {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: samples.withUnsafeBufferPointer { Data(buffer: $0) })
            try handle.close()
        }
        var tail = PCMTail(url: url)
        #expect(tail.read().isEmpty) // not created yet
        try append([16_384, -16_384])
        #expect(tail.read() == [0.5, -0.5])
        #expect(tail.read().isEmpty)
        try append([8_192])
        #expect(tail.read() == [0.25])
    }

    @Test func micLinesThatEchoThemAreHiddenAndTheRestIsInTimeOrder() {
        let lines = [
            LiveLine(track: "system", start: 10, end: 13, text: "We shipped the integration last week"),
            LiveLine(track: "mic", start: 10.4, end: 13.2, text: "we shipped the integration last week"), // echo
            LiveLine(track: "mic", start: 2, end: 4, text: "Hi everyone"),
            LiveLine(track: "mic", start: 15, end: 17, text: "Great, what about pricing?"),
        ]
        #expect(lines.withoutEchoes.map(\.text) == ["Hi everyone", "We shipped the integration last week", "Great, what about pricing?"])
    }

    @Test func partialsShowBesideFinalLinesAndEchoPartialsAreHidden() {
        let finals = [LiveLine(track: "system", start: 10, end: 13, text: "We shipped the integration last week")]
        let partials = [
            LiveLine(track: "mic", start: 10.3, end: 12, text: "we shipped the integration", partial: true), // echo
            LiveLine(track: "system", start: 14, end: 15, text: "And the next", partial: true),
        ]
        let shown = finals.withPartials(partials)
        #expect(shown.map(\.text) == ["We shipped the integration last week", "And the next"])
        #expect(shown.last?.partial == true)
    }

    @Test func topicsTranscriptUsesFinalLinesWithYouAndThem() {
        let lines = [
            LiveLine(track: "mic", start: 2, end: 4, text: "Hi"),
            LiveLine(track: "system", start: 65, end: 67, text: "Pricing next"),
            LiveLine(track: "mic", start: 70, end: 71, text: "and then", partial: true),
        ]
        #expect(LiveTopics.transcript(lines) == "[00:02] You: Hi\n[01:05] Them: Pricing next")
    }
}
