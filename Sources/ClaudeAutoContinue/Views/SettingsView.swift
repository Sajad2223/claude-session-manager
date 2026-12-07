import SwiftUI

/// Global settings pane (the macOS Settings window).
struct SettingsView: View {
    @EnvironmentObject var manager: JobManager

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle("Show notifications", isOn: binding(\.notificationsEnabled))
                Toggle("Play sound", isOn: binding(\.soundEnabled))
                    .disabled(!manager.globalSettings.notificationsEnabled)
                if !Notifier.available {
                    Label("Notifications require the packaged .app (run build_app.sh). They're disabled when run via `swift run`.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("On completion of any job") {
                TextField("Optional shell command", text: binding(\.completionShellCommand),
                          prompt: Text("e.g. say \"Claude finished\""))
                    .textFieldStyle(.roundedBorder)
                Text("Runs via `zsh -lc`. Env vars: CLAUDE_AC_SESSION, CLAUDE_AC_CWD, CLAUDE_AC_PROJECT.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text("This app does not bypass Anthropic's usage limits. It waits for the limit window to reset and then resumes your conversation. Per-job settings (resume prompt, nudge cap, skip-permissions, safety caps) live on each watch job.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 360)
        .onChange(of: manager.globalSettings) { _, _ in manager.persist() }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<GlobalSettings, T>) -> Binding<T> {
        Binding(
            get: { manager.globalSettings[keyPath: keyPath] },
            set: { manager.globalSettings[keyPath: keyPath] = $0 }
        )
    }
}
