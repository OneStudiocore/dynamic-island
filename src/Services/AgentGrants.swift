import Foundation

/// 本会话内“始终允许某一类 Agent 操作”的授权表。
///
/// 刻意不持久化：用户说的是“本段会话”，App 重启后所有自动授权清空，
/// 避免一次勾选变成永久免确认。删除、shell、文件整理分别授权，不搞一个总开关。
@MainActor
final class AgentGrantStore: ObservableObject {
    static let shared = AgentGrantStore()

    @Published private(set) var grantedCategories: Set<String> = []

    private init() {}

    func isGranted(_ category: String) -> Bool {
        grantedCategories.contains(category)
    }

    func grant(_ category: String) {
        guard category != "read", category != "interactive" else { return }
        grantedCategories.insert(category)
    }

    func revoke(_ category: String) {
        grantedCategories.remove(category)
    }

    func revokeAll() {
        grantedCategories.removeAll()
    }

    var grantedList: [String] {
        Array(grantedCategories).sorted()
    }
}
