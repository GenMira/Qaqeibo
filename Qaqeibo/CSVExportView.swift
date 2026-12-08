import AppKit
import SwiftUI

struct CSVExportView: View {
    let ledger: LedgerStore

    @Environment(\.dismiss) private var dismiss
    @State private var filter: CSVExportFilter
    @State private var result: (file: URL, count: Int)?
    @State private var saveFailure: UUID?

    init(ledger: LedgerStore) {
        self.ledger = ledger
        _filter = State(initialValue: CSVExportFilter(month: ledger.month))
    }

    private var months: [LedgerMonth] {
        Set(ledger.transactions.map { $0.date.month } + [ledger.month]).sorted {
            ($0.year, $0.month) > ($1.year, $1.month)
        }
    }

    private var labels: [String] {
        if let type = filter.type { return type.labels }
        return TransactionType.income.labels + TransactionType.expense.labels.filter {
            !TransactionType.income.labels.contains($0)
        }
    }

    private var typeSelection: Binding<TransactionType?> {
        Binding {
            filter.type
        } set: { type in
            var selection = filter
            selection.type = type
            if let type, let label = selection.label, !type.labels.contains(label) {
                selection.label = nil
            }
            filter = selection
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("CSVを書き出す").font(.title2.bold())

            if let result {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(result.count)件の取引を保存しました。")
                            .font(.headline.monospacedDigit())
                        Text(result.file.lastPathComponent)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .ledgerCard()
                HStack {
                    Spacer()
                    Button("閉じる") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Finderで開く") {
                        NSWorkspace.shared.activateFileViewerSelecting([result.file])
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Form {
                    Picker("対象月", selection: $filter.month) {
                        Text("全期間").tag(nil as LedgerMonth?)
                        ForEach(months, id: \.self) { Text($0.title).tag($0 as LedgerMonth?) }
                    }
                    Picker("収支区分", selection: typeSelection) {
                        Text("収入と支出").tag(nil as TransactionType?)
                        ForEach(TransactionType.allCases) { Text($0.title).tag($0 as TransactionType?) }
                    }
                    Picker("ラベル", selection: $filter.label) {
                        Text("すべてのラベル").tag(nil as String?)
                        ForEach(labels, id: \.self) { Text($0).tag($0 as String?) }
                    }
                }
                Text("再取り込みの照合情報と、対象条件に一致する削除済み取引の記録も含みます。削除済みの行はdeleted列がtrueです。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("キャンセル") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("書き出す", action: export)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
        .saveFailureNotice($saveFailure)
    }

    private func export() {
        do {
            result = try ledger.exportCSV(matching: filter)
            saveFailure = nil
        } catch {
            saveFailure = UUID()
        }
    }
}
