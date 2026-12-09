import Foundation

enum ExternalImportParser {
    static func payPay(_ data: Data) throws -> [ImportCandidate] {
        var bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        var reader = TransactionCSV.Reader(bytes: bytes)
        guard let header = try reader.next() else { throw ImportFailure("CSVが空です。") }
        let names = header.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard Set(names).count == names.count else { throw ImportFailure("CSVの列名が重複しています。") }
        let required = ["取引日", "出金金額（円）", "入金金額（円）", "取引内容", "取引先", "取引番号"]
        guard required.allSatisfy(names.contains) else {
            throw ImportFailure("PayPayの個人向け取引履歴CSVを選択してください。必要な列は「" + required.joined(separator: "」「") + "」です。")
        }
        var candidates: [ImportCandidate] = []
        while let row = try reader.next() {
            if row.fields == [""] { continue }
            let location = "\(row.line)行目"
            guard row.fields.count == names.count else {
                candidates.append(.rejected(location: location, reason: "列数がヘッダーと一致しません。", status: "解析失敗"))
                continue
            }
            let fields = Dictionary(uniqueKeysWithValues: zip(names, row.fields))
            if let candidate = payPayRow(fields, location: location) {
                candidates.append(candidate)
            }
        }
        return candidates
    }

    private static func payPayRow(_ fields: [String: String], location: String) -> ImportCandidate? {
        let event = fields["取引内容", default: ""].trimmingCharacters(in: .whitespaces)
        let memo = fields["取引先", default: ""].trimmingCharacters(in: .whitespaces)
        let id = fields["取引番号", default: ""].trimmingCharacters(in: .whitespaces)
        guard !event.isEmpty else {
            return .rejected(location: location, reason: "取引内容が空です。", memo: memo, status: "解析失敗")
        }
        let type: TransactionType
        let canonicalEvent: String
        switch event {
        case "支払い": type = .expense; canonicalEvent = "payment"
        case "送った金額": type = .expense; canonicalEvent = "send"
        case "受け取った金額": type = .income; canonicalEvent = "receive"
        default:
            return nil
        }
        if id.hasPrefix("lp-") || (type == .income && fields["取引方法", default: ""].contains("ポイント")) {
            return nil
        }
        let amountKey = type == .expense ? "出金金額（円）" : "入金金額（円）"
        let oppositeKey = type == .expense ? "入金金額（円）" : "出金金額（円）"
        guard let amount = yen(fields[amountKey, default: ""]),
              ["", "-", "0"].contains(fields[oppositeKey, default: ""].trimmingCharacters(in: .whitespaces)),
              let date = payPayDate(fields["取引日", default: ""]), !id.isEmpty else {
            return .rejected(location: location, reason: "取引日・円金額・取引番号を確認してください。出金と入金が両方ある行は自動変換できません。", memo: memo, status: "解析失敗")
        }
        let signature = [fields["取引日", default: ""], String(amount), memo, canonicalEvent,
                         fields["取引方法", default: ""], fields["利用者", default: ""]].joined(separator: "\n")
        var origin = ImportOrigin(source: .paypay, key: id, event: canonicalEvent,
                                  originalDate: date.iso8601, originalType: type.rawValue,
                                  originalAmount: amount, originalMemo: memo,
                                  fingerprint: ImportOrigin.digest(signature), importedAt: .now)
        origin.reference = id
        return ImportCandidate(date: date.iso8601, amount: String(amount), memo: memo,
                               type: type, origin: origin, location: location)
    }

    private static let payPayDateFormatters: [DateFormatter] = {
        // Minute precision is retained for earlier PayPay exports.
        ["yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.gregorianStartDate = .distantPast
            formatter.timeZone = TimeZone(secondsFromGMT: 9 * 60 * 60)
            formatter.dateFormat = format
            formatter.isLenient = false
            return formatter
        }
    }()

    private static func payPayDate(_ value: String) -> LedgerDate? {
        let timestamp = value.trimmingCharacters(in: .whitespaces)
        guard payPayDateFormatters.contains(where: { formatter in
            guard let date = formatter.date(from: timestamp) else { return false }
            return formatter.string(from: date) == timestamp
        }) else { return nil }
        return parseDate(timestamp)
    }

    static func mailEML(_ data: Data, location: String = "EMLファイル") -> ImportCandidate {
        do {
            return mail(try EMLMessage.plainText(from: data), location: location)
        } catch {
            return .rejected(location: location, reason: error.localizedDescription)
        }
    }

