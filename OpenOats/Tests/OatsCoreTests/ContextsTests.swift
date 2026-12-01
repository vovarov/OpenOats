import Foundation
import OatsCore
import Testing

/// Contexts: picking a Meeting's Context, laying it over the global Settings, and moving a finished Meeting.
@Suite final class ContextsTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    let fynex = MeetingContext(id: "fynex", name: "Fynex", language: "ru", notesPrompt: "Fynex prompt",
                               vocabulary: ["Fynex"], titleKeywords: ["fynex", "Standup"])
    let spanish = MeetingContext(id: "es", name: "Spanish class", language: "es", titleKeywords: ["spanish", "clase"])
    let personal = MeetingContext(id: "personal", name: "Personal", callApps: ["ru.keepcoder.Telegram"])

    func settings() -> Settings {
        var s = Settings()
        s.notesFolder = ws.notesFolder
        s.language = "en"
        s.vocabulary = ["Almarai"]
        s.contexts = [fynex, spanish, personal]
        s.defaultContext = "personal"
        return s
    }

    @Test func picksChosenThenFirstMatchingRuleThenDefault() {
        let s = settings()
        #expect(s.pickContext(chosen: "es", calendarTitle: "Fynex standup", callApp: nil)?.id == "es")
        #expect(s.pickContext(chosen: nil, calendarTitle: "Weekly STANDUP", callApp: nil)?.id == "fynex")
        #expect(s.pickContext(chosen: nil, calendarTitle: "Clase de español", callApp: nil)?.id == "es")
        #expect(s.pickContext(chosen: nil, calendarTitle: nil, callApp: "ru.keepcoder.Telegram")?.id == "personal")
        #expect(s.pickContext(chosen: nil, calendarTitle: "Dentist", callApp: "us.zoom.xos")?.id == "personal") // default
        #expect(s.pickContext(chosen: "deleted", calendarTitle: nil, callApp: nil)?.id == "personal")
        var none = s
        none.defaultContext = nil
        #expect(none.pickContext(chosen: nil, calendarTitle: "Dentist", callApp: nil) == nil)
    }

    @Test func resolveLaysContextOverGlobalSettings() {
        let s = settings()
        let r = s.resolve(contextID: "fynex")
        #expect(r.notesFolder == ws.notesFolder && r.language == "ru" && r.notesPrompt == "Fynex prompt")
        #expect(r.vocabulary == ["Almarai", "Fynex"])
        let global = s.resolve(contextID: nil)
        #expect(global.language == "en" && global.notesPrompt == nil && global.context == nil)
        #expect(s.resolve(contextID: "gone") == global)
    }

    @Test func settingsWithoutContextsDecodeAndRoundTrip() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"language": "ru"}"#.utf8))
        #expect(old.contexts.isEmpty && old.defaultContext == nil && old.language == "ru")
        let s = settings()
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func meetingWritesIntoItsContextFolderWithItsPrompt() async throws {
        let fynexFolder = ws.root.appendingPathComponent("Fynex")
        var s = settings()
        s.contexts[0].notesFolder = fynexFolder
        let folder = try ws.recordedMeeting()
        try folder.assign(s.context(id: "fynex"), settings: s)
        #expect(try folder.readStatus().context == "fynex")
        #expect(try folder.readStatus().language == "ru")

        let notes = ScriptedNotes { system, _ in isVocabularyRequest(system) ? "[]" : "Title: Sync\n\n## Summary\n\nDone." }
        let r = s.resolve(contextID: "fynex")
        let options = ProcessingOptions(transcription: FakeTranscription(segments: basicTracks), notes: notes,
                                        notesStep: NotesWriter.step(prompt: r.notesPrompt!, vocabulary: r.vocabulary),
                                        notesFolder: r.notesFolder)
        let status = try await Processing.run(folder, options: options)
        #expect(status.state == .done)
        #expect(status.meetingFile?.hasPrefix(fynexFolder.path) == true)
        #expect(notes.requests.last?.system.hasPrefix("Fynex prompt") == true)
    }

    @Test func movingAFinishedMeetingRewritesNotesInTheNewFolderWithoutAudio() async throws {
        let first = ws.root.appendingPathComponent("A"), second = ws.root.appendingPathComponent("B")
        let notes = ScriptedNotes { system, _ in isVocabularyRequest(system) ? "[]" : "Title: Sync\n\n## Summary\n\n\(system.prefix(8))" }
        func options(_ folder: URL, _ prompt: String) -> ProcessingOptions {
            ProcessingOptions(transcription: FakeTranscription(segments: basicTracks), notes: notes,
                              notesStep: NotesWriter.step(prompt: prompt), notesFolder: folder, keepAudio: false)
        }
        let folder = try ws.recordedMeeting()
        let done = try await Processing.run(folder, options: options(first, "Prompt A"))
        let oldFile = try #require(done.meetingFile)

        try folder.prepareForNewContext()
        #expect(try folder.readStatus().state == .processing)
        // The audio is gone; the Transcript checkpoint is enough to write the Notes again.
        let moved = try await Processing.run(folder, options: options(second, "Prompt B"))
        #expect(moved.state == .done)
        let newFile = try #require(moved.meetingFile)
        #expect(newFile.hasPrefix(second.path))
        #expect(!FileManager.default.fileExists(atPath: oldFile))
        #expect(try String(contentsOfFile: newFile, encoding: .utf8).contains("Prompt B"))
        #expect(try String(contentsOfFile: newFile, encoding: .utf8).contains("Happy to be here."))
    }

    @Test func oldMeetingStatusWithoutContextStillDecodes() throws {
        let folder = try ws.recordedMeeting()
        #expect(try folder.readStatus().context == nil)
    }
}
