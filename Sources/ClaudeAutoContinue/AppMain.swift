import SwiftUI
import AppKit

@main
struct ClaudeAutoContinueApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var manager = JobManager.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(manager)
        } label: {
            // The label observes the manager directly so the badge tracks overall state.
            StatusIcon(manager: manager)
        }
        .menuBarExtraStyle(.window)   // window style → richer dropdown (lists, buttons)

        Window("Pick a Chat to Watch", id: WindowID.picker) {
            ChatPickerView().environmentObject(manager)
        }
        .defaultSize(width: 720, height: 520)

        WindowGroup("Watch Job", id: WindowID.jobSettings, for: UUID.self) { $jobID in
            JobSettingsView(jobID: jobID).environmentObject(manager)
        }
        .defaultSize(width: 560, height: 640)

        WindowGroup("Job Log", id: WindowID.log, for: UUID.self) { $jobID in
            JobLogView(jobID: jobID).environmentObject(manager)
        }
        .defaultSize(width: 680, height: 560)

        Settings {
            SettingsView().environmentObject(manager)
        }
    }
}

enum WindowID {
    static let picker = "picker"
    static let jobSettings = "jobSettings"
    static let log = "log"
}

/// Hides the dock icon (no Info.plist needed) and wires up notifications + persistence.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Verification aid: `CAC_SELFTEST=1 swift run` prints classify/parse results and exits.
        if SelfTest.runIfRequested() { exit(0) }

        // Menu-bar-only: no dock icon, even when launched via `swift run`.
        NSApp.setActivationPolicy(.accessory)
        Notifier.shared.bootstrap()
        JobManager.shared.bootstrap()
    }
}

/// The menu-bar glyph. Observes the manager so it updates as jobs change state.
struct StatusIcon: View {
    @ObservedObject var manager: JobManager
    var body: some View {
        Image(systemName: manager.overallSymbol)
    }
}

/// Bring the app forward and open a window (accessory apps don't focus automatically).
@MainActor
func openWindowActivating(_ open: () -> Void) {
    NSApp.activate(ignoringOtherApps: true)
    open()
}
