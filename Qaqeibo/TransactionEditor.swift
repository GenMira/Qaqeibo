import SwiftUI

struct TransactionEditor: View {
    struct Context: Identifiable {
        let id = UUID()
        let transaction: Transaction?
        let month: LedgerMonth
    }

    let context: Context
    let ledger: LedgerStore

    @Environment(\.dismiss) private var dismiss
    @FocusState private var memoFocused: Bool
    @State private var type: TransactionType
    @State private var date: String
    @State private var label: String
    @State private var memo: String
    @State private var amount: String
    @State private var attemptedSave = false
    @State private var saveError: String?

    init(context: Context, ledger: LedgerStore) {
        self.context = context
        self.ledger = ledger
        let transaction = context.transaction
        let today = LedgerDate.today
        let defaultDate = today.month == context.month
            ? today.iso8601
            : String(format: "%04d-%02d-01", context.month.year, context.month.month)
        let initialType = transaction?.type ?? .expense
        _type = State(initialValue: initialType)
        _date = State(initialValue: transaction?.date.iso8601 ?? defaultDate)
        _label = State(initialValue: transaction?.label ?? initialType.labels[0])
        _memo = State(initialValue: transaction?.memo ?? "")
        _amount = State(initialValue: transaction.map { String($0.amount) } ?? "")
    }

    private var suggestions: [String] {
        guard type == .expense, memoFocused else { return [] }
        return Transaction.suggestedMemos(for: memo, in: ledger.transactions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(context.transaction == nil ? "取引を追加" : "取引を編集")
                .font(.title2.bold())

            Form {
                Picker("収支区分", selection: $type) {
                    ForEach(TransactionType.allCases) { Text($0.title).tag($0) }
                }
                TextField("日付", text: $date, prompt: Text("YYYY-MM-DD"))
                if attemptedSave && LedgerDate(date) == nil {
                    validationMessage("有効な日付をYYYY-MM-DD形式で入力してください。")
                }
                Picker("ラベル", selection: $label) {
                    ForEach(type.labels, id: \.self) { Text($0).tag($0) }
                }
                TextField(type.memoTitle, text: $memo)
                    .focused($memoFocused)
                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                memo = suggestion
                            } label: {
                                Text(suggestion).lineLimit(1)
                            }
                        }
                    }
                }
                if attemptedSave && memo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    validationMessage("\(type.memoTitle)を入力してください。")
                }
                TextField("金額（円）", text: $amount)
                if attemptedSave && Transaction.parseAmount(amount) == nil {
                    validationMessage("金額を正の整数で入力してください。")
                }
            }
            .onChange(of: type) { _, newType in
                label = newType.labels[0]
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func validationMessage(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.red)
    }

    private func save() {
        attemptedSave = true
        saveError = nil
        guard let date = LedgerDate(date), let amount = Transaction.parseAmount(amount) else { return }
        let memo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !memo.isEmpty else { return }

        do {
            let transaction = try Transaction(id: context.transaction?.id ?? UUID(), date: date,
                                              type: type, label: label, memo: memo, amount: amount)
            try ledger.save(transaction)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
