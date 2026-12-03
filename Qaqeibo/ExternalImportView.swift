import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExternalImportView: View {
    enum Source: String, Identifiable {
        case paypay, mail
        var id: String { rawValue }
        var title: String { self == .paypay ? "PayPayから読み込み" : "メールから読み込み" }
    }

    let source: Source
    let ledger: LedgerStore
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText = ""
    @State private var candidates: [ImportCandidate]?
    @State private var revision: UUID?
    @State private var errorMessage: String?
    @State private var completed: Int?
    @State private var visibleCount = 100
    @State private var busy = false

    private var selectedCount: Int { candidates?.filter(\.selected).count ?? 0 }
    private var ready: Bool {
        guard let candidates else { return false }
        return selectedCount > 0 && candidates.filter(\.selected).allSatisfy { !$0.locked && $0.transaction != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(source.title).font(.title2.weight(.semibold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            if let completed {
                Label("\(completed)件を登録しました。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if let candidates {
                reviewTable(candidates)
                HStack {
                    Text("登録対象 \(selectedCount)件 / 全\(candidates.count)件")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("選択した取引を登録", action: commit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!ready || busy)
                }
            } else {
                sourceInput
                HStack {
                    Spacer()
                    Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                    if source == .mail {
                        Button("本文を解析", action: parseMail)
                            .buttonStyle(.borderedProminent)
                            .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: candidates == nil ? 640 : 960)
        .frame(minHeight: candidates == nil ? 260 : 500)
        .background(LedgerAppearance.background)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var sourceInput: some View {
        if source == .paypay {
            Text("PayPayアプリからダウンロードした個人向け利用履歴CSVを選択してください。「支払い」「送った金額」を支出、「受け取った金額」を収入として取り込みます。")
                .foregroundStyle(.secondary)
            Button("PayPayのCSVを選択…", action: chooseCSV)
                .disabled(busy)
        } else {
            Text("yuchodebit@jp-bank.japanpost.jp の利用明細を1通分貼り付けてください。初版では確定通知として扱います。本文のみのため送信元は検証できません。")
                .foregroundStyle(.secondary)
                .font(.subheadline)
            TextEditor(text: $bodyText)
                .font(.body.monospaced())
                .frame(height: 230)
                .scrollContentBackground(.hidden)
                .padding(8)
                .ledgerCard()
                .accessibilityLabel("利用明細の本文")
            Text("対応項目の例　ご利用日：2026/11/22　ご利用金額：1,000円　ご利用店名：店舗名")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func reviewTable(_ rows: [ImportCandidate]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ラベルを選択して登録してください。重複候補や削除済みの取引は、内容を確認して登録対象を選べます。")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text("登録").frame(width: 40)
                Text("日付").frame(width: 108)
                Text("区分").frame(width: 62)
                Text("金額（円）").frame(width: 100)
                Text("用途").frame(maxWidth: .infinity, alignment: .leading)
                Text("ラベル").frame(width: 120)
            }
            .font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(Array(rows.prefix(visibleCount).indices), id: \.self) { index in
                        candidateRow(index)
                    }
                    if visibleCount < rows.count {
                        Color.clear.frame(height: 1)
                            .onScrollVisibilityChange(threshold: 1) { visible in
                                if visible { visibleCount += 100 }
                            }
                            .id(visibleCount)
                    }
                }
            }
            .frame(height: 360)
            Text("\(min(visibleCount, rows.count)) / \(rows.count)件を表示")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func candidateRow(_ index: Int) -> some View {
        let candidate = candidates![index]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("登録", isOn: binding(index, \.selected))
                    .labelsHidden()
                    .frame(width: 40)
                    .disabled(candidate.locked)
                TextField("YYYY-MM-DD", text: binding(index, \.date)).frame(width: 108)
                Text(candidate.type.title).frame(width: 62)
                TextField("金額", text: binding(index, \.amount)).frame(width: 100)
                TextField("用途", text: binding(index, \.memo))
                Picker("ラベル", selection: binding(index, \.label)) {
                    Text("未選択").tag("")
                    ForEach(candidate.type.labels, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
            }
            .disabled(candidate.issue != nil)
            .monospacedDigit()
            Text(candidate.location + " · " + (candidate.issue ?? candidate.status))
                .font(.caption)
                .foregroundStyle(candidate.issue == nil ? Color.secondary : .red)
            if candidate.selected && candidate.transaction == nil {
                Text("ラベル、YYYY-MM-DD形式の日付、正の整数円、用途を入力してください。")
                    .font(.caption).foregroundStyle(.red)
            }
            if !candidate.comparisons.isEmpty {
                DisclosureGroup("照合先の取引（\(candidate.comparisons.count)件）") {
                    ForEach(Array(candidate.comparisons.enumerated()), id: \.offset) { _, detail in
                        Text(detail).font(.caption).textSelection(.enabled)
                    }
                }
                .font(.caption)
            }
        }
        .padding(10)
        .ledgerCard()
    }

    private func binding<Value>(_ index: Int, _ keyPath: WritableKeyPath<ImportCandidate, Value>) -> Binding<Value> {
        Binding(get: { candidates![index][keyPath: keyPath] },
                set: { candidates![index][keyPath: keyPath] = $0 })
    }

    private func showReview(_ rows: [ImportCandidate]) {
        candidates = ledger.review(rows)
        revision = ledger.revision
        visibleCount = 100
        errorMessage = rows.isEmpty ? "取り込める行がありません。" : nil
        bodyText = ""
    }

    private func parseMail() {
        showReview([ExternalImportParser.mail(bodyText)])
    }

    private func chooseCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            do {
                showReview(try ledger.payPayCandidates(from: file))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func commit() {
        guard let candidates, let revision else { return }
        busy = true
        defer { busy = false }
        do {
            completed = try ledger.commitImport(candidates, revision: revision)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
