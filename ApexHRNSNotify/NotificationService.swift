import Foundation
import UserNotifications

/// Opens the sealed part of a notification on the phone and writes its text. Apple and the relay only ever
/// saw the general one, which stays when anything at all is wrong, without buttons.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    /// What to deliver when time runs out, and to whom. Gone once something was delivered.
    private var waiting: (plain: UNNotificationContent, deliver: (UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler deliver: @escaping (UNNotificationContent) -> Void) {
        let plain = AlertDelivery.stripped(request.content)
        lock.withLock { waiting = (plain, deliver) }
        finish(AlertDelivery.opened(request.content, vault: SharedKeychainVault()))
    }

    /// Without this iOS would show what came in, with whatever keys and buttons a sender put there.
    override func serviceExtensionTimeWillExpire() { finish(nil) }

    private func finish(_ content: UNNotificationContent?) {
        let last = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        guard let last else { return }
        last.deliver(content ?? last.plain)
    }
}
