import OatsCore
import SwiftUI

/// The live transcript as a chat: your lines (Mic track) on the right, the other side (System track) on the left,
/// a time stamp after a pause, and the newest line kept in view.
struct LiveTranscriptView: View {
    let lines: [LiveLine]
    /// Still recording: show a hint until the first words arrive.
    let waiting: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if lines.isEmpty && waiting {
                        Text("Listening… the first words appear a few seconds after someone speaks.")
                            .font(Theme.meta).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity).padding(.top, Theme.s5)
                    }
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        if index == 0 || line.start - lines[index - 1].end > 30 {
                            Text(MeetingFileWriterTime.label(line.start)).font(Theme.meta).monospacedDigit()
                                .foregroundStyle(Theme.ink3).frame(maxWidth: .infinity).padding(.vertical, Theme.s2)
                        }
                        bubble(line)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.vertical, Theme.s2)
            }
            .frame(minHeight: 360, maxHeight: 620)
            .onChange(of: lines.map(\.text).joined().count) { withAnimation(Theme.gentle) { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
        .accessibilityIdentifier("meeting.liveTranscript")
    }

    private func bubble(_ line: LiveLine) -> some View {
        let mine = line.track == "mic"
        return HStack {
            if mine { Spacer(minLength: 60) }
            Text(line.text)
                .font(Theme.ui).foregroundStyle(line.partial == true ? Theme.ink2 : Theme.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Color.green.opacity(line.partial == true ? 0.08 : 0.16) : Theme.ink.opacity(line.partial == true ? 0.03 : 0.06),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if line.partial == true { // still being spoken
                        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ink.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .help(mine ? "You" : "Them")
            if !mine { Spacer(minLength: 60) }
        }
    }
}

/// `HH:MM:SS` into the Meeting, as the Meeting file writes it.
enum MeetingFileWriterTime {
    static func label(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
}

/// "Topics so far": the Notes backend's running summary of the meeting, above the live chat.
struct LiveTopicsBox: View {
    let topics: String?
    let updating: Bool
    /// A Notes backend is set; without one, a one-line hint instead.
    let available: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold))
                Text("Topics so far").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6)
                if updating { ProgressView().controlSize(.mini) }
                Spacer()
            }
            .foregroundStyle(Theme.ink3)
            if !available {
                Text("Add an AI key in Settings → AI to see the topics while the meeting runs.").font(Theme.meta).foregroundStyle(Theme.ink3)
            } else if let topics {
                Text((try? AttributedString(markdown: topics, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(topics))
                    .font(Theme.ui).foregroundStyle(Theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("They appear after the first minute or so of conversation, and update every couple of minutes.")
                    .font(Theme.meta).foregroundStyle(Theme.ink3)
            }
        }
        .padding(Theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("meeting.liveTopics")
    }
}
