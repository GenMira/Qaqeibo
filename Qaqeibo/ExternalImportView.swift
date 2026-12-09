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
                    Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        // Keep the sheet size stable while switching from file selection to review and completion.
        .frame(width: 960, height: 540, alignment: .topLeading)
        .background(LedgerAppearance.background)
        .saveFailureNotice($saveFailure)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var sourceInput: some View {
        if source == .paypay {
            Text("PayPayアプリからダウンロードした個人向け利用履歴CSVを選択してください。「支払い」「送った金額」を支出、「受け取った金額」を収入として取り込みます。")
                .foregroundStyle(.secondary)
            Button("PayPayのCSVを選択…", action: chooseFile)
                .disabled(busy)
        } else {
            Text("ゆうちょデビットの利用明細を含むEMLファイル、ZIPファイル、またはフォルダを選択してください。複数選択できます。")
                .foregroundStyle(.secondary)
            Button("ファイルやフォルダを選択…", action: chooseFile)
                .disabled(busy)
        }
    }

    private func showReview(_ rows: [ImportCandidate]) {
        candidates = ledger.review(rows)
        revision = ledger.revision
        errorMessage = rows.isEmpty ? "取り込める行がありません。" : nil
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = source == .paypay
            ? [.commaSeparatedText]
            : [UTType(filenameExtension: "eml") ?? UTType(importedAs: "public.email-message"), .zip]
        panel.canChooseDirectories = source == .mail
        panel.allowsMultipleSelection = source == .mail
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            do {
                switch source {
                case .paypay: showReview(try ledger.payPayCandidates(from: file))
                case .mail: loadMail(from: panel.urls)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadMail(from urls: [URL]) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            let inputs = await MailImportBatch.read(urls)
            guard !inputs.isEmpty else {
                errorMessage = "選択した場所に .eml ファイルがありません。"
                return
            }
            let rows = inputs.map { input -> ImportCandidate in
                switch input.result {
                case .success(let data): ExternalImportParser.mailEML(data, location: input.location)
                case .failure(let error): .rejected(location: input.location, reason: error.localizedDescription)
                }
            }
            showReview(rows)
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
