import CryptoKit
import Foundation

struct ImportOrigin: Codable, Equatable {
    enum Source: String, Codable { case paypay, yuchoMail }

    let source: Source
    let key: String
    let event: String
    let originalDate: String
    let originalType: String
    let originalAmount: Int64
    let originalMemo: String
    let fingerprint: String
    let importedAt: Date
    var reference: String? = nil

    var identity: String { source.rawValue + "|" + key + "|" + event }

    var encoded: String {
        // This structure contains only finite dates and JSON primitive values.
        String(decoding: try! JSONEncoder().encode(self), as: UTF8.self)
    }

    static func decode(_ value: String) throws -> Self {
        let origin = try JSONDecoder().decode(Self.self, from: Data(value.utf8))
        guard !origin.key.isEmpty, !origin.event.isEmpty,
              LedgerDate(origin.originalDate) != nil,
              TransactionType(rawValue: origin.originalType) != nil,
              origin.originalAmount > 0, !origin.fingerprint.isEmpty else {
            throw ImportFailure("取り込み元の情報が不正です。")
        }
        return origin
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct ImportCandidate: Identifiable {
    let id = UUID()
    var selected = false
    var date: String
    var amount: String
    var memo: String
    var type: TransactionType
    var label = TransactionType.unclassifiedLabel
    let origin: ImportOrigin?
    let location: String
    var issue: String?
    var status = "新規"
    var comparisons: [String] = []
    var locked = false
    var matchedRuleKeyword: String? = nil
    var labelEditedManually = false

    var transaction: Transaction? {
        guard issue == nil, let date = LedgerDate(date), let amount = Transaction.parseAmount(amount) else { return nil }
        return try? Transaction(date: date, type: type, label: label, memo: memo, amount: amount, origin: origin)
    }

    static func rejected(location: String, reason: String, memo: String = "", status: String = "対象外・解析失敗") -> Self {
        Self(date: "", amount: "", memo: memo, type: .expense, origin: nil,
             location: location, issue: reason, status: status, locked: true)
    }
}

struct ImportFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum ImportReview {
    static func classify(_ candidates: [ImportCandidate], records: [Transaction], rules: [AutoLabelRule] = []) -> [ImportCandidate] {
        var seen: [String: Set<String>] = [:]
        var seenValues: [String: String] = [:]
        let bySource = Dictionary(grouping: records.compactMap { transaction in
            transaction.origin.map { ($0, transaction) }
        }) { $0.0.identity }
        let byValue = Dictionary(grouping: records.filter { !$0.isDeleted }) {
            $0.date.iso8601 + "|" + $0.type.rawValue + "|" + String($0.amount)
        }

        return candidates.map { candidate in
            var row = candidate
            if row.issue == nil, row.label == TransactionType.unclassifiedLabel,
               let rule = AutoLabelRule.firstMatch(for: row.memo, type: row.type, in: rules) {
                row.label = rule.label
                row.matchedRuleKeyword = rule.keyword
            }
            guard row.issue == nil, let origin = row.origin else { return row }
            let same = bySource[origin.identity, default: []]
            let valueKey = row.date + "|" + row.type.rawValue + "|" + row.amount
            row.comparisons = same.map { describe($0.1) }

            if let fingerprints = seen[origin.identity] {
                let repeated = fingerprints.contains(origin.fingerprint)
                row.status = repeated ? "同じ読み込み内の重複" : "同じ識別子で内容が異なります"
                row.locked = origin.source == .paypay && repeated
            } else if same.contains(where: { !$0.1.isDeleted && $0.0.fingerprint == origin.fingerprint }) {
                row.status = origin.source == .paypay ? "取り込み済み" : "同じ本文を取り込み済み・別取引なら選択"
                row.locked = origin.source == .paypay
            } else if same.allSatisfy({ $0.1.isDeleted }) && !same.isEmpty {
                row.status = "以前削除した取引・再登録する場合は選択"
            } else if !same.isEmpty {
                row.status = "元データに変更あり・追加する場合は選択"
            } else {
                let similar = byValue[valueKey, default: []]
                row.comparisons = similar.map { describe($0) }
                if let prior = seenValues[valueKey] {
                    row.comparisons.append("今回の読み込み内 / " + prior)
                }
                if row.comparisons.isEmpty {
                    row.selected = row.memo != "お店"
                    row.status = row.memo == "お店" ? "用途を確認してください" : "新規"
                } else {
                    row.status = "重複候補・登録する場合は選択"
                }
            }
            seen[origin.identity, default: []].insert(origin.fingerprint)
            seenValues[valueKey] = row.location + " / " + row.memo
            return row
        }
    }

    static func reapplyRules(_ rules: [AutoLabelRule], to candidates: [ImportCandidate]) -> [ImportCandidate] {
        candidates.map { candidate in
            guard candidate.issue == nil, !candidate.labelEditedManually else { return candidate }
            var row = candidate
            let rule = AutoLabelRule.firstMatch(for: row.memo, type: row.type, in: rules)
            row.label = rule?.label ?? TransactionType.unclassifiedLabel
            row.matchedRuleKeyword = rule?.keyword
            return row
        }
    }

    private static func describe(_ transaction: Transaction) -> String {
        let source = transaction.origin?.source.rawValue ?? "手入力・CSV"
        let current = "\(transaction.date.iso8601) / \(transaction.type.title) / \(transaction.amount)円 / \(transaction.memo) / \(transaction.label) / \(source)"
        guard let origin = transaction.origin else { return current }
        return current + "\n読み込み時：\(origin.originalDate) / \(origin.originalAmount)円 / \(origin.originalMemo)"
    }
}
