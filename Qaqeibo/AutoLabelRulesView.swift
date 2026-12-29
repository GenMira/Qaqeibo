import SwiftUI

struct AutoLabelRulesView: View {
    let ledger: LedgerStore

    @Environment(\.dismiss) private var dismiss
    @State private var selectedType = TransactionType.expense
    @State private var keyword = ""
    @State private var label = TransactionType.expense.assignableLabels[0]
    @State private var editingRule: AutoLabelRule?
    @State private var validationError: String?
    @State private var saveFailure: UUID?
    @State private var confirmingRestore = false

    private var rules: [AutoLabelRule] { ledger.labelRules.filter { $0.type == selectedType } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("自動ラベル設定").font(.title2.weight(.semibold))
            Text("PayPayとゆうちょデビットのメールを取り込むとき、一覧の上から順にキーワードを照合し、最初に一致したルールのラベルを初期値にします。")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("収支区分", selection: $selectedType) {
                Text("支出").tag(TransactionType.expense)
                Text("収入").tag(TransactionType.income)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: selectedType) { _, type in
                label = type.assignableLabels[0]
                keyword = ""
                cancelEdit()
            }

            addForm
            if let validationError {
                Text(validationError).font(.caption).foregroundStyle(.red)
            }

            if rules.isEmpty {
                Text("この収支区分のルールはありません。")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(rules.enumerated()), id: \.element.id) { priority, rule in
                            ruleRow(rule, priority: priority)
                        }
                    }
                    .padding(1)
                }
            }

            Divider()
            HStack {
                Button("初期ルールに戻す") { confirmingRestore = true }
                Spacer()
                Text("\(rules.count)件").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 640, height: 500)
        .background(LedgerAppearance.background)
        .saveFailureNotice($saveFailure)
        .alert("初期ルールに戻しますか？", isPresented: $confirmingRestore) {
            Button("キャンセル", role: .cancel) {}
            Button("初期ルールに戻す", role: .destructive) {
                if saveRules(AutoLabelRule.defaultPresets) { cancelEdit() }
            }
        } message: {
            Text("支出と収入のルールがすべて初期設定に置き換わります。")
        }
    }

    private var addForm: some View {
        HStack(spacing: 10) {
            TextField("キーワード", text: $keyword)
                .onSubmit(addRule)
            labelPicker(for: selectedType, selection: $label)
            Button("追加", action: addRule)
                .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .ledgerCard()
    }

    private func ruleRow(_ rule: AutoLabelRule, priority: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(priority + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, minHeight: 22)
                .background(.quaternary, in: .capsule)
                .accessibilityLabel("優先順位 \(priority + 1)")

            if let draft = Binding($editingRule), draft.wrappedValue.id == rule.id {
                TextField("キーワード", text: draft.keyword)
                    .onSubmit { saveEdit(draft.wrappedValue) }
                labelPicker(for: rule.type, selection: draft.label)
                Button("キャンセル", action: cancelEdit)
                Button("保存") { saveEdit(draft.wrappedValue) }
                    .buttonStyle(.borderedProminent)
            } else {
                Text(rule.keyword)
                    .lineLimit(1)
                    .help(rule.keyword)
                Spacer(minLength: 8)
                Text(rule.label)
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(LedgerAppearance.category(rule.label, in: rule.type).opacity(0.15), in: .capsule)
                HStack(spacing: 10) {
                    Button("編集", systemImage: "pencil") {
                        validationError = nil
                        editingRule = rule
                    }
                    .help("編集")
                    Button("上へ移動", systemImage: "arrow.up") { moveRule(at: priority, by: -1) }
                        .help("上へ移動")
                        .disabled(priority == 0)
                    Button("下へ移動", systemImage: "arrow.down") { moveRule(at: priority, by: 1) }
                        .help("下へ移動")
                        .disabled(priority == rules.count - 1)
                    Button("削除", systemImage: "trash") {
                        saveRules(ledger.labelRules.filter { $0.id != rule.id })
                    }
                    .help("削除")
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
            }
        }
        .padding(10)
        .ledgerCard()
    }

    private func labelPicker(for type: TransactionType, selection: Binding<String>) -> some View {
        Picker("ラベル", selection: selection) {
            ForEach(type.assignableLabels, id: \.self) { label in
                Text(label).tag(label)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 144)
    }

    private func addRule() {
        do {
            let rule = try AutoLabelRule(type: selectedType, keyword: keyword, label: label)
            if saveRules(ledger.labelRules + [rule]) { keyword = "" }
        } catch {
            validationError = error.localizedDescription
        }
    }

    private func cancelEdit() {
        editingRule = nil
        validationError = nil
    }

    private func saveEdit(_ rule: AutoLabelRule) {
        var updated = ledger.labelRules
        guard let index = updated.firstIndex(where: { $0.id == rule.id }) else { return }
        updated[index] = rule
        if saveRules(updated) { cancelEdit() }
    }

    private func moveRule(at priority: Int, by offset: Int) {
        var updated = ledger.labelRules
        let indices = updated.indices.filter { updated[$0].type == selectedType }
        let neighbor = priority + offset
        guard indices.indices.contains(priority), indices.indices.contains(neighbor) else { return }
        updated.swapAt(indices[priority], indices[neighbor])
        saveRules(updated)
    }

    @discardableResult
    private func saveRules(_ updated: [AutoLabelRule]) -> Bool {
        validationError = nil
        do {
            try ledger.saveLabelRules(updated)
            saveFailure = nil
            return true
        } catch is LedgerWriteError {
            saveFailure = UUID()
        } catch {
            validationError = error.localizedDescription
        }
        return false
    }
}
