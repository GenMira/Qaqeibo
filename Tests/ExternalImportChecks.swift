import Foundation

// Run with Tests/check-external-import.sh. All filesystem writes use a temporary folder.
@main
struct ExternalImportChecks {
    static func main() async throws {
        let header = "取引日,出金金額（円）,入金金額（円）,取引内容,取引先,取引番号"
        let csv = """
        \(header)
        2026/11/22 10:00,"1,200",-,支払い,"店,舗",000123
        2026/11/22 11:00,100,-,送った金額,友人,002
        2026/11/22 12:00,-,200,受け取った金額,友人,003
        2026/11/22 12:00,-,10,ポイント獲得,ポイント,lp-004
        2026/11/22 13:00,-,300,返金,店,005
        2026/11/22 14:00,-,1000,チャージ,銀行,006
        2026/02/30 15:00,100,-,支払い,店,007
        2026/11/22 10:00,"1,200",-,支払い,"店,舗",000123
        """
        let parsed = try ExternalImportParser.payPay(Data(("\u{FEFF}" + csv).utf8))
        precondition(parsed.count == 5)
        precondition(parsed[0].origin?.key == "000123" && parsed[0].amount == "1200")
        precondition(parsed[0].memo == "店,舗")
        precondition(parsed[1].issue == nil && parsed[1].type == .expense && parsed[1].origin?.event == "send")
        precondition(parsed[2].type == .income)
        precondition(parsed[3].issue != nil && parsed[3].status == "解析失敗" && parsed[3].location == "8行目")

        let mail = """
        ご利用日時：2026年11月22日 10:30
        ご利用金額：1,234円
        ご利用店名：セブンイレブン
        """
        let email = ExternalImportParser.mail(mail)
        precondition(email.issue == nil && email.amount == "1234" && email.date == "2026-11-22")
        checkEMLEncodings(body: mail, expected: email)
        try await checkMailBatch(body: mail)
        try checkMailAppImport()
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
        conflictingRows[2].date = parsed[0].date
        conflictingRows[2].type = parsed[0].type
        conflictingRows[2].amount = parsed[0].amount
        let batchReview = ImportReview.classify(conflictingRows, records: [])
        precondition(batchReview[2].status.contains("重複候補") && !batchReview[2].selected)

        try checkMailSamples()
        try checkPayPaySamples()
        try checkUnclassifiedImports()
        try checkAutoLabelRules()
        try checkYearlyCSVStorage()

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let preferencesKey = "Qaqeibo.import.tests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: preferencesKey)!
        defer { prefs.removePersistentDomain(forName: preferencesKey) }
        let ledger = LedgerStore(preferences: prefs, defaultLabelRules: [])
        try ledger.selectFolder(root)
        precondition(ledger.latestEntryDates.isEmpty)

        let rows = ledger.review(parsed)
        precondition(rows[4].locked && rows[4].status == "同じ読み込み内の重複")
        precondition(rows[0].transaction?.label == TransactionType.unclassifiedLabel)
        let count = try ledger.commitImport(rows, revision: ledger.revision)
        precondition(count == 3 && ledger.transactions.count == 3)
        precondition(ledger.review(parsed)[0].locked)

        let original = ledger.transactions[0]
        let edited = try Transaction(id: original.id, date: LedgerDate("2026-12-20")!, type: original.type,
                                     label: TransactionType.expense.labels[1], memo: "変更後", amount: original.amount)
        try ledger.save(edited)
        precondition(ledger.latestEntryDates[.paypay] == original.date)
        precondition(ledger.review(parsed)[0].locked) // User edits preserve source identity.
        try ledger.delete(ledger.transactions[0])
        var deleted = ledger.review([parsed[0]])
        precondition(!deleted[0].selected && !deleted[0].locked && deleted[0].status.contains("以前削除"))
        deleted[0].selected = true
        deleted[0].label = TransactionType.expense.labels[0]
        _ = try ledger.commitImport(deleted, revision: ledger.revision)
        precondition(ledger.review([parsed[0]])[0].locked)

        let restored = LedgerStore(preferences: prefs, defaultLabelRules: [])
        precondition(restored.transactions.count == 3 && restored.review([parsed[0]])[0].locked)
        let export = try restored.exportCSV(matching: .init())
        let exported = try TransactionCSV.decode(Data(contentsOf: export.file))
        precondition(export.count == 3 && exported.count == 4 && exported.filter(\.isDeleted).count == 1)
        let destination = root.appending(path: "restored")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try restored.selectFolder(destination)
        let imported = try restored.importCSV(from: export.file)
        precondition(imported.added == 3 && restored.review([parsed[0]])[0].locked)

        let sameExpense = try Transaction(date: LedgerDate(email.date)!, type: .expense,
                                         label: TransactionType.expense.labels[0], memo: "手入力", amount: 1234)
        try restored.save(sameExpense)
        var reviewedMail = restored.review([email])
        precondition(reviewedMail[0].status.contains("重複候補") && !reviewedMail[0].selected)
        reviewedMail[0].selected = true
        reviewedMail[0].label = TransactionType.expense.labels[0]
        _ = try restored.commitImport(reviewedMail, revision: restored.revision)
        precondition(restored.latestEntryDates[nil] == sameExpense.date &&
                     restored.latestEntryDates[.paypay] == original.date &&
                     restored.latestEntryDates[.yuchoMail] == LedgerDate(email.date))
        precondition(LedgerStore(preferences: prefs, defaultLabelRules: []).latestEntryDates == restored.latestEntryDates)
        let repeatMail = restored.review([email])[0]
        precondition(repeatMail.status.contains("同じ本文") && !repeatMail.selected && !repeatMail.locked)

        let staleRevision = restored.revision
        let entryDates = restored.latestEntryDates
        restored.selectMonth(LedgerMonth(year: 2026, month: 10))
        // Switching the displayed month does not invalidate the review.
        precondition(restored.revision == staleRevision)
        precondition(restored.latestEntryDates == entryDates)
        try restored.save(try Transaction(date: original.date, type: .income, label: "給与", memo: "給与", amount: 1))
        do {
            _ = try restored.commitImport(reviewedMail, revision: staleRevision)
            preconditionFailure("Stale review accepted")
        } catch is ImportFailure {}

        let old = Data("id,date,type,label,description,amount\r\n\(UUID()),2026-11-22,expense,\(TransactionType.expense.labels[0]),旧形式,100\r\n".utf8)
        let legacy = try TransactionCSV.decode(old)
        precondition(legacy.count == 1 && legacy[0].origin == nil && !legacy[0].isDeleted)
        let file = destination.appending(path: "data/transactions/2026.csv")
        try Data("external modification".utf8).write(to: file)
        var nextMail = restored.review([refund])
        nextMail[0].selected = true
        nextMail[0].label = "その他"
        let addedRefunds = try restored.commitImport(nextMail, revision: restored.revision)
        let saved = try TransactionCSV.decode(Data(contentsOf: file))
        precondition(addedRefunds == 1 && saved.filter { !$0.isDeleted } == restored.transactions)
        print("External import checks passed")
    }

