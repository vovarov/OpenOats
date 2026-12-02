import Foundation

/// One open action item from a Meeting file's `## Action Items` section: `- [ ] task [owner:: Name] [due:: date]`.
public struct ActionItem: Sendable, Equatable, Identifiable {
    public var text: String
    public var owner: String?
    public var due: String?
    /// The whole line as it stands in the Meeting file, to put the issue link next to it.
    public var line: String
    public var id: String { line }
}

/// Turns a Meeting's action items into GitHub issues (via the user's own `gh` login) and links them back into the note.
public enum GitHubTasks {
    /// Open action items without an issue yet (a line that already links a GitHub issue is skipped).
    public static func actionItems(in markdown: String) -> [ActionItem] {
        var inSection = false
        var items: [ActionItem] = []
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("## ") { inSection = line.lowercased().hasPrefix("## action items"); continue }
            guard inSection, line.hasPrefix("- [ ] "), !line.contains("](https://github.com/") else { continue }
            var text = String(line.dropFirst(6))
            let owner = field("owner", in: &text), due = field("due", in: &text)
            text = text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            items.append(ActionItem(text: text, owner: owner, due: due, line: line))
        }
        return items
    }

    /// Removes `[name:: value]` from `text` and returns the value.
    static func field(_ name: String, in text: inout String) -> String? {
        guard let range = text.range(of: #"\[\#(name)::\s*([^\]]*)\]"#, options: .regularExpression) else { return nil }
        let value = text[range].dropFirst(name.count + 3).dropLast().trimmingCharacters(in: .whitespaces)
        text.removeSubrange(range)
        text = text.replacingOccurrences(of: "  ", with: " ")
        return value.isEmpty ? nil : value
    }

    /// The note with ` ([repo#12](url))` after each linked item's line.
    public static func linking(_ markdown: String, _ links: [(item: ActionItem, url: String)]) -> String {
        var out = markdown
        for (item, url) in links {
            let label = issueLabel(url) ?? "issue"
            out = out.replacingOccurrences(of: item.line, with: "\(item.line) ([\(label)](\(url)))")
        }
        return out
    }

    /// `fynex-agent#12` for `https://github.com/fynex-ai/fynex-agent/issues/12`.
    public static func issueLabel(_ url: String) -> String? {
        let parts = url.split(separator: "/")
        guard parts.count >= 6, parts[parts.count - 2] == "issues" else { return nil }
        return "\(parts[parts.count - 3])#\(parts[parts.count - 1])"
    }

    /// The GitHub login for an owner named in the call, from the Context's people map (case-insensitive; a first
    /// name matches "Rost" for "Rostislav"). nil when unknown.
    public static func login(for owner: String?, in people: [String: String]) -> String? {
        guard let owner = owner?.trimmingCharacters(in: .whitespaces).lowercased(), !owner.isEmpty else { return nil }
        if let exact = people.first(where: { $0.key.lowercased() == owner }) { return exact.value }
        return people.first { key, _ in
            let k = key.lowercased()
            return k.hasPrefix(owner) || owner.hasPrefix(k)
        }?.value
    }

    /// `Name=login` lines (the Settings field) as a map.
    public static func people(_ entries: [String]) -> [String: String] {
        var map: [String: String] = [:]
        for entry in entries {
            let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { map[parts[0]] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "@")) }
        }
        return map
    }

    /// The issue body: the task, its owner and due date, and where it came from.
    public static func body(_ item: ActionItem, meetingTitle: String, date: Date, recordedBy: String?, noteURL: String?) -> String {
        var lines = [item.text, ""]
        if let owner = item.owner { lines.append("**Owner:** \(owner)") }
        if let due = item.due { lines.append("**Due:** \(due)") }
        let when = date.formatted(date: .abbreviated, time: .shortened)
        let source = noteURL.map { "[\(meetingTitle)](\($0))" } ?? "“\(meetingTitle)”"
        lines.append("")
        lines.append("From the meeting \(source), \(when)\(recordedBy.map { ", recorded by \($0)" } ?? ""). Created with Cashew.")
        return lines.joined(separator: "\n")
    }

    /// The prompt asking the Notes backend which repo each task belongs to.
    public static func repoPrompt(repos: [String]) -> String {
        """
        You route tasks from a meeting to GitHub repositories. The repositories are: \(repos.joined(separator: ", ")).
        For each numbered task, pick the single most fitting repository from that list by what the task is about.
        Reply with only a JSON array of repository names, one per task, in order, e.g. ["\(repos.first ?? "repo")"].
        """
    }

    /// The repos the backend chose, one per task; a missing or unknown answer falls back to the first repo.
    public static func parseRepos(_ reply: String, count: Int, allowed: [String]) -> [String] {
        let fallback = allowed.first ?? ""
        guard let open = reply.firstIndex(of: "["), let close = reply.lastIndex(of: "]"), open < close,
              let names = try? JSONDecoder().decode([String].self, from: Data(reply[open...close].utf8)) else {
            return Array(repeating: fallback, count: count)
        }
        return (0..<count).map { i in
            guard i < names.count else { return fallback }
            let name = names[i].lowercased()
            return allowed.first { $0.lowercased() == name || $0.lowercased().hasSuffix("/" + name) } ?? fallback
        }
    }

    /// Creates the issue with `gh issue create` and returns its URL. Uses the user's own `gh` login.
    public static func createIssue(repo: String, title: String, body: String, assignee: String?) throws -> String {
        guard let gh = ghPath() else { throw TeamSyncError.git("The GitHub CLI (gh) isn't installed. Install it and run `gh auth login`.") }
        var args = ["issue", "create", "--repo", repo, "--title", title, "--body", body]
        if let assignee { args += ["--assignee", assignee] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let url = output.split(separator: "\n").map(String.init).last { $0.hasPrefix("https://github.com/") }
        guard process.terminationStatus == 0, let url else {
            throw TeamSyncError.git(errors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "gh issue create failed" : errors.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return url
    }

    /// `gh` from the usual install places (an app launched from Finder has a bare PATH).
    static func ghPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/gh", "/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The note's address on GitHub when it sits in a clone of a GitHub repo (`…/blob/<branch>/<path>`), else nil.
    public static func noteURL(_ file: URL) -> String? {
        let folder = file.deletingLastPathComponent()
        guard let root = TeamSync.repoRoot(of: folder),
              let remote = try? TeamSync.git(["remote", "get-url", "origin"], in: root),
              let branch = try? TeamSync.git(["rev-parse", "--abbrev-ref", "HEAD"], in: root) else { return nil }
        var web = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if web.hasPrefix("git@github.com:") { web = "https://github.com/" + web.dropFirst("git@github.com:".count) }
        if web.hasSuffix(".git") { web.removeLast(4) }
        guard web.hasPrefix("https://github.com/") else { return nil }
        let relative = file.resolvingSymlinksInPath().path.dropFirst(root.resolvingSymlinksInPath().path.count + 1)
        let path = relative.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
        return "\(web)/blob/\(branch.trimmingCharacters(in: .whitespacesAndNewlines))/\(path.joined(separator: "/"))"
    }
}

extension GitHubTasks {
    /// Writes the note with its new issue links. When the Meeting's own file is the one changed, its hash is updated
    /// too, so a later re-process still treats the file as unedited and replaces it in place.
    public static func writeBack(_ markdown: String, to file: URL, folder: MeetingFolder?) throws {
        let data = Data(markdown.utf8)
        try data.write(to: file, options: .atomic)
        guard let folder, (try? folder.readStatus().meetingFile) == file.path else { return }
        try folder.updateStatus { $0.meetingFileHash = MeetingFileWriter.hash(data) }
    }
}
