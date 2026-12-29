import Foundation

enum TransactionType: String, CaseIterable, Identifiable, Codable {
    case income, expense
    static let unclassifiedLabel = "未登録"

    var id: Self { self }
    var title: String { self == .income ? "収入" : "支出" }
    var memoTitle: String { self == .income ? "収入元" : "用途" }

    var labels: [String] {
        let categories: [String] = switch self {
        case .income: ["給与", "奨学金", "支払受取", "その他"]
        case .expense: ["食材購入費", "会食費", "外食費", "飲食品購入費", "生活費", "雑貨費", "交友費", "有料サービス", "その他"]
        }
        return categories + [Self.unclassifiedLabel]
    }

    var assignableLabels: [String] { labels.filter { $0 != Self.unclassifiedLabel } }
}

struct LedgerMonth: Hashable {
    let year: Int
    let month: Int

    var title: String { "\(year)年\(month)月" }

    func offset(by months: Int) -> Self? {
        let index = (year - 1) * 12 + month - 1 + months
        guard (0..<(9999 * 12)).contains(index) else { return nil }
        return Self(year: index / 12 + 1, month: index % 12 + 1)
    }
}

struct LedgerDate: Comparable, Hashable {
    let iso8601: String
    let month: LedgerMonth

    init?(_ value: String) {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].utf8.count == 4,
              parts[1].utf8.count == 2, parts[2].utf8.count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), day > 0 else { return nil }

        let leapYear = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let daysPerMonth = [31, leapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= daysPerMonth[month - 1] else { return nil }
        iso8601 = value
        self.month = LedgerMonth(year: year, month: month)
    }

    var heading: String {
        let day = Int(iso8601.suffix(2))!
        let offsets = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let year = month.month < 3 ? month.year - 1 : month.year
        let weekday = (year + year / 4 - year / 100 + year / 400 + offsets[month.month - 1] + day) % 7
        return "\(month.month)月\(day)日 (\(["日", "月", "火", "水", "木", "金", "土"][weekday]))"
    }

    static var today: Self {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: .now)
        return Self(String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!))!
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.iso8601 < rhs.iso8601 }
}

struct Transaction: Identifiable, Equatable {
    let id: UUID
    let date: LedgerDate
    let type: TransactionType
    let label: String
    let memo: String
    let amount: Int64
    var origin: ImportOrigin?
    var isDeleted: Bool

    init(id: UUID = UUID(), date: LedgerDate, type: TransactionType, label: String, memo: String, amount: Int64, origin: ImportOrigin? = nil, isDeleted: Bool = false) throws {
        guard type.labels.contains(label) else { throw TransactionError.invalidLabel }
        guard !memo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TransactionError.emptyMemo }
        guard amount > 0 else { throw TransactionError.invalidAmount }
        self.id = id
        self.date = date
        self.type = type
        self.label = label
        self.memo = memo
        self.amount = amount
        self.origin = origin
        self.isDeleted = isDeleted
    }

    static func parseAmount(_ value: String) -> Int64? {
        guard value.utf8.allSatisfy({ (48...57).contains($0) }),
              let amount = Int64(value), amount > 0 else { return nil }
        return amount
    }

    static func suggestedMemos(for query: String, in transactions: [Self]) -> [String] {
        let prefix = normalizedMemo(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !prefix.isEmpty else { return [] }

        var seen: Set<String> = []
        var matches: [String] = []
        for transaction in transactions where transaction.type == .expense {
            let memo = normalizedMemo(transaction.memo)
            if transaction.memo != query, memo.hasPrefix(prefix), seen.insert(memo).inserted {
                matches.append(transaction.memo)
                if matches.count == 5 { break }
            }
        }
        return matches
    }

    private static func normalizedMemo(_ value: String) -> String {
        (value.applyingTransform(.hiraganaToKatakana, reverse: true) ?? value)
            .precomposedStringWithCanonicalMapping
    }
}

enum TransactionError: LocalizedError {
    case invalidLabel, emptyMemo, invalidAmount

    var errorDescription: String? {
        switch self {
        case .invalidLabel: "収支区分に対応するラベルを選んでください。"
        case .emptyMemo: "用途または収入元を入力してください。"
        case .invalidAmount: "金額を正の整数で入力してください。"
        }
    }
}
