import Foundation
@testable import OatsCore
import Testing

/// Team Contexts: the recorder's name in the Meeting file, and git publishing to a shared repo (a local bare repo here).
@Suite final class TeamTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    @discardableResult
    func git(_ args: String..., in dir: URL) throws -> String { try TeamSync.git(args, in: dir) }

    /// A bare "remote" and two clones of it, as two teammates would have.
    func remoteAndClones() throws -> (URL, URL) {
        let remote = ws.root.appendingPathComponent("team.git"), a = ws.root.appendingPathComponent("a")
        let b = ws.root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try git("init", "-q", "--bare", "-b", "main", in: remote)
        for clone in [a, b] {
            try git("clone", "-q", remote.path, clone.path, in: ws.root)
            try git("config", "user.name", "Test", in: clone)
            try git("config", "user.email", "test@example.com", in: clone)
        }
        try FileManager.default.createDirectory(at: a.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        try "# Team\n".write(to: a.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try git("add", "-A", in: a)
        try git("commit", "-q", "-m", "init", in: a)
        try git("push", "-q", "-u", "origin", "main", in: a)
        try git("pull", "-q", "origin", "main", in: b)
        try git("branch", "-q", "--set-upstream-to=origin/main", "main", in: b)
        return (a, b)
    }

    @Test func teamMeetingFileCarriesTheRecorderNameAndContext() async throws {
        let folder = try ws.recordedMeeting()
        var options = ws.options(FakeTranscription(segments: basicTracks))
        options.recorderName = "Vova"
        options.contextName = "Fynex"
        try await Processing.run(folder, options: options)
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("[00:00:00] **Vova:** Hi there, thanks for joining."))
        #expect(file.contains("[00:00:03] **Them:** Happy to be here."))
        #expect(file.contains("context: \"Fynex\"\nrecorded_by: \"Vova\"\n"))
        #expect(!file.contains("**You:**"))
    }

    @Test func localMeetingFileKeepsYou() async throws {
        try await Processing.run(try ws.recordedMeeting(), options: ws.options(FakeTranscription(segments: basicTracks)))
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("**You:**") && !file.contains("recorded_by"))
    }

    @Test func recorderNameOnlyInSharedContextsWithANameSet() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = SettingsStore(defaults: defaults, secrets: MemorySecrets())
        var s = Settings()
        s.userName = "Vova"
        s.contexts = [MeetingContext(id: "team", name: "Fynex", shared: true), MeetingContext(id: "me", name: "Personal")]
        store.save(s)
        #expect(store.processingOptions(contextID: "team").recorderName == "Vova")
        #expect(store.processingOptions(contextID: "team").contextName == "Fynex")
        #expect(store.processingOptions(contextID: "me").recorderName == nil)
        s.userName = "  "
        store.save(s)
        #expect(store.processingOptions(contextID: "team").recorderName == nil)
    }

    @Test func publishCommitsAndPushesAndATeammatePullsIt() throws {
        let (a, b) = try remoteAndClones()
        let meetings = a.appendingPathComponent("meetings")
        try "note".write(to: meetings.appendingPathComponent("2026-12-01-1000-sync.md"), atomically: true, encoding: .utf8)
        try TeamSync.publish(meetings, message: "Meeting: sync (Vova)")
        try TeamSync.sync(b)
        #expect(FileManager.default.fileExists(atPath: b.appendingPathComponent("meetings/2026-12-01-1000-sync.md").path))
        #expect(try git("log", "-1", "--format=%s", in: b).contains("Meeting: sync (Vova)"))
        // Nothing new: publishing again neither fails nor adds a commit.
        let before = try git("rev-parse", "HEAD", in: a)
        try TeamSync.publish(meetings, message: "Meeting: again")
        #expect(try git("rev-parse", "HEAD", in: a) == before)
    }

    @Test func concurrentTeammatesRebaseInsteadOfFailing() throws {
        let (a, b) = try remoteAndClones()
        try "a".write(to: a.appendingPathComponent("meetings/a.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: b.appendingPathComponent("meetings"), withIntermediateDirectories: true)
        try "b".write(to: b.appendingPathComponent("meetings/b.md"), atomically: true, encoding: .utf8)
        try TeamSync.publish(a.appendingPathComponent("meetings"), message: "a")
        try TeamSync.publish(b.appendingPathComponent("meetings"), message: "b") // behind: pulls with rebase, then pushes
        try TeamSync.sync(a)
        #expect(FileManager.default.fileExists(atPath: a.appendingPathComponent("meetings/b.md").path))
    }

    @Test func aFolderOutsideAnyRepoIsReported() throws {
        let plain = ws.root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(TeamSync.repoRoot(of: plain) == nil)
        #expect(throws: TeamSyncError.self) { try TeamSync.publish(plain, message: "x") }
    }

    @Test func oldSettingsAndContextsDecodeWithTeamDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"contexts": [{"id": "x", "name": "X"}]}"#.utf8))
        #expect(s.userName == nil && s.contexts.first?.shared == false)
    }
}
