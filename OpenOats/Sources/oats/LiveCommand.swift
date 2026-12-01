import Foundation
import OatsCore
import OatsOnDevice

/// `oats live <meeting-id>`: the live transcript of a Meeting being recorded. Reads what the Recorder flushes to the
/// Mic and System tracks, transcribes each piece on-device once a pause arrives, and prints one JSON `LiveLine` per
/// line. Exits once the recording has stopped and the rest is transcribed, so the model's memory is freed.
/// The Meeting file is still written by Processing afterwards, from the whole tracks (more accurate than live pieces).
func liveCommand(_ id: String) async throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let language = try folder.readStatus().language
    let backend = OnDeviceTranscription(language: language)
    // `partialAt`: how much pending audio the last partial covered; `showing`: a partial is on screen for the track.
    var tails: [(track: String, tail: PCMTail, pending: [Float], offset: Int, partialAt: Int, showing: Bool)] = [
        ("mic", PCMTail(url: folder.micTrackURL), [], 0, 0, false),
        ("system", PCMTail(url: folder.systemTrackURL), [], 0, 0, false),
    ]
    let encoder = JSONEncoder()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("oats-live-\(UUID().uuidString).pcm")
    defer { try? FileManager.default.removeItem(at: temp) }
    func emit(_ line: LiveLine) {
        if let data = try? encoder.encode(line) { FileHandle.standardOutput.write(data + Data("\n".utf8)) }
    }
    func transcribe(_ samples: ArraySlice<Float>) async throws -> [TimedSegment] {
        try write(samples, to: temp)
        return ((try? await backend.transcribe(temp, language: language)) ?? []).filter { !$0.text.isEmpty }
    }

    while true {
        let recording = (try? folder.readStatus().state) == .recording
        for i in tails.indices {
            tails[i].pending += tails[i].tail.read()
            // Finished phrases: final lines (each one replaces the track's partial in the app).
            while let count = LiveChunker.cut(tails[i].pending[...], final: !recording) {
                let chunk = tails[i].pending.prefix(count)
                let offset = Double(tails[i].offset) / 16_000
                if !LiveChunker.isSilent(chunk) {
                    for segment in try await transcribe(chunk) {
                        emit(LiveLine(track: tails[i].track, start: offset + segment.start, end: offset + segment.end, text: segment.text))
                        tails[i].showing = false
                    }
                }
                tails[i].pending.removeFirst(count)
                tails[i].offset += count
                tails[i].partialAt = 0
            }
            // The phrase still being spoken: its words so far, refreshed as about half a second more arrives.
            let pending = tails[i].pending
            let offset = Double(tails[i].offset) / 16_000
            if recording, pending.count >= LiveChunker.partialMinimum, pending.count - tails[i].partialAt >= LiveChunker.partialStep,
               !LiveChunker.isSilent(pending[...]) {
                let text = try await transcribe(pending[...]).map(\.text).joined(separator: " ")
                if !text.isEmpty {
                    emit(LiveLine(track: tails[i].track, start: offset, end: offset + Double(pending.count) / 16_000, text: text, partial: true))
                    tails[i].showing = true
                }
                tails[i].partialAt = pending.count
            } else if tails[i].showing, pending.isEmpty || LiveChunker.isSilent(pending[...]) {
                emit(LiveLine(track: tails[i].track, start: offset, end: offset, text: "", partial: true)) // clear it
                tails[i].showing = false
            }
        }
        if !recording { break }
        if getppid() == 1 { break } // the app quit
        try await Task.sleep(for: .milliseconds(300))
    }
    await backend.unload()
}

/// Raw 16 kHz Int16 PCM, padded to 1 s (both models skip shorter clips).
private func write(_ samples: ArraySlice<Float>, to url: URL) throws {
    var ints = samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
    if ints.count < 16_000 { ints += [Int16](repeating: 0, count: 16_000 - ints.count) }
    try ints.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: url)
}

/// `oats warm`: loads the on-device model once and exits. macOS keeps one compiled copy of the model per binary, and
/// recompiling after an update takes ~30 s; the app runs this at launch so a live transcript, dictation or Meeting
/// never waits for it. About 1 s when the compiled model is still cached.
func warmCommand(language: String?) async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("oats-warm-\(UUID().uuidString).pcm")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(count: 2 * 16_000).write(to: url)
    let backend = OnDeviceTranscription(language: language)
    _ = try await backend.transcribe(url, language: language)
    await backend.unload()
}
