import Foundation

public enum TeamSyncError: LocalizedError {
    case notARepo(String)
    case git(String)

    public var errorDescription: String? {
        switch self {
        case let .notARepo(path): "The team folder \(path) isn't inside a git clone of the team repo."
        case let .git(message): "Team sync failed: \(message)"
        }
    }
}

/// Team Contexts keep their Meeting files in a git clone of the team's private repo. After each Meeting file is written
/// it is committed and pushed; the app also pulls on launch and every few minutes, so teammates' Meetings appear.
/// Uses the user's own git and its credentials (SSH key or `gh` credential helper); nothing is stored here.
public enum TeamSync {
    /// The clone holding `folder`, or nil when `folder` isn't in a git work tree.
    public static func repoRoot(of folder: URL) -> URL? {
        guard let out = try? git(["rev-parse", "--show-toplevel"], in: folder) else { return nil }
        let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Commits every change under `folder` (a new Meeting file, or one moved or rewritten) and pushes.
    /// A failed push leaves the commit in place; the next `sync` pushes it.
    public static func publish(_ folder: URL, message: String) throws {
        guard let repo = repoRoot(of: folder) else { throw TeamSyncError.notARepo(folder.path) }
        try git(["add", "-A", "--", folder.path], in: repo)
        if (try? git(["diff", "--cached", "--quiet"], in: repo)) == nil { // non-zero exit: something is staged
            try git(["commit", "-q", "-m", message], in: repo)
        }
        try sync(repo)
    }

    /// Pulls teammates' commits (rebasing ours on top) and pushes any of ours not yet pushed.
    public static func sync(_ repo: URL) throws {
        try git(["pull", "-q", "--rebase", "--autostash"], in: repo)
        try git(["push", "-q"], in: repo)
    }

    /// After Processing: publishes a done Meeting of a team Context and records the outcome in `syncError`.
    /// A Meeting outside team Contexts is left alone.
    public static func publishIfShared(_ folder: MeetingFolder, settings: Settings, notesFolder: URL) {
        guard let status = try? folder.readStatus(), status.state == .done,
              settings.resolve(contextID: status.context).context?.shared == true else { return }
        let title = status.meetingFile.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? folder.id
        let who = settings.userName.map { " (\($0))" } ?? ""
        var failure: String?
        do { try publish(notesFolder, message: "Meeting: \(title)\(who)") } catch { failure = error.localizedDescription }
        _ = try? folder.updateStatus { $0.syncError = failure }
    }

    /// Runs `/usr/bin/git` without prompting for credentials; returns stdout, throws with stderr on a non-zero exit.
    @discardableResult
    static func git(_ args: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        // An app launched from Finder has a bare PATH; add the usual places for `gh` (credential helper) and ssh.
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw TeamSyncError.git(message.isEmpty ? "git \(args.first ?? "") exited with \(process.terminationStatus)" : message)
        }
        return String(decoding: output, as: UTF8.self)
    }
}
