import Foundation

enum TransactionCSV {
    private static let header = ["id", "date", "type", "label", "description", "amount"]

    private static let extendedHeader = header + ["origin", "deleted"]

    struct ImportResult {
        let additions: [Transaction]
        let skipped: Int
    }

    static func encode(_ transactions: [Transaction]) -> Data {
        let extended = transactions.contains { $0.origin != nil || $0.isDeleted }
        let rows = transactions.map { transaction in
            var fields = [transaction.id.uuidString, transaction.date.iso8601, transaction.type.rawValue,
                          transaction.label, transaction.memo, String(transaction.amount)]
            if extended {
                fields += [transaction.origin?.encoded ?? "", transaction.isDeleted ? "true" : "false"]
            }
            return fields.map { escape($0) }.joined(separator: ",")
        }
        let columns = extended ? extendedHeader : header
        return Data(([columns.joined(separator: ",")] + rows).joined(separator: "\r\n").appending("\r\n").utf8)
    }

    static func decode(_ data: Data) throws -> [Transaction] {
        try validateImport(data, existing: []).additions
    }

    static func validateImport(_ data: Data, existing: [Transaction]) throws -> ImportResult {
        var bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes.removeFirst(3)
        }
        var reader = Reader(bytes: bytes)
        let columns = try reader.next()?.fields
        guard columns == header || columns == extendedHeader else {
            throw CSVError(line: 1, message: "CSVのヘッダーが一致しません。")
        }

        var additions: [Transaction] = []
        var skipped = 0
        var byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        while let row = try reader.next() {
            let transaction = try decodeTransaction(row, extended: columns == extendedHeader)
            if let previous = byID[transaction.id] {
                guard previous == transaction else {
                    throw CSVError(line: row.line, message: "同じIDの取引に異なる内容が含まれています。")
                }
                skipped += 1
            } else {
                additions.append(transaction)
                byID[transaction.id] = transaction
            }
        }
        return ImportResult(additions: additions, skipped: skipped)
    }

    private static func decodeTransaction(_ row: Row, extended: Bool) throws -> Transaction {
        let fields = row.fields
        guard fields.count == (extended ? extendedHeader.count : header.count) else {
            throw CSVError(line: row.line, message: "列数がヘッダーと一致しません。")
        }
        guard let id = UUID(uuidString: fields[0]) else {
            throw CSVError(line: row.line, message: "取引IDがUUID形式ではありません。")
        }
        guard let date = LedgerDate(fields[1]) else {
            throw CSVError(line: row.line, message: "日付をYYYY-MM-DD形式で指定してください。")
        }
        guard let type = TransactionType(rawValue: fields[2]) else {
            throw CSVError(line: row.line, message: "収支区分はincomeまたはexpenseを指定してください。")
        }
        guard let amount = Transaction.parseAmount(fields[5]) else {
            throw CSVError(line: row.line, message: "金額を正の整数で指定してください。")
        }
        do {
            let origin = extended && !fields[6].isEmpty ? try ImportOrigin.decode(fields[6]) : nil
            guard !extended || ["true", "false"].contains(fields[7]) else {
                throw CSVError(line: row.line, message: "deletedはtrueまたはfalseを指定してください。")
            }
            return try Transaction(id: id, date: date, type: type, label: fields[3], memo: fields[4],
                                   amount: amount, origin: origin, isDeleted: extended && fields[7] == "true")
        } catch {
            throw CSVError(line: row.line, message: error.localizedDescription)
        }
    }

    private static func escape(_ field: String) -> String {
        guard field.utf8.contains(where: { [10, 13, 34, 44].contains($0) }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    struct Row {
        let line: Int
        let fields: [String]
    }

    struct Reader {
        let bytes: [UInt8]
        private var index = 0
        private var line = 1

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func next() throws -> Row? {
            guard index < bytes.count else { return nil }
            let startLine = line
            var fields: [String] = []

            while true {
                fields.append(try readField(startLine: startLine))
                if index == bytes.count {
                    return Row(line: startLine, fields: fields)
                }

                switch bytes[index] {
                case 44: // Comma
                    index += 1
                case 10: // LF
                    index += 1
                    line += 1
                    return Row(line: startLine, fields: fields)
                case 13 where index + 1 < bytes.count && bytes[index + 1] == 10: // CRLF
                    index += 2
                    line += 1
                    return Row(line: startLine, fields: fields)
                default:
                    throw CSVError(line: startLine, message: "CSVの区切りが不正です。")
                }
            }
        }

        private mutating func readField(startLine: Int) throws -> String {
            if index < bytes.count, bytes[index] == 34 {
                index += 1
                var field: [UInt8] = []
                while index < bytes.count {
                    let byte = bytes[index]
                    index += 1
                    if byte == 34 {
                        guard index < bytes.count, bytes[index] == 34 else {
                            return try utf8String(field, startLine: startLine)
                        }
                        index += 1
                    }
                    if byte == 10 { line += 1 }
                    field.append(byte)
                }
                throw CSVError(line: startLine, message: "引用符で囲んだ項目が閉じられていません。")
            }

            let start = index
            while index < bytes.count, ![10, 13, 44].contains(bytes[index]) {
                guard bytes[index] != 34 else {
                    throw CSVError(line: startLine, message: "CSVの引用符の位置が不正です。")
                }
                index += 1
            }
            return try utf8String(bytes[start..<index], startLine: startLine)
        }

        private func utf8String(_ field: some Collection<UInt8>, startLine: Int) throws -> String {
            guard let value = String(bytes: field, encoding: .utf8) else {
                throw CSVError(line: startLine, message: "UTF-8として読み込めない文字が含まれています。")
            }
            return value
        }
    }
}

struct CSVError: LocalizedError, Identifiable {
    let line: Int
    let message: String
    var id: Int { line }

    var errorDescription: String? {
        "\(line)行目：\(message)"
    }
}

struct CSVExportFilter {
    var month: LedgerMonth? = nil
    var type: TransactionType? = nil
    var label: String? = nil

    func matches(_ transaction: Transaction) -> Bool {
        (month == nil || transaction.date.month == month)
            && (type == nil || transaction.type == type)
            && (label == nil || transaction.label == label)
    }
}
