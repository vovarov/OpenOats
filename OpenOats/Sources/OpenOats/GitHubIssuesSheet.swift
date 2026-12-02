import OatsCore
import SwiftUI

/// "Create GitHub issues": a Meeting's open action items, each with a repo (suggested by the AI from the Context's
/// list) and an assignee (from the Context's people map). Nothing is created until Create; the issue links are then
/// written into the note (and pushed, for a team Context).
struct GitHubIssuesSheet: View {
    let entry: MeetingEntry
    let context: MeetingContext
    @Environment(\.dismiss) private var dismiss

    struct Row: Identifiable {
        var item: ActionItem
        var selected = true
        var repo: String
        var assignee: String
        var result: String?
        var failed = false
        var id: String { item.id }
    }

    @State private var rows: [Row] = []
    @State private var loaded = false
    @State private var suggesting = false
    @State private var creating = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "checklist")
                Text("Create GitHub issues").font(.system(size: 15, weight: .semibold))
                if suggesting { ProgressView().controlSize(.small); Text("Picking repos…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else if rows.isEmpty {
                Text("No open action items in this note. Action items come from the AI summary: set a key in Settings → AI, then use ✨ Summarize.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($rows) { $row in rowView($row) }
                    }
                }
                .frame(maxHeight: 420)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            HStack {
                Text("Issues are created with your own GitHub login (gh).").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(rows.contains { $0.result != nil } ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(creating ? "Creating…" : "Create \(pending.count) issue\(pending.count == 1 ? "" : "s")") { create() }
                    .keyboardShortcut(.defaultAction).disabled(pending.isEmpty || creating || suggesting)
            }
        }
        .padding(18)
        .frame(width: 620)
        .task { await load() }
    }

    private var pending: [Row] { rows.filter { $0.selected && $0.result == nil } }

    private func rowView(_ row: Binding<Row>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: row.selected).labelsHidden().disabled(row.wrappedValue.result != nil)
            VStack(alignment: .leading, spacing: 6) {
                Text(row.wrappedValue.item.text).fixedSize(horizontal: false, vertical: true)
                if let result = row.wrappedValue.result {
                    if row.wrappedValue.failed {
                        Text(result).font(.caption).foregroundStyle(.orange)
                    } else if let url = URL(string: result) {
                        Link(GitHubTasks.issueLabel(result) ?? result, destination: url).font(.caption)
                    }
                } else {
                    HStack(spacing: 8) {
                        Picker("Repo", selection: row.repo) {
                            ForEach(context.githubRepos, id: \.self) { Text($0.split(separator: "/").last.map(String.init) ?? $0).tag($0) }
                        }
                        .labelsHidden().frame(width: 200)
                        TextField("assignee", text: row.assignee).frame(width: 150)
                        if let owner = row.wrappedValue.item.owner {
                            Text("owner: \(owner)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!row.wrappedValue.selected)
                }
            }
        }
        .opacity(row.wrappedValue.selected || row.wrappedValue.result != nil ? 1 : 0.5)
    }

    private func load() async {
        guard let file = entry.meetingFile, let markdown = try? String(contentsOf: file, encoding: .utf8) else { return loaded = true }
        let people = GitHubTasks.people(context.githubPeople)
        let first = context.githubRepos.first ?? ""
        rows = GitHubTasks.actionItems(in: markdown).map {
            Row(item: $0, repo: first, assignee: GitHubTasks.login(for: $0.owner, in: people) ?? "")
        }
        loaded = true
        // With several repos, ask the Notes backend which one each task belongs to.
        let store = AppModel.shared.settings
        guard rows.count > 0, context.githubRepos.count > 1, let backend = store.notesBackend(store.load().notes) else { return }
        suggesting = true
        let tasks = rows.enumerated().map { "\($0.offset + 1). \($0.element.item.text)" }.joined(separator: "\n")
        let reply = try? await backend.complete(system: GitHubTasks.repoPrompt(repos: context.githubRepos), user: tasks)
        let repos = GitHubTasks.parseRepos(reply ?? "", count: rows.count, allowed: context.githubRepos)
        for i in rows.indices where rows[i].result == nil { rows[i].repo = repos[i] }
        suggesting = false
    }

    private func create() {
        guard let file = entry.meetingFile else { return }
        creating = true
        problem = nil
        let jobs = rows.enumerated().filter { $0.element.selected && $0.element.result == nil }
        let shared = context.shared, recordedBy = shared ? AppModel.shared.settings.load().userName : nil
        let title = entry.title, date = entry.date, folder = entry.folder
        Task.detached(priority: .userInitiated) {
            let noteURL = GitHubTasks.noteURL(file)
            var results: [(Int, String, Bool)] = []
            for (index, row) in jobs {
                let body = GitHubTasks.body(row.item, meetingTitle: title, date: date, recordedBy: recordedBy, noteURL: noteURL)
                let issueTitle = row.item.text.count > 120 ? String(row.item.text.prefix(117)) + "…" : row.item.text
                let assignee = row.assignee.trimmingCharacters(in: .whitespaces)
                do {
                    let url = try GitHubTasks.createIssue(repo: row.repo, title: issueTitle, body: body, assignee: assignee.isEmpty ? nil : assignee)
                    results.append((index, url, false))
                } catch {
                    results.append((index, error.localizedDescription, true))
                }
            }
            // Link the created issues in the note, and push it for a team Context.
            var writeError: String?
            if let markdown = try? String(contentsOf: file, encoding: .utf8) {
                let pairs = results.filter { !$0.2 }.compactMap { result in jobs.first { $0.offset == result.0 }.map { ($0.element.item, result.1) } }
                do {
                    try GitHubTasks.writeBack(GitHubTasks.linking(markdown, pairs), to: file, folder: folder)
                    if shared, !pairs.isEmpty { try? TeamSync.publish(file.deletingLastPathComponent(), message: "Link issues: \(title)") }
                } catch { writeError = error.localizedDescription }
            }
            await MainActor.run {
                for (index, text, failed) in results {
                    rows[index].result = text
                    rows[index].failed = failed
                }
                creating = false
                if let writeError { problem = "Issues created, but the note couldn't be updated: \(writeError)" }
                else if results.contains(where: { $0.2 }) { problem = "Some issues weren't created; see the rows above." }
            }
        }
    }
}
