import Foundation
import UserNotifications

/// Thin wrapper over UserNotifications.
///
/// IMPORTANT: UNUserNotificationCenter requires a real app bundle (a bundle identifier).
/// When the app is launched as a bare SwiftPM binary via `swift run`, there is no
/// bundle, so we degrade gracefully and just log — notifications light up once you run
/// the packaged .app produced by build_app.sh. Everything else still works.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// True only when we're running inside a bundle that can post notifications.
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    private var authorized = false

    func bootstrap() {
        guard Self.available else {
            NSLog("[ClaudeAutoContinue] No bundle id — notifications disabled (run the .app for notifications).")
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in self?.authorized = granted }
        }
    }

    /// Post a notification, honoring the global enable/sound toggles.
    func post(title: String, body: String, settings: GlobalSettings) {
        guard settings.notificationsEnabled, Self.available else {
            NSLog("[ClaudeAutoContinue] (notify) \(title) — \(body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if settings.soundEnabled { content.sound = .default }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // Show banners even though we're an accessory/foreground app.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
