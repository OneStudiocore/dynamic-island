import Foundation

/// 上下文占用换算：把「真正要发给模型的文本」折成 token，再算百分比。
///
/// 以前是一刀切 `字数 / 1.5`，对中文勉强能用，但代码、英文、JSON 会被虚高
/// 两倍多；而且只数界面上显示的那几行字，没算系统提示、目录树、工具观测结果，
/// 于是控制台里出现过「一条消息 1%、两条消息 2%」这种明显不对的数字。
enum ContextMeter {

    /// 中日韩字符 + 全角标点约 1.5 字符 / token，拉丁字母、数字、符号约 4 字符 / token，
    /// 空白不计数。换行也算分隔，忽略掉不会影响量级。
    static func tokens(in text: String) -> Double {
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF,      // CJK 统一汉字
                 0x3400...0x4DBF,      // 扩展 A
                 0x3000...0x303F,      // CJK 标点
                 0xFF00...0xFFEF,      // 全角符号
                 0xF900...0xFAFF,      // 兼容汉字
                 0x20000...0x2FA1F:    // 扩展 B 起
                cjk += 1
            case 0x09, 0x0A, 0x0D, 0x20:
                continue
            default:
                other += 1
            }
        }
        return Double(cjk) / 1.5 + Double(other) / 4.0
    }

    static func tokens(in texts: [String]) -> Double {
        texts.reduce(0) { $0 + tokens(in: $1) }
    }

    /// tokens 占窗口的百分比，四舍五入到整数，夹在 0…100
    static func percent(tokens: Double, limit: Double) -> Int {
        guard limit > 0, tokens > 0 else { return 0 }
        return max(0, min(100, Int((tokens / limit * 100).rounded())))
    }
}
