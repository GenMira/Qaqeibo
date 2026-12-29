import Foundation

struct AutoLabelRule: Identifiable, Codable, Equatable {
    let id: UUID
    var type: TransactionType
    var keyword: String
    var label: String

    init(id: UUID = UUID(), type: TransactionType, keyword: String, label: String) throws {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw AutoLabelRuleError.emptyKeyword }
        guard type.assignableLabels.contains(label) else { throw AutoLabelRuleError.invalidLabel }
        self.id = id
        self.type = type
        self.keyword = keyword
        self.label = label
    }

    static func normalize(_ value: String) -> String {
        let compatible = value.precomposedStringWithCompatibilityMapping
        let hiragana = compatible.applyingTransform(.hiraganaToKatakana, reverse: true) ?? compatible
        return hiragana.lowercased().precomposedStringWithCanonicalMapping
    }

    var normalizedKeyword: String { Self.normalize(keyword) }

    func matches(memo: String, type: TransactionType) -> Bool {
        self.type == type && Self.normalize(memo).contains(normalizedKeyword)
    }

    static func firstMatch(for memo: String, type: TransactionType, in rules: [Self]) -> Self? {
        rules.first { $0.matches(memo: memo, type: type) }
    }

    static func encode(_ rules: [Self]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(rules)
    }

    static func decode(_ data: Data) throws -> [Self] {
        guard let rules = try? JSONDecoder().decode([Self].self, from: data) else {
            throw AutoLabelRuleError.invalidFile
        }
        return try validate(rules)
    }

    static func validate(_ rules: [Self]) throws -> [Self] {
        var keywords: [TransactionType: Set<String>] = [:]
        var ids: Set<UUID> = []
        return try rules.map { rule in
            let validated = try Self(id: rule.id, type: rule.type, keyword: rule.keyword, label: rule.label)
            guard keywords[validated.type, default: []].insert(validated.normalizedKeyword).inserted else {
                throw AutoLabelRuleError.duplicateKeyword
            }
            guard ids.insert(validated.id).inserted else { throw AutoLabelRuleError.invalidFile }
            return validated
        }
    }

    static var defaultPresets: [Self] {
        let presets = [
            ("ローソン", "飲食品購入費"),
            ("セブン-イレブン", "飲食品購入費"),
            ("SEVEN-ELEVEN", "飲食品購入費"),
            ("ファミリーマート", "飲食品購入費"),
            ("NewDays", "飲食品購入費"),
            ("Amazon", "雑貨費"),
            ("ダイソー", "雑貨費"),
            ("キャンドゥ", "雑貨費"),
            ("マツモトキヨシ", "雑貨費"),
            ("MUJIRUSHIRYOHIN", "雑貨費"),
            ("松屋", "外食費"),
            ("マクドナルド", "外食費"),
            ("MCDONALDS", "外食費"),
            ("SAIZERIYA", "外食費"),
            ("AEON", "食材購入費"),
            ("Google", "有料サービス")
        ]
        return presets.map { keyword, label in
            try! Self(type: .expense, keyword: keyword, label: label)
        }
    }
}

enum AutoLabelRuleError: LocalizedError {
    case emptyKeyword, invalidLabel, duplicateKeyword, invalidFile

    var errorDescription: String? {
        switch self {
        case .emptyKeyword: "キーワードを入力してください。"
        case .invalidLabel: "収支区分に対応する有効なラベルを選んでください。"
        case .duplicateKeyword: "同じ収支区分に同じキーワードのルールが既にあります。"
        case .invalidFile: "自動ラベル設定ファイルの形式が正しくありません。"
        }
    }
}
