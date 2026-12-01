import AppKit
import AVFoundation
import OatsCapture
import OatsCore
import UniformTypeIdentifiers

/// Recording runs in-process; Processing runs through the shared `ProcessingQueue`, each Meeting in an
/// `oats process <id>` child at background priority, so CoreML memory never stays in the app.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    struct QueuedMeeting { var id: String, label: String }

    /// `OATS_MEETINGS_DIR` overrides the root (tests); the `oats` child inherits it.
    let store = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"].map { MeetingStore(root: URL(fileURLWithPath: $0)) }
        ?? MeetingStore()
    let settings = SettingsStore()
    @Published private(set) var recorder: Recorder?
    @Published private(set) var startedAt: Date?
    @Published private(set) var queue: [QueuedMeeting] = []
    @Published private(set) var processingID: String?
    /// Free bytes once the Recorder warns about disk space, until the recording ends.
    @Published private(set) var lowDiskSpace: Int64?
    /// The Meeting selected in the window (a notification click selects its Meeting).
    @Published var selection: MeetingEntry.ID?
    /// Onboarding's status line for the background `oats download` of the on-device model.
    @Published private(set) var modelDownload: String?
    /// Calls in progress, oldest first, without ignored apps.
    @Published private(set) var calls: [CallApp] = []
    /// The Call a recording was started for; the recording stops when that Call ends.
    private var recordingCall: CallApp?
    /// The Context picked in the menu for the current or next recording; nil = Auto (rules, then the default).
    /// Goes back to Auto after each recording.
    @Published var chosenContext: String?
    private lazy var callWatcher: CallWatcher = CallWatcher { event in Task { @MainActor in AppModel.shared.handle(event) } }
    private lazy var processing: ProcessingQueue = ProcessingQueue(store: store) { folder in await AppModel.shared.runChild(folder) }
    private var child: Process?
    private var quitting = false
    /// A recording was stopped because the Mac went to sleep; on wake, Meeting detection starts over.
    private var stoppedForSleep = false

    var onboarded: Bool {
        get { settings.consentAcknowledged }
        set { settings.consentAcknowledged = newValue }
    }

    /// Migration, then recovery of Interrupted meetings, then the queue.
    func launch() {
        Migration.runIfNeeded(settings)
        if ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] == nil { store.adoptStrayMeetings() }
        for meeting in store.recoverInterruptedMeetings() {
            nameFromCalendar(meeting.folder)
            if (try? meeting.folder.readStatus())?.context == nil { assignContext(meeting.folder, callApp: nil, chosen: nil) }
            Notifier.post(meeting.message, "Its Meeting file will be marked as interrupted.", meeting: meeting.folder.id)
        }
        Task {
            await processing.resumePending()
            refreshQueue()
        }
        watchCalls()
        watchSleep()
        startTeamSync()
        warmModel()
    }

    /// Loads the speech model once in a background child at launch, so the first live transcript, dictation or Meeting
    /// after an update doesn't wait ~30 s while macOS recompiles it for this build. ~1 s when already compiled.
    private func warmModel() {
        guard settings.load().transcription.type == .onDevice, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1",
              Bundle.main.bundleIdentifier != nil else { return }
        try? Self.oatsChild("warm").run()
    }

    /// Team Contexts: pull teammates' Meetings and push any of ours still waiting, now and every 10 minutes.
    private var teamSyncTimer: Timer?

    private func startTeamSync() {
        syncTeamRepos()
        teamSyncTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.syncTeamRepos() }
        }
    }

    func syncTeamRepos() {
        let s = settings.load()
        let folders = s.contexts.filter(\.shared).map { s.resolve(contextID: $0.id).notesFolder }
        guard !folders.isEmpty else { return }
        Task.detached(priority: .background) {
            let repos = Set(folders.compactMap(TeamSync.repoRoot(of:)))
            for repo in repos { try? TeamSync.sync(repo) }
        }
    }

    /// Closing the lid (or any sleep) ends the recording, and the Meeting is processed like any other: the `oats`
    /// child starts now and carries on when the Mac wakes. Left running, the recording would pick up again on
    /// wake and keep capturing the room, hours later, into the same Meeting.
    private func watchSleep() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.systemWillSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.systemDidWake() }
        }
    }

    func systemWillSleep() {
        guard recorder != nil else { return }
        stop()
        stoppedForSleep = true
        Notifier.post("Recording stopped", "Your Mac went to sleep. The meeting will be processed as usual.")
    }

    /// The Call detector still holds the Call recorded before sleep, and asks once per Call, so a Call that is still
    /// on after wake would never prompt. Starting detection over makes it a new Call that asks again.
    func systemDidWake() {
        guard stoppedForSleep else { return }
        stoppedForSleep = false
        guard settings.load().askToRecordCalls, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" else { return }
        callWatcher.stop()
        CallPrompt.withdraw(calls)
        calls = []
        callWatcher.start()
    }

    /// Meeting detection follows its setting. Off in the UI smoke suite, whose fake capture has no Calls.
    func watchCalls() {
        if settings.load().askToRecordCalls, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" {
            callWatcher.start()
            watchZoomMeetings(true)
        } else {
            callWatcher.stop()
            watchZoomMeetings(false)
            CallPrompt.withdraw(calls)
            calls = []
        }
    }

    /// Zoom starts its meeting process (`us.zoom.CptHost`) the moment you join, before any audio flows; the audio
    /// signal the Call watcher waits for comes seconds later. Seeing that process start is an instant Zoom Call.
    private var zoomObserver: NSKeyValueObservation?
    private var zoomMeeting = false
    static let zoomMeetingProcess = "us.zoom.CptHost"

    private func watchZoomMeetings(_ on: Bool) {
        zoomObserver = nil
        guard on else { return zoomMeeting = false }
        zoomObserver = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) { _, _ in
            Task { @MainActor in AppModel.shared.zoomMeetingChanged() }
        }
    }

    private func zoomMeetingChanged() {
        let inMeeting = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.zoomMeetingProcess }
        guard inMeeting != zoomMeeting, let zoom = CallApp.of("us.zoom.xos") else { return }
        zoomMeeting = inMeeting
        handle(inMeeting ? .started(zoom) : .ended(zoom))
    }

    /// Records a Call from its prompt or the menu, if it is still on.
    func record(_ call: CallApp) {
        guard calls.contains(call), recorder == nil else { return }
        start()
        if recorder != nil { recordingCall = call }
    }

    /// "Don't Ask for <app>": its Calls are left alone until Settings asks again.
    func ignore(_ call: CallApp) {
        if !SettingsModel.shared.settings.ignoredCallApps.contains(call.id) { SettingsModel.shared.settings.ignoredCallApps.append(call.id) }
        CallPrompt.withdraw([call])
        calls.removeAll { $0 == call }
    }

    private func handle(_ event: CallEvent) {
        switch event {
        case let .started(call):
            guard !settings.load().ignoredCallApps.contains(call.id), !calls.contains(call) else { return }
            calls.append(call)
            // One prompt per Call, and none while recording: a Call that was recorded, or answered, isn't asked again.
            if recorder == nil { CallPrompt.post(call) }
        case let .ended(call):
            // While Zoom's meeting process runs, the meeting is on, even if Zoom let go of the mic for a while.
            if zoomMeeting, call.id == "us.zoom.xos", NSWorkspace.shared.runningApplications.contains(where: {
                $0.bundleIdentifier == Self.zoomMeetingProcess
            }) { return }
            calls.removeAll { $0 == call }
            CallPrompt.withdraw([call])
            guard call == recordingCall, recorder != nil else { return }
            stop()
            Notifier.post("Recording stopped", "The \(call.name) call ended.")
        }
    }

    func toggleRecording() { recorder == nil ? start() : stop() }

    /// Why the last recording couldn't start, shown in the menu bar panel until the next start.
    @Published private(set) var recordError: String?

    /// The capture error, plus what to do when it's a missing permission.
    static func explain(_ error: Error) -> String {
        let text = error.localizedDescription
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            return "Cashew can't use the microphone. Allow it in Settings → General → Permissions. (\(text))"
        }
        return text
    }

    func start() {
        guard recorder == nil else { return }
        recordError = nil
        do {
            // `OATS_FAKE_CAPTURE=1` (UI smoke suite): a test tone instead of the mic and system audio.
            let source: any CaptureSource = ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] == "1" ? ToneSource()
                : LiveCapture { problem in Task { @MainActor in Notifier.post("Recording problem", "\(problem)") } }
            // With the live transcript on, flush tracks every 0.5 s (not 2 s) so the words reach it sooner.
            let live = settings.load().liveTranscript
            recorder = try Recorder.start(store: store, source: source, language: settings.load().meetingLanguage,
                                          flushInterval: live ? 0.5 : 2,
                                          onEvent: { event in Task { @MainActor in AppModel.shared.handle(event) } })
            startedAt = Date()
            CallPrompt.withdraw(calls)
            selection = recorder?.folder.id // the window shows the new recording
            if let folder = recorder?.folder, settings.load().liveTranscript, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" {
                LiveSession.shared.start(folder)
            }
        } catch {
            recordError = Self.explain(error)
            Notifier.post("Couldn't start recording", recordError ?? "")
        }
    }

    func stop() {
        guard let recorder else { return }
        let call = recordingCall, chosen = chosenContext
        self.recorder = nil
        startedAt = nil
        lowDiskSpace = nil
        recordingCall = nil
        chosenContext = nil
        do { try recorder.stop() } catch { Notifier.post("The recording didn't close cleanly", error.localizedDescription) }
        nameFromCalendar(recorder.folder)
        assignContext(recorder.folder, callApp: call?.id, chosen: chosen)
        enqueue(recorder.folder)
    }

    /// Puts a just-recorded Meeting in its Context before Processing: the one picked in the menu, else the first whose
    /// rules match the calendar event or the Call's app, else the default Context.
    private func assignContext(_ folder: MeetingFolder, callApp: String?, chosen: String?) {
        let s = settings.load()
        guard !s.contexts.isEmpty, let status = try? folder.readStatus() else { return }
        let end = max(status.endedAt ?? Date(), status.startedAt.addingTimeInterval(1))
        let title = CalendarTitles.title(for: DateInterval(start: status.startedAt, end: end)) ?? status.title
        try? folder.assign(s.pickContext(chosen: chosen, calendarTitle: title, callApp: callApp), settings: s)
    }

    /// Writes the summary, decisions, action items and title again from the kept Transcript (no audio needed).
    /// Without a Notes backend, opens Settings so one can be added.
    func summarize(_ entry: MeetingEntry) throws {
        guard let folder = entry.folder, !entry.isBusy else { return }
        guard settings.load().notes.type != .none else {
            Notifier.post("Add a summarizer first", "Settings → AI → Notes backend: choose Anthropic and paste your Claude API key.")
            return AppActions.openSettings()
        }
        try folder.prepareForNewContext()
        enqueue(folder)
    }

    /// Moves a Meeting to another Context: the Notes are written again with its prompt, and the Meeting file moves to
    /// its folder. The Transcript is kept (a language change doesn't re-transcribe; the audio may be gone).
    func move(_ entry: MeetingEntry, to contextID: String?) throws {
        guard let folder = entry.folder, !entry.isBusy else { return }
        let s = settings.load()
        try folder.assign(s.context(id: contextID), settings: s)
        try folder.prepareForNewContext()
        enqueue(folder)
    }

    /// With "Name Meetings from your calendar" on, titles a just-recorded Meeting after the event it was part of,
    /// before Processing writes its Meeting file. Without a matching event the Notes title is used, as always.
    private func nameFromCalendar(_ folder: MeetingFolder) {
        guard settings.load().titleFromCalendar == true, let status = try? folder.readStatus(), status.title == nil,
              let end = status.endedAt, end > status.startedAt,
              let title = CalendarTitles.title(for: DateInterval(start: status.startedAt, end: end)) else { return }
        _ = try? folder.updateStatus { $0.title = title }
    }

    /// Queues a Meeting (after Stop, Retry, re-process, import).
    func enqueue(_ folder: MeetingFolder) {
        Task {
            try? await processing.enqueue(folder)
            refreshQueue()
        }
    }

    /// Clears the checkpoints and queues the Meeting again, with the current Settings backends.
    func reprocess(_ entry: MeetingEntry) throws {
        guard let folder = entry.folder, !entry.isBusy else { return }
        try Processing.prepareReprocess(folder)
        enqueue(folder)
    }

    /// One audio file becomes a Meeting with a single mixed track, labelled `Speaker`, in the saved language.
    func importAudio(_ urls: [URL]) throws {
        guard urls.count == 1, let url = urls.first,
              UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) == true else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey: "Drop a single audio file to import it."])
        }
        let folder = try store.importAudio([url], language: settings.load().meetingLanguage)
        let s = settings.load()
        try? folder.assign(s.pickContext(chosen: chosenContext, calendarTitle: nil, callApp: nil), settings: s)
        enqueue(folder)
        selection = folder.id
    }

    private func handle(_ event: RecorderEvent) {
        switch event {
        case let .lowDisk(free):
            lowDiskSpace = free
            Notifier.post("Low disk space", "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free. Recording stops below 200 MB.")
        case let .stopped(folder, reason):
            if recorder?.folder == folder {
                recorder = nil
                startedAt = nil
                lowDiskSpace = nil
                recordingCall = nil
            }
            Notifier.post("Recording stopped", reason)
            nameFromCalendar(folder)
            assignContext(folder, callApp: nil, chosen: chosenContext)
            chosenContext = nil
            enqueue(folder)
        }
    }

    private func refreshQueue() {
        queue = store.list().compactMap { folder in
            guard let status = try? folder.readStatus(), status.state == .processing else { return nil }
            return QueuedMeeting(id: folder.id, label: status.title ?? status.startedAt.formatted(date: .abbreviated, time: .shortened))
        }
    }

    /// The queue's runner: an `oats process` child with the API keys on stdin. Returns when it exits.
    private func runChild(_ folder: MeetingFolder) async {
        let process = Self.oatsChild("process", folder.id)
        let input = Pipe()
        process.standardInput = input
        processingID = folder.id
        refreshQueue()
        var launchError: Error?
        await withCheckedContinuation { (exited: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in exited.resume() }
            do { try process.run() } catch {
                launchError = error
                return exited.resume()
            }
            child = process
            // Fails only if the child already exited; its meeting.json then says why.
            try? input.fileHandleForWriting.write(contentsOf: passedSecrets())
            try? input.fileHandleForWriting.close()
        }
        child = nil
        processingID = nil
        guard !quitting else { return }
        if let launchError { fail(folder, "Couldn't start Processing: \(launchError.localizedDescription)") } else { finished(folder) }
        refreshQueue()
    }

    /// An `oats` child at background priority that exits with the app.
    private static func oatsChild(_ arguments: String...) -> Process {
        let process = Process()
        process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("oats")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["OATS_APP_CHILD": "1"]) { $1 }
        process.qualityOfService = .background
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// Fetches the on-device model now, so the first Meeting doesn't wait for it.
    func downloadModel() {
        guard modelDownload == nil, settings.load().transcription.type == .onDevice else { return }
        let process = Self.oatsChild("download")
        process.terminationHandler = { process in
            let ok = process.terminationStatus == 0
            Task { @MainActor in
                AppModel.shared.modelDownload = ok ? "Transcription model ready." : "The transcription model will download with your first Meeting."
            }
        }
        modelDownload = "Downloading the transcription model in the background…"
        do { try process.run() } catch { modelDownload = nil }
    }

    private func finished(_ folder: MeetingFolder) {
        let status = try? folder.readStatus()
        switch status?.state {
        case .done:
            let name = status?.meetingFile.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? ""
            Notifier.post("Meeting file ready", name, meeting: folder.id)
            publishToTeam(folder)
        case .needsAttention: Notifier.post("A Meeting needs attention", status?.lastError ?? "", meeting: folder.id)
        case .processing where !folder.isBusy: fail(folder, "Processing stopped unexpectedly.")
        default: break // deleted, or another OpenOats (the CLI) is processing it
        }
    }

    /// A done Meeting of a team Context: commit and push its note in the background, after it is already on screen.
    private func publishToTeam(_ folder: MeetingFolder) {
        let s = settings.load()
        guard let status = try? folder.readStatus(), s.resolve(contextID: status.context).context?.shared == true else { return }
        let notesFolder = s.resolve(contextID: status.context).notesFolder
        Task.detached(priority: .utility) {
            TeamSync.publishIfShared(folder, settings: s, notesFolder: notesFolder)
            guard let after = try? folder.readStatus(), let error = after.syncError else { return }
            let name = after.meetingFile.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? ""
            Notifier.post("Saved, but not shared with the team", "\(name): \(error) It will be pushed on the next sync.",
                          meeting: folder.id)
        }
    }

    private func fail(_ folder: MeetingFolder, _ error: String) {
        _ = try? folder.updateStatus {
            $0.state = .needsAttention
            $0.lastError = error
        }
        Notifier.post("A Meeting needs attention", error, meeting: folder.id)
    }

    /// On quit; the Meeting stays `processing` and resumes on next launch.
    func stopProcessingChild() {
        quitting = true
        child?.terminate()
    }

    /// The API keys of the saved backends, for the child's stdin.
    private func passedSecrets() -> Data {
        let s = settings.load()
        var keys: [String: String] = [:]
        keys[SettingsStore.keyAccount(for: s.transcription)] = settings.apiKey(for: s.transcription)
        keys[SettingsStore.keyAccount(for: s.notes)] = settings.apiKey(for: s.notes)
        return (try? JSONEncoder().encode(keys)) ?? Data("{}".utf8)
    }
}
