import Foundation
import OatsCore
import OatsOnDevice

/// `oats dictate [--language <code>]`: raw 16 kHz mono Int16 PCM on stdin → the text on stdout, then exit.
/// The app runs one of these per dictation, so the model's memory is gone as soon as the text is back.
/// Always on-device, whatever the Meeting transcription backend is.
func dictateCommand(language: String?) async throws -> String {
    var pcm = FileHandle.standardInput.readDataToEndOfFile()
    guard pcm.count >= 2 * 4_000 else { return "" } // under 0.25 s: a tap of the hotkey, not speech
    // Both models skip clips under 1 s; pad short ones with silence.
    if pcm.count < 2 * 16_000 { pcm.append(Data(count: 2 * 16_000 - pcm.count)) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("oats-dictation-\(UUID().uuidString).pcm")
    try pcm.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let backend = OnDeviceTranscription(language: language)
    let segments = try await backend.transcribe(url, language: language)
    await backend.unload()
    return segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
}
