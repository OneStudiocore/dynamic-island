import Foundation

// MARK: - 激活：把向导里选的「地区 / 语言」真的写进灵动岛

/// 向导收尾时调用一次：
/// - 地区 → 温度单位、默认城市（换地区才换城市，不覆盖用户自己设的）
/// - 语言 → 日期 / 时间的书写语言、12/24 小时制、AI 回答语言
/// 结果全部存进 UserDefaults，下次开机直接生效。
enum RegionKit {

    private static let zh = Locale(identifier: "zh_CN")

    private static let enUS = Locale(identifier: "en_US")
    private static let jaJP = Locale(identifier: "ja_JP")

    /// 某个语言下的「地区名 → 代码」表（重名取先出现的一个，按代码排序保证稳定）
    static func regionTable(_ loc: Locale) -> [String: String] {
        var m: [String: String] = [:]
        for code in Locale.Region.isoRegions.map({ $0.identifier }).sorted() {
            guard let name = loc.localizedString(forRegionCode: code), !name.isEmpty else { continue }
            if m[name] == nil { m[name] = code }
        }
        return m
    }

    /// 某个语言下的「语言名 → 代码」表
    static func languageTable(_ loc: Locale) -> [String: String] {
        var m: [String: String] = [:]
        for code in Locale.LanguageCode.isoLanguageCodes.map({ $0.identifier }).sorted() {
            guard let name = loc.localizedString(forLanguageCode: code),
                  !name.isEmpty, name != code else { continue }
            if m[name] == nil { m[name] = code }
        }
        return m
    }

    static let regionTable: [String: String] = regionTable(zh)
    static let languageTable: [String: String] = languageTable(zh)
    static let enRegionTable: [String: String] = regionTable(enUS)
    static let enLanguageTable: [String: String] = languageTable(enUS)
    static let jaRegionTable: [String: String] = regionTable(jaJP)
    static let jaLanguageTable: [String: String] = languageTable(jaJP)

    /// 向导列表按当前界面语言显示（激活之前，用的是上一次激活的语言）
    static var displayLocale: Locale {
        switch L10n.lang {
        case "en": return enUS
        case "ja": return jaJP
        default: return zh
        }
    }

    @MainActor private static var nameCache: (lang: String, regions: [String], languages: [String])?

    /// 当前语言下的国家与地区 / 语言清单（按当前语言排序规则排）
    @MainActor static func displayNames() -> (regions: [String], languages: [String]) {
        let lang = L10n.lang
        if let c = nameCache, c.lang == lang { return (c.regions, c.languages) }
        let loc = displayLocale
        var rs = Set<String>(), ls = Set<String>()
        for code in Locale.Region.isoRegions.map({ $0.identifier }) {
            if let n = loc.localizedString(forRegionCode: code), !n.isEmpty { rs.insert(n) }
        }
        for code in Locale.LanguageCode.isoLanguageCodes.map({ $0.identifier }) {
            if let n = loc.localizedString(forLanguageCode: code), !n.isEmpty, n != code { ls.insert(n) }
        }
        var r = rs.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var l = ls.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        // 自己的地区与语言永远排第一：中国大陆、简体中文（中文）
        if let cn = loc.localizedString(forRegionCode: "CN"), let i = r.firstIndex(of: cn) {
            r.insert(r.remove(at: i), at: 0)
        }
        let lmap = languageTable(loc)
        if let i = l.firstIndex(where: { lmap[$0]?.hasPrefix("zh") == true }) {
            l.insert(l.remove(at: i), at: 0)
        }

        nameCache = (lang, r, l)
        return (r, l)
    }

    /// 存盘里可能是中文 / 英文 / 日文的地区名，统一换成当前语言的显示名
    static func regionDisplayName(_ name: String) -> String {
        displayLocale.localizedString(forRegionCode: regionCode(name)) ?? name
    }

    static func languageDisplayName(_ name: String) -> String {
        displayLocale.localizedString(forLanguageCode: languageCode(name)) ?? name
    }

    /// 官方还在用华氏度的地区（美国、利比里亚、缅甸，以及几个美国属地）
    static let fahrenheitRegions: Set<String> = [
        "US", "LR", "MM", "BS", "BZ", "KY", "PW", "FM", "MH"
    ]

