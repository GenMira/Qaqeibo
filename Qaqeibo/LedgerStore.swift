import Foundation
import Observation
import OSLog

@Observable
final class LedgerStore {
    private(set) var transactions: [Transaction] = []
    private(set) var month = LedgerDate.today.month
    private(set) var income: [Transaction] = []
    private(set) var expenses: [Transaction] = []
    private(set) var folder: URL?
    private(set) var loadError: String?

    @ObservationIgnored private var savedData: Data?
    @ObservationIgnored private let preferences: UserDefaults
    private static let bookmarkKey = "ledgerFolderBookmark"
    private static let logger = Logger(subsystem: "Qaqeibo", category: "Ledger")

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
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

    func selectMonth(_ month: LedgerMonth) {
        let start = ContinuousClock.now
        self.month = month
        updateMonth()
        log("selectMonth", count: transactions.count, start: start, success: true)
    }

    func save(_ transaction: Transaction) throws {
        var updated = transactions
        let operation: String
        if let index = updated.firstIndex(where: { $0.id == transaction.id }) {
            updated[index] = transaction
            operation = "edit"
        } else {
            updated.append(transaction)
            operation = "add"
        }
        try persist(updated, operation: operation)
        if month != transaction.date.month { selectMonth(transaction.date.month) }
    }

    func delete(_ transaction: Transaction) throws {
        try persist(transactions.filter { $0.id != transaction.id }, operation: "delete")
    }

    private func openFolder(_ url: URL, refreshBookmark: Bool) throws {
        let start = ContinuousClock.now
        do {
            // NSOpenPanel URLs already carry access. Resolved bookmarks need an explicit scope.
            let opened = try withFolderAccess(url) {
                guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw LedgerError.missingFolder
                }
                let data = try Self.readData(from: Self.transactionFile(in: url))
                let records = try data.map { try TransactionCSV.decode($0) } ?? []
                if refreshBookmark {
                    let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                    preferences.set(bookmark, forKey: Self.bookmarkKey)
                }
                return (records, data)
            }
            transactions = opened.0
            savedData = opened.1
            folder = url
            loadError = nil
            updateMonth()
            log("load", count: transactions.count, start: start, success: true)
        } catch {
            log("load", count: 0, start: start, success: false)
            throw error
        }
    }

    private func persist(_ updated: [Transaction], operation: String) throws {
        let start = ContinuousClock.now
        do {
            guard let folder else { throw LedgerError.missingFolder }
            let file = Self.transactionFile(in: folder)
            let data = TransactionCSV.encode(updated)
            do {
                try withFolderAccess(folder) {
                    guard try Self.readData(from: file) == savedData else { throw LedgerError.changedFile }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                }
            } catch LedgerError.changedFile {
                loadError = LedgerError.changedFile.localizedDescription
                self.folder = nil
                throw LedgerError.changedFile
            }
            savedData = data
            transactions = updated
            updateMonth()
            log(operation, count: updated.count, start: start, success: true)
        } catch {
            log(operation, count: updated.count, start: start, success: false)
            throw error
        }
    }

    private func updateMonth() {
        let matching = transactions.filter { $0.date.month == month }.sorted { $0.date > $1.date }
        income = matching.filter { $0.type == .income }
        expenses = matching.filter { $0.type == .expense }
    }

    private func withFolderAccess<T>(_ url: URL, perform: () throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try perform()
    }

    private static func transactionFile(in folder: URL) -> URL {
        folder.appending(path: "data/transactions.csv", directoryHint: .notDirectory)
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

private enum LedgerError: LocalizedError {
    case missingFolder, changedFile

    var errorDescription: String? {
        switch self {
        case .missingFolder: "保存フォルダを選択してください。"
        case .changedFile: "保存済みのCSVが外部で変更されました。保存フォルダを読み込み直してください。"
        }
    }
}
