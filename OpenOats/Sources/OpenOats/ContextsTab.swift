import AppKit
import OatsCore
import SwiftUI

/// Settings > Contexts: each Context has its own notes folder, language, prompt and vocabulary, and rules that pick it
/// for a recording. Rules are checked top to bottom; the first match wins, else the default Context.
struct ContextsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                TextField("Your name", text: $model.settings.userName.orEmpty, prompt: Text("as the team knows you, e.g. Vova"))
                Picker("Default Context", selection: $model.settings.defaultContext) {
                    Text("None (global settings)").tag(String?.none)
                    ForEach(model.settings.contexts) { Text($0.name).tag(String?.some($0.id)) }
                }
            } footer: {
                Text("A recording goes to the Context picked in the menu bar; otherwise to the first Context whose rules match "
                    + "the calendar event or the call app; otherwise to the default. You can move a Meeting later from its menu.")
                    .foregroundStyle(.secondary)
            }
            ForEach($model.settings.contexts) { $context in
                ContextSection(model: model, context: $context)
            }
            Section {
                Button("Add Context") { model.settings.contexts.append(MeetingContext(name: "New Context")) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ContextSection: View {
    @ObservedObject var model: SettingsModel
    @Binding var context: MeetingContext

    private var index: Int? { model.settings.contexts.firstIndex { $0.id == context.id } }

    /// Whether the notes folder is in a git clone; team Meetings are committed and pushed there.
    private var teamStatus: String {
        guard let folder = context.notesFolder else { return "Choose a notes folder inside your clone of the team repo." }
        guard let repo = TeamSync.repoRoot(of: folder) else {
            return "This folder isn't in a git clone. Clone the team repo and choose a folder inside it."
        }
        return "Meetings are committed and pushed to \(repo.lastPathComponent). Your name replaces \"You\"."
    }

    var body: some View {
        Section {
            TextField("Name", text: $context.name)
            Toggle("Team Context (shared with git)", isOn: $context.shared)
            if context.shared {
                Text(teamStatus).font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("Notes folder") {
                HStack {
                    Text(context.notesFolder?.path(percentEncoded: false) ?? "Global folder")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(context.notesFolder == nil ? .secondary : .primary)
                    Button("Choose…") { if let url = model.chooseFolder(start: context.notesFolder) { context.notesFolder = url } }
                    if context.notesFolder != nil { Button("Reset") { context.notesFolder = nil } }
                }
            }
            Picker("Language", selection: $context.language) {
                Text("Global").tag(String?.none)
                ForEach(model.languages, id: \.self) { Text(SettingsModel.languageName($0)).tag(String?.some($0)) }
            }
            ListField(title: "Calendar keywords", items: $context.titleKeywords, prompt: "e.g. Fynex, standup")
            LabeledContent("Call apps") {
                Menu(context.callApps.isEmpty ? "Any" : context.callApps.map { CallApp.named($0)?.name ?? $0 }.joined(separator: ", ")) {
                    ForEach(CallApp.known) { app in
                        Toggle(app.name, isOn: Binding {
                            context.callApps.contains(app.id)
                        } set: { on in
                            context.callApps.removeAll { $0 == app.id }
                            if on { context.callApps.append(app.id) }
                        })
                    }
                }
                .fixedSize()
            }
            ListField(title: "Vocabulary", items: $context.vocabulary, prompt: "added to the global vocabulary")
            ListField(title: "GitHub repos", items: $context.githubRepos, prompt: "owner/name, e.g. fynex-ai/fynex-agent")
            if !context.githubRepos.isEmpty {
                ListField(title: "People on GitHub", items: $context.githubPeople, prompt: "Name=login, e.g. Rost=rostislavnagimov")
            }
            DisclosureGroup("Notes prompt") {
                Toggle("Use the global prompt", isOn: Binding { context.notesPrompt == nil } set: {
                    context.notesPrompt = $0 ? nil : (model.settings.notesPrompt ?? NotesWriter.defaultPrompt)
                })
                if context.notesPrompt != nil {
                    TextEditor(text: $context.notesPrompt.orEmpty).font(.body.monospaced()).frame(minHeight: 160)
                }
            }
            HStack {
                Button("Move Up") { move(-1) }.disabled(index == 0)
                Button("Move Down") { move(1) }.disabled(index == model.settings.contexts.count - 1)
                Spacer()
                Button("Delete", role: .destructive) { delete() }
            }
        } header: { Text(context.name.isEmpty ? "Untitled" : context.name) }
    }

    private func move(_ offset: Int) {
        guard let i = index, model.settings.contexts.indices.contains(i + offset) else { return }
        model.settings.contexts.swapAt(i, i + offset)
    }

    private func delete() {
        let id = context.id
        if model.settings.defaultContext == id { model.settings.defaultContext = nil }
        model.settings.contexts.removeAll { $0.id == id }
    }
}

/// A comma-separated list. Edits a draft and writes the parsed list on each change, so a trailing comma survives typing.
private struct ListField: View {
    let title: String
    @Binding var items: [String]
    let prompt: String
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .onAppear { text = items.joined(separator: ", ") }
            .onChange(of: text) {
                let parsed = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if parsed != items { items = parsed }
            }
    }
}
