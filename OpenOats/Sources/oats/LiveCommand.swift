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
    var tails: [(track: String, tail: PCMTail, pending: [Float], offset: Int)] = [
        ("mic", PCMTail(url: folder.micTrackURL), [], 0),
        ("system", PCMTail(url: folder.systemTrackURL), [], 0),
    ]
    let encoder = JSONEncoder()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("oats-live-\(UUID().uuidString).pcm")
    defer { try? FileManager.default.removeItem(at: temp) }

    while true {
        let recording = (try? folder.readStatus().state) == .recording
        for i in tails.indices {
            tails[i].pending += tails[i].tail.read()
            while let count = LiveChunker.cut(tails[i].pending[...], final: !recording) {
                let chunk = tails[i].pending.prefix(count)
                let offset = Double(tails[i].offset) / 16_000
                if !LiveChunker.isSilent(chunk) {
                    try write(chunk, to: temp)
                    for segment in (try? await backend.transcribe(temp, language: language)) ?? [] where !segment.text.isEmpty {
                        let line = LiveLine(track: tails[i].track, start: offset + segment.start, end: offset + segment.end,
                                            text: segment.text)
                        if let data = try? encoder.encode(line) {
                            FileHandle.standardOutput.write(data + Data("\n".utf8))
                        }
                    }
                }
                tails[i].pending.removeFirst(count)
                tails[i].offset += count
            }
        }
        if !recording { break }
        if getppid() == 1 { break } // the app quit
        try await Task.sleep(for: .seconds(1))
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