    private static func checkUnclassifiedImports() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "Qaqeibo.unclassified.tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let ledger = LedgerStore(preferences: preferences, defaultLabelRules: [])
        try ledger.selectFolder(folder)
        let body = "利用日時  2026/12/03 10:00:00\n利用金額  100円\n利用店舗  テスト店舗"
        let rows = ledger.review([ExternalImportParser.mail(body)])
        _ = try ledger.commitImport(rows, revision: ledger.revision)
        let transaction = ledger.transactions[0]
        precondition(transaction.label == TransactionType.unclassifiedLabel)
        ledger.selectMonth(transaction.date.month)
        precondition(ledger.expenseSummary.labels.first?.count == 1)
        let exported = try ledger.exportCSV(matching: .init(label: TransactionType.unclassifiedLabel))
        precondition(exported.count == 1)
        let records = try TransactionCSV.decode(Data(contentsOf: exported.file))
        precondition(records == [transaction])
        let restored = LedgerStore(preferences: preferences, defaultLabelRules: [])
        precondition(restored.transactions == [transaction])

        let file = folder.appending(path: "data/transactions/2026.csv")
        let external = try Transaction(date: transaction.date, type: .income, label: "給与",
                                       memo: "外部で追加", amount: 500)
        try TransactionCSV.encode([transaction, external]).write(to: file)
        try ledger.reloadFolder()
        precondition(ledger.transactions == [transaction, external])

