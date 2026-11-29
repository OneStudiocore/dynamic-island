import Foundation
import UserNotifications

/// 审批单有更新时给一条系统通知，别让用户非盯着岛看不可
enum NotifyService {
    private static var askedOnce = false

    static func approvalPending(count: Int, reason: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                guard !askedOnce else { return }
                askedOnce = true
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { post(count: count, reason: reason) }
                }
            case .authorized, .provisional:
                post(count: count, reason: reason)
            default:
                break
            }
        }
    }

    private static func post(count: Int, reason: String) {
        let content = UNMutableNotificationContent()
        content.title = "有 \(count) 步操作等你点头"
        content.body = reason.isEmpty ? "点开灵动岛，回「批准」就会照做。" : reason
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
