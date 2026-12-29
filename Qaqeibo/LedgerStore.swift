import Foundation
import Observation
import OSLog

@Observable
final class LedgerStore {
    struct DayGroup: Identifiable {
        let date: LedgerDate
        let transactions: [Transaction]

        var id: String { date.iso8601 }
    }

    private(set) var revision = UUID()
    @ObservationIgnored private var records: [Transaction] = []

    private(set) var days: [DayGroup] = []
    private(set) var transactions: [Transaction] = []
    // A nil source covers records whose CSV data does not distinguish manual input from CSV import.
    private(set) var latestEntryDates: [ImportOrigin.Source?: LedgerDate] = [:]
    private(set) var month = LedgerDate.today.month
    private(set) var income: [Transaction] = []
    private(set) var expenses: [Transaction] = []
    private(set) var incomeSummary = MonthlySummary(type: .income, transactions: [])
    private(set) var expenseSummary = MonthlySummary(type: .expense, transactions: [])
    private(set) var labelRules: [AutoLabelRule]
    private(set) var folder: URL?
    private(set) var loadError: String?

    @ObservationIgnored private var transactionsByMonth: [LedgerMonth: [Transaction]] = [:]
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let defaultLabelRules: [AutoLabelRule]
    private static let bookmarkKey = "ledgerFolderBookmark"
    private static let logger = Logger(subsystem: "Qaqeibo", category: "Ledger")

    init(preferences: UserDefaults = .standard, defaultLabelRules: [AutoLabelRule] = AutoLabelRule.defaultPresets) {
        self.preferences = preferences
        self.defaultLabelRules = defaultLabelRules
        self.labelRules = defaultLabelRules
        restoreFolder()
    }

