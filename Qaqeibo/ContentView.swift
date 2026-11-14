import AppKit
import SwiftUI

struct ContentView: View {
    let ledger: LedgerStore

    @State private var selectedID: Transaction.ID?
    @State private var editor: TransactionEditor.Context?
    @State private var pendingDeletion: Transaction?
    @State private var errorMessage = ""
    @State private var showingError = false
    @State private var showingMonthPicker = false

    private var selectedTransaction: Transaction? {
        ledger.income.first { $0.id == selectedID } ?? ledger.expenses.first { $0.id == selectedID }
    }

    var body: some View {
        Group {
            if ledger.folder != nil {
                monthlyList
            } else {
                ContentUnavailableView {
                    Label(ledger.loadError == nil ? "保存フォルダを設定" : "取引を読み込めません",
                          systemImage: "folder")
                } description: {
                    Text(ledger.loadError ?? "「書類」フォルダ内の「Qaqeibo」を選択してください。フォルダは選択画面で作成できます。")
                } actions: {
                    Button("保存フォルダを選択…", action: chooseFolder)
                        .buttonStyle(.borderedProminent)
                    if ledger.loadError != nil {
                        Button("再読み込み", action: ledger.restoreFolder)
                    }
                }
            }
        }
        .sheet(item: $editor) { context in
            TransactionEditor(context: context, ledger: ledger)
        }
        .alert("取引を削除しますか？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { transaction in
            Button("削除", role: .destructive) { delete(transaction) }
            Button("キャンセル", role: .cancel) {}
        } message: { transaction in
            Text("\(transaction.date.iso8601)の「\(transaction.memo)」を削除します。")
        }
        .alert("操作できませんでした", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var monthlyList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { shiftMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("前月")
                    .disabled(ledger.month.offset(by: -1) == nil)

                Button(ledger.month.title) { showingMonthPicker.toggle() }
                    .font(.headline)
                    .popover(isPresented: $showingMonthPicker) {
                        MonthPicker(month: ledger.month) { month in
                            selectedID = nil
                            ledger.selectMonth(month)
                            showingMonthPicker = false
                        }
                    }

                Button { shiftMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("翌月")
                    .disabled(ledger.month.offset(by: 1) == nil)

                Spacer()

                Button("編集", systemImage: "pencil") {
                    if let selectedTransaction {
                        editor = .init(transaction: selectedTransaction, month: ledger.month)
                    }
                }
                .disabled(selectedTransaction == nil)

                Button("削除", systemImage: "trash") { pendingDeletion = selectedTransaction }
                    .disabled(selectedTransaction == nil)
            }
            .padding()
            Divider()

            List(selection: $selectedID) {
                transactionSection(.income, transactions: ledger.income)
                transactionSection(.expense, transactions: ledger.expenses)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        .toolbar {
            ToolbarItem {
                Button("取引を追加", systemImage: "plus") {
                    editor = .init(transaction: nil, month: ledger.month)
                }
                .keyboardShortcut("n")
            }
            ToolbarItem {
                Button("保存フォルダを変更", systemImage: "folder", action: chooseFolder)
            }
        }
    }

    private func transactionSection(_ type: TransactionType, transactions: [Transaction]) -> some View {
        Section(type.title) {
            if transactions.isEmpty {
                Text("\(type.title)の取引はありません")
                    .foregroundStyle(.secondary)
            }
            ForEach(transactions) { transaction in
                HStack(spacing: 16) {
                    Text(transaction.date.iso8601)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    Text(transaction.label)
                        .frame(width: 84, alignment: .leading)
                    Text(transaction.memo)
                        .lineLimit(1)
                    Spacer()
                    Text(transaction.amount.formatted(.number.locale(Locale(identifier: "ja_JP"))) + "円")
                        .monospacedDigit()
                }
                .padding(.vertical, 5)
                .tag(transaction.id)
                .contextMenu {
                    Button("編集") { editor = .init(transaction: transaction, month: ledger.month) }
                    Button("削除", role: .destructive) { pendingDeletion = transaction }
                }
            }
        }
    }

    private func shiftMonth(by offset: Int) {
        guard let next = ledger.month.offset(by: offset) else { return }
        selectedID = nil
        ledger.selectMonth(next)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選択"
        panel.message = "「書類」内の「Qaqeibo」フォルダを選択してください。"
        panel.directoryURL = ledger.folder ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents", directoryHint: .isDirectory)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try ledger.selectFolder(url)
                selectedID = nil
            } catch {
                present(error)
            }
        }
    }

    private func delete(_ transaction: Transaction) {
        do {
            try ledger.delete(transaction)
            selectedID = nil
        } catch {
            present(error)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        showingError = true
    }
}

private struct MonthPicker: View {
    @State private var year: String
    @State private var month: Int
    let select: (LedgerMonth) -> Void

    init(month: LedgerMonth, select: @escaping (LedgerMonth) -> Void) {
        _year = State(initialValue: String(month.year))
        _month = State(initialValue: month.month)
        self.select = select
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            TextField("年", text: $year)
            Picker("月", selection: $month) {
                ForEach(1...12, id: \.self) { Text("\($0)月").tag($0) }
            }
            Button("表示") {
                if let year = Int(year) { select(LedgerMonth(year: year, month: month)) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!(1...9999).contains(Int(year) ?? 0))
        }
        .padding()
        .frame(width: 176)
    }
}
