import SwiftUI

struct MonthlyTransactionsView: View {
    private struct ListScope: Hashable {
        let folder: URL?
        let month: LedgerMonth
        let type: TransactionType?
        let label: String?
    }

    let ledger: LedgerStore
    @Binding var type: TransactionType?
    @Binding var label: String?
    let edit: (Transaction) -> Void
    let delete: (Transaction) -> Void
    let classify: (Transaction, String) -> Void

    private var groups: [LedgerStore.DayGroup] {
        guard type != nil || label != nil else { return ledger.days }
        return ledger.days.compactMap { day in
            let matches = day.transactions.filter {
                (type == nil || $0.type == type) && (label == nil || $0.label == label)
            }
            return matches.isEmpty ? nil : LedgerStore.DayGroup(date: day.date, transactions: matches)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("取引一覧").font(.headline)
                Spacer()
                Picker("収支区分", selection: Binding(get: { type }, set: { selection in
                    type = selection
                    label = nil
                })) {
                    Text("すべて").tag(nil as TransactionType?)
                    Text("支出").tag(TransactionType.expense as TransactionType?)
                    Text("収入").tag(TransactionType.income as TransactionType?)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            HStack(spacing: 12) {
                entryDate("手動入力・CSV", source: nil)
                entryDate("PayPay入力", source: .paypay)
                entryDate("メール入力", source: .yuchoMail)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)

            HStack(spacing: 8) {
                if let type {
                    filterChip(type.title) { self.type = nil }
                }
                if let label {
                    filterChip(label) { self.label = nil }
                }
                Spacer(minLength: 0)
                if label != TransactionType.unclassifiedLabel {
                    Button("未登録のみ") { label = TransactionType.unclassifiedLabel }
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
            Divider()

            let groups = groups
            if groups.isEmpty {
                ContentUnavailableView("対象の取引はありません", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PagedTransactions(groups: groups, edit: edit, delete: delete, classify: classify)
                    .id(ListScope(folder: ledger.folder, month: ledger.month, type: type, label: label))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LedgerAppearance.surface)
    }

    private func entryDate(_ title: String, source: ImportOrigin.Source?) -> some View {
        let date = ledger.latestEntryDates[source]?.iso8601.replacingOccurrences(of: "-", with: "/")
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(date.map { $0 + "まで" } ?? "記録なし")
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func filterChip(_ title: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            Label(title, systemImage: "xmark.circle.fill")
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: .capsule)
        }
        .buttonStyle(.plain)
        .help(title + "の絞り込みを解除")
    }

}

private struct PagedTransactions: View {
    let groups: [LedgerStore.DayGroup]
    let edit: (Transaction) -> Void
    let delete: (Transaction) -> Void
    let classify: (Transaction, String) -> Void

    private static let pageSize = 100
    @State private var limit = Self.pageSize

    private var visibleGroups: [LedgerStore.DayGroup] {
        var remaining = limit
        var visible: [LedgerStore.DayGroup] = []
        for day in groups {
            if remaining == 0 { break }
            if day.transactions.count <= remaining {
                visible.append(day)
                remaining -= day.transactions.count
            } else {
                visible.append(.init(date: day.date, transactions: Array(day.transactions.prefix(remaining))))
                break
            }
        }
        return visible
    }

    var body: some View {
        let total = groups.reduce(0) { $0 + $1.transactions.count }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(visibleGroups) { day in
                    Text(day.date.heading)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 14)
                        .padding(.bottom, 5)
                    ForEach(day.transactions) { transaction in
                        TransactionRow(transaction: transaction, edit: edit, delete: delete, classify: classify)
                    }
                }
                if limit < total {
                    Color.clear
                        .frame(height: 1)
                        .accessibilityHidden(true)
                        .onScrollVisibilityChange(threshold: 1) { isVisible in
                            if isVisible && limit < total {
                                limit += Self.pageSize
                            }
                        }
                        .id(limit)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, limit < total ? 0 : 14)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("\(min(limit, total)) / \(total) 件")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if limit < total {
                    Button("さらに100件表示") { limit += Self.pageSize }
                        .font(.caption)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(LedgerAppearance.background)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

private struct TransactionRow: View {
    let transaction: Transaction
    let edit: (Transaction) -> Void
    let delete: (Transaction) -> Void
    let classify: (Transaction, String) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @FocusState private var actionsFocused: Bool

    var body: some View {
        HStack(spacing: 9) {
            TransactionLabelMenu(label: transaction.label, type: transaction.type) { label in
                classify(transaction, label)
            }
            .help("ラベルを変更")
            .accessibilityLabel("ラベルを変更、現在は" + transaction.label)
            Text(transaction.memo)
                .lineLimit(1)
                .help(transaction.memo)
            Spacer(minLength: 4)
            YenAmount(amount: UInt128(transaction.amount), sign: transaction.type == .income ? "+" : "−")
                .foregroundStyle(LedgerAppearance.tint(transaction.type, in: scheme))
                .font(.body.weight(.medium))
            HStack(spacing: 6) {
                Button { edit(transaction) } label: { Image(systemName: "pencil") }
                    .help("編集").accessibilityLabel("編集")
                Button(role: .destructive) { delete(transaction) } label: { Image(systemName: "trash") }
                    .help("削除").accessibilityLabel("削除")
            }
            .buttonStyle(.borderless)
            .focusable()
            .focused($actionsFocused)
            .opacity(hovered || actionsFocused ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        }
        .padding(.horizontal, 5).padding(.vertical, 7)
        .background(hovered ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { edit(transaction) }
        .contextMenu {
            Button("編集") { edit(transaction) }
            Button("削除", role: .destructive) { delete(transaction) }
        }
        .accessibilityAction(named: Text("編集")) { edit(transaction) }
        .accessibilityAction(named: Text("削除")) { delete(transaction) }
    }
}