    /// 换地区时顺带换掉天气城市（只收常见地区；没收录就保留用户当前的城市）
    static let cities: [String: (name: String, lat: Double, lon: Double)] = [
        "CN": ("沈阳", 41.80, 123.43),
        "US": ("纽约", 40.71, -74.01),
        "JP": ("东京", 35.68, 139.69),
        "KR": ("首尔", 37.57, 126.98),
        "GB": ("伦敦", 51.51, -0.13),
        "FR": ("巴黎", 48.86, 2.35),
        "DE": ("柏林", 52.52, 13.40),
        "RU": ("莫斯科", 55.75, 37.62),
        "ES": ("马德里", 40.42, -3.70),
        "IT": ("罗马", 41.90, 12.50),
        "CA": ("渥太华", 45.42, -75.70),
        "AU": ("悉尼", -33.87, 151.21),
        "BR": ("圣保罗", -23.55, -46.63),
        "IN": ("新德里", 28.61, 77.21),
        "SG": ("新加坡", 1.35, 103.82),
        "TH": ("曼谷", 13.76, 100.50),
        "AE": ("迪拜", 25.20, 55.27),
        "HK": ("香港", 22.32, 114.17),
        "TW": ("台北", 25.03, 121.57),
        "MO": ("澳门", 22.20, 113.54),
        "NZ": ("奥克兰", -36.85, 174.76),
        "MX": ("墨西哥城", 19.43, -99.13),
        "EG": ("开罗", 30.04, 31.24),
        "ZA": ("约翰内斯堡", -26.20, 28.05)
    ]

    /// 也认英文名、日文名与原始代码：中国大陆 / China / 中国 / CN 都进同一个地区
    static func regionCode(_ name: String) -> String {
        if let c = regionTable[name] ?? enRegionTable[name] ?? jaRegionTable[name] { return c }
        if Locale.Region.isoRegions.map({ $0.identifier }).contains(name) { return name }
        let loc = displayLocale
        for code in Locale.Region.isoRegions.map({ $0.identifier }).sorted()
        where (loc.localizedString(forRegionCode: code) ?? "") == name { return code }
        return "CN"
    }

    static func languageCode(_ name: String) -> String {
        if let c = languageTable[name] ?? enLanguageTable[name] ?? jaLanguageTable[name] { return c }
        if Locale.LanguageCode.isoLanguageCodes.map({ $0.identifier }).contains(name) { return name }
        let loc = displayLocale
        for code in Locale.LanguageCode.isoLanguageCodes.map({ $0.identifier }).sorted()
        where (loc.localizedString(forLanguageCode: code) ?? "") == name { return code }
        return "zh"
    }
    static func usesFahrenheit(_ regionCode: String) -> Bool { fahrenheitRegions.contains(regionCode) }

    /// 12/24 小时制跟着语言走（英/韩等 12 小时，中日俄等 24 小时）
    static func uses12Hour(_ locale: Locale) -> Bool {
        guard let t = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) else { return false }
        return !t.contains("H")
    }

    /// 把一句话读写进灵动岛，返回「中国大陆 · 中文 · °C · 沈阳」这样的确认文案
    @MainActor
    @discardableResult
    static func activate(region: String, language: String, island: IslandModel) -> String {
        let rc = regionCode(region)
        let lc = languageCode(language)
        let oldRegion = island.regionCode

        island.regionCode = rc
        island.languageCode = lc
        island.temperatureUnit = usesFahrenheit(rc) ? 1 : 0
        island.use24Hour = !uses12Hour(Locale(identifier: "\(lc)_\(rc)"))

        // 真换了地区，才把城市挪过去（同地区不动用户自己设的城市）
        var cityLine = ""
        if rc != oldRegion, let c = cities[rc] {
            island.weatherCity = c.name
            island.weatherLat = c.lat
            island.weatherLon = c.lon
            island.refreshWeather()
            cityLine = " · \(c.name)"
        }

        island.saveSettings()
        L10n.reload()
        UserDefaults.standard.set(region, forKey: "welcome.region")
        UserDefaults.standard.set(language, forKey: "welcome.lang")
        UserDefaults.standard.set(rc, forKey: "locale.region")
        UserDefaults.standard.set(lc, forKey: "locale.lang")

        return "\(region) · \(language) · \(island.temperatureUnit == 0 ? "°C" : "°F")\(cityLine)"
    }

    /// 命令行/自测入口：`--apply-locale=美国,English`
    @MainActor
    static func applyFromCommandLine(_ raw: String, island: IslandModel) {
        let parts = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { print("用法：--apply-locale=美国,English"); return }
        let line = activate(region: parts[0], language: parts[1], island: island)
        print("已激活：\(line)")
    }
}
