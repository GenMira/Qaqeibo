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
    private enum Field: Hashable { case amount, memo }
    private struct Classification {
        var type: TransactionType
        var label: String
    }

    @FocusState private var focusedField: Field?
    @State private var classification: Classification
    @State private var date: String
    @State private var memo: String
    @State private var amount: String
    @State private var attemptedSave = false
    @State private var saveFailure: UUID?
    @State private var highlightedSuggestion: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.gregorianStartDate = .distantPast
        return formatter
    }()

    private var pickerDate: Binding<Date> {
        Binding(
            get: { Self.dateFormatter.date(from: date) ?? .now },
            set: { date = Self.dateFormatter.string(from: $0) }
        )
    }

    private var invalidAmount: Bool { attemptedSave && Transaction.parseAmount(amount) == nil }

    private var invalidMemo: Bool {
        attemptedSave && memo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var type: TransactionType { classification.type }

    private var typeSelection: Binding<TransactionType> {
        Binding {
            type
        } set: { newType in
            guard type != newType else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                classification = Classification(type: newType, label: newType.labels[0])
                highlightedSuggestion = nil
            }
        }
    }

    init(context: Context, ledger: LedgerStore) {
        self.context = context
        self.ledger = ledger
        let transaction = context.transaction
        let today = LedgerDate.today
        let defaultDate = today.month == context.month
            ? today.iso8601
            : String(format: "%04d-%02d-01", context.month.year, context.month.month)
        let initialType = transaction?.type ?? .expense
        _classification = State(initialValue: Classification(type: initialType,
                                                              label: transaction?.label ?? initialType.labels[0]))
        _date = State(initialValue: transaction?.date.iso8601 ?? defaultDate)
        _memo = State(initialValue: transaction?.memo ?? "")
        _amount = State(initialValue: transaction.map { String($0.amount) } ?? "")
    }

    private var suggestions: [String] {
        guard type == .expense, focusedField == .memo else { return [] }
        return Transaction.suggestedMemos(for: memo, in: ledger.transactions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(context.transaction == nil ? "取引を追加" : "取引を編集")
                .font(.title2.bold())

            ScrollView {
                fields.padding(2)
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
        // Keep the sheet size stable as suggestions and validation messages appear.
        .frame(width: 480, height: 400)
        .saveFailureNotice($saveFailure)
        .task { focusedField = .amount }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("収支区分", selection: typeSelection) {
                Text("支出").tag(TransactionType.expense)
                Text("収入").tag(TransactionType.income)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 6) {
                Text("金額").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("¥").font(.title3).foregroundStyle(.secondary)
                    TextField("金額（円）", text: $amount, prompt: Text("0"))
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .amount)
                        .font(.system(.title, design: .rounded, weight: .semibold).monospacedDigit())
                }
                .padding(10)
                .ledgerCard()
                .overlay { validationBorder(invalidAmount) }
                if invalidAmount {
                    validationMessage("金額を正の整数で入力してください。")
                }
            }

            DatePicker("日付", selection: pickerDate,
                       in: Self.dateFormatter.date(from: "0001-01-01")!...Self.dateFormatter.date(from: "9999-12-31")!,
                       displayedComponents: .date)
                .environment(\.calendar, Self.dateFormatter.calendar)
                .environment(\.timeZone, Self.dateFormatter.timeZone)
                .monospacedDigit()

            Picker("ラベル", selection: $classification.label) {
                ForEach(type.labels, id: \.self) { label in
                    Label(label, systemImage: "circle.fill")
                        .foregroundStyle(LedgerAppearance.category(label, in: type))
                        .tag(label)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(type.memoTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField(type.memoTitle, text: $memo)
                    .focused($focusedField, equals: .memo)
                    .onChange(of: memo) { highlightedSuggestion = nil }
                    .onChange(of: focusedField) { highlightedSuggestion = nil }
                    .onKeyPress(.downArrow) { moveSuggestion(by: 1) }
                    .onKeyPress(.upArrow) { moveSuggestion(by: -1) }
                    .onKeyPress(.return) {
                        guard let highlightedSuggestion, suggestions.indices.contains(highlightedSuggestion) else {
                            return .ignored
                        }
                        chooseSuggestion(suggestions[highlightedSuggestion])
                        return .handled
                    }
                    .overlay { validationBorder(invalidMemo) }

                if !suggestions.isEmpty {
                    suggestionList
                }
                if invalidMemo {
                    validationMessage("\(type.memoTitle)を入力してください。")
                }
            }
        }
    }

    private var suggestionList: some View {
        VStack(spacing: 2) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                Button {
                    chooseSuggestion(suggestion)
                } label: {
                    Text(suggestion).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(highlightedSuggestion == index ? Color.accentColor.opacity(0.2) : .clear,
                                    in: .rect(cornerRadius: 5))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(LedgerAppearance.border).allowsHitTesting(false) }
    }

    private func moveSuggestion(by offset: Int) -> KeyPress.Result {
        let count = suggestions.count
        guard count > 0 else { return .ignored }
        if let highlightedSuggestion {
            self.highlightedSuggestion = (highlightedSuggestion + offset + count) % count
        } else {
            highlightedSuggestion = offset > 0 ? 0 : count - 1
        }
        return .handled
    }

    private func chooseSuggestion(_ suggestion: String) {
        memo = suggestion
        highlightedSuggestion = nil
    }

    private func validationBorder(_ invalid: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .strokeBorder(invalid ? Color.red : .clear)
            .allowsHitTesting(false)
    }

    private func validationMessage(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.red)
    }

    private func save() {
        attemptedSave = true
        guard let date = LedgerDate(date), let amount = Transaction.parseAmount(amount) else { return }
        let memo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !memo.isEmpty else { return }

        do {
            let transaction = try Transaction(id: context.transaction?.id ?? UUID(), date: date,
                                              type: type, label: classification.label, memo: memo, amount: amount)
            try ledger.save(transaction)
            dismiss()
        } catch {
            saveFailure = UUID()
        }
    }
}
