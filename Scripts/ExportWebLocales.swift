import Foundation
@main enum ExportWebLocales {
    static func main() throws {
        let args = CommandLine.arguments
        var table = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let extra = try JSONDecoder().decode(I18n.Table.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        for (key, value) in extra { table[key] = value }
        var output: I18n.Table = [:]
        for key in table.keys {
            output[key] = Dictionary(uniqueKeysWithValues: InterfaceLanguage.allCases.map { ($0.rawValue, I18n.text(key, language: $0, table: table)) })
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(output).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
    }
}
