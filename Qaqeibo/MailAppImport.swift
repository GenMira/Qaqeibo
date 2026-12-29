import Foundation

nonisolated enum MailAppImport {
    enum Scope: Hashable, Sendable {
        case sinceLastImport(LedgerDate)
        case last30Days
        case all

        // Use the stored date string so hashing does not depend on LedgerDate's actor isolation.
        private var key: String {
            switch self {
            case .sinceLastImport(let latest): latest.iso8601
            case .last30Days: "last30Days"
            case .all: "all"
            }
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
        func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    static let sender = "yuchodebit@jp-bank.japanpost.jp"

    struct FetchedMessage: Equatable, Sendable {
        let receivedAt: String
        let messageID: String
        let subject: String
        let rawSource: String

        var location: String {
            if !receivedAt.isEmpty { return "メール.app / \(receivedAt)" }
            return subject.isEmpty ? "メール.app" : "メール.app / \(subject)"
        }

        func asBatchInput() -> MailImportBatch.Input {
            MailImportBatch.Input(location: location, result: .success(Data(rawSource.utf8)))
        }
    }

    static func cutoffDate(for scope: Scope, referenceDate: Date = .now, calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 60 * 60) ?? .current
        return cal
    }()) -> (year: Int, month: Int, day: Int)? {
        let start: Date
        let offset: Int
        switch scope {
        case .all:
            return nil
        case .last30Days:
            start = referenceDate
            offset = -30
        case .sinceLastImport(let latest):
            let parts = latest.iso8601.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
                return nil
            }
            start = date
            offset = -7
        }

        guard let cutoff = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: cutoff)
        if case .sinceLastImport = scope, parts.era == 0 { return (1, 1, 1) }
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return (year, month, day)
    }

    static func appleScript(cutoff: (year: Int, month: Int, day: Int)?) -> String {
        let dateCondition = cutoff == nil ? "" : " and date received ≥ cutoffDate"
        let script = """
            tell application id "com.apple.mail"
                set matchedMessages to every message of inbox whose sender contains "\(sender)"\(dateCondition)
                set fetchedMessages to {}
                repeat with msg in matchedMessages
                    set {y, m, dy, hr, mn} to {0, 0, 0, 0, 0}
                    set {msgId, subj, rawSource} to {"", "", ""}
                    try
                        set d to date received of msg
                        set {y, m, dy, hr, mn} to {year of d, (month of d) as integer, day of d, hours of d, minutes of d}
                    end try
                    try
                        set fieldValue to message id of msg
                        if fieldValue is not missing value then set msgId to fieldValue as text
                    end try
                    try
                        set fieldValue to subject of msg
                        if fieldValue is not missing value then set subj to fieldValue as text
                    end try
                    try
                        set fieldValue to source of msg
                        if fieldValue is not missing value then set rawSource to fieldValue as text
                    end try
                    set end of fetchedMessages to {y, m, dy, hr, mn, msgId, subj, rawSource}
                end repeat
                return fetchedMessages
            end tell
            """
        guard let cutoff else { return script }
        return """
            set cutoffDate to current date
            set day of cutoffDate to 1
            set year of cutoffDate to \(cutoff.year)
            set month of cutoffDate to \(cutoff.month)
            set day of cutoffDate to \(cutoff.day)
            set time of cutoffDate to 0
            \(script)
            """
    }

    private static let listType = NSAppleEventDescriptor.list().descriptorType
    private static let integerType = NSAppleEventDescriptor(int32: 0).descriptorType

    static func parseDescriptor(_ descriptor: NSAppleEventDescriptor) throws -> [FetchedMessage] {
        guard descriptor.descriptorType == listType else { throw MailAppImportError.invalidResponse }
        var messages: [FetchedMessage] = []
        var seen: Set<String> = []
        for index in 0..<descriptor.numberOfItems {
            guard let row = descriptor.atIndex(index + 1),
                  row.descriptorType == listType, row.numberOfItems == 8 else {
                throw MailAppImportError.invalidResponse
            }
            let messageID = row.atIndex(6)?.stringValue ?? ""
            guard messageID.isEmpty || seen.insert(messageID).inserted else { continue }
            messages.append(FetchedMessage(
                receivedAt: receivedAt(from: row),
                messageID: messageID,
                subject: row.atIndex(7)?.stringValue ?? "",
                rawSource: row.atIndex(8)?.stringValue ?? ""
            ))
        }
        return messages.sorted { $0.receivedAt > $1.receivedAt }
    }

    private static func receivedAt(from row: NSAppleEventDescriptor) -> String {
        let parts = (1...5).compactMap { row.atIndex($0)?.coerce(toDescriptorType: integerType)?.int32Value }
        guard parts.count == 5, (1...9999).contains(parts[0]),
              (0...23).contains(parts[3]), (0...59).contains(parts[4]) else { return "" }
        let date = DateComponents(year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
        guard date.isValidDate(in: Calendar(identifier: .gregorian)) else { return "" }
        return String(format: "%04d/%02d/%02d %02d:%02d", parts[0], parts[1], parts[2], parts[3], parts[4])
    }

    static func mapAppleScriptError(_ errorInfo: NSDictionary?) -> MailAppImportError {
        switch (errorInfo?["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue {
        case -1743: return .permissionDenied
        case -600, -609: return .mailNotAvailable
        default:
            let message = errorInfo?["NSAppleScriptErrorMessage"] as? String
                ?? errorInfo?["NSAppleScriptErrorBriefMessage"] as? String
                ?? ""
            return .scriptFailed(message)
        }
    }

    // NSAppleScript execution blocks, and concurrent executions must be serialized.
    private static let scriptQueue = DispatchQueue(label: "Qaqeibo.MailAppImport")

    @concurrent
    static func fetch(scope: Scope) async throws -> [MailImportBatch.Input] {
        let script = appleScript(cutoff: cutoffDate(for: scope))
        return try await withCheckedThrowingContinuation { continuation in
            scriptQueue.async {
                continuation.resume(with: Result {
                    var errorInfo: NSDictionary?
                    let result = NSAppleScript(source: script)?.executeAndReturnError(&errorInfo)
                    guard errorInfo == nil, let result else { throw mapAppleScriptError(errorInfo) }
                    return try parseDescriptor(result).map { $0.asBatchInput() }
                })
            }
        }
    }
}

nonisolated enum MailAppImportError: LocalizedError, Equatable {
    case permissionDenied
    case mailNotAvailable
    case scriptFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "「メール」アプリへのアクセスが許可されていません。システム設定 ＞ プライバシーとセキュリティ ＞ オートメーション で Qaqeibo の「メール」をオンにしてください。"
        case .mailNotAvailable:
            "「メール」アプリに接続できませんでした。「メール」アプリを起動してから再度お試しください。"
        case .scriptFailed(let detail):
            "「メール」アプリからの取得に失敗しました。\(detail)"
        case .invalidResponse:
            "「メール」アプリから取得したデータの形式を解釈できませんでした。"
        }
    }
}