    static func mail(_ body: String, location: String = "メール本文") -> ImportCandidate {
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return .rejected(location: location, reason: "メール本文が空です。")
        }
        let lines = normalized.components(separatedBy: "\n")
        let fields = extractMailFields(lines)
        let currency = field(["利用通貨", "ご利用通貨"], in: fields)
        guard currency.isEmpty || currency == "JPY" else {
            return .rejected(location: location, reason: "利用通貨がJPYではありません。円換算後の金額を確認し、手動入力してください。")
        }
        let refund = ["返金", "取消", "キャンセル", "減額"].contains { normalized.contains($0) }
        let change = normalized.contains("変更") || normalized.contains("増額")
        if change && !refund {
            return .rejected(location: location, reason: "金額変更・増額通知です。追加支出の要否と差額を確認し、手動入力してください。")
        }
        let dateValue = field(["ご利用日時", "利用日時", "ご利用日", "利用日", "ご利用年月日", "利用年月日"], in: fields)
        let memo = field(["ご利用店名", "利用店名", "ご利用店舗", "利用店舗", "ご利用先", "利用先", "ご利用加盟店", "利用加盟店"], in: fields)
        let amountNames = refund ? ["返金額", "ご返金額", "返金金額", "取消金額", "減額金額"]
                                 : ["ご利用金額", "利用金額", "ご利用額", "利用額", "確定金額"]
        let amountValue = field(amountNames, in: fields)
        guard let date = parseDate(dateValue), let amount = yen(amountValue), !memo.isEmpty else {
            return .rejected(
                location: location,
                reason: refund
                    ? "利用日・利用先・返金（取消・減額）の金額を特定できません。元の支払金額との混同を避けるため、手動入力してください。"
                    : "利用日・利用金額・利用先を一意に取得できません。各項目と値を「ご利用日：2026/11/22」の形式で確認してください。",
                memo: memo
            )
        }
        let reference = field(["取引番号", "ご利用番号", "利用番号", "受付番号", "承認番号"], in: fields)
        let fingerprint = ImportOrigin.digest(normalized)
        let event = refund ? "refund" : "payment"
        let type: TransactionType = refund ? .income : .expense
        // Approval numbers can recur. Keep the original timestamp in the identity.
        let key = reference.isEmpty ? fingerprint : reference + "|" + dateValue
        var origin = ImportOrigin(source: .yuchoMail, key: key,
                                  event: event, originalDate: date.iso8601,
                                  originalType: type.rawValue, originalAmount: amount,
                                  originalMemo: memo, fingerprint: fingerprint, importedAt: .now)
        origin.reference = reference.isEmpty ? nil : reference
        return ImportCandidate(date: date.iso8601, amount: String(amount), memo: memo,
                               type: type, origin: origin, location: location)
    }

    private static func extractMailFields(_ lines: [String]) -> [String: [String]] {
        var fields: [String: [String]] = [:]
        for (index, line) in lines.enumerated() {
            let pattern = #"^\s*[■●・\[【]?([^：:\]】]+?)(?:[\]】]\s*[：:]?|[：:]|[ \t　]+(?=[^ \t　]))\s*(.*)$"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let nameRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 2), in: line) else { continue }
            let name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
            var value = String(line[valueRange]).trimmingCharacters(in: .whitespaces)
            if value.isEmpty, index + 1 < lines.count {
                value = lines[index + 1].trimmingCharacters(in: .whitespaces)
            }
            fields[name, default: []].append(value)
        }
        return fields
    }

    private static func field(_ names: [String], in fields: [String: [String]]) -> String {
        let values = names.flatMap { fields[$0, default: []] }
        let unique = Set(values.filter { !$0.isEmpty })
        return unique.count == 1 ? unique.first! : ""
    }

    static func parseDate(_ value: String) -> LedgerDate? {
        let pattern = #"^\s*(\d{4})[/年-](\d{1,2})[/月-](\d{1,2})(?:日)?(?:\s|[（(]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        let parts = (1...3).compactMap { index -> Int? in
            guard let range = Range(match.range(at: index), in: value) else { return nil }
            return Int(value[range])
        }
        guard parts.count == 3 else { return nil }
        return LedgerDate(String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2]))
    }

    static func yen(_ value: String) -> Int64? {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "円", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard cleaned.range(of: #"^(?:[0-9]+|[1-9][0-9]{0,2}(?:,[0-9]{3})+)$"#,
                            options: .regularExpression) != nil else { return nil }
        return Transaction.parseAmount(cleaned.replacingOccurrences(of: ",", with: ""))
    }
}