        let backup = folder.appending(path: "test-ledger-backup.csv")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let revision = ledger.revision
        let label = TransactionType.expense.labels[0]
        do {
            try ledger.setLabel(for: transaction.id, to: label)
            preconditionFailure("Relabeling succeeded with a directory at the CSV path")
        } catch is LedgerWriteError {
            precondition(ledger.transactions == [transaction, external] && ledger.revision == revision)
        }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        try ledger.setLabel(for: transaction.id, to: label)
        precondition(ledger.transactions.map(\.label) == [label, external.label])
    }

    private static func checkYearlyCSVStorage() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let suite = "Qaqeibo.yearly.tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }

        let ledger = LedgerStore(preferences: preferences)
        try ledger.selectFolder(folder)
        let december = LedgerDate("2026-12-31")!
        let january = LedgerDate("2027-01-01")!
        let older = try Transaction(date: december, type: .expense, label: "生活費", memo: "旧年", amount: 100)
        let newer = try Transaction(date: january, type: .income, label: "給与", memo: "新年", amount: 200)
        let oldFile = folder.appending(path: "data/transactions/2026.csv")
        let newFile = folder.appending(path: "data/transactions/2027.csv")
        try ledger.save(older)
        try ledger.save(newer)
        let oldContents = try Data(contentsOf: oldFile)
        let oldRecords = try TransactionCSV.decode(oldContents)
        let newRecords = try TransactionCSV.decode(Data(contentsOf: newFile))
        precondition(oldRecords == [older] && newRecords == [newer])
        let restored = LedgerStore(preferences: preferences)
        precondition(restored.transactions == [older, newer])

        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                             ofItemAtPath: oldFile.path)
        let oldAttributes = try fm.attributesOfItem(atPath: oldFile.path)
        try ledger.setLabel(for: newer.id, to: "その他")
        let edited = ledger.transactions[1]
        let editedRecords = try TransactionCSV.decode(Data(contentsOf: newFile))
        let unchangedContents = try Data(contentsOf: oldFile)
        let unchangedAttributes = try fm.attributesOfItem(atPath: oldFile.path)
        precondition(edited.label == "その他" && editedRecords == [edited])
        precondition(unchangedContents == oldContents &&
                     unchangedAttributes[.modificationDate] as? Date == oldAttributes[.modificationDate] as? Date &&
                     unchangedAttributes[.systemFileNumber] as? NSNumber == oldAttributes[.systemFileNumber] as? NSNumber)

        let moved = try Transaction(id: older.id, date: january, type: older.type, label: older.label,
                                    memo: older.memo, amount: older.amount)
        let parkedFile = folder.appending(path: "parked-2027.csv")
        try fm.moveItem(at: newFile, to: parkedFile)
        try fm.createDirectory(at: newFile, withIntermediateDirectories: false)
        ledger.selectMonth(december.month)
        let revision = ledger.revision
        let entryDates = ledger.latestEntryDates
        do {
            try ledger.save(moved)
            preconditionFailure("Cross-year edit succeeded with a directory at the destination")
        } catch is LedgerWriteError {
            let rolledBackContents = try Data(contentsOf: oldFile)
            precondition(rolledBackContents == oldContents)
            precondition(ledger.transactions == [older, edited] && ledger.revision == revision)
            precondition(ledger.month == december.month && ledger.latestEntryDates == entryDates)
            precondition(ledger.days.first?.transactions == [older] && ledger.expenseSummary.total == 100)
        }
        try fm.removeItem(at: newFile)
        try fm.moveItem(at: parkedFile, to: newFile)
        try ledger.save(moved)
        let movedRecords = try TransactionCSV.decode(Data(contentsOf: newFile))
        precondition(!fm.fileExists(atPath: oldFile.path) && movedRecords == [moved, edited])
        precondition(ledger.month == january.month && ledger.days.first?.transactions == [moved, edited])
        precondition(ledger.incomeSummary.total == 200 && ledger.expenseSummary.total == 100)
        ledger.selectMonth(december.month)
        precondition(ledger.days.isEmpty && ledger.expenseSummary.total == 0)
        try restored.reloadFolder()
        precondition(restored.transactions == [moved, edited])

        try checkLegacyLedgerMigration(in: folder, preferences: preferences, older: older, newer: newer)
        try checkYearlyCSVIntegrity(in: folder, preferences: preferences, older: older, newer: newer)
    }

    private static func checkLegacyLedgerMigration(in root: URL, preferences: UserDefaults,
                                                   older: Transaction, newer: Transaction) throws {
        let fm = FileManager.default
        let folder = root.appending(path: "migration")
        let legacy = folder.appending(path: "data/transactions.csv")
        let oldFile = folder.appending(path: "data/transactions/2026.csv")
        let newFile = folder.appending(path: "data/transactions/2027.csv")
        let trashed = root.appending(path: "trashed.csv")
        let origin = ImportOrigin(source: .paypay, key: "migration", event: "payment",
                                  originalDate: older.date.iso8601, originalType: older.type.rawValue,
                                  originalAmount: older.amount, originalMemo: older.memo, fingerprint: "migration",
                                  importedAt: Date(timeIntervalSince1970: 1_700_000_000))
        var imported = older
        imported.origin = origin
        let tombstone = try Transaction(date: newer.date, type: older.type, label: older.label,
                                        memo: older.memo, amount: older.amount, origin: origin, isDeleted: true)
        let legacyContents = TransactionCSV.encode([newer, imported, tombstone])
        try fm.createDirectory(at: newFile, withIntermediateDirectories: true)
        try legacyContents.write(to: legacy)

        var trashCalls: [URL] = []
        let ledger = LedgerStore(preferences: preferences, trashLegacyFile: { file in
            trashCalls.append(file)
            try fm.moveItem(at: file, to: trashed)
        })
        do {
            try ledger.selectFolder(folder)
            preconditionFailure("Migration succeeded with a directory at the second year path")
        } catch let error as CocoaError {
            precondition(error.code == .fileWriteFileExists)
            let remainingLegacy = try Data(contentsOf: legacy)
            precondition(trashCalls.isEmpty && remainingLegacy == legacyContents && !fm.fileExists(atPath: oldFile.path))
        }

        try fm.removeItem(at: newFile)
        try ledger.selectFolder(folder)
        let oldRecords = try TransactionCSV.decode(Data(contentsOf: oldFile))
        let newRecords = try TransactionCSV.decode(Data(contentsOf: newFile))
        precondition(oldRecords == [imported] && newRecords == [newer, tombstone])
        precondition(trashCalls == [legacy] && !fm.fileExists(atPath: legacy.path))
        let reopened = LedgerStore(preferences: preferences, trashLegacyFile: { _ in
            preconditionFailure("Yearly files triggered a second migration")
        })
        precondition(reopened.transactions == ledger.transactions && ledger.transactions == [imported, newer])

        let fallback = root.appending(path: "migration-fallback")
        let fallbackLegacy = fallback.appending(path: "data/transactions.csv")
        try fm.createDirectory(at: fallbackLegacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try legacyContents.write(to: fallbackLegacy)
        let fallbackLedger = LedgerStore(preferences: preferences, trashLegacyFile: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        try fallbackLedger.selectFolder(fallback)
        let backedUp = try Data(contentsOf: fallbackLegacy.appendingPathExtension("backup"))
        precondition(backedUp == legacyContents && !fm.fileExists(atPath: fallbackLegacy.path))
        precondition(fallbackLedger.transactions == reopened.transactions)
    }

    private static func checkYearlyCSVIntegrity(in root: URL, preferences: UserDefaults,
                                                older: Transaction, newer: Transaction) throws {
        let fm = FileManager.default
        let folder = root.appending(path: "integrity")
        let directory = folder.appending(path: "data/transactions")
        let oldFile = directory.appending(path: "2026.csv")
        let newFile = directory.appending(path: "2027.csv")
        let ignored = Data("invalid CSV".utf8)
        try fm.createDirectory(at: directory.appending(path: "2028.csv"), withIntermediateDirectories: true)
        try ignored.write(to: directory.appending(path: ".DS_Store"))
        try ignored.write(to: directory.appending(path: "other.csv"))
        try ignored.write(to: folder.appending(path: "data/transactions.csv"))
        try TransactionCSV.encode([older]).write(to: oldFile)
        try TransactionCSV.encode([newer]).write(to: newFile)
        let ledger = LedgerStore(preferences: preferences, trashLegacyFile: { _ in
            preconditionFailure("Existing yearly files should take precedence over the legacy file")
        })
        try ledger.selectFolder(folder)
        precondition(ledger.transactions == [older, newer])
        let revision = ledger.revision

        try TransactionCSV.encode([newer]).write(to: oldFile)
        do {
            try ledger.reloadFolder()
            preconditionFailure("A record from the wrong year was loaded")
        } catch {
            precondition(error.localizedDescription == "2026.csvに別の年の取引が含まれています。")
        }

        let duplicate = try Transaction(id: older.id, date: newer.date, type: newer.type,
                                        label: newer.label, memo: newer.memo, amount: newer.amount)
        try TransactionCSV.encode([older]).write(to: oldFile)
        try TransactionCSV.encode([duplicate]).write(to: newFile)
        do {
            try ledger.reloadFolder()
            preconditionFailure("A duplicate ID across years was loaded")
        } catch {
            precondition(error.localizedDescription == "年別CSV間で同じ取引IDが重複しています。")
        }
        precondition(ledger.transactions == [older, newer] && ledger.revision == revision)
    }

    private static func checkAutoLabelRules() throws {
        let unclassified = TransactionType.unclassifiedLabel
        for (keyword, memo) in [("amazon", "Amazon.co.jp"), ("saizeriya", "SAIZERIYA"), ("FUJI", "ＦＵＪＩ"),
                                ("ろーそん", "ローソン"), ("ﾛｰｿﾝ", "ローソン")] {
            let rule = try AutoLabelRule(type: .expense, keyword: " \(keyword)\n", label: "その他")
            precondition(rule.keyword == keyword && rule.matches(memo: memo, type: .expense))
            precondition(!rule.matches(memo: memo, type: .income))
        }

        let specific = try AutoLabelRule(type: .expense, keyword: "ナチュラルローソン", label: "食材購入費")
        let general = try AutoLabelRule(type: .expense, keyword: "ローソン", label: "飲食品購入費")
        let income = try AutoLabelRule(type: .income, keyword: "ろーそん", label: "その他")
        let ordered = [specific, income, general]
        let reversed = Array(ordered.reversed())
        let naturalLawson = "ローソン - ナチュラルローソン九品仏小前"
        let ordinaryLawson = "ローソン - 奥沢七丁目"
        precondition(AutoLabelRule.firstMatch(for: naturalLawson, type: .expense, in: ordered) == specific)
        precondition(AutoLabelRule.firstMatch(for: ordinaryLawson, type: .expense, in: ordered) == general)
        for memo in [naturalLawson, ordinaryLawson] {
            precondition(AutoLabelRule.firstMatch(for: memo, type: .expense, in: reversed) == general)
        }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let suite = "Qaqeibo.label.rules.tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let ledger = LedgerStore(preferences: preferences)
        try ledger.selectFolder(folder)
        let file = folder.appending(path: "data/label_rules.json")
        precondition(ledger.labelRules.count == 16 && ledger.labelRules.allSatisfy { $0.type == .expense })
        precondition(!fm.fileExists(atPath: file.path))

        let fixtures = URL(fileURLWithPath: "Qaqeibo/sample", isDirectory: true)
        let payPay = try ledger.payPayCandidates(from: fixtures.appending(path: "paypay0.csv"))
        let reviewed = ledger.review(payPay)
        for (prefix, expectedLabel, keyword) in [("ローソン", "飲食品購入費", "ローソン"),
                                                 ("Amazon.co.jp", "雑貨費", "Amazon"),
                                                 ("NewDays", "飲食品購入費", "NewDays"),
                                                 ("松屋フーズ", "外食費", "松屋"),
                                                 ("セブン-イレブン", "飲食品購入費", "セブン-イレブン"),
                                                 ("Google", "有料サービス", "Google"),
                                                 ("FUJI", unclassified, nil), ("takumi", unclassified, nil)] as [(String, String, String?)] {
            let matches = reviewed.filter { $0.memo.hasPrefix(prefix) }
            precondition(!matches.isEmpty && matches.allSatisfy {
                $0.label == expectedLabel && $0.matchedRuleKeyword == keyword && !$0.labelEditedManually
            }, "Unexpected automatic label for \(prefix)")
        }
        for (initial, labeled) in zip(ImportReview.classify(payPay, records: []), reviewed) {
            precondition(initial.selected == labeled.selected && initial.locked == labeled.locked &&
                         initial.status == labeled.status && initial.comparisons == labeled.comparisons)
        }
        let body = try String(contentsOf: fixtures.appending(path: "mail1.txt"), encoding: .utf8)
        let mail = ledger.review([ExternalImportParser.mail(body)])[0]
        precondition(mail.memo == "SAIZERIYA" && mail.label == "外食費" && mail.matchedRuleKeyword == "SAIZERIYA")
        var similarIncome = mail
        similarIncome.type = .income
        similarIncome.label = unclassified
        similarIncome.matchedRuleKeyword = nil
        let reviewedIncome = ledger.review([similarIncome])[0]
        precondition(reviewedIncome.label == unclassified && reviewedIncome.matchedRuleKeyword == nil)

        let natural = reviewed.first { $0.memo == naturalLawson }!
        var manual = reviewed.first { $0.memo == ordinaryLawson }!
        manual.label = "生活費"
        manual.labelEditedManually = true
        manual.matchedRuleKeyword = nil
        let rejected = ImportCandidate.rejected(location: "テスト", reason: "解析失敗", memo: naturalLawson)
        let revision = ledger.revision
        try ledger.saveLabelRules(ordered)
        precondition(ledger.revision == revision && ledger.labelRules == ordered)
        let reapplied = ledger.reapplyLabelRules(to: [natural, manual, rejected])
        precondition(reapplied[0].label == specific.label && reapplied[0].matchedRuleKeyword == specific.keyword)
        precondition(reapplied[1].label == manual.label && reapplied[1].labelEditedManually && reapplied[1].matchedRuleKeyword == nil)
        precondition(reapplied[2].label == unclassified && reapplied[2].matchedRuleKeyword == nil && reapplied[2].issue == rejected.issue)

        let restored = LedgerStore(preferences: preferences)
        precondition(restored.folder != nil && restored.labelRules == ordered)
        try ledger.saveLabelRules(reversed)
        try restored.reloadFolder()
        precondition(restored.labelRules == reversed)
        try checkLabelRuleValidation(ledger, file: file, rule: general)
        precondition(ledger.revision == revision)

        try ledger.saveLabelRules([])
        try restored.reloadFolder()
        precondition(restored.labelRules.isEmpty && LedgerStore(preferences: preferences).labelRules.isEmpty)
        let cleared = ledger.reapplyLabelRules(to: reapplied)
        precondition(cleared[0].label == unclassified && cleared[0].matchedRuleKeyword == nil)
        precondition(cleared[1].label == manual.label && cleared[1].labelEditedManually)
        precondition(ledger.revision == revision)
        let added = try ledger.commitImport(cleared, revision: revision)
        precondition(added == 2 && ledger.transactions.map(\.label) == [unclassified, manual.label])
    }

    private static func checkLabelRuleValidation(_ ledger: LedgerStore, file: URL, rule: AutoLabelRule) throws {
        let previous = ledger.labelRules
        let previousData = try Data(contentsOf: file)
        let revision = ledger.revision
        var empty = rule
        empty.keyword = " \t\n"
        var unclassified = rule
        unclassified.label = TransactionType.unclassifiedLabel
        var wrongType = rule
        wrongType.type = .income
        let duplicate = try AutoLabelRule(type: .expense, keyword: " ﾛｰｿﾝ ", label: "食材購入費")
        for (rules, expectedError) in [([empty], AutoLabelRuleError.emptyKeyword),
                                       ([unclassified], .invalidLabel), ([wrongType], .invalidLabel),
                                       ([rule, duplicate], .duplicateKeyword)] {
            do {
                try ledger.saveLabelRules(rules)
                preconditionFailure("Invalid label rules were saved")
            } catch let error as AutoLabelRuleError {
                precondition(error == expectedError)
            }
            let stored = try Data(contentsOf: file)
            precondition(ledger.labelRules == previous && ledger.revision == revision && stored == previousData)
        }
        do {
            _ = try AutoLabelRule.decode(Data("{}".utf8))
            preconditionFailure("Invalid rule file was decoded")
        } catch AutoLabelRuleError.invalidFile {}

        let fm = FileManager.default
        let backup = file.appendingPathExtension("backup")
        try fm.moveItem(at: file, to: backup)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        do {
            try ledger.saveLabelRules([])
            preconditionFailure("Rules were saved with a directory at the JSON path")
        } catch is LedgerWriteError {
            precondition(ledger.labelRules == previous && ledger.revision == revision)
        }
        try fm.removeItem(at: file)
        try fm.moveItem(at: backup, to: file)
    }

    private static func checkPayPaySamples() throws {
        let folder = URL(fileURLWithPath: "Qaqeibo/sample", isDirectory: true)
        let inputs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.range(of: #"^paypay[0-9]+\.csv$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        precondition(!inputs.isEmpty, "No PayPay fixtures found")
        for input in inputs {
            let data = try Data(contentsOf: input)
            let expectedURL = folder.appending(path: input.deletingPathExtension().lastPathComponent + "_output.txt")
            var expectedReader = TransactionCSV.Reader(bytes: Array(try Data(contentsOf: expectedURL)))
            var expected: [[String]] = []
            while let row = try expectedReader.next() {
                if row.fields == [""] { continue }
                precondition(row.fields.count == 8, "Expected eight output fields")
                precondition(TransactionType(rawValue: row.fields[2]) != nil, "Invalid expected type")
                precondition(Transaction.parseAmount(row.fields[5]) != nil, "Expected a positive integer amount")
                expected.append(row.fields)
            }

            let parsed = try ExternalImportParser.payPay(data)
            let supported = parsed.filter { $0.issue == nil }
            precondition(parsed.count == expected.count, "Unsupported PayPay rows must be omitted")
            let actual = supported.map { candidate in
                ["-", candidate.date, candidate.type.rawValue, candidate.label == TransactionType.unclassifiedLabel ? "#" : candidate.label,
                 candidate.memo, candidate.amount, candidate.origin?.reference ?? "", "false"]
            }
            precondition(actual == expected, "\(input.lastPathComponent): output differs")
            precondition(!supported.isEmpty && supported.allSatisfy {
                $0.transaction?.label == TransactionType.unclassifiedLabel
            }, "Unclassified imports must be registrable")
            precondition(parsed.filter { $0.issue != nil }.allSatisfy { $0.locked && !$0.selected })

            let fm = FileManager.default
            let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            let suite = "Qaqeibo.paypay.tests." + UUID().uuidString
            let preferences = UserDefaults(suiteName: suite)!
            defer { preferences.removePersistentDomain(forName: suite) }
            let ledger = LedgerStore(preferences: preferences, defaultLabelRules: [])
            try ledger.selectFolder(root)
            var reviewed = ledger.review(try ledger.payPayCandidates(from: input))
            for index in reviewed.indices where reviewed[index].issue == nil {
                // Explicitly confirm similar same-day transactions as separate purchases.
                reviewed[index].selected = true
            }
            let added = try ledger.commitImport(reviewed, revision: ledger.revision)
            precondition(added == expected.count && ledger.transactions.count == expected.count)
            precondition(ledger.transactions.allSatisfy { $0.label == TransactionType.unclassifiedLabel })
            precondition(ledger.review(parsed).allSatisfy { $0.locked && !$0.selected })

            ledger.selectMonth(ledger.transactions[0].date.month)
            let expenseCount = ledger.expenses.count
            let incomeCount = ledger.income.count
            precondition(ledger.expenseSummary.labels.first?.count == expenseCount)
            precondition(ledger.incomeSummary.labels.first?.count == incomeCount)
            let original = ledger.expenses[0]
            let total = ledger.expenseSummary.total
            try ledger.setLabel(for: original.id, to: TransactionType.expense.labels[0])
            let updated = ledger.transactions.first { $0.id == original.id }!
            precondition(updated.label == TransactionType.expense.labels[0])
            precondition(updated.amount == original.amount && updated.memo == original.memo && updated.origin == original.origin)
            precondition(ledger.expenseSummary.total == total)
            let unclassified = ledger.expenseSummary.labels.first { $0.label == TransactionType.unclassifiedLabel }
            precondition(unclassified?.count == expenseCount - 1)
            precondition(unclassified?.amount == total - UInt128(original.amount))
            precondition(ledger.review(parsed).allSatisfy { $0.locked && !$0.selected })

            let restored = LedgerStore(preferences: preferences, defaultLabelRules: [])
            precondition(restored.transactions == ledger.transactions)
            precondition(restored.review(parsed).allSatisfy { $0.locked && !$0.selected })
            let exported = try restored.exportCSV(matching: .init())
            let roundTrip = try TransactionCSV.decode(Data(contentsOf: exported.file))
            precondition(roundTrip == ledger.transactions)
            print("\(input.lastPathComponent): \(expected.count) expected rows matched; unsupported rows omitted")
        }

        try checkPayPayEdgeCases()
    }

    private static func checkPayPayEdgeCases() throws {
        let header = "取引日,出金金額（円）,入金金額（円）,取引内容,取引先,取引方法,取引番号"
        let csv = """
        \(header)

        2026/11/22 10:00:00,"1,234",-,支払い,"店,舗",PayPay残高,00012345678901234567
        2026/11/22 10:00:00,-,1,ポイント、残高の獲得,ポイント,PayPayポイント,00012345678901234567
        2026/11/22 10:01:00,-,500,受け取った金額,友人,PayPay残高,00000000000000000002
        2026/11/22 10:02:00,100,-,送った金額,友人,PayPay残高,3
        2026/11/22 10:03:00,-,1000,チャージ,PayPay,銀行,4
        2026/11/22 10:04:00,1,-,投資,ポイント運用,PayPayポイント,5
        2026/11/22 10:05:00,-,100,返金,店舗,PayPay残高,6
        2026/11/22 25:00:00,100,-,支払い,店舗,PayPay残高,7
        2026/02/30 10:00:00,100,-,支払い,店舗,PayPay残高,8
        2026/11/22 10:06:00,"12,34",-,支払い,店舗,PayPay残高,9
        2026/11/22 10:07:00,100,100,支払い,店舗,PayPay残高,10
        2026/11/22 10:08:00,-,100,受け取った金額,ポイント,PayPayポイント,lp-11
        """
        let parsed = try ExternalImportParser.payPay(Data(csv.utf8))
        precondition(parsed.count == 7 && parsed.filter { $0.issue == nil }.count == 3)
        precondition(parsed[0].origin?.reference == "00012345678901234567" && parsed[0].amount == "1234")
        precondition(parsed[0].memo == "店,舗" && parsed[1].type == .income)
        precondition(parsed[2].type == .expense && parsed[2].amount == "100" && parsed[2].origin?.event == "send")
        precondition(parsed.filter { $0.issue != nil }.allSatisfy { $0.status == "解析失敗" && $0.locked })
        precondition(parsed[3].location == "10行目")
        let malformed = try ExternalImportParser.payPay(Data((csv + "\n2026/11/22 10:09:00,100,-,支払い\n2026/11/22 10:10:00,100,-,,店舗,PayPay残高,12").utf8))
        precondition(malformed.count == parsed.count + 2)
        precondition(malformed.suffix(2).allSatisfy { $0.issue != nil && $0.status == "解析失敗" })
        let excludedOnly = """
        \(header)
        2026/11/22 10:00:00,100,-,投資,ポイント運用,PayPayポイント,1
        2026/11/22 10:00:01,-,100,チャージ,PayPay,銀行,2
        """
        let excludedRows = try ExternalImportParser.payPay(Data(excludedOnly.utf8))
        precondition(excludedRows.isEmpty)
        let repeated = try ExternalImportParser.payPay(Data((csv + "\n" + csv.components(separatedBy: "\n")[2]).utf8))
        let review = ImportReview.classify(repeated, records: [])
        precondition(review.last?.locked == true && review.last?.status == "同じ読み込み内の重複")
        let reordered = """
        取引番号,取引内容,取引先,入金金額（円）,出金金額（円）,取引日
        0001,支払い,店舗,-,100,2026/11/22 10:00:00
        """
        let reorderedRows = try ExternalImportParser.payPay(Data(reordered.utf8))
        precondition(reorderedRows[0].issue == nil && reorderedRows[0].origin?.reference == "0001")
        let minutePrecision = reordered.replacingOccurrences(of: "10:00:00", with: "10:00")
        let legacyRows = try ExternalImportParser.payPay(Data(minutePrecision.utf8))
        precondition(legacyRows[0].issue == nil)
        let crlfBOM = Data(("\u{FEFF}" + csv.replacingOccurrences(of: "\n", with: "\r\n")).utf8)
        let crlfRows = try ExternalImportParser.payPay(crlfBOM)
        precondition(crlfRows[0].origin?.fingerprint == parsed[0].origin?.fingerprint)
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
            let actual = ["-", candidate.date, candidate.type.rawValue, candidate.label == TransactionType.unclassifiedLabel ? "#" : candidate.label,
                          candidate.memo, candidate.amount, candidate.origin?.reference ?? "", "false"]
            precondition(actual == expected, "\(input.lastPathComponent): output differs")
            precondition(candidate.transaction?.label == TransactionType.unclassifiedLabel, "Unclassified mail must be registrable")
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
            let emlURL = input.deletingPathExtension().appendingPathExtension("eml")
            if FileManager.default.fileExists(atPath: emlURL.path) {
                let eml = ExternalImportParser.mailEML(try Data(contentsOf: emlURL))
                precondition(eml.issue == nil && eml.date == candidate.date && eml.amount == candidate.amount &&
                             eml.memo == candidate.memo && eml.type == candidate.type &&
                             eml.origin?.identity == candidate.origin?.identity, "\(emlURL.lastPathComponent): output differs")
                print("\(emlURL.lastPathComponent): expected output matched")
            }
        }
    }

    private static func checkEMLEncodings(body: String, expected: ImportCandidate) {
        let from = "From: =?UTF-8?B?5ZCN5YmN?=\r\n <yuchodebit@jp-bank.japanpost.jp>"
        let bytes = Array(body.data(using: .iso2022JP)!)
        let quoted = stride(from: 0, to: bytes.count, by: 24).map { start in
            bytes[start..<min(start + 24, bytes.count)].map { String(format: "=%02X", $0) }.joined()
        }.joined(separator: "=\r\n")
        let plain = from + "\r\nContent-Type: text/plain; charset=ISO-2022-JP\r\n" +
            "Content-Transfer-Encoding: quoted-printable\r\n\r\n" + quoted
        let multipart = """
        \(from)
        Content-Type: multipart/mixed; boundary="fixture"

        --fixture
        Content-Type: text/plain
        Content-Disposition: attachment; filename="note.txt"

        Attachment
        --fixture
        Content-Type: text/plain; charset=UTF-8
        Content-Transfer-Encoding: base64

        \(Data(body.utf8).base64EncodedString())
        --fixture--
        """
        for input in [plain, multipart] {
            let candidate = ExternalImportParser.mailEML(Data(input.utf8))
            precondition(candidate.issue == nil && candidate.date == expected.date &&
                         candidate.amount == expected.amount && candidate.memo == expected.memo &&
                         candidate.origin?.identity == expected.origin?.identity)
        }
        let wrongSender = plain.replacingOccurrences(of: "<yuchodebit@jp-bank.japanpost.jp>",
                                                      with: "<other@example.com>")
        precondition(ExternalImportParser.mailEML(Data(wrongSender.utf8)).issue != nil)
        precondition(ExternalImportParser.mailEML(Data(body.utf8)).issue != nil)
    }

    private static func checkMailBatch(body: String) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "mail")
        let nested = folder.appending(path: "nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let eml = Data(("From: yuchodebit@jp-bank.japanpost.jp\nContent-Type: text/plain; charset=UTF-8\n\n" + body).utf8)
        let single = root.appending(path: "single.eml")
        let message = nested.appending(path: "message.EML")
        try eml.write(to: single)
        try eml.write(to: message)
        try Data("invalid".utf8).write(to: folder.appending(path: "invalid.eml"))
        try eml.write(to: folder.appending(path: "ignored.txt"))
        try fm.createSymbolicLink(at: folder.appending(path: "link.eml"), withDestinationURL: single)

        let archive = root.appending(path: "mail.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-qry", archive.path, "mail"]
        zip.currentDirectoryURL = root
        try zip.run()
        zip.waitUntilExit()
        precondition(zip.terminationStatus == 0)

        let corrupt = root.appending(path: "corrupt.zip")
        try Data("invalid ZIP".utf8).write(to: corrupt)
        let inputs = await MailImportBatch.read([single, folder, archive, corrupt])
        precondition(inputs.map(\.location) == ["single.eml", "mail/invalid.eml", "mail/nested/message.EML",
                                              "mail.zip/mail/invalid.eml", "mail.zip/mail/nested/message.EML",
                                              "corrupt.zip"])
        let candidates = try inputs.dropLast().map { input in
            ExternalImportParser.mailEML(try input.result.get(), location: input.location)
        }
        let suite = "Qaqeibo.mail.batch.tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let ledger = LedgerStore(preferences: preferences)
        try ledger.selectFolder(root)
        let review = ledger.review(candidates)
        precondition(review.filter { $0.issue != nil }.count == 2)
        precondition(review.filter(\.selected).count == 1)
        precondition(review.filter { $0.status == "同じ読み込み内の重複" }.count == 2)
        guard case .failure? = inputs.last?.result else { preconditionFailure("Corrupt ZIP was not reported") }
        let saved = try ledger.commitImport(review, revision: ledger.revision)
        precondition(saved == 1 && ledger.transactions.count == 1)
        precondition(ledger.latestEntryDates[.yuchoMail] == LedgerDate(candidates[0].date))
        try ledger.delete(ledger.transactions[0])
        precondition(ledger.latestEntryDates[.yuchoMail] == nil)
    }

    private static func checkMailAppImport() throws {
        precondition(MailAppImport.cutoffDate(for: .all) == nil)
        let cutoff = MailAppImport.cutoffDate(for: .sinceLastImport(LedgerDate("2026-11-21")!))!
        precondition(cutoff == (2026, 11, 14))
        precondition(MailAppImport.cutoffDate(for: .sinceLastImport(LedgerDate("2026-03-02")!))! == (2026, 2, 23))
        precondition(MailAppImport.cutoffDate(for: .sinceLastImport(LedgerDate("0001-01-04")!))! == (1, 1, 1))
        let referenceDate = ISO8601DateFormatter().date(from: "2026-03-02T16:00:00Z")!
        precondition(MailAppImport.cutoffDate(for: .last30Days, referenceDate: referenceDate)! == (2026, 2, 1))

        let script = MailAppImport.appleScript(cutoff: cutoff)
        for line in [
            #"tell application id "com.apple.mail""#,
            #"every message of inbox whose sender contains "yuchodebit@jp-bank.japanpost.jp""#,
            "set cutoffDate to current date", "set day of cutoffDate to 1", "set year of cutoffDate to 2026",
            "set month of cutoffDate to 11", "set day of cutoffDate to 14", "set time of cutoffDate to 0",
            "and date received ≥ cutoffDate",
        ] {
            precondition(script.contains(line), "Mail script is missing \(line)")
        }
        precondition(!MailAppImport.appleScript(cutoff: nil).contains("cutoffDate"))

        func list(_ fields: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let descriptor = NSAppleEventDescriptor.list()
            for (index, field) in fields.enumerated() {
                descriptor.insert(field, at: index + 1)
            }
            return descriptor
        }

        func message(date: [Int32], id: String, subject: String, source: String) -> NSAppleEventDescriptor {
            list(date.map { NSAppleEventDescriptor(int32: $0) } +
                 [id, subject, source].map { NSAppleEventDescriptor(string: $0) })
        }

        let fixtures = URL(fileURLWithPath: "Qaqeibo/sample", isDirectory: true)
        let firstSource = try String(contentsOf: fixtures.appending(path: "mail0.eml"), encoding: .utf8)
        let secondSource = try String(contentsOf: fixtures.appending(path: "mail1.eml"), encoding: .utf8)
        let first = message(date: [2026, 11, 23, 1, 2], id: "mail0", subject: "明細 0", source: firstSource)
        let second = message(date: [2026, 11, 24, 18, 7], id: "mail1", subject: "明細 1", source: secondSource)
        let duplicate = message(date: [2026, 11, 25, 18, 7], id: "mail1", subject: "重複", source: secondSource)
        let fetched = try MailAppImport.parseDescriptor(list([first, second, duplicate]))
        precondition(fetched.map(\.messageID) == ["mail1", "mail0"])
        precondition(fetched.map(\.location) == ["メール.app / 2026/11/24 18:07", "メール.app / 2026/11/23 01:02"])
        precondition(fetched.map(\.subject) == ["明細 1", "明細 0"])
        precondition(fetched.map(\.rawSource) == [secondSource, firstSource])

        let empty = try MailAppImport.parseDescriptor(list([]))
        precondition(empty.isEmpty)
        let missingDate = message(date: [0, 0, 0, 0, 0], id: "", subject: "明細", source: "")
        let missingSubject = message(date: [2026, 2, 30, 0, 0], id: "", subject: "", source: "")
        let incomplete = try MailAppImport.parseDescriptor(list([missingDate, missingSubject]))
        precondition(incomplete.map(\.location) == ["メール.app / 明細", "メール.app"])
        let unreadable = incomplete[0].asBatchInput()
        let rejected = ExternalImportParser.mailEML(try unreadable.result.get(), location: unreadable.location)
        precondition(rejected.issue != nil && rejected.location == "メール.app / 明細")
        do {
            _ = try MailAppImport.parseDescriptor(list([list([])]))
            preconditionFailure("Malformed Mail.app response accepted")
        } catch MailAppImportError.invalidResponse {}

        let candidates = try fetched.map { message in
            let input = message.asBatchInput()
            return ExternalImportParser.mailEML(try input.result.get(), location: input.location)
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let suite = "Qaqeibo.mail.app.tests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let ledger = LedgerStore(preferences: preferences)
        try ledger.selectFolder(folder)
        let review = ledger.review(candidates)
        precondition(review.count == 2 && review.allSatisfy { $0.issue == nil && $0.selected })
        precondition(review[0].location == fetched[0].location)
        precondition(review[0].memo == "SAIZERIYA" && review[0].label == "外食費" && review[0].matchedRuleKeyword == "SAIZERIYA")
        let count = try ledger.commitImport(review, revision: ledger.revision)
        precondition(count == 2)
        let repeated = ledger.review(candidates)
        precondition(repeated.allSatisfy { !$0.selected && $0.status == "同じ本文を取り込み済み・別取引なら選択" })

        for (number, expected) in [
            (-1743, MailAppImportError.permissionDenied), (-600, .mailNotAvailable),
            (-609, .mailNotAvailable), (-1708, .scriptFailed("Script error")),
        ] {
            let info: NSDictionary = ["NSAppleScriptErrorNumber": number, "NSAppleScriptErrorMessage": "Script error"]
            precondition(MailAppImport.mapAppleScriptError(info) == expected)
        }
    }

}
