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
            .onChange(of: lines.count) { withAnimation(Theme.gentle) { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
        .accessibilityIdentifier("meeting.liveTranscript")
    }

    private func bubble(_ line: LiveLine) -> some View {
        let mine = line.track == "mic"
        return HStack {
            if mine { Spacer(minLength: 60) }
            Text(line.text)
                .font(Theme.ui).foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Color.green.opacity(0.16) : Theme.ink.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
