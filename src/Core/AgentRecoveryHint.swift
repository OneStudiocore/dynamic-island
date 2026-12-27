import Foundation

/// 根据一次工具调用的返回，给 Agent 下一轮注入“具体怎么恢复”的指令。
///
/// 背景：自训小模型在工具报错或返回空候选时，容易无视错误反复发同一个调用，
/// 表现为“一直在弹英文串 / 死循环”。这里只对高置信的错误签名给确定性建议，
/// 匹配不到就返回 nil，交由通用续写提示处理，避免误判正常结果。
///
/// 纯字符串逻辑、不依赖 AppKit，便于离线单测。
enum AgentRecoveryHint {
    /// - Parameters:
    ///   - tool: 本轮执行的工具名。
    ///   - result: 工具返回给模型的文本（错误也通常被包成字符串）。
    /// - Returns: 需要追加到下一轮的恢复指令；无需特殊处理时为 nil。
    static func hint(tool: String, result: String) -> String? {
        let text = result

        // 1. 权限类：重试无意义，必须等人在系统设置里授权。
        if text.contains("辅助功能权限") || text.contains("Accessibility permission") {
            return """
            系统缺少「辅助功能」权限，任何鼠标键盘/控件操作都不会生效。\
            不要重复调用同一操作；用一句话告诉用户需要到 系统设置 → 隐私与安全性 → 辅助功能 中允许灵动岛，\
            授权后再让我继续。
            """
        }
        if text.contains("屏幕录制权限") || text.contains("屏幕录制授权") {
            return """
            系统缺少「屏幕录制」权限，无法回读屏幕。不要反复截图；\
            提示用户到 系统设置 → 隐私与安全性 → 屏幕录制 允许灵动岛后重试。
            """
        }

        // 2. 网页 DOM 点击链路。
        if text.contains("允许从 Apple 事件执行 JavaScript") {
            return """
            Safari 未允许 Apple 事件执行 JavaScript，网页点击无法进行。\
            不要重复点击；引导用户在 Safari「设置 → 高级」显示开发菜单，\
            再在「开发」里勾选「允许从 Apple 事件执行 JavaScript」，完成后重试。
            """
        }
        if text.contains("Safari 没有打开的窗口") || text.contains("NO_WINDOW") {
            return """
            Safari 当前没有打开的窗口。下一步先打开/激活 Safari 并导航到目标网址，\
            等页面加载后再查找元素；不要继续在空窗口上点击。
            """
        }
        if tool == "local.web_click",
           text.contains("没找到写着") || text.contains("NOT_FOUND") || text.contains("near=") {
            return """
            当前页面没有匹配该文字的可点元素。不要用完全相同的文字再点一次；\
            先滚动页面、展开菜单，或改用截图/候选控件确认实际文案，\
            也可以用更短的关键词重试一次。若仍找不到，换一种导航方式（地址栏/搜索）。
            """
        }

        // 3. 坐标/参数类：纠正格式，禁止原样重发。
        if text.contains("坐标不合法") || text.contains("超出范围") || text.contains("invalidCoordinate") {
            return """
            坐标格式不对。请重新观察屏幕，使用 0...1 的归一化坐标（或 0...999 整数刻度），\
            不要使用像素大数；修正后只调用一次，不要原样重发错误坐标。
            """
        }
        if text.contains("参数不合法") || text.contains("未知鼠标动作") || text.contains("未知键盘动作") {
            return "工具参数不被支持。请按工具定义修正 action/按键名后再调用；不要重复同样的错误参数。"
        }

        // 4. 空候选：AX 读不到控件时改走坐标/截图，而不是反复查候选。
        if tool == "local.gui_candidates", text.contains("候选控件：无") {
            return """
            当前界面读不到可访问性控件。下一步直接截图，依据画面用归一化坐标点击，\
            或先点击目标窗口/Dock 图标把它激活到前台；不要连续重复查询候选清单。
            """
        }

        // 5. 事件投递/超时类：允许一次“激活目标应用后”的重试，仍失败就停下说明。
        if text.contains("系统输入事件创建失败") || text.contains("eventFailed")
            || text.contains("(-1712)") || text.contains("AppleEvent 已超时") {
            return """
            输入事件没有成功送达，可能是目标应用无响应或不在前台。\
            可先激活目标窗口/应用再重试一次；若仍失败，停止自动操作并向用户说明是哪一步、哪个应用无响应。
            """
        }

        return nil
    }
}
