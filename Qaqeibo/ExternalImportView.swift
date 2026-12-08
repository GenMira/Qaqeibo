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
    @State private var saveFailure: UUID?
    @State private var completed: Int?
    @State private var busy = false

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
            } else if candidates != nil {
                ImportReviewView(candidates: Binding(get: { candidates ?? [] }, set: { candidates = $0 }),
                                 busy: busy, cancel: { dismiss() }, commit: commit)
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
        .saveFailureNotice($saveFailure)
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

    private func showReview(_ rows: [ImportCandidate]) {
        candidates = ledger.review(rows)
        revision = ledger.revision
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
            saveFailure = nil
        } catch is LedgerWriteError {
            errorMessage = nil
            saveFailure = UUID()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
