import AppKit
import AssistantCore
import UserNotifications

/// Mac notifications for alerts. Nothing here runs unless the user turned alerts on, and the permission prompt comes only from that click.
final class SystemNotifier: NSObject, AlertNotifier, UNUserNotificationCenterDelegate {
    var onOpen: @MainActor (String?) -> Void = { _ in }

    /// UNUserNotificationCenter crashes outside an app bundle (swift test, a bare binary), so even asking for it is guarded.
    var available: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    func start() {
        if available { UNUserNotificationCenter.current().delegate = self }
    }

    func requestPermission() async -> Bool {
        guard available else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    /// Reads the live macOS setting each time: the user may have switched Sabai off in System Settings since.
    func post(_ text: String) async { await post(text, taskID: nil) }

    func post(_ text: String, taskID: String) async { await post(text, taskID: Optional(taskID)) }

    private func post(_ text: String, taskID: String?) async {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Sabai"
        content.body = text
        if let taskID { content.userInfo = ["task": taskID] }
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Sabai is often the front app when a check runs: without this the banner would not show.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let task = response.notification.request.content.userInfo["task"] as? String
        await MainActor.run { onOpen(task) }
    }
}
