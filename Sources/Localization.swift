import Foundation

enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case traditional = "zh-Hant", cantoneseTraditional = "yue-Hant"
    case simplified = "zh-Hans", cantoneseSimplified = "yue-Hans", english = "en"
    case japanese = "ja", french = "fr", thai = "th", hindi = "hi"
    case korean = "ko", vietnamese = "vi", malay = "ms", indonesian = "id"
    case spanish = "es", portuguese = "pt", german = "de", italian = "it", dutch = "nl"
    case russian = "ru", ukrainian = "uk", polish = "pl", turkish = "tr", greek = "el"
    case finnish = "fi", swedish = "sv", arabic = "ar", hebrew = "he", bengali = "bn", tamil = "ta", urdu = "ur"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .traditional: return "繁體中文"
        case .cantoneseTraditional: return "繁體粵語中文"
        case .simplified: return "简体中文"
        case .cantoneseSimplified: return "简体粤语中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .french: return "Français"
        case .thai: return "ไทย"
        case .hindi: return "हिन्दी"
        case .korean: return "한국어"
        case .vietnamese: return "Tiếng Việt"
        case .malay: return "Bahasa Melayu"
        case .indonesian: return "Bahasa Indonesia"
        case .spanish: return "Español"
        case .portuguese: return "Português"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        case .dutch: return "Nederlands"
        case .russian: return "Русский"
        case .ukrainian: return "Українська"
        case .polish: return "Polski"
        case .turkish: return "Türkçe"
        case .greek: return "Ελληνικά"
        case .finnish: return "Suomi"
        case .swedish: return "Svenska"
        case .arabic: return "العربية"
        case .hebrew: return "עברית"
        case .bengali: return "বাংলা"
        case .tamil: return "தமிழ்"
        case .urdu: return "اردو"
        }
    }
    var short: String {
        switch self {
        case .traditional: return "繁"
        case .cantoneseTraditional: return "粵"
        case .simplified: return "简"
        case .cantoneseSimplified: return "粤"
        case .english: return "EN"
        case .japanese: return "日"
        case .french: return "FR"
        case .thai: return "ไทย"
        case .hindi: return "हिं"
        default: return rawValue.uppercased()
        }
    }
    var fontName: String {
        switch self {
        case .japanese: return "Hiragino Sans"
        case .thai: return "Thonburi"
        case .hindi: return "Kohinoor Devanagari"
        case .bengali: return "Kohinoor Bangla"
        case .tamil: return "Tamil Sangam MN"
        case .arabic, .urdu: return "Geeza Pro"
        case .hebrew: return "Arial Hebrew"
        case .korean: return "Apple SD Gothic Neo"
        case .simplified, .cantoneseSimplified: return "Songti SC"
        case .traditional, .cantoneseTraditional: return "Songti TC"
        default: return "Verdana"
        }
    }
    var isRTL: Bool { [.arabic, .hebrew, .urdu].contains(self) }
}

enum MartianProfile: String, CaseIterable, Identifiable {
    case traditional, cantoneseTraditional, simplified, cantoneseSimplified
    var id: String { rawValue }
    var language: InterfaceLanguage {
        switch self { case .traditional: return .traditional; case .cantoneseTraditional: return .cantoneseTraditional; case .simplified: return .simplified; case .cantoneseSimplified: return .cantoneseSimplified }
    }
    var name: String {
        switch self { case .traditional: return "繁體火星文"; case .cantoneseTraditional: return "繁體粵語火星文"; case .simplified: return "简体火星文"; case .cantoneseSimplified: return "简体粤语火星文" }
    }
    static func decorate(_ value: String) -> String {
        value.replacingOccurrences(of: "拾光", with: "拾洸").replacingOccurrences(of: "相片", with: "葙魸").replacingOccurrences(of: "影片", with: "影魸").replacingOccurrences(of: "照片", with: "照魸").replacingOccurrences(of: "搵返", with: "揾返").replacingOccurrences(of: "搜尋", with: "蒐尋").replacingOccurrences(of: "搜索", with: "蒐索").replacingOccurrences(of: "檔案", with: "檔桉").replacingOccurrences(of: "文件", with: "呅件").replacingOccurrences(of: "紀錄", with: "汜錄").replacingOccurrences(of: "记录", with: "汜录").replacingOccurrences(of: "恢復", with: "徊復").replacingOccurrences(of: "恢复", with: "徊複")
    }
}

enum I18n {
    typealias Table = [String: [String: String]]
    static let table: Table = {
        guard let url = Bundle.main.url(forResource: "messages", withExtension: "json", subdirectory: "Localizations"),
              let data = try? Data(contentsOf: url), let result = try? JSONDecoder().decode(Table.self, from: data) else { return [:] }
        return result
    }()
    static func text(_ key: String, language: InterfaceLanguage, table: Table = table) -> String {
        guard let values = table[key] else { return key }
        if let exact = values[language.rawValue] { return exact }
        if language == .simplified || language == .cantoneseSimplified {
            let base = values[language == .simplified ? "zh-Hant" : "yue-Hant"] ?? values["zh-Hant"] ?? values["en"] ?? key
            let result = base.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? base
            return language == .simplified ? result.replacingOccurrences(of: "硬碟", with: "硬盘").replacingOccurrences(of: "档案", with: "文件") : result
        }
        return values["en"] ?? values["zh-Hant"] ?? key
    }
}
