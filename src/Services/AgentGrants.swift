import Foundation

/// 本会话内“始终允许某一类 Agent 操作”的授权表。
///
/// 低风险的打开应用 / 连续界面操控在本次运行内默认放行，并写审计；
/// 删除、shell、文件整理、覆盖写入等高风险类别仍逐次询问。
/// 用户手动撤销后，本次运行不再自动放行；App 重启会恢复默认低风险策略。
@MainActor
final class AgentGrantStore: ObservableObject {
    static let shared = AgentGrantStore()

    /// 可连续执行、但仍保留审计和敏感节点人工接管的低风险类别。
    static let automaticCategories: Set<String> = [
        "app.open",
        "gui.control"
    ]

    @Published private(set) var grantedCategories: Set<String> = automaticCategories

    /// 用户在审批卡上明确勾选“本会话始终允许”的类别，用于区分审计来源。
    private(set) var explicitlyGrantedCategories: Set<String> = []

    private init() {}

    func isGranted(_ category: String) -> Bool {
        grantedCategories.contains(category)
    }

    func isExplicitlyGranted(_ category: String) -> Bool {
        explicitlyGrantedCategories.contains(category)
    }

    func grant(_ category: String) {
        guard category != "read", category != "interactive", category != "file.search" else { return }
        explicitlyGrantedCategories.insert(category)
        grantedCategories.insert(category)
    }

    func revoke(_ category: String) {
        explicitlyGrantedCategories.remove(category)
        grantedCategories.remove(category)
    }

    func revokeAll() {
        explicitlyGrantedCategories.removeAll()
        grantedCategories.removeAll()
    }

    var grantedList: [String] {
        Array(grantedCategories).sorted()
    }
}
