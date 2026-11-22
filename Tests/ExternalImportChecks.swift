import Foundation

// Run with Tests/check-external-import.sh. All filesystem writes use a temporary folder.
@main
struct ExternalImportChecks {
    static func main() throws {
        let header = "取引日,出金金額（円）,入金金額（円）,取引内容,取引先,取引番号"
        let csv = """
        \(header)
        2026/11/22 10:00,"1,200",-,支払い,"店,舗",000123
        2026/11/22 11:00,100,-,送金,友人,002
        2026/11/22 12:00,-,200,受け取り,友人,003
        2026/11/22 12:00,-,10,ポイント獲得,ポイント,lp-004
        2026/11/22 13:00,-,300,返金,店,005
        2026/11/22 14:00,-,1000,チャージ,銀行,006
        2026/02/30 15:00,100,-,支払い,店,007
        2026/11/22 10:00,"1,200",-,支払い,"店,舗",000123
        """
        let parsed = try ExternalImportParser.payPay(Data(("\u{FEFF}" + csv).utf8))
        precondition(parsed.count == 8)
        precondition(parsed[0].origin?.key == "000123" && parsed[0].amount == "1200")
        precondition(parsed[0].memo == "店,舗")
        precondition(parsed[1].type == .expense && parsed[2].type == .income)
        precondition(parsed[3].issue != nil && parsed[4].type == .income && parsed[5].issue != nil)
        precondition(parsed[6].issue != nil)

        let mail = """
        ご利用日時：2026年11月22日 10:30
        ご利用金額：1,234円
        ご利用店名：セブンイレブン
        """
        let email = ExternalImportParser.mail(mail)
        precondition(email.issue == nil && email.amount == "1234" && email.date == "2026-11-22")
        precondition(email.origin?.fingerprint == ExternalImportParser.mail(mail.replacingOccurrences(of: "\n", with: "\r\n")).origin?.fingerprint)
        precondition(ExternalImportParser.mail(mail + "\nご利用金額：500円").issue != nil)
        precondition(ExternalImportParser.mail("会員情報変更のお知らせ").issue != nil)
        precondition(ExternalImportParser.mail(mail + "\n金額変更・増額のお知らせ").issue != nil)
        let refund = ExternalImportParser.mail(mail + "\n返金額：234円")
        precondition(refund.type == .income && refund.amount == "234")
        precondition(ExternalImportParser.mail(mail + "\n返金のお知らせ").issue != nil)
        precondition(ExternalImportParser.yen("12,34") == nil)
        let bracketed = ExternalImportParser.mail("""
        【ご利用日】
        2026/11/22(日)
        【ご利用金額】1,234円
        【ご利用店名】セブンイレブン
        """)
        precondition(bracketed.issue == nil && bracketed.amount == "1234")
        var conflictingRows = parsed
        conflictingRows[1].date = parsed[0].date
        conflictingRows[1].type = parsed[0].type
        conflictingRows[1].amount = parsed[0].amount
        let batchReview = ImportReview.classify(conflictingRows, records: [])
        precondition(batchReview[1].status.contains("重複候補") && !batchReview[1].selected)

        try checkMailSamples()

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let preferencesKey = "Qaqeibo.import.tests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: preferencesKey)!
        defer { prefs.removePersistentDomain(forName: preferencesKey) }
        let ledger = LedgerStore(preferences: prefs)
        try ledger.selectFolder(root)

        var rows = ledger.review(parsed)
        precondition(rows[7].locked && rows[7].status == "同じ読み込み内の重複")
        precondition(rows[0].transaction == nil) // Label must be chosen explicitly.
        for index in rows.indices where rows[index].selected {
            rows[index].label = rows[index].type.labels[0]
        }
        let count = try ledger.commitImport(rows, revision: ledger.revision)
        precondition(count == 4 && ledger.transactions.count == 4)
        precondition(ledger.review(parsed)[0].locked)

        let original = ledger.transactions[0]
        let edited = try Transaction(id: original.id, date: original.date, type: original.type,
                                     label: TransactionType.expense.labels[1], memo: "変更後", amount: original.amount)
        try ledger.save(edited)
        precondition(ledger.review(parsed)[0].locked) // User edits preserve source identity.
        try ledger.delete(ledger.transactions[0])
        var deleted = ledger.review([parsed[0]])
        precondition(!deleted[0].selected && !deleted[0].locked && deleted[0].status.contains("以前削除"))
        deleted[0].selected = true
        deleted[0].label = TransactionType.expense.labels[0]
        _ = try ledger.commitImport(deleted, revision: ledger.revision)
        precondition(ledger.review([parsed[0]])[0].locked)

        let restored = LedgerStore(preferences: prefs)
        precondition(restored.transactions.count == 4 && restored.review([parsed[0]])[0].locked)
        let export = try restored.exportCSV(matching: .init())
        let exported = try TransactionCSV.decode(Data(contentsOf: export.file))
        precondition(export.count == 4 && exported.count == 5 && exported.filter(\.isDeleted).count == 1)
        let destination = root.appending(path: "restored")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try restored.selectFolder(destination)
        let imported = try restored.importCSV(from: export.file)
        precondition(imported.added == 4 && restored.review([parsed[0]])[0].locked)

        let sameExpense = try Transaction(date: LedgerDate(email.date)!, type: .expense,
                                         label: TransactionType.expense.labels[0], memo: "手入力", amount: 1234)
        try restored.save(sameExpense)
        var reviewedMail = restored.review([email])
        precondition(reviewedMail[0].status.contains("重複候補") && !reviewedMail[0].selected)
        reviewedMail[0].selected = true
        reviewedMail[0].label = TransactionType.expense.labels[0]
        _ = try restored.commitImport(reviewedMail, revision: restored.revision)
        let repeatMail = restored.review([email])[0]
        precondition(repeatMail.status.contains("同じ本文") && !repeatMail.selected && !repeatMail.locked)

        let staleRevision = restored.revision
        restored.selectMonth(LedgerMonth(year: 2026, month: 10))
        // Switching the displayed month does not invalidate the review.
        precondition(restored.revision == staleRevision)
        try restored.save(try Transaction(date: original.date, type: .income, label: "給与", memo: "給与", amount: 1))
        do {
            _ = try restored.commitImport(reviewedMail, revision: staleRevision)
            preconditionFailure("Stale review accepted")
        } catch is ImportFailure {}

        let old = Data("id,date,type,label,description,amount\r\n\(UUID()),2026-11-22,expense,\(TransactionType.expense.labels[0]),旧形式,100\r\n".utf8)
        let legacy = try TransactionCSV.decode(old)
        precondition(legacy.count == 1 && legacy[0].origin == nil && !legacy[0].isDeleted)
        let before = restored.transactions
        let file = destination.appending(path: "data/transactions.csv")
        let changed = Data("external modification".utf8)
        try changed.write(to: file)
        do {
            var nextMail = restored.review([refund])
            nextMail[0].selected = true
            nextMail[0].label = "その他"
            _ = try restored.commitImport(nextMail, revision: restored.revision)
            preconditionFailure("External modification overwritten")
        } catch {
            let after = try Data(contentsOf: file)
            precondition(before == restored.transactions && after == changed)
        }
        print("External import checks passed")
    }
    private static func checkMailSamples() throws {
        let folder = URL(fileURLWithPath: "Qaqeibo/sample", isDirectory: true)
        let inputs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.range(of: #"^mail[0-9]+\.txt$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        precondition(!inputs.isEmpty, "No mail fixtures found")
        for input in inputs {
            let body = try String(contentsOf: input, encoding: .utf8)
            let expectedURL = input.deletingLastPathComponent()
                .appending(path: input.deletingPathExtension().lastPathComponent + "_output.txt")
            let expectedData = try Data(contentsOf: expectedURL)
            var reader = TransactionCSV.Reader(bytes: Array(expectedData))
            guard let expected = try reader.next()?.fields else {
                preconditionFailure("Empty fixture output")
            }
            precondition(expected.count == 8, "Expected eight output columns")
            while let extra = try reader.next() {
                precondition(extra.fields.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty },
                             "Expected one output row")
            }
            var candidate = ExternalImportParser.mail(body)
            precondition(candidate.issue == nil, "\(input.lastPathComponent): parsing failed")
            let actual = ["-", candidate.date, candidate.type.rawValue, candidate.label.isEmpty ? "#" : candidate.label,
                          candidate.memo, candidate.amount, candidate.origin?.reference ?? "", "false"]
            precondition(actual == expected, "\(input.lastPathComponent): output differs")
            precondition(candidate.transaction == nil, "Manual label selection must be required")
            candidate.label = candidate.type.labels[0]
            guard let transaction = candidate.transaction else { preconditionFailure("Cannot register fixture") }
            let roundTrip = try TransactionCSV.decode(TransactionCSV.encode([transaction]))
            precondition(roundTrip == [transaction], "Fixture failed CSV round trip")

            let crlf = ExternalImportParser.mail(body.replacingOccurrences(of: "\n", with: "\r\n"))
            precondition(crlf.origin?.fingerprint == candidate.origin?.fingerprint)
            let missingAmount = body.components(separatedBy: "\n")
                .filter { !$0.hasPrefix("利用金額") }.joined(separator: "\n")
            precondition(ExternalImportParser.mail(missingAmount).issue != nil)
            let conflictingAmount = body + "\n利用金額  999円"
            precondition(ExternalImportParser.mail(conflictingAmount).issue != nil)
            let reusedApproval = ExternalImportParser.mail(body.replacingOccurrences(of: "2026/11/", with: "2026/10/"))
            precondition(reusedApproval.issue == nil && reusedApproval.origin?.key != candidate.origin?.key)
            print("\(input.lastPathComponent): expected output matched")
        }
    }

}
