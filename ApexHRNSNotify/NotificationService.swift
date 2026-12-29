import Foundation
import UserNotifications

/// Opens the sealed part of a notification on the phone and writes its text. Apple and the relay only ever
/// saw the general one, which stays when anything at all is wrong, without buttons.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest, withContentHandler deliver: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return deliver(request.content) }
        let text = Self.text(of: request.content)
        // Only what was sealed may choose buttons or say what they are about.
        content.categoryIdentifier = text?.category?.rawValue ?? ""
        content.userInfo = text?.userInfo ?? [:]
        if let text {
            content.title = text.title
            content.subtitle = text.subtitle
            content.body = text.body.escapingPercent
            if let chat = text.info["chatId"]?.string { content.threadIdentifier = chat }
        }
        deliver(content)
    }

    private static func text(of content: UNNotificationContent) -> AlertText? {
        guard let apex = content.userInfo["apex"], JSONSerialization.isValidJSONObject(apex),
              let data = try? JSONSerialization.data(withJSONObject: apex), let sealed = try? JSONValue(parsing: data),
              let setup = try? SharedKeychainVault().load() else { return nil }
        return AlertText(sealed, setup: setup)
    }
}
