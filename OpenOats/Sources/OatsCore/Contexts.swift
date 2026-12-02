import Foundation

/// A Context: one area of the user's work (a company, a class, personal life) with its own notes folder, language,
/// notes prompt and vocabulary. Each Meeting belongs to one Context; unset fields fall back to the global Settings.
public struct MeetingContext: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// nil = the global notes folder.
    public var notesFolder: URL?
    /// BCP 47 code; nil = the global language. Decides the transcription model (e.g. "es" goes to Whisper).
    public var language: String?
    /// nil = the global notes prompt.
    public var notesPrompt: String?
    /// Added to the global vocabulary.
    public var vocabulary: [String] = []
    /// Case-insensitive words; a calendar event title containing one picks this Context.
    public var titleKeywords: [String] = []
    /// `CallApp` ids (bundle ids); a recording started for a Call in one of these apps picks this Context.
    public var callApps: [String] = []
    /// A team Context: its notes folder is inside a git clone of the team's repo. Meeting files carry the recorder's
    /// name instead of "You", and each one is committed and pushed (TeamSync.swift).
    public var shared = false
    /// GitHub repos (`owner/name`) this Context's action items can become issues in; empty = no GitHub button.
    public var githubRepos: [String] = []
    /// `Name=login` pairs: who is who on GitHub, for assigning issues to the owners named in a call.
    public var githubPeople: [String] = []

    public init(id: String = UUID().uuidString, name: String, notesFolder: URL? = nil, language: String? = nil,
                notesPrompt: String? = nil, vocabulary: [String] = [], titleKeywords: [String] = [], callApps: [String] = [],
                shared: Bool = false) {
        self.id = id
        self.name = name
        self.notesFolder = notesFolder
        self.language = language
        self.notesPrompt = notesPrompt
        self.vocabulary = vocabulary
        self.titleKeywords = titleKeywords
        self.callApps = callApps
        self.shared = shared
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        notesFolder = try c.decodeIfPresent(URL.self, forKey: .notesFolder)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        notesPrompt = try c.decodeIfPresent(String.self, forKey: .notesPrompt)
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? []
        titleKeywords = try c.decodeIfPresent([String].self, forKey: .titleKeywords) ?? []
        callApps = try c.decodeIfPresent([String].self, forKey: .callApps) ?? []
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        githubRepos = try c.decodeIfPresent([String].self, forKey: .githubRepos) ?? []
        githubPeople = try c.decodeIfPresent([String].self, forKey: .githubPeople) ?? []
    }

    /// True when the calendar title contains one of the keywords, or the Call's app is one of `callApps`.
    public func matches(calendarTitle: String?, callApp: String?) -> Bool {
        if let callApp, callApps.contains(callApp) { return true }
        guard let title = calendarTitle?.lowercased(), !title.isEmpty else { return false }
        return titleKeywords.contains { !$0.isEmpty && title.contains($0.lowercased()) }
    }
}

/// What a Meeting is processed with once its Context is applied to the global Settings.
public struct ResolvedContext: Sendable, Equatable {
    public var context: MeetingContext?
    public var notesFolder: URL
    public var language: String
    public var notesPrompt: String?
    public var vocabulary: [String]
}

extension Settings {
    public func context(id: String?) -> MeetingContext? {
        guard let id else { return nil }
        return contexts.first { $0.id == id }
    }

    /// The Context a recording belongs to: the one the user picked, else the first whose rules match, else the default.
    public func pickContext(chosen: String?, calendarTitle: String?, callApp: String?) -> MeetingContext? {
        if let chosen = context(id: chosen) { return chosen }
        return contexts.first { $0.matches(calendarTitle: calendarTitle, callApp: callApp) } ?? context(id: defaultContext)
    }

    /// The global Settings with a Context's fields laid over them. An unknown or deleted id gives the global Settings.
    public func resolve(contextID: String?) -> ResolvedContext {
        let c = context(id: contextID)
        var vocabulary = self.vocabulary
        for term in c?.vocabulary ?? [] where !vocabulary.contains(term) { vocabulary.append(term) }
        return ResolvedContext(context: c, notesFolder: c?.notesFolder ?? notesFolder, language: c?.language ?? meetingLanguage,
                               notesPrompt: c?.notesPrompt ?? notesPrompt, vocabulary: vocabulary)
    }
}

extension SettingsStore {
    /// `processingOptions()` with the Meeting's Context applied: its notes folder, prompt and vocabulary, and for a
    /// team Context the recorder's name in place of "You".
    public func processingOptions(contextID: String?) -> ProcessingOptions {
        let s = load()
        let r = s.resolve(contextID: contextID)
        var options = processingOptions()
        options.notesFolder = r.notesFolder
        options.notesStep = NotesWriter.step(prompt: r.notesPrompt ?? NotesWriter.defaultPrompt, vocabulary: r.vocabulary)
        options.contextName = r.context?.name
        if r.context?.shared == true, let name = s.userName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            options.recorderName = name
        }
        return options
    }

    /// Options for a Meeting folder, from the Context in its `meeting.json`.
    public func processingOptions(for folder: MeetingFolder) -> ProcessingOptions {
        processingOptions(contextID: (try? folder.readStatus())?.context)
    }
}

extension MeetingFolder {
    /// Puts the Meeting in a Context and sets its language from it. Call before Processing, or follow with
    /// `prepareForNewContext` to move a finished Meeting.
    public func assign(_ context: MeetingContext?, settings: Settings) throws {
        let language = settings.resolve(contextID: context?.id).language
        try updateStatus {
            $0.context = context?.id
            $0.language = language
        }
    }

    /// After a finished Meeting's Context changed: clears the Notes and queues it again, so the next run writes the
    /// Notes with the new prompt and moves the Meeting file to the new folder. The Transcript is kept, so this works
    /// after the audio was deleted.
    public func prepareForNewContext() throws {
        try Processing.prepareNotes(self)
        try updateStatus { $0.state = .processing }
    }
}
