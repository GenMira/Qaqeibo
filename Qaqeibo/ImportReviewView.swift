import SwiftUI

struct ImportReviewView: View {
    @Binding var candidates: [ImportCandidate]
    let busy: Bool
    let cancel: () -> Void
    let commit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleCount = 100
    @State private var scrollTarget: Int?

    private var selectedCount: Int { candidates.filter(\.selected).count }
    private var invalidIndex: Int? {
        candidates.firstIndex { $0.selected && ($0.locked || $0.transaction == nil) }
    }
    private var issueIndex: Int? {
        invalidIndex ?? candidates.firstIndex { $0.issue != nil }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                Text("自動ラベル設定に一致した行には初期ラベルが入ります。「未登録」のままでも登録できます。重複候補や用途要確認の行は、内容を確認して登録対象を選んでください。")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Text("登録").frame(width: 32)
                    Text("日付").frame(width: 106)
                    Text("区分").frame(width: 48)
                    Text("金額（円）").frame(width: 96, alignment: .trailing)
                    Text("用途").frame(maxWidth: .infinity, alignment: .leading)
                    Text("ラベル").frame(width: 132)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                Divider()

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(candidates.prefix(visibleCount).indices), id: \.self) { index in
                            candidateRow(index).id(index)
                        }
                        if visibleCount < candidates.count {
                            Color.clear.frame(height: 1)
                                .onScrollVisibilityChange(threshold: 1) { visible in
                                    if visible { visibleCount += 100 }
                                }
                                .id(visibleCount)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 240, idealHeight: 360, maxHeight: 480)
                .task(id: scrollTarget) {
                    guard let scrollTarget else { return }
                    await Task.yield()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(scrollTarget, anchor: .center)
                    }
                    self.scrollTarget = nil
                }

                Divider()
                footer
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(min(visibleCount, candidates.count)) / \(candidates.count)件を表示")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if let issueIndex {
                    Button(invalidIndex == nil ? candidates[issueIndex].status + "の行へ" : "入力エラーの行へ") {
                        visibleCount = max(visibleCount, (issueIndex / 100 + 1) * 100)
                        scrollTarget = issueIndex
                    }
                    .font(.caption)
                }
            }
            HStack {
                Text("登録対象 \(selectedCount)件 / 全\(candidates.count)件")
                    .font(.subheadline.monospacedDigit())
                Spacer()
                Button("キャンセル", action: cancel).keyboardShortcut(.cancelAction)
                Button("選択した取引を登録", action: commit)
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedCount == 0 || invalidIndex != nil || busy)
            }
        }
    }

    private func candidateRow(_ index: Int) -> some View {
        let candidate = candidates[index]
        let invalid = candidate.selected && candidate.transaction == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("登録", isOn: $candidates[index].selected)
                    .labelsHidden().frame(width: 32)
                    .disabled(candidate.locked)
                TextField("YYYY-MM-DD", text: $candidates[index].date).frame(width: 106)
                    .accessibilityLabel(candidate.location + "の日付")
                Text(candidate.type.title).frame(width: 48)
                TextField("金額", text: $candidates[index].amount).frame(width: 96)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel(candidate.location + "の金額")
                TextField("用途", text: $candidates[index].memo)
                    .accessibilityLabel(candidate.location + "の用途")
                labelPicker(index)
                    .frame(width: 132)
            }
            .disabled(candidate.issue != nil)
            .monospacedDigit()

            HStack(alignment: .top, spacing: 8) {
                Text(badgeTitle(candidate))
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(badgeColor(candidate).opacity(0.12), in: .capsule)
                    .foregroundStyle(badgeColor(candidate))
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.location).font(.caption).foregroundStyle(.secondary)
                    if candidate.issue != nil || candidate.status != "新規" {
                        Text(candidate.issue ?? candidate.status)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let keyword = candidate.matchedRuleKeyword {
                    Text("自動設定：\(keyword)")
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary, in: .capsule)
                        .help("自動設定：\(keyword)")
                }
            }
            if invalid {
                Text("日付をYYYY-MM-DD形式、金額を正の整数円で入力し、用途とラベルを確認してください。")
                    .font(.caption).foregroundStyle(.red)
            }
            if !candidate.comparisons.isEmpty {
                DisclosureGroup("照合先を表示（\(candidate.comparisons.count)件）") {
                    ForEach(Array(candidate.comparisons.enumerated()), id: \.offset) { _, detail in
                        Text(detail).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.caption)
            }
        }
        .padding(12)
        .ledgerCard()
        .overlay {
            if invalid {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.red.opacity(0.6))
                    .allowsHitTesting(false)
            }
        }
    }

    private func labelPicker(_ index: Int) -> some View {
        let candidate = candidates[index]
        return TransactionLabelMenu(label: candidate.label, type: candidate.type) { label in
            candidates[index].label = label
            candidates[index].labelEditedManually = true
            candidates[index].matchedRuleKeyword = nil
        }
        .accessibilityLabel(candidate.location + "のラベル、" + candidate.label)
    }

    private func badgeTitle(_ row: ImportCandidate) -> String {
        if row.issue != nil { return row.status }
        if row.locked { return row.status == "同じ読み込み内の重複" ? "重複" : "取り込み済み" }
        if row.status == "新規" { return "新規" }
        if row.status.contains("用途") { return "用途要確認" }
        if row.status.contains("削除") { return "削除済み" }
        if row.status.contains("変更") || row.status.contains("異なる") { return "元データ変更あり" }
        return "重複候補"
    }

    private func badgeColor(_ row: ImportCandidate) -> Color {
        if row.issue != nil || row.locked { return .secondary }
        return row.status == "新規" ? .green : .orange
    }
}
