import Foundation
import UserNotifications

/// What the notification extension does with an alert that came in. It is here so that it can be tested.
enum AlertDelivery {
    /// The alert with its general text and nothing else. A sender can put any keys and buttons into it, so none of them stay.
    static func stripped(_ content: UNNotificationContent) -> UNMutableNotificationContent {
        let plain = content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        plain.userInfo = [:]
        plain.categoryIdentifier = ""
        return plain
    }

    /// The alert with its own text, and with buttons only when the app can check later that they came from here.
    /// Nil when it does not open.
    static func opened(_ content: UNNotificationContent, vault: any NotifyVault) -> UNNotificationContent? {
        guard let apex = content.userInfo["apex"], JSONSerialization.isValidJSONObject(apex),
              let data = try? JSONSerialization.data(withJSONObject: apex), let sealed = try? JSONValue(parsing: data),
              let setup = try? vault.load(), let text = AlertText(sealed, setup: setup) else { return nil }
        let result = stripped(content)
        result.title = text.title
        result.subtitle = text.subtitle
        result.body = text.body.escapingPercent
        // The name the PC gives the group too, so an alert that did not open and one that ends another stay with their chat.
        if let chat = text.info["chatId"]?.string { result.threadIdentifier = PushSeal.chatReference(chat) }
        if let key = setup.proofKey {
            result.categoryIdentifier = text.category?.rawValue ?? ""
            result.userInfo = VerifiedAlert.userInfo(text.info, text.category, key: key)
        }
        return result
    }
}
