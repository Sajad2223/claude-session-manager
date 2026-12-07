import SwiftUI
import AppKit

/// The dropdown shown from the menu-bar icon.
struct MenuContent: View {
    @EnvironmentObject var manager: JobManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            Divider()

            if manager.jobs.isEmpty {
                Text("No chats are being watched yet.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(manager.jobs) { job in
                            JobRow(job: job)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 360)
            }

            Button {
                openWindowActivating { openWindow(id: WindowID.picker) }
                manager.rescanSessions()
            } label: {
                Label("Pick a chat to watch…", systemImage: "plus.circle")
            }

            Divider()

            HStack {
                Button {
                    openWindowActivating { openSettings() }
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                }
                Spacer()
                Button(role: .destructive) {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Claude AutoContinue")
                .font(.headline)
            // Be honest about what this is.
            Text("Doesn't bypass usage limits — it waits for the reset window, then resumes the chat for you.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One job's row, with an inline expander for per-job actions.
struct JobRow: View {
    @ObservedObject var job: WatchJob
    @EnvironmentObject var manager: JobManager
    @Environment(\.openWindow) private var openWindow
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: job.state.symbol)
                    .foregroundStyle(job.state.color)
                    .imageScale(.large)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.summary)
                        .font(.callout)
                        .lineLimit(2)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(job.state.color)
                    if !job.lastMessage.isEmpty {
                        Text(job.lastMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless)
            }

            if expanded { actions }
        }
        .padding(.vertical, 2)
    }

    private var statusLine: String {
        var parts = [job.state.label]
        if job.state == .waiting, let next = job.nextRetryDate {
            parts = ["Waiting until \(JobManager.timeString(next))"]
        }
        if job.state == .error, let next = job.nextRetryDate {
            parts.append("retry \(JobManager.timeString(next))")
        }
        if let last = job.lastActivity {
            parts.append("· \(relative(last))")
        }
        if job.runCount > 0 { parts.append("· \(job.runCount) runs") }
        return parts.joined(separator: " ")
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if job.isActive {
                    Button { manager.pause(job) } label: { Label("Pause", systemImage: "pause.fill") }
                } else {
                    Button { manager.resume(job) } label: { Label("Resume", systemImage: "play.fill") }
                }
                Button { manager.stop(job) } label: { Label("Stop", systemImage: "stop.fill") }
                Button { manager.runOnce(job) } label: { Label("Run Continue now", systemImage: "bolt") }
                    .disabled(job.isActive)
            }
            HStack(spacing: 8) {
                Button { openWindowActivating { openWindow(id: WindowID.log, value: job.id) } } label: {
                    Label("View log", systemImage: "doc.text.magnifyingglass")
                }
                Button { openWindowActivating { openWindow(id: WindowID.jobSettings, value: job.id) } } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                Button { revealInFinder() } label: {
                    Label("Open session folder", systemImage: "folder")
                }
            }
            Button(role: .destructive) { manager.removeJob(job) } label: {
                Label("Remove from list", systemImage: "trash")
            }
            .font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.top, 4)
    }

    private func revealInFinder() {
        let url = URL(fileURLWithPath: job.transcriptPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: job.cwd))
        }
    }

    private func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }
}
