import SwiftUI

/// Per-job settings. Opened from a job row. Edits take effect on the next run.
struct JobSettingsView: View {
    @EnvironmentObject var manager: JobManager
    let jobID: UUID?

    var body: some View {
        if let job = jobID.flatMap({ manager.job(withID: $0) }) {
            JobSettingsForm(job: job).environmentObject(manager)
        } else {
            Text("This job no longer exists.")
                .foregroundStyle(.secondary)
                .frame(width: 480, height: 200)
        }
    }
}

private struct JobSettingsForm: View {
    @ObservedObject var job: WatchJob
    @EnvironmentObject var manager: JobManager

    var body: some View {
        Form {
            Section("Chat") {
                LabeledContent("Summary") { Text(job.summary).lineLimit(3) }
                LabeledContent("Project") { Text(job.projectName) }
                LabeledContent("Working dir") { Text(job.cwd).font(.caption).textSelection(.enabled) }
                LabeledContent("Session id") { Text(job.sessionId).font(.caption).monospaced().textSelection(.enabled) }
            }

            Section("Continuing") {
                Toggle("Auto-continue across natural pauses", isOn: $job.settings.autoContinueAcrossPauses)
                Stepper("Max consecutive nudges: \(job.settings.maxConsecutiveNudges)",
                        value: $job.settings.maxConsecutiveNudges, in: 1...500)
                Stepper("Post-reset buffer: \(job.settings.postResetBufferSeconds)s",
                        value: $job.settings.postResetBufferSeconds, in: 0...3600, step: 15)
            }

            Section("Prompts") {
                VStack(alignment: .leading) {
                    Text("Resume prompt").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $job.settings.resumePrompt)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 120)
                        .border(.quaternary)
                }
                LabeledContent("Completion token") {
                    TextField("token", text: $job.settings.completionToken)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
            }

            Section("Permissions") {
                Toggle("Use --dangerously-skip-permissions", isOn: $job.settings.skipPermissions)
                if job.settings.skipPermissions {
                    Label("This lets the resumed session run tools and edit files unattended, with no approval prompts. Only enable for work you trust.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Safety caps (hard stops)") {
                Stepper("Max total runs: \(job.settings.maxTotalRuns)",
                        value: $job.settings.maxTotalRuns, in: 1...100_000, step: 10)
                Stepper("Max wall-clock: \(Int(job.settings.maxWallClockHours)) h",
                        value: $job.settings.maxWallClockHours, in: 1...2000, step: 12)
            }

            Section("Status") {
                LabeledContent("State") { Text(job.state.label).foregroundStyle(job.state.color) }
                LabeledContent("Runs so far") { Text("\(job.runCount)") }
                LabeledContent("Consecutive nudges") { Text("\(job.consecutiveNudges)") }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 600)
        .onChange(of: job.settings) { _, _ in manager.persist() }
    }
}