    func restoreFolder() {
        guard let bookmark = preferences.data(forKey: Self.bookmarkKey) else { return }
        do {
            var isStale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &isStale)
            try openFolder(url, refreshBookmark: isStale)
        } catch {
            folder = nil
            loadError = error.localizedDescription
        }
    }

    func selectFolder(_ url: URL) throws {
        try openFolder(url, refreshBookmark: true)
    }

    func reloadFolder() throws {
        guard let folder else { throw LedgerError.missingFolder }
        try openFolder(folder, refreshBookmark: false)
    }

    func selectMonth(_ month: LedgerMonth) {
        let start = ContinuousClock.now
        self.month = month
        updateMonth()
        log("selectMonth", count: transactions.count, start: start, success: true)
    }

    func save(_ transaction: Transaction) throws {
        var updated = records
        let operation: String
        if let index = updated.firstIndex(where: { $0.id == transaction.id }) {
            var edited = transaction
            edited.origin = records[index].origin
            updated[index] = edited
            operation = "edit"
        } else {
            updated.append(transaction)
            operation = "add"
        }
        try persist(updated, operation: operation)
        if month != transaction.date.month { selectMonth(transaction.date.month) }
    }

    func delete(_ transaction: Transaction) throws {
        var updated = records
        guard let index = updated.firstIndex(where: { $0.id == transaction.id }) else { return }
        if transaction.origin != nil {
            updated[index].isDeleted = true
        } else {
            updated.remove(at: index)
        }
        try persist(updated, operation: "delete")
    }

    func setLabel(for id: UUID, to label: String) throws {
        guard let current = transactions.first(where: { $0.id == id }) else {
            throw ImportFailure("対象の取引が見つかりません。")
        }
        let updated = try Transaction(id: current.id, date: current.date, type: current.type,
                                      label: label, memo: current.memo, amount: current.amount,
                                      origin: current.origin)
        try save(updated)
    }

    func importCSV(from file: URL) throws -> (added: Int, skipped: Int) {
        let start = ContinuousClock.now
        var rowCount = 0
        do {
            guard folder != nil else { throw LedgerError.missingFolder }
            let data = try withSecurityScope(file) { try Data(contentsOf: file) }
            let result = try TransactionCSV.validateImport(data, existing: records)
            rowCount = result.additions.count + result.skipped
            if !result.additions.isEmpty {
                try persist(records + result.additions)
            }
            log("importCSV", count: rowCount, start: start, success: true)
            return (result.additions.filter { !$0.isDeleted }.count, result.skipped)
        } catch {
            log("importCSV", count: rowCount, start: start, success: false)
            throw error
        }
    }

    func exportCSV(matching filter: CSVExportFilter) throws -> (file: URL, count: Int) {
        let start = ContinuousClock.now
        let records = records.filter { filter.matches($0) }
        do {
            guard let folder else { throw LedgerError.missingFolder }
            let output = folder.appending(path: "output", directoryHint: .isDirectory)
            let file = output.appending(path: "transactions-\(UUID().uuidString).csv", directoryHint: .notDirectory)
            try withSecurityScope(folder) {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try TransactionCSV.encode(records).write(to: file, options: .atomic)
            }
            log("exportCSV", count: records.count, start: start, success: true)
            return (file, records.filter { !$0.isDeleted }.count)
        } catch {
            log("exportCSV", count: records.count, start: start, success: false)
            throw error
        }
    }

    func payPayCandidates(from file: URL) throws -> [ImportCandidate] {
        let data = try withSecurityScope(file) { try Data(contentsOf: file) }
        return try ExternalImportParser.payPay(data)
    }

    func review(_ candidates: [ImportCandidate]) -> [ImportCandidate] {
        ImportReview.classify(candidates, records: records, rules: labelRules)
    }

    func reapplyLabelRules(to candidates: [ImportCandidate]) -> [ImportCandidate] {
        ImportReview.reapplyRules(labelRules, to: candidates)
    }

    func saveLabelRules(_ updated: [AutoLabelRule]) throws {
        let start = ContinuousClock.now
        let validated = try AutoLabelRule.validate(updated)
        let data = try AutoLabelRule.encode(validated)
        do {
            guard let folder else { throw LedgerError.missingFolder }
            let file = Self.labelRulesFile(in: folder)
            try withSecurityScope(folder) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            }
        } catch {
            log("saveLabelRules", count: validated.count, start: start, success: false)
            throw LedgerWriteError(cause: error)
        }
        labelRules = validated
        log("saveLabelRules", count: validated.count, start: start, success: true)
    }

    func commitImport(_ candidates: [ImportCandidate], revision expected: UUID) throws -> Int {
        let start = ContinuousClock.now
        let selected = candidates.filter { $0.selected }
        do {
            guard revision == expected else {
                throw ImportFailure("確認中に台帳が更新されました。取り込み画面を閉じて、再度読み込んでください。")
            }
            guard !selected.isEmpty else { throw ImportFailure("登録する取引を選択してください。") }
            let additions = try selected.map { candidate in
                guard !candidate.locked, let transaction = candidate.transaction, transaction.origin != nil else {
                    throw ImportFailure("\(candidate.location)のラベル・日付・金額・用途を確認してください。")
                }
                return transaction
            }
            try persist(records + additions)
            log("externalImport", count: additions.count, start: start, success: true)
            return additions.count
        } catch {
            log("externalImport", count: selected.count, start: start, success: false)
            throw error
        }
    }

    private func openFolder(_ url: URL, refreshBookmark: Bool) throws {
        let start = ContinuousClock.now
        do {
            // NSOpenPanel URLs already carry access. Resolved bookmarks need an explicit scope.
            let (loadedRecords, loadedRules) = try withSecurityScope(url) {
                guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw LedgerError.missingFolder
                }
                let data = try Self.readData(from: Self.transactionFile(in: url))
                let records = try data.map { try TransactionCSV.decode($0) } ?? []
                let rulesData = try Self.readData(from: Self.labelRulesFile(in: url))
                let rules = try rulesData.map { try AutoLabelRule.decode($0) } ?? defaultLabelRules
                if refreshBookmark {
                    let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                    preferences.set(bookmark, forKey: Self.bookmarkKey)
                }
                return (records, rules)
            }
            records = loadedRecords
            labelRules = loadedRules
            transactions = records.filter { !$0.isDeleted }
            revision = UUID()
            folder = url
            loadError = nil
            rebuildMonthIndex()
            log("load", count: transactions.count, start: start, success: true)
        } catch {
            log("load", count: 0, start: start, success: false)
            throw error
        }
    }

    private func persist(_ updated: [Transaction], operation: String) throws {
        let start = ContinuousClock.now
        do {
            try persist(updated)
            log(operation, count: updated.count, start: start, success: true)
        } catch {
            log(operation, count: updated.count, start: start, success: false)
            throw error
        }
    }

    private func persist(_ updated: [Transaction]) throws {
        do {
            guard let folder else { throw LedgerError.missingFolder }
            let file = Self.transactionFile(in: folder)
            let data = TransactionCSV.encode(updated)
            try withSecurityScope(folder) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            }
            records = updated
            transactions = records.filter { !$0.isDeleted }
            revision = UUID()
            rebuildMonthIndex()
        } catch {
            throw LedgerWriteError(cause: error)
        }
    }

    private func rebuildMonthIndex() {
        var dates: [ImportOrigin.Source?: LedgerDate] = [:]
        for transaction in transactions {
            let source = transaction.origin?.source
            let date = transaction.origin.flatMap { LedgerDate($0.originalDate) } ?? transaction.date
            dates[source] = dates[source].map { max($0, date) } ?? date
        }
        latestEntryDates = dates
        transactionsByMonth = Dictionary(grouping: transactions.sorted { $0.date > $1.date }) {
            $0.date.month
        }
        updateMonth()
    }

    private func updateMonth() {
        let matching = transactionsByMonth[month] ?? []
        let byDate = Dictionary(grouping: matching) { $0.date }
        days = byDate.keys.sorted(by: >).map { date in
            DayGroup(date: date, transactions: byDate[date, default: []])
        }
        income = matching.filter { $0.type == .income }
        expenses = matching.filter { $0.type == .expense }

        let start = ContinuousClock.now
        incomeSummary = MonthlySummary(type: .income, transactions: income)
        expenseSummary = MonthlySummary(type: .expense, transactions: expenses)
        log("summarizeMonth", count: matching.count, start: start, success: true)
    }

    private func withSecurityScope<T>(_ url: URL, perform: () throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try perform()
    }

    private static func transactionFile(in folder: URL) -> URL {
        folder.appending(path: "data/transactions.csv", directoryHint: .notDirectory)
    }

    private static func labelRulesFile(in folder: URL) -> URL {
        folder.appending(path: "data/label_rules.json", directoryHint: .notDirectory)
    }

    private static func readData(from file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func log(_ operation: String, count: Int, start: ContinuousClock.Instant, success: Bool) {
        let elapsed = start.duration(to: .now).components
        let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        Self.logger.info("operation=\(operation, privacy: .public) rows=\(count) elapsed_ms=\(milliseconds) success=\(success)")
    }
}

struct LedgerWriteError: LocalizedError {
    let cause: Error
    var errorDescription: String? { cause.localizedDescription }
}

private enum LedgerError: LocalizedError {
    case missingFolder

    var errorDescription: String? {
        "保存フォルダを選択してください。"
    }
}
