import Foundation
import UserNotifications

/// 审批单有更新时给一条系统通知，别让用户非盯着岛看不可
enum NotifyService {
    private static var askedOnce = false

    static func approvalPending(count: Int, reason: String) {
        requestAuthorizationAndPost {
            postApproval(count: count, reason: reason)
        }
    }

    static func agentQuestion(_ question: String) {
        requestAuthorizationAndPost {
            let content = UNMutableNotificationContent()
            content.title = "灵动岛 AI 想先问你"
            content.body = question.isEmpty ? "点开灵动岛回答它的问题。" : String(question.prefix(120))
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString,
                                                content: content,
                                                trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    private static func requestAuthorizationAndPost(_ work: @escaping () -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                guard !askedOnce else { return }
                askedOnce = true
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { work() }
                }
            case .authorized, .provisional:
                work()
            default:
                break
            }
        }
    }

    private static func postApproval(count: Int, reason: String) {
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
